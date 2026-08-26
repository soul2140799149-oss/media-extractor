from __future__ import annotations

import logging
import hashlib
import json
import re
import socket
import tempfile
import threading
import time
import zipfile
import uuid
from logging.handlers import RotatingFileHandler
from ipaddress import ip_address, ip_network
from pathlib import Path
from urllib.parse import quote, urlsplit

from flask import Flask, Response, g, has_request_context, jsonify, render_template, request, send_file, stream_with_context
from requests import RequestException
from werkzeug.middleware.proxy_fix import ProxyFix

from config import load_environment_config
from mobileconfig import MobileConfigError, generate_mobileconfig_bytes, validate_webclip_url
from parsers import DouyinParser, ParseError, TwitterParser, XiaohongshuParser
from services.http_client import (
    HTTPClient,
    HTTPClientError,
    HTTPConnectionError,
    HTTPTimeoutError,
    UpstreamHTTPError,
)
from services.image_converter import (
    ImageConversionError,
    image_bytes_to_jpeg,
    image_bytes_to_preview_jpeg,
    response_to_image_bytes,
    response_to_image_file,
)
from services.media_store import MediaStore
from services.ios_image_prepare import IOSImagePreparer
from services.maintenance import MaintenanceService
from services.photo_save_jobs import PhotoSaveJobError, PhotoSaveJobStore, abbreviated_token, utc_iso
from services.rate_limiter import SlidingWindowRateLimiter
from services.twitter_chain import TwitterProviderChain
from services.twitter_browser import TwitterPlaywrightProvider
from services.twitter_fxembed import FxTwitterProvider
from services.twitter_syndication import TwitterSyndicationProvider
from utils.media_assets import ImageAsset, MediaCandidate
from utils.url_utils import (
    URLValidationError,
    extract_first_url,
    host_matches,
    identify_platform,
    normalized_host,
    validate_url,
)


MAX_INPUT_LENGTH = 10_000
RANGE_RE = re.compile(r"^bytes=(?:\d+-\d*|-\d+)$")
SENSITIVE_QUERY_RE = re.compile(r"(?i)(token|xsec_token|share_sign|did|iid)=([^&\s]+)")
PHOTO_PATH_TOKEN_RE = re.compile(
    r"(?i)(/(?:api/photo-save-job|media/photo-save)/)[A-Za-z0-9_-]+"
)
TAILSCALE_CGNAT_NETWORK = ip_network("100.64.0.0/10")
PHOTO_SAVE_HTTP_NOTICE = "当前为局域网测试模式，正式部署需要 HTTPS。"


class RedactAccessLogFilter(logging.Filter):
    def filter(self, record: logging.LogRecord) -> bool:
        def redact(value):
            if isinstance(value, str):
                value = SENSITIVE_QUERY_RE.sub(lambda match: f"{match.group(1)}=<redacted>", value)
                return PHOTO_PATH_TOKEN_RE.sub(lambda match: f"{match.group(1)}<redacted>", value)
            return value

        record.msg = redact(record.msg)
        if isinstance(record.args, tuple):
            record.args = tuple(redact(value) for value in record.args)
        elif isinstance(record.args, dict):
            record.args = {key: redact(value) for key, value in record.args.items()}
        return True


def create_app(test_config: dict | None = None) -> Flask:
    app = Flask(__name__)
    app.config.update(load_environment_config())
    if test_config:
        app.config.update(test_config)
    if app.config["PRODUCTION"]:
        app.debug = False
        if app.config["TRUST_PROXY_HEADERS"]:
            app.wsgi_app = ProxyFix(app.wsgi_app, x_for=1, x_proto=1, x_host=1)
    app.secret_key = str(app.config["SECRET_KEY"])

    log_level = getattr(logging, str(app.config["LOG_LEVEL"]).upper(), logging.WARNING)
    logging.basicConfig(level=log_level, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    app.logger.setLevel(log_level)
    if app.config["LOG_TO_FILE"] and not app.config.get("TESTING"):
        active_log = Path(app.config["APP_LOG_DIR"]) / "service.active.log"
        active_log.unlink(missing_ok=True)
        file_handler = RotatingFileHandler(
            active_log,
            maxBytes=int(app.config["LOG_FILE_MAX_BYTES"]),
            backupCount=int(app.config["LOG_FILE_BACKUP_COUNT"]),
            encoding="utf-8",
        )
        file_handler.setLevel(log_level)
        file_handler.setFormatter(
            logging.Formatter("%(asctime)s %(levelname)s %(name)s: %(message)s")
        )
        file_handler.addFilter(RedactAccessLogFilter())
        logging.getLogger().addHandler(file_handler)
    werkzeug_logger = logging.getLogger("werkzeug")
    werkzeug_logger.setLevel(max(log_level, logging.WARNING))
    if not any(isinstance(item, RedactAccessLogFilter) for item in werkzeug_logger.filters):
        werkzeug_logger.addFilter(RedactAccessLogFilter())

    http_client = app.config.get("HTTP_CLIENT") or HTTPClient(
        proxy_url=str(app.config["OUTBOUND_PROXY_URL"])
    )
    media_store = app.config.get("MEDIA_STORE") or MediaStore(
        ttl_seconds=int(app.config["MEDIA_TOKEN_TTL"]),
        max_entries=int(app.config["MEDIA_STORE_MAX_ENTRIES"]),
        max_tasks=int(app.config["MEDIA_STORE_MAX_TASKS"]),
    )
    app.extensions["http_client"] = http_client
    app.extensions["media_store"] = media_store
    ios_image_preparer = app.config.get("IOS_IMAGE_PREPARER") or IOSImagePreparer(
        http_client,
        Path(app.config["IOS_PHOTO_TEMP_DIR"]),
        max_source_bytes=int(app.config["MAX_IMAGE_SIZE"]),
        jpeg_quality=95,
    )
    photo_save_jobs = app.config.get("PHOTO_SAVE_JOB_STORE") or PhotoSaveJobStore(
        media_store,
        ios_image_preparer,
        Path(app.config["IOS_PHOTO_TEMP_DIR"]),
        ttl_seconds=int(app.config["IOS_PHOTO_JOB_TTL_SECONDS"]),
        image_grace_seconds=int(app.config["IOS_PHOTO_IMAGE_GRACE_SECONDS"]),
        max_manifest_reads=int(app.config["PHOTO_SAVE_MANIFEST_READ_LIMIT"]),
        max_images=int(app.config["IOS_PHOTO_JOB_MAX_IMAGES"]),
        max_active_jobs=int(app.config["IOS_PHOTO_JOB_MAX_ACTIVE_JOBS"]),
        max_total_bytes=int(app.config["IOS_PHOTO_JOB_MAX_TOTAL_BYTES"]),
        prepare_workers=int(app.config["IOS_PHOTO_PREPARE_WORKERS"]),
    )
    app.extensions["photo_save_jobs"] = photo_save_jobs
    rate_limiter = app.config.get("RATE_LIMITER") or SlidingWindowRateLimiter()
    app.extensions["rate_limiter"] = rate_limiter
    maintenance = app.config.get("MAINTENANCE_SERVICE")
    if maintenance is None and not app.config.get("TESTING"):
        maintenance = MaintenanceService(
            (
                Path(app.config["APP_TEMP_DIR"]),
                Path(app.config["APP_CACHE_DIR"]),
                Path(app.config["APP_DOWNLOAD_DIR"]),
                Path(app.config["IOS_PHOTO_TEMP_DIR"]),
                Path(app.config["APP_LOG_DIR"]),
            ),
            ttl_hours=int(app.config["TEMP_FILE_TTL_HOURS"]),
            interval_seconds=int(app.config["TEMP_CLEANUP_INTERVAL_SECONDS"]),
            cleanup_callbacks=(media_store.cleanup_expired, photo_save_jobs.cleanup_expired),
        )
    app.extensions["maintenance_service"] = maintenance
    twitter_provider_chain = app.config.get("TWITTER_PROVIDER_CHAIN")
    if twitter_provider_chain is None:
        twitter_providers = []
        if app.config["TWITTER_SYNDICATION_PROVIDER_ENABLED"]:
            twitter_providers.append(
                TwitterSyndicationProvider(
                    timeout_seconds=int(app.config["TWITTER_SYNDICATION_TIMEOUT_SECONDS"]),
                    proxy_url=str(app.config["OUTBOUND_PROXY_URL"]),
                )
            )
        if app.config["FXTWITTER_PROVIDER_ENABLED"]:
            twitter_providers.append(
                FxTwitterProvider(
                    timeout_seconds=int(app.config["FXTWITTER_TIMEOUT_SECONDS"]),
                    max_attempts=int(app.config["FXTWITTER_MAX_ATTEMPTS"]),
                    proxy_url=str(app.config["OUTBOUND_PROXY_URL"]),
                )
            )
        if app.config["TWITTER_PLAYWRIGHT_PROVIDER_ENABLED"]:
            twitter_providers.append(
                TwitterPlaywrightProvider(
                    timeout_seconds=int(app.config["TWITTER_PLAYWRIGHT_TIMEOUT_SECONDS"]),
                    proxy_url=str(app.config["OUTBOUND_PROXY_URL"]),
                )
            )
        twitter_provider_chain = TwitterProviderChain(twitter_providers)
    app.extensions["twitter_provider_chain"] = twitter_provider_chain
    video_stream_slots = threading.BoundedSemaphore(int(app.config["MAX_CONCURRENT_VIDEO_STREAMS"]))

    def enforce_rate_limit(scope: str, limit: int):
        client_key = request.remote_addr or "unknown"
        allowed, retry_after = rate_limiter.check(f"{scope}:{client_key}", limit)
        if allowed:
            return None
        g.failure_code = "RATE_LIMITED"
        response, status = api_error(
            "请求过于频繁，请稍后重试。",
            429,
            "RATE_LIMITED",
            retryable=True,
        )
        response.headers["Retry-After"] = str(retry_after)
        return response, status

    def build_video_payload(
        asset,
        *,
        resolved_video_id: str,
        platform: str,
        referer: str,
        source_page_url: str,
        asset_position: int = 0,
    ) -> dict[str, object]:
        max_video_candidates = int(app.config["MAX_CANDIDATES_PER_VIDEO"])
        safe_video_candidates: list[MediaCandidate] = []
        for candidate in asset.candidates[:max_video_candidates]:
            if platform == "douyin" and candidate.status == "invalid":
                continue
            try:
                candidate.url = validate_url(candidate.url, purpose="media", platform=platform)
                candidate.referer = candidate.referer or referer
                safe_video_candidates.append(candidate)
            except URLValidationError as exc:
                app.logger.warning(
                    "Unsafe video candidate rejected platform=%s code=%s",
                    platform,
                    classify_url_rejection(exc),
                )
        if not safe_video_candidates:
            raise ParseError("已找到视频数据，但所有视频 CDN 候选均未通过受控安全校验。")

        plan_version = str(app.config["DOUYIN_DOWNLOAD_PLAN_VERSION"]) if platform == "douyin" else ""
        asset_key = f"video:{resolved_video_id}:{asset_position}"
        video_token = media_store.add_candidates(
            safe_video_candidates,
            "video",
            referer,
            platform=platform,
            source_page_url=source_page_url,
            asset_id=f"{asset_key}:preview",
            algorithm_version=str(app.config["MEDIA_CANDIDATE_ALGORITHM_VERSION"]),
            purpose="video_preview",
            candidate_version=safe_video_candidates[0].candidate_version,
            plan_version=plan_version,
        )

        safe_download_candidates: list[MediaCandidate] = []
        for candidate in (asset.download_candidates or asset.candidates)[:max_video_candidates]:
            if platform == "douyin" and candidate.status == "invalid":
                continue
            try:
                candidate.url = validate_url(candidate.url, purpose="media", platform=platform)
                candidate.referer = candidate.referer or referer
                safe_download_candidates.append(candidate)
            except URLValidationError:
                continue
        download_candidates = safe_download_candidates or safe_video_candidates
        download_token = media_store.add_candidates(
            download_candidates,
            "video",
            referer,
            platform=platform,
            source_page_url=source_page_url,
            asset_id=f"{asset_key}:download",
            algorithm_version=str(app.config["MEDIA_CANDIDATE_ALGORITHM_VERSION"]),
            purpose="video_download",
            candidate_version=download_candidates[0].candidate_version,
            plan_version=plan_version,
        )

        poster_proxy_url = None
        safe_posters: list[MediaCandidate] = []
        for candidate in asset.poster_candidates[: int(app.config["MAX_CANDIDATES_PER_IMAGE"])]:
            try:
                candidate.url = validate_url(candidate.url, purpose="media", platform=platform)
                candidate.referer = candidate.referer or referer
                safe_posters.append(candidate)
            except URLValidationError:
                continue
        if safe_posters:
            poster_token = media_store.add_candidates(
                safe_posters,
                "image",
                referer,
                platform=platform,
                source_page_url=source_page_url,
                asset_id=f"{asset_key}:poster",
                algorithm_version=str(app.config["MEDIA_CANDIDATE_ALGORITHM_VERSION"]),
                purpose="image_preview",
                candidate_version=str(app.config["MEDIA_CANDIDATE_ALGORITHM_VERSION"]),
            )
            poster_proxy_url = f"/api/media/image?token={quote(poster_token)}&index={asset_position + 1}"

        format_payloads: list[dict[str, object]] = []
        safe_preview_by_url = {candidate.url: candidate for candidate in safe_video_candidates}
        safe_download_by_url = {candidate.url: candidate for candidate in download_candidates}
        for video_format in asset.formats:
            preview_mirrors = [
                safe_preview_by_url[mirror.url]
                for mirror in video_format.mirrors
                if mirror.url in safe_preview_by_url
            ]
            download_mirrors = [
                safe_download_by_url[mirror.url]
                for mirror in video_format.mirrors
                if mirror.url in safe_download_by_url
            ]
            if not download_mirrors:
                continue
            preview_plan = [
                *preview_mirrors,
                *[item for item in safe_video_candidates if item.url not in {m.url for m in preview_mirrors}],
            ]
            download_plan = [
                *download_mirrors,
                *[item for item in download_candidates if item.url not in {m.url for m in download_mirrors}],
            ]
            format_preview_token = media_store.add_candidates(
                preview_plan,
                "video",
                referer,
                platform=platform,
                source_page_url=source_page_url,
                asset_id=f"{asset_key}:format:{video_format.format_id}:preview",
                algorithm_version=str(app.config["MEDIA_CANDIDATE_ALGORITHM_VERSION"]),
                purpose="video_preview",
                candidate_version=preview_plan[0].candidate_version,
                plan_version=plan_version,
                selected_format_id=video_format.format_id,
            )
            format_download_token = media_store.add_candidates(
                download_plan,
                "video",
                referer,
                platform=platform,
                source_page_url=source_page_url,
                asset_id=f"{asset_key}:format:{video_format.format_id}:download",
                algorithm_version=str(app.config["MEDIA_CANDIDATE_ALGORITHM_VERSION"]),
                purpose="video_download",
                candidate_version=download_plan[0].candidate_version,
                plan_version=plan_version,
                selected_format_id=video_format.format_id,
            )
            format_payloads.append({
                "format_id": video_format.format_id,
                "label": video_format.label,
                "codec": video_format.codec,
                "width": video_format.width,
                "height": video_format.height,
                "bitrate": video_format.bitrate,
                "fps": video_format.fps,
                "filesize": video_format.data_size,
                "protocol": video_format.protocol,
                "extension": video_format.extension,
                "progressive": video_format.progressive,
                "preview_compatible": video_format.preview_compatible,
                "watermark_state": video_format.watermark_state,
                "watermark_verdict": "not_checked",
                "source_strategy": video_format.source_strategy,
                "track_class": video_format.track_class,
                "has_video_track": video_format.has_video_track,
                "has_audio_track": video_format.has_audio_track,
                "mirror_count": len(download_mirrors),
                "preview_url": f"/api/media/video?token={quote(format_preview_token)}",
                "download_url": f"/api/media/video?token={quote(format_download_token)}&download=1",
            })

        return {
            "index": asset_position,
            "title": getattr(asset, "title", ""),
            "description": getattr(asset, "description", ""),
            "uploader": getattr(asset, "uploader", ""),
            "duration": asset.duration,
            "animated_gif": bool(getattr(asset, "animated_gif", False)),
            "proxy_url": f"/api/media/video?token={quote(video_token)}",
            "download_proxy_url": f"/api/media/video?token={quote(download_token)}&download=1",
            "poster_proxy_url": poster_proxy_url,
            "watermark_state": download_candidates[0].watermark_state,
            "candidate_count": len(download_candidates),
            "source_strategy": safe_video_candidates[0].source_strategy,
            "download_source_strategy": download_candidates[0].source_strategy,
            "formats": format_payloads,
            "capture_status": "capture_unavailable",
            "watermark_verdict": "not_checked",
            "candidate_algorithm_version": safe_video_candidates[0].candidate_version,
            "download_plan_version": plan_version,
        }

    @app.before_request
    def begin_request_log() -> None:
        requested_id = request.headers.get("X-Request-ID", "")[:64]
        g.request_id = (
            requested_id
            if re.fullmatch(r"[A-Za-z0-9._-]{1,64}", requested_id)
            else uuid.uuid4().hex
        )
        g.request_started = time.monotonic()
        g.platform = "unknown"
        g.content_id = "unknown"
        g.failure_code = "none"

    @app.after_request
    def security_and_cache_headers(response: Response) -> Response:
        response.headers.setdefault("X-Content-Type-Options", "nosniff")
        response.headers.setdefault("X-Frame-Options", "DENY")
        response.headers.setdefault("Referrer-Policy", "no-referrer")
        response.headers.setdefault(
            "Permissions-Policy",
            "camera=(), microphone=(), geolocation=(), payment=(), usb=()",
        )
        if app.config["PRODUCTION"] and request.is_secure:
            response.headers.setdefault(
                "Strict-Transport-Security", "max-age=31536000; includeSubDomains"
            )
        path = request.path
        if (
            path.startswith("/api/")
            or path.startswith("/media/photo-save/")
            or path == "/ios-photo-callback"
            or path == "/healthz"
            or path.endswith(".mobileconfig")
        ):
            response.headers.setdefault("Cache-Control", "no-store")
        elif path.endswith("/sw.js") or path.endswith("manifest.webmanifest"):
            response.headers["Cache-Control"] = "no-cache"
        elif path.startswith("/static/"):
            response.headers["Cache-Control"] = "public, max-age=3600"
        response.headers.setdefault("X-Request-ID", getattr(g, "request_id", "unknown"))
        if response.status_code >= 400 and getattr(g, "failure_code", "none") == "none":
            g.failure_code = f"HTTP_{response.status_code}"
        if response.status_code >= 400:
            app.logger.warning(
                "Request failed request_id=%s route=%s platform=%s status=%s elapsed_ms=%s code=%s",
                getattr(g, "request_id", "unknown"),
                redacted_request_path(request.path),
                getattr(g, "platform", "unknown"),
                response.status_code,
                int((time.monotonic() - getattr(g, "request_started", time.monotonic())) * 1000),
                getattr(g, "failure_code", "none"),
            )
        return response

    @app.get("/")
    def index() -> str:
        base_url, _ = configured_base_url(app)
        return render_template("index.html", base_url=base_url)

    @app.get("/healthz")
    def healthz():
        return jsonify({
            "status": "ok",
            "service": "media-extractor",
            "version": "2026.07-deploy-v1",
            "environment": "production" if app.config["PRODUCTION"] else "development",
        })

    @app.get("/install")
    def install_page():
        base_url, base_url_error = configured_base_url(app)
        return render_template(
            "install.html",
            app_name="媒体提取器",
            base_url=base_url,
            base_url_error=base_url_error,
            local_http=bool(base_url and base_url.startswith("http://")),
        )

    @app.get("/install-shortcut")
    def install_shortcut_page():
        photo_base_url, photo_base_error = configured_photo_base_url(app)
        local_http_test_mode = bool(
            photo_base_url and urlsplit(photo_base_url).scheme.lower() == "http"
        )
        return render_template(
            "install-shortcut.html",
            shortcut_name="媒体提取器保存",
            photo_base_url=photo_base_url,
            photo_base_error=photo_base_error,
            local_http_test_mode=local_http_test_mode,
            local_http_notice=PHOTO_SAVE_HTTP_NOTICE,
        )

    @app.get("/ios-photo-callback")
    def ios_photo_callback():
        callback_state = str(request.args.get("photo_save", "")).strip().lower()
        result_text = sanitize_callback_text(request.args.get("result", ""), maximum=200)
        error_text = sanitize_callback_text(request.args.get("errorMessage", ""), maximum=160)
        saved = total = None
        saved_match = re.search(r"(?:^|&)saved=(\d+)(?:&|$)", result_text)
        total_match = re.search(r"(?:^|&)total=(\d+)(?:&|$)", result_text)
        if saved_match and total_match:
            saved = int(saved_match.group(1))
            total = int(total_match.group(1))
        if callback_state == "success":
            heading = "照片保存完成"
            message = f"已保存 {saved}/{total} 张图片" if saved is not None and total is not None else "快捷指令已执行完成。"
        elif callback_state == "cancel":
            heading = "已取消保存"
            message = "没有继续执行照片保存任务。"
        else:
            callback_state = "error"
            heading = "照片保存未完成"
            message = error_text or "快捷指令返回了错误，请重新解析后再试。"
            app.logger.warning(
                "iOS photo callback failed request_id=%s",
                getattr(g, "request_id", "unknown"),
            )
        return render_template(
            "ios-photo-callback.html",
            callback_state=callback_state,
            heading=heading,
            message=message,
            trace_id=getattr(g, "request_id", "unknown"),
        )

    @app.get("/install/media-extractor.mobileconfig")
    def download_mobileconfig():
        base_url, base_url_error = configured_base_url(app)
        if not base_url:
            return api_error(base_url_error or "APP_BASE_URL 未配置。", 503)
        icon_path = Path(app.root_path) / "static" / "icons" / "apple-touch-icon.png"
        try:
            profile = generate_mobileconfig_bytes(
                url=base_url,
                icon_bytes=icon_path.read_bytes(),
                name="媒体提取器",
                identifier="com.mediaextractor.webclip",
                organization="Media Extractor",
                description="将当前媒体提取器网站添加到 iPhone 主屏幕",
                removable=True,
                fullscreen=True,
                allow_http=not bool(app.config["PRODUCTION"]),
            )
        except (OSError, MobileConfigError) as exc:
            app.logger.error(
                "Could not generate mobileconfig error_type=%s",
                exc.__class__.__name__,
            )
            return api_error(f"无法生成描述文件：{exc}", 503)
        return Response(
            profile,
            status=200,
            headers={
                "Content-Type": "application/x-apple-aspen-config",
                "Content-Disposition": 'attachment; filename="media-extractor.mobileconfig"',
                "Cache-Control": "no-store",
            },
        )

    @app.post("/api/parse")
    def parse_api():
        limited = enforce_rate_limit("parse", int(app.config["PARSE_RATE_LIMIT_PER_MINUTE"]))
        if limited is not None:
            return limited
        data = request.get_json(silent=True)
        if not isinstance(data, dict) or not isinstance(data.get("text"), str):
            return api_error("请提交包含 text 字段的 JSON。", 400)
        text = data["text"].strip()
        if not text:
            return api_error("请先粘贴分享内容。", 400)
        if len(text) > MAX_INPUT_LENGTH:
            return api_error(f"分享内容过长，请控制在 {MAX_INPUT_LENGTH} 个字符以内。", 400)

        try:
            share_url = extract_first_url(text)
            platform = identify_platform(share_url)
            try:
                validate_url(share_url, purpose="page")
            except URLValidationError as exc:
                if platform == "xiaohongshu":
                    raise ParseError(str(exc), "XHS_INVALID_URL") from exc
                raise
            g.platform = platform
            if platform == "douyin":
                parser = DouyinParser(http_client)
            elif platform == "xiaohongshu":
                parser = XiaohongshuParser(http_client)
            else:
                if not app.config["TWITTER_ENABLED"]:
                    raise ParseError("X/Twitter 解析功能当前未启用。", "TWITTER_DISABLED")
                parser = TwitterParser(twitter_provider_chain)
            if platform == "twitter":
                result = parser.parse(share_url, trace_id=g.request_id)
            else:
                result = parser.parse(share_url)
            parsed_video_assets = list(result.video_assets)
            # Twitter multi-video assets are serialized below. The old single-video
            # branch remains untouched for Douyin and Xiaohongshu regression safety.
            if platform == "twitter":
                result.video_asset = None
                result.video = None
            g.content_id = result.content_id or "unknown"

            source_page_url = result.source_page_url or share_url
            referer = media_referer(platform, source_page_url)
            image_payload: list[dict[str, object]] = []
            image_tokens: list[str] = []
            known_only_assets = 0
            parsed_assets = result.image_assets or [
                ImageAsset(
                    index=index,
                    platform=platform,
                    candidates=[MediaCandidate(media_url, "legacy_parser", priority=100)],
                )
                for index, media_url in enumerate(result.images)
            ]
            max_images = int(app.config["MAX_IMAGES_PER_POST"])
            max_candidates = int(app.config["MAX_CANDIDATES_PER_IMAGE"])
            for asset in parsed_assets[:max_images]:
                safe_candidates: list[MediaCandidate] = []
                for candidate in asset.candidates[:max_candidates]:
                    try:
                        candidate.url = validate_url(candidate.url, purpose="media", platform=platform)
                        candidate.referer = candidate.referer or referer
                        safe_candidates.append(candidate)
                    except URLValidationError as exc:
                        app.logger.warning(
                            "Unsafe image candidate rejected platform=%s code=%s",
                            platform,
                            classify_url_rejection(exc),
                        )
                if not safe_candidates:
                    app.logger.warning("Image asset rejected platform=%s code=no_safe_candidate", platform)
                    continue
                if platform == "xiaohongshu":
                    confirmed_candidates = [
                        candidate
                        for candidate in safe_candidates
                        if not candidate.is_known_watermarked_source
                    ]
                    if not confirmed_candidates:
                        known_only_assets += 1
                        app.logger.warning(
                            "Image asset rejected platform=xiaohongshu code=only_known_watermarked_images",
                        )
                        continue
                    safe_candidates = confirmed_candidates
                    def xhs_proxy_order(candidate: MediaCandidate) -> tuple[int, int]:
                        source = candidate.source_field.upper()
                        explicit_original = any(marker in source for marker in ("ORI", "ORIGINAL", "RAW", "DWN", "DLD"))
                        if explicit_original:
                            return (0, candidate.priority)
                        if candidate.source_field.startswith("token."):
                            return (2, candidate.priority)
                        if candidate.source_field.startswith("file_id."):
                            return (2, candidate.priority)
                        return (1, candidate.priority)

                    safe_candidates.sort(key=xhs_proxy_order)
                preview_candidates = [
                    candidate for candidate in safe_candidates if candidate.is_watermarked is not True
                ]
                if platform == "xiaohongshu":
                    def xhs_preview_order(candidate: MediaCandidate) -> tuple[int, int]:
                        source = candidate.source_field
                        if source.startswith("infoList.") and "DFT" in source.upper() and "H5_DTL" not in source.upper():
                            return (0, candidate.priority)
                        if source.startswith("infoList.") and "PRV" in source.upper():
                            return (1, candidate.priority)
                        if source == "urlDefault":
                            return (2, candidate.priority)
                        if source == "urlPre":
                            return (3, candidate.priority)
                        if source.startswith("infoList.") and "H5_DTL" not in source.upper():
                            return (4, candidate.priority)
                        return (5, candidate.priority)
                    preview_candidates.sort(key=xhs_preview_order)
                elif platform == "douyin":
                    def douyin_preview_order(candidate: MediaCandidate) -> tuple[int, int]:
                        source = candidate.source_field
                        if source == "display_image":
                            return (0, candidate.priority)
                        if source in {"url_list", "urlList", "url"}:
                            return (1, candidate.priority)
                        if source == "origin_image":
                            return (2, candidate.priority)
                        return (3, candidate.priority)
                    preview_candidates.sort(key=douyin_preview_order)
                if not preview_candidates:
                    preview_candidates = safe_candidates
                preview_token = media_store.add_candidates(
                    preview_candidates,
                    "image",
                    referer,
                    platform=platform,
                    source_page_url=source_page_url,
                    asset_id=f"image:{asset.index}:preview",
                    algorithm_version=str(app.config["IMAGE_PREVIEW_ALGORITHM_VERSION"]),
                    purpose="image_preview",
                    candidate_version=str(app.config["MEDIA_CANDIDATE_ALGORITHM_VERSION"]),
                )
                download_token = media_store.add_candidates(
                    safe_candidates,
                    "image",
                    referer,
                    platform=platform,
                    source_page_url=source_page_url,
                    asset_id=f"image:{asset.index}:download",
                    algorithm_version=str(app.config["MEDIA_CANDIDATE_ALGORITHM_VERSION"]),
                    purpose="image_download_original",
                    candidate_version=str(app.config["MEDIA_CANDIDATE_ALGORITHM_VERSION"]),
                )
                image_tokens.append(download_token)
                index = len(image_payload) + 1
                preview_url = f"/api/media/image?token={quote(preview_token)}&index={index}"
                download_url = f"/api/media/image?token={quote(download_token)}&index={index}&download=1"
                live_photo_payload = None
                safe_live_candidates: list[MediaCandidate] = []
                for live_candidate in asset.live_video_candidates[: int(app.config["MAX_CANDIDATES_PER_VIDEO"])]:
                    try:
                        live_candidate.url = validate_url(live_candidate.url, purpose="media", platform=platform)
                        live_candidate.referer = live_candidate.referer or referer
                        safe_live_candidates.append(live_candidate)
                    except URLValidationError:
                        continue
                if safe_live_candidates:
                    live_preview_token = media_store.add_candidates(
                        safe_live_candidates,
                        "video",
                        referer,
                        platform=platform,
                        source_page_url=source_page_url,
                        asset_id=f"image:{asset.index}:live:preview",
                        purpose="live_photo_preview",
                        candidate_version=safe_live_candidates[0].candidate_version,
                    )
                    live_download_token = media_store.add_candidates(
                        safe_live_candidates,
                        "video",
                        referer,
                        platform=platform,
                        source_page_url=source_page_url,
                        asset_id=f"image:{asset.index}:live:download",
                        purpose="live_photo_download",
                        candidate_version=safe_live_candidates[0].candidate_version,
                    )
                    live_photo_payload = {
                        "preview_url": f"/api/media/video?token={quote(live_preview_token)}",
                        "download_url": f"/api/media/video?token={quote(live_download_token)}&download=1",
                        "candidate_count": len(safe_live_candidates),
                    }
                image_payload.append(
                    {
                        "url": safe_candidates[0].url,
                        "proxy_url": preview_url,
                        "preview_url": preview_url,
                        "download_url": download_url,
                        "previewUrl": preview_url,
                        "downloadUrl": download_url,
                        "asset_id": f"{platform}:image:{asset.index}",
                        "width": asset.width,
                        "height": asset.height,
                        "live_photo": live_photo_payload,
                    }
                )

            if known_only_assets and not result.video_asset:
                raise ParseError("未取得可确认的原始图片候选，请稍后重试。")

            video_payload = None
            if result.video_asset:
                resolved_video_id = result.content_id or result.video_asset.resource_id or "unknown"
                max_video_candidates = int(app.config["MAX_CANDIDATES_PER_VIDEO"])
                safe_video_candidates: list[MediaCandidate] = []
                for candidate in result.video_asset.candidates[:max_video_candidates]:
                    if platform == "douyin" and candidate.status == "invalid":
                        continue
                    try:
                        candidate.url = validate_url(candidate.url, purpose="media", platform=platform)
                        candidate.referer = candidate.referer or referer
                        safe_video_candidates.append(candidate)
                    except URLValidationError as exc:
                        app.logger.warning(
                            "Unsafe video candidate rejected platform=%s code=%s",
                            platform,
                            classify_url_rejection(exc),
                        )
                if not safe_video_candidates:
                    raise ParseError("已找到视频数据，但所有视频 CDN 候选均未通过受控安全校验。")
                video_token = media_store.add_candidates(
                    safe_video_candidates,
                    "video",
                    referer,
                    platform=platform,
                    source_page_url=source_page_url,
                    asset_id=f"video:{resolved_video_id}:preview",
                    algorithm_version=str(app.config["MEDIA_CANDIDATE_ALGORITHM_VERSION"]),
                    purpose="video_preview",
                    candidate_version=safe_video_candidates[0].candidate_version,
                    plan_version=str(app.config["DOUYIN_DOWNLOAD_PLAN_VERSION"]) if platform == "douyin" else "",
                )

                safe_download_candidates: list[MediaCandidate] = []
                for candidate in (result.video_asset.download_candidates or result.video_asset.candidates)[:max_video_candidates]:
                    if platform == "douyin" and candidate.status == "invalid":
                        continue
                    try:
                        candidate.url = validate_url(candidate.url, purpose="media", platform=platform)
                        candidate.referer = candidate.referer or referer
                        safe_download_candidates.append(candidate)
                    except URLValidationError:
                        continue
                download_token = media_store.add_candidates(
                    safe_download_candidates or safe_video_candidates,
                    "video",
                    referer,
                    platform=platform,
                    source_page_url=source_page_url,
                    asset_id=f"video:{resolved_video_id}:download",
                    algorithm_version=str(app.config["MEDIA_CANDIDATE_ALGORITHM_VERSION"]),
                    purpose="video_download",
                    candidate_version=(safe_download_candidates or safe_video_candidates)[0].candidate_version,
                    plan_version=str(app.config["DOUYIN_DOWNLOAD_PLAN_VERSION"]) if platform == "douyin" else "",
                )

                poster_proxy_url = None
                safe_posters: list[MediaCandidate] = []
                for candidate in result.video_asset.poster_candidates[: int(app.config["MAX_CANDIDATES_PER_IMAGE"])]:
                    try:
                        candidate.url = validate_url(candidate.url, purpose="media", platform=platform)
                        candidate.referer = candidate.referer or referer
                        safe_posters.append(candidate)
                    except URLValidationError:
                        continue
                if safe_posters:
                    poster_token = media_store.add_candidates(
                        safe_posters,
                        "image",
                        referer,
                        platform=platform,
                        source_page_url=source_page_url,
                        asset_id="video:poster",
                        algorithm_version=str(app.config["MEDIA_CANDIDATE_ALGORITHM_VERSION"]),
                        purpose="image_preview",
                        candidate_version=str(app.config["MEDIA_CANDIDATE_ALGORITHM_VERSION"]),
                    )
                    poster_proxy_url = f"/api/media/image?token={quote(poster_token)}&index=1"
                format_payloads: list[dict[str, object]] = []
                safe_preview_by_url = {candidate.url: candidate for candidate in safe_video_candidates}
                safe_download_by_url = {candidate.url: candidate for candidate in safe_download_candidates or safe_video_candidates}
                for video_format in result.video_asset.formats:
                    preview_mirrors = [safe_preview_by_url[mirror.url] for mirror in video_format.mirrors if mirror.url in safe_preview_by_url]
                    download_mirrors = [safe_download_by_url[mirror.url] for mirror in video_format.mirrors if mirror.url in safe_download_by_url]
                    if not download_mirrors:
                        continue
                    preview_plan = [
                        *preview_mirrors,
                        *[candidate for candidate in safe_video_candidates if candidate.url not in {item.url for item in preview_mirrors}],
                    ]
                    download_plan = [
                        *download_mirrors,
                        *[candidate for candidate in (safe_download_candidates or safe_video_candidates) if candidate.url not in {item.url for item in download_mirrors}],
                    ]
                    format_preview_token = media_store.add_candidates(
                        preview_plan,
                        "video",
                        referer,
                        platform=platform,
                        source_page_url=source_page_url,
                        asset_id=f"video:{resolved_video_id}:format:{video_format.format_id}:preview",
                        algorithm_version=str(app.config["MEDIA_CANDIDATE_ALGORITHM_VERSION"]),
                        purpose="video_preview",
                        candidate_version=preview_plan[0].candidate_version,
                        plan_version=str(app.config["DOUYIN_DOWNLOAD_PLAN_VERSION"]) if platform == "douyin" else "",
                        selected_format_id=video_format.format_id,
                    )
                    format_download_token = media_store.add_candidates(
                        download_plan,
                        "video",
                        referer,
                        platform=platform,
                        source_page_url=source_page_url,
                        asset_id=f"video:{resolved_video_id}:format:{video_format.format_id}:download",
                        algorithm_version=str(app.config["MEDIA_CANDIDATE_ALGORITHM_VERSION"]),
                        purpose="video_download",
                        candidate_version=download_plan[0].candidate_version,
                        plan_version=str(app.config["DOUYIN_DOWNLOAD_PLAN_VERSION"]) if platform == "douyin" else "",
                        selected_format_id=video_format.format_id,
                    )
                    format_payloads.append({
                        "format_id": video_format.format_id,
                        "label": video_format.label,
                        "codec": video_format.codec,
                        "width": video_format.width,
                        "height": video_format.height,
                        "bitrate": video_format.bitrate,
                        "progressive": video_format.progressive,
                        "preview_compatible": video_format.preview_compatible,
                        "watermark_state": video_format.watermark_state,
                        "watermark_verdict": "not_checked",
                        "source_strategy": video_format.source_strategy,
                        "track_class": video_format.track_class,
                        "has_video_track": video_format.has_video_track,
                        "has_audio_track": video_format.has_audio_track,
                        "mirror_count": len(download_mirrors),
                        "preview_url": f"/api/media/video?token={quote(format_preview_token)}",
                        "download_url": f"/api/media/video?token={quote(format_download_token)}&download=1",
                    })
                video_payload = {
                    "proxy_url": f"/api/media/video?token={quote(video_token)}",
                    "download_proxy_url": f"/api/media/video?token={quote(download_token)}&download=1",
                    "poster_proxy_url": poster_proxy_url,
                    "watermark_state": safe_download_candidates[0].watermark_state if safe_download_candidates else safe_video_candidates[0].watermark_state,
                    "candidate_count": len(safe_download_candidates or safe_video_candidates),
                    "source_strategy": safe_video_candidates[0].source_strategy,
                    "download_source_strategy": (safe_download_candidates or safe_video_candidates)[0].source_strategy,
                    "formats": format_payloads,
                    "capture_status": "capture_unavailable",
                    "watermark_verdict": "not_checked",
                    "candidate_algorithm_version": safe_video_candidates[0].candidate_version,
                    "download_plan_version": str(app.config["DOUYIN_DOWNLOAD_PLAN_VERSION"]) if platform == "douyin" else "",
                }
            elif result.video:
                try:
                    safe_video_url = validate_url(result.video, purpose="media", platform=platform)
                    legacy_candidate = MediaCandidate(
                        safe_video_url,
                        "page_structured_video_fallback",
                        kind="video",
                        status="fallback_playback",
                        watermark_risk="unknown",
                        watermark_state="unknown",
                        candidate_id=f"{platform}-video-fallback-0",
                        source_path="page.structured_video",
                        source_schema="public_page_metadata",
                        source_group="playback_fallback",
                        candidate_version=(
                            str(app.config["DOUYIN_VIDEO_CANDIDATE_VERSION"])
                            if platform == "douyin" else ""
                        ),
                    )
                    video_token = media_store.add_candidates(
                        [legacy_candidate],
                        "video",
                        referer,
                        platform=platform,
                        source_page_url=source_page_url,
                        asset_id="video:unknown:preview",
                        purpose="video_preview",
                        candidate_version=legacy_candidate.candidate_version,
                        plan_version=str(app.config["DOUYIN_DOWNLOAD_PLAN_VERSION"]) if platform == "douyin" else "",
                    )
                    download_token = media_store.add_candidates(
                        [legacy_candidate],
                        "video",
                        referer,
                        platform=platform,
                        source_page_url=source_page_url,
                        asset_id="video:unknown:download",
                        purpose="video_download",
                        candidate_version=legacy_candidate.candidate_version,
                        plan_version=str(app.config["DOUYIN_DOWNLOAD_PLAN_VERSION"]) if platform == "douyin" else "",
                    )
                    video_payload = {
                        "proxy_url": f"/api/media/video?token={quote(video_token)}",
                        "download_proxy_url": f"/api/media/video?token={quote(download_token)}&download=1",
                        "poster_proxy_url": None,
                        "watermark_state": "unknown",
                        "candidate_count": 1,
                        "watermark_verdict": "not_checked",
                    }
                except URLValidationError as exc:
                    app.logger.warning(
                        "Unsafe parsed video rejected platform=%s code=%s",
                        platform,
                        classify_url_rejection(exc),
                    )

            video_payloads: list[dict[str, object]] = []
            if platform == "twitter":
                for asset_position, asset in enumerate(parsed_video_assets[:8]):
                    try:
                        video_payloads.append(
                            build_video_payload(
                                asset,
                                resolved_video_id=result.content_id or asset.resource_id or str(asset_position),
                                platform=platform,
                                referer=referer,
                                source_page_url=source_page_url,
                                asset_position=asset_position,
                            )
                        )
                    except ParseError as exc:
                        app.logger.warning(
                            "Twitter video asset rejected code=%s",
                            classify_parse_error(exc),
                        )
                video_payload = video_payloads[0] if video_payloads else None
            elif video_payload:
                video_payloads = [video_payload]

            if not image_payload and not video_payload:
                if known_only_assets:
                    raise ParseError("未取得可确认的原始图片候选，请稍后重试。")
                raise ParseError("解析结果中的媒体地址未通过安全校验，无法提供下载。")
            content_type = "mixed" if image_payload and video_payload else "image" if image_payload else "video"
            task_token = media_store.create_task(result.title, image_tokens)
            photo_save_payload = None
            if image_tokens and app.config["IOS_PHOTO_SAVE_ENABLED"]:
                photo_base_url, photo_base_error = configured_photo_base_url(app)
                if photo_base_url:
                    try:
                        creation = photo_save_jobs.create_jobs(result.title, image_tokens)
                        local_http_test_mode = urlsplit(photo_base_url).scheme.lower() == "http"
                        all_job_url = f"{photo_base_url}/api/photo-save-job/{quote(creation.all_job_token)}"
                        single_job_urls = [
                            f"{photo_base_url}/api/photo-save-job/{quote(token)}"
                            for token in creation.single_job_tokens
                        ]
                        photo_save_payload = {
                            "available": True,
                            "status": "preparing",
                            "all_job_url": all_job_url,
                            "all_job_text_url": f"{all_job_url}/urls.txt",
                            "all_job_status_url": f"{all_job_url}/status",
                            "single_job_urls": single_job_urls,
                            "single_job_text_urls": [f"{url}/urls.txt" for url in single_job_urls],
                            "single_job_status_urls": [f"{url}/status" for url in single_job_urls],
                            "callback_url": f"{photo_base_url}/ios-photo-callback",
                            "install_url": f"{photo_base_url}/install-shortcut",
                            "expires_at": utc_iso(creation.expires_at),
                            "local_http_test_mode": local_http_test_mode,
                            "notice": PHOTO_SAVE_HTTP_NOTICE if local_http_test_mode else "",
                        }
                    except PhotoSaveJobError as exc:
                        app.logger.warning(
                            "iOS photo jobs unavailable code=%s images=%s",
                            exc.code,
                            len(image_tokens),
                        )
                        photo_save_payload = {
                            "available": False,
                            "status": "unavailable",
                            "error_code": exc.code,
                            "reason": str(exc),
                            "install_url": "/install-shortcut",
                        }
                else:
                    photo_save_payload = {
                        "available": False,
                        "status": "https_required",
                        "error_code": "PHOTO_SAVE_HTTPS_REQUIRED",
                        "reason": photo_base_error,
                        "install_url": "/install-shortcut",
                    }
            return jsonify(
                success=True,
                platform=platform,
                content_type=content_type,
                title=result.title,
                content_id=result.content_id,
                canonical_url=result.canonical_url,
                media_type=("gallery" if content_type == "image" else content_type),
                warnings=result.warnings,
                debug_summary=result.debug_summary,
                images=image_payload,
                gallery_items=[
                    {
                        "index": index,
                        "asset_id": image.get("asset_id"),
                        "width": image.get("width"),
                        "height": image.get("height"),
                        "preview_token": image.get("previewUrl"),
                        "download_token": image.get("downloadUrl"),
                        "live_photo": image.get("live_photo"),
                    }
                    for index, image in enumerate(image_payload)
                ],
                video=video_payload,
                videos=video_payloads,
                task_token=task_token,
                photo_save=photo_save_payload,
            )
        except (URLValidationError, ParseError, HTTPClientError) as exc:
            error_code = classify_parse_error(exc)
            app.logger.warning(
                "Parse failed platform=%s code=%s error_type=%s",
                getattr(g, "platform", "unknown"),
                error_code,
                exc.__class__.__name__,
            )
            return api_error(
                str(exc),
                parse_error_status(exc),
                error_code,
                retryable=bool(getattr(exc, "retryable", False)),
            )
        except RequestException as exc:
            app.logger.error(
                "Remote HTTP failure while parsing platform=%s error_type=%s",
                getattr(g, "platform", "unknown"),
                exc.__class__.__name__,
            )
            return api_error("平台服务器返回异常，请稍后重试。", 502)
        except Exception as exc:
            app.logger.error(
                "Unexpected parse failure platform=%s error_type=%s",
                getattr(g, "platform", "unknown"),
                exc.__class__.__name__,
            )
            return api_error("解析时发生内部错误，请稍后重试。", 500)

    @app.get("/api/photo-save-job/<job_token>/status")
    def photo_save_job_status(job_token: str):
        try:
            payload = photo_save_jobs.status(job_token)
        except PhotoSaveJobError as exc:
            return api_error(str(exc), exc.status_code, exc.code, details=exc.details)
        g.content_id = f"photo-job:{abbreviated_token(job_token)}"
        return jsonify(success=True, **payload)

    @app.get("/api/photo-save-job/<job_token>")
    def photo_save_job_manifest(job_token: str):
        photo_base_url, photo_base_error = configured_photo_base_url(app)
        if not photo_base_url:
            return api_error(
                photo_base_error or "相册任务必须使用可信 HTTPS 地址。",
                503,
                "PHOTO_SAVE_HTTPS_REQUIRED",
            )
        try:
            manifest = photo_save_jobs.read_manifest(job_token)
        except PhotoSaveJobError as exc:
            return api_error(str(exc), exc.status_code, exc.code, details=exc.details)
        g.content_id = f"photo-job:{abbreviated_token(job_token)}"
        return jsonify(
            version=1,
            job_id=manifest.job_id,
            status=manifest.status,
            count=len(manifest.image_tokens),
            total_count=manifest.total_count,
            ready_count=manifest.ready_count,
            failed_count=manifest.failed_count,
            expires_at=utc_iso(manifest.expires_at),
            images=[
                f"{photo_base_url}/media/photo-save/{quote(image_token)}"
                for image_token in manifest.image_tokens
            ],
        )

    @app.get("/api/photo-save-job/<job_token>/urls.txt")
    def photo_save_job_urls_text(job_token: str):
        photo_base_url, photo_base_error = configured_photo_base_url(app)
        if not photo_base_url:
            return api_error(
                photo_base_error or "相册任务必须使用可信 HTTPS 地址。",
                503,
                "PHOTO_SAVE_HTTPS_REQUIRED",
            )
        try:
            manifest = photo_save_jobs.read_urls_text(job_token)
        except PhotoSaveJobError as exc:
            return api_error(str(exc), exc.status_code, exc.code, details=exc.details)
        g.content_id = f"photo-job:{abbreviated_token(job_token)}"
        body = "\n".join(
            f"{photo_base_url}/media/photo-save/{quote(image_token)}"
            for image_token in manifest.image_tokens
        )
        response = Response(body, status=200, content_type="text/plain; charset=utf-8")
        response.headers["Cache-Control"] = "private, no-store"
        response.headers["X-Content-Type-Options"] = "nosniff"
        return response

    @app.route("/media/photo-save/<image_token>", methods=["GET", "HEAD"])
    def photo_save_image(image_token: str):
        image, token_status = photo_save_jobs.lookup_image(image_token)
        if token_status == "expired":
            return api_error("相册图片链接已过期，请重新解析。", 410, "PHOTO_SAVE_IMAGE_EXPIRED")
        if image is None:
            return api_error("相册图片链接不存在，请重新解析。", 410, "PHOTO_SAVE_IMAGE_NOT_FOUND")
        if image.status == "preparing":
            return api_error("图片仍在准备，请稍后重试。", 409, "PHOTO_SAVE_IMAGE_PREPARING")
        if image.status != "ready" or image.path is None or not image.path.is_file():
            return api_error("图片准备失败，请重新解析。", 422, "PHOTO_SAVE_IMAGE_FAILED")
        try:
            image.path.resolve().relative_to(Path(app.config["IOS_PHOTO_TEMP_DIR"]).resolve())
        except (OSError, ValueError):
            app.logger.error("Rejected photo-save path outside configured temp directory")
            return api_error("相册图片文件不可用，请重新解析。", 500, "PHOTO_SAVE_IMAGE_INVALID_PATH")
        g.content_id = f"photo-image:{image.index}"
        response = send_file(
            image.path,
            mimetype=image.content_type,
            as_attachment=False,
            download_name=f"image_{image.index:03d}.{image.extension}",
            conditional=True,
            etag=False,
            max_age=0,
        )
        response.headers["Content-Disposition"] = f'inline; filename="image_{image.index:03d}.{image.extension}"'
        response.headers["Cache-Control"] = "private, no-store, max-age=0"
        response.headers["X-Content-Type-Options"] = "nosniff"
        return response

    @app.get("/api/media/image")
    def image_proxy():
        token = request.args.get("token", "")
        record, token_status = media_store.lookup_media(token, expected_kind="image")
        if token_status == "expired":
            return api_error(
                "图片链接已过期，请重新解析",
                410,
                "MEDIA_TOKEN_EXPIRED",
            )
        if not record:
            return api_error(
                "图片链接不存在，请重新解析",
                404,
                "MEDIA_TOKEN_NOT_FOUND",
            )
        g.platform = record.platform or "unknown"
        g.content_id = record.asset_id or "unknown"

        failures: list[tuple[int, str, str]] = []
        selected: tuple[int, bytes, str] | None = None
        max_bytes = int(app.config["MAX_IMAGE_SIZE"])
        for attempt, (candidate_index, candidate) in enumerate(record.ordered_candidates(), start=1):
            try:
                upstream = http_client.stream_media(
                    candidate.url,
                    candidate.referer or record.referer,
                    media_kind="image",
                    platform=record.platform or None,
                )
                content_type = upstream.headers.get("Content-Type", "").split(";", 1)[0].strip().lower()
                content_error = image_content_type_error(content_type)
                if content_error:
                    upstream.close()
                    code, message = content_error
                    failures.append((502, code, message))
                    app.logger.warning(
                        "Image candidate failed platform=%s attempt=%s code=%s",
                        record.platform or "unknown",
                        attempt,
                        code,
                    )
                    continue
                body, detected_content_type = response_to_image_bytes(upstream, max_bytes)
                selected = (candidate_index, body, detected_content_type)
                media_store.mark_selected(token, candidate_index)
                break
            except URLValidationError:
                failures.append((403, "MEDIA_DOMAIN_BLOCKED", "图片来源域名暂未支持"))
            except UpstreamHTTPError as exc:
                failures.append(image_http_error_details(exc))
                if exc.status_code == 429 and int(app.config["CANDIDATE_RETRY_BACKOFF_MS"]):
                    time.sleep(int(app.config["CANDIDATE_RETRY_BACKOFF_MS"]) / 1000)
            except HTTPTimeoutError:
                failures.append((504, "MEDIA_UPSTREAM_TIMEOUT", "图片服务器响应超时，请稍后重试"))
            except ImageConversionError:
                failures.append((502, "MEDIA_DECODE_FAILED", "图片二进制解码失败，请重新解析后再试"))
                app.logger.warning(
                    "Image candidate failed platform=%s attempt=%s code=MEDIA_DECODE_FAILED",
                    record.platform or "unknown",
                    attempt,
                )
                continue
            except (HTTPConnectionError, HTTPClientError, RequestException):
                failures.append((502, "MEDIA_CONNECTION_FAILED", "无法连接图片服务器，请稍后重试"))
            app.logger.warning(
                "Image candidate failed platform=%s attempt=%s code=%s",
                record.platform or "unknown",
                attempt,
                failures[-1][1],
            )

        if not selected:
            if len(record.candidates) > 1:
                return api_error(
                    "这张图片的全部官方资源候选均无法访问，请稍后重试或重新解析",
                    502,
                    "MEDIA_ALL_CANDIDATES_FAILED",
                )
            status, code, message = failures[-1] if failures else (
                502,
                "MEDIA_CONNECTION_FAILED",
                "无法连接图片服务器，请稍后重试",
            )
            return api_error(message, status, code)

        _, body, content_type = selected
        legacy_purpose = not record.purpose
        download = record.purpose in {"image_download", "image_download_original"} or (
            legacy_purpose and request.args.get("download") == "1"
        )
        convert_to_jpeg = record.purpose != "image_download_original" and download
        if convert_to_jpeg:
            try:
                body = image_bytes_to_jpeg(body, quality=95)
            except ImageConversionError:
                return api_error("JPEG 转换失败，请重新解析后再试", 502, "MEDIA_JPEG_CONVERSION_FAILED")
            content_type = "image/jpeg"
        elif record.purpose == "image_preview":
            try:
                body, _, _ = image_bytes_to_preview_jpeg(
                    body,
                    max_edge=int(app.config["IMAGE_PREVIEW_MAX_EDGE"]),
                    quality=int(app.config["IMAGE_PREVIEW_JPEG_QUALITY"]),
                )
            except ImageConversionError:
                return api_error("预览图生成失败，请重新解析后再试", 502, "MEDIA_PREVIEW_CONVERSION_FAILED")
            content_type = "image/jpeg"
        index = download_index(request.args.get("index"))
        extension = image_extension(content_type)
        disposition = (
            content_disposition(f"image_{index:03d}.{extension}") if download else "inline"
        )
        return Response(
            body,
            status=200,
            headers={
                "Content-Type": content_type,
                "Content-Length": str(len(body)),
                "Content-Disposition": disposition,
                "Cache-Control": "private, max-age=300" if record.purpose == "image_preview" else "private, no-store, max-age=0",
                "ETag": f'"{hashlib.sha256(body).hexdigest()}"' if record.purpose == "image_preview" else "",
                "X-Content-Type-Options": "nosniff",
            },
        )

    @app.post("/api/download-all")
    def download_all_images():
        limited = enforce_rate_limit(
            "download-all", int(app.config["DOWNLOAD_RATE_LIMIT_PER_MINUTE"])
        )
        if limited is not None:
            return limited
        data = request.get_json(silent=True)
        task_token = (
            data.get("task_token", "") if isinstance(data, dict)
            else request.form.get("task_token", "")
        )
        task = media_store.consume_task(task_token)
        if not task:
            return api_error("批量下载任务不存在或已过期，请重新解析", 410, "MEDIA_TOKEN_EXPIRED")

        temp_dir = tempfile.TemporaryDirectory(
            prefix="media-extractor-", dir=str(app.config["APP_TEMP_DIR"])
        )
        zip_path = Path(temp_dir.name) / "images.zip"
        manifest: dict[str, object] = {"title": task.title, "success": [], "failed": []}
        total_bytes = 0
        max_total = int(app.config["MAX_TOTAL_DOWNLOAD_SIZE"])
        deadline = time.monotonic() + int(app.config["BATCH_DOWNLOAD_TIMEOUT_SECONDS"])
        try:
            with zipfile.ZipFile(
                zip_path, "w", compression=zipfile.ZIP_DEFLATED, allowZip64=True
            ) as archive:
                for position, image_token in enumerate(task.image_tokens, start=1):
                    if time.monotonic() >= deadline:
                        manifest["failed"].append({"index": position, "reason": "task_timeout"})
                        break
                    record = media_store.get_media(image_token, expected_kind="image")
                    if not record:
                        manifest["failed"].append({"index": position, "reason": "token_expired"})
                        continue
                    saved = False
                    reasons: list[str] = []
                    for candidate_number, (_, candidate) in enumerate(
                        record.ordered_candidates(), start=1
                    ):
                        if time.monotonic() >= deadline:
                            reasons.append("task_timeout")
                            break
                        source_path = Path(temp_dir.name) / (
                            f"image-{position:03d}-{candidate_number:02d}.part"
                        )
                        try:
                            upstream = http_client.stream_media(
                                candidate.url,
                                candidate.referer or record.referer,
                                media_kind="image",
                                platform=record.platform or None,
                            )
                            remaining = max_total - total_bytes
                            if remaining <= 0:
                                upstream.close()
                                reasons.append("download_size_limit")
                                break
                            detected_type, image_bytes = response_to_image_file(
                                upstream,
                                source_path,
                                min(int(app.config["MAX_IMAGE_SIZE"]), remaining),
                                deadline=deadline,
                            )
                            extension = image_extension(detected_type)
                            filename = f"image_{position:03d}.{extension}"
                            archive.write(source_path, filename)
                            total_bytes += image_bytes
                            manifest["success"].append({
                                "index": position,
                                "filename": filename,
                                "content_type": detected_type,
                                "bytes": image_bytes,
                            })
                            saved = True
                            break
                        except ImageConversionError as exc:
                            reason = "task_timeout" if "超时" in str(exc) else "image_validation_failed"
                            reasons.append(reason)
                            if reason == "task_timeout":
                                break
                        except (HTTPClientError, RequestException, OSError):
                            reasons.append("upstream_unavailable")
                        finally:
                            source_path.unlink(missing_ok=True)
                    if not saved:
                        manifest["failed"].append({
                            "index": position,
                            "reason": reasons[-1] if reasons else "all_candidates_unreachable",
                        })
                    if reasons and reasons[-1] == "task_timeout":
                        break
                archive.writestr(
                    "manifest.json",
                    json.dumps(manifest, ensure_ascii=False, indent=2),
                )
        except Exception as exc:
            temp_dir.cleanup()
            app.logger.error(
                "Batch image archive failed error_type=%s",
                exc.__class__.__name__,
            )
            return api_error("批量下载生成失败，请重新解析后再试。", 500, "BATCH_DOWNLOAD_FAILED")

        def stream_zip():
            try:
                with zip_path.open("rb") as handle:
                    while chunk := handle.read(64 * 1024):
                        yield chunk
            finally:
                temp_dir.cleanup()

        title = safe_filename(task.title) or "media"
        return Response(
            stream_with_context(stream_zip()),
            headers={
                "Content-Type": "application/zip",
                "Content-Disposition": content_disposition(f"{title}_images.zip"),
                "Cache-Control": "private, no-store",
            },
        )

    @app.get("/api/media/video")
    def video_proxy():
        token = request.args.get("token", "")
        record, token_status = media_store.lookup_media(token, expected_kind="video")
        if token_status == "expired":
            return api_error("视频链接已过期，请重新解析", 410, "MEDIA_TOKEN_EXPIRED")
        if not record:
            return api_error("视频链接不存在，请重新解析", 404, "MEDIA_TOKEN_NOT_FOUND")
        g.platform = record.platform or "unknown"
        g.content_id = record.asset_id or "unknown"
        if (
            record.platform == "douyin"
            and record.candidate_version
            and record.candidate_version != str(app.config["DOUYIN_VIDEO_CANDIDATE_VERSION"])
        ):
            return api_error("视频候选规则已更新，请重新解析", 410, "MEDIA_TOKEN_VERSION_EXPIRED")
        allowed_video_purposes = {"video_preview", "video_download", "live_photo_preview", "live_photo_download"}
        if record.purpose and record.purpose not in allowed_video_purposes:
            return api_error("Video token purpose is invalid.", 403, "TOKEN_INVALID")
        if (
            record.platform == "douyin"
            and record.purpose in {"video_preview", "video_download"}
            and record.candidate_version
            and record.plan_version != str(app.config["DOUYIN_DOWNLOAD_PLAN_VERSION"])
        ):
            return api_error("Video download plan changed; parse the share again.", 410, "CACHE_VERSION_MISMATCH")
        requested_download = request.args.get("download") == "1"
        if requested_download and record.purpose in {"video_preview", "live_photo_preview"}:
            return api_error("A preview token cannot be used as a download token.", 403, "TOKEN_INVALID")
        range_header = request.headers.get("Range")
        if_range_header = request.headers.get("If-Range")
        if range_header and not RANGE_RE.fullmatch(range_header.strip()):
            return Response(status=416, headers={"Content-Range": "bytes */*"})
        probe_bytes = int(app.config["VIDEO_PROBE_BYTES"])
        selected = None
        failures: list[str] = []
        candidate_order = record.ordered_candidates()
        twitter_tag_fallback_sources: set[str] = set()
        if record.platform == "twitter":
            # Twitter tag fallbacks are authorization-specific mirrors. Always
            # retry the original signed URL first, even if a prior request had
            # selected the tagless mirror for this short-lived token.
            candidate_order = list(enumerate(record.candidates))
        for attempt, (candidate_index, candidate) in enumerate(candidate_order, start=1):
            is_twitter_tag_fallback = (
                record.platform == "twitter"
                and candidate.source_field.endswith(".without_tag")
            )
            if is_twitter_tag_fallback:
                original_source = candidate.source_field.removesuffix(".without_tag")
                if original_source not in twitter_tag_fallback_sources:
                    continue
            probe = None
            try:
                try:
                    probe = http_client.stream_media(
                        candidate.url,
                        candidate.referer or record.referer,
                        f"bytes=0-{probe_bytes - 1}",
                        media_kind="video",
                        platform=record.platform or None,
                    )
                except UpstreamHTTPError as exc:
                    if exc.status_code != 416:
                        raise
                    probe = http_client.stream_media(
                        candidate.url,
                        candidate.referer or record.referer,
                        None,
                        media_kind="video",
                        platform=record.platform or None,
                    )
                probe_content_type = normalized_content_type(probe.headers.get("Content-Type"))
                prefix = read_response_prefix(probe, probe_bytes)
                first_box_type = video_probe_validate(prefix, probe_content_type)
                track_class = classify_iso_bmff_tracks(prefix) if first_box_type in {"ftyp", "styp"} else "fragmented_unknown"
                if (
                    record.purpose in {"video_preview", "live_photo_preview"}
                    and track_class in {"audio_only", "video_only"}
                    and not (record.platform == "twitter" and track_class == "video_only")
                ):
                    raise ValueError(f"VIDEO_PREVIEW_{track_class.upper()}")
                probe_headers = dict(probe.headers)
                if request.method == "HEAD":
                    media_store.mark_selected(token, candidate_index)
                    return video_head_response(probe_headers, probe_content_type)
                final_request_options = {}
                if if_range_header:
                    final_request_options["if_range"] = if_range_header
                upstream = http_client.stream_media(
                    candidate.url,
                    candidate.referer or record.referer,
                    range_header,
                    media_kind="video",
                    platform=record.platform or None,
                    **final_request_options,
                )
                content_type = normalized_content_type(upstream.headers.get("Content-Type"))
                if not is_allowed_video_content_type(content_type):
                    upstream.close()
                    raise ValueError("VIDEO_INVALID_CONTENT_TYPE")
                selected = (candidate_index, candidate, upstream, content_type)
                media_store.mark_selected(token, candidate_index)
                break
            except URLValidationError as exc:
                failures.append(classify_url_rejection(exc))
            except UpstreamHTTPError as exc:
                if (
                    record.platform == "twitter"
                    and not is_twitter_tag_fallback
                    and exc.status_code in {401, 403}
                ):
                    twitter_tag_fallback_sources.add(candidate.source_field)
                failures.append(
                    f"status_{exc.status_code}"
                    if exc.status_code in {403, 404, 410, 429}
                    else "status_5xx" if exc.status_code >= 500 else f"status_{exc.status_code}"
                )
                if exc.status_code == 429 and int(app.config["CANDIDATE_RETRY_BACKOFF_MS"]):
                    time.sleep(int(app.config["CANDIDATE_RETRY_BACKOFF_MS"]) / 1000)
            except HTTPTimeoutError:
                failures.append("timeout")
            except (HTTPConnectionError, HTTPClientError, RequestException):
                failures.append("connection_failed")
            except ValueError as exc:
                failures.append(
                    {
                        "VIDEO_UPSTREAM_HTML": "content_type_html",
                        "VIDEO_UPSTREAM_JSON": "content_type_json",
                        "VIDEO_INVALID_CONTENT_TYPE": "invalid_content_type",
                        "VIDEO_INVALID_SIGNATURE": "invalid_mp4_header",
                    }.get(str(exc), str(exc).lower())
                )
            finally:
                if probe is not None:
                    probe.close()
            app.logger.warning(
                "Video candidate failed platform=%s attempt=%s code=%s",
                record.platform or "unknown",
                attempt,
                failures[-1],
            )
        if not selected:
            if record.platform == "twitter":
                return api_error(
                    "X/Twitter 元数据解析成功，但全部媒体 CDN 候选均无法访问或校验失败。",
                    502,
                    "TWITTER_MEDIA_PROXY_FAILED",
                    retryable=True,
                )
            failure_code = "ALL_CANDIDATES_UNREACHABLE"
            if failures and all(reason == "video_preview_video_only" for reason in failures):
                failure_code = "VIDEO_ONLY_NOT_PREVIEWABLE"
            elif failures and all(reason == "video_preview_audio_only" for reason in failures):
                failure_code = "AUDIO_ONLY_NOT_VIDEO"
            elif failures and all(
                reason.startswith("content_type_") or reason == "invalid_content_type"
                for reason in failures
            ):
                failure_code = "CONTENT_TYPE_MISMATCH"
            return api_error(
                "全部视频资源候选均无法通过访问和文件校验，请重新解析或稍后重试",
                502,
                failure_code,
            )

        _, selected_candidate, upstream, content_type = selected
        content_length = integer_header(upstream.headers.get("Content-Length"))
        max_bytes = int(
            app.config["MAX_VIDEO_BYTES"]
            if record.platform == "twitter"
            else app.config["MAX_VIDEO_SIZE"]
        )
        declared_total = content_range_total(upstream.headers.get("Content-Range")) or content_length
        if declared_total and declared_total > max_bytes:
            upstream.close()
            return api_error("视频超过服务器允许的大小限制。", 413, "VIDEO_TOO_LARGE")
        extension = extension_for_content_type(content_type, ".mp4")
        download = record.purpose in {"video_download", "live_photo_download"}
        download_name = video_download_filename(record, selected_candidate, extension)
        headers = {
            "Content-Type": content_type,
            "Content-Disposition": content_disposition(download_name) if download else "inline",
            "Cache-Control": "private, no-store, max-age=0",
            "X-Content-Type-Options": "nosniff",
        }
        for name in ("Content-Length", "Content-Range", "Accept-Ranges", "ETag", "Last-Modified"):
            if upstream.headers.get(name):
                headers[name] = upstream.headers[name]
        status = 206 if upstream.status_code == 206 else 200

        if not video_stream_slots.acquire(blocking=False):
            upstream.close()
            return api_error(
                "当前视频播放任务较多，请稍后再试。",
                429,
                "VIDEO_STREAM_BUSY",
                retryable=True,
            )

        def video_stream():
            try:
                for chunk in limited_stream(
                    http_client.iter_chunks(
                        upstream,
                        chunk_size=int(app.config["VIDEO_STREAM_CHUNK_BYTES"]),
                    ),
                    max_bytes,
                ):
                    yield chunk
            finally:
                upstream.close()
                video_stream_slots.release()
        return Response(
            stream_with_context(video_stream()),
            status=status,
            headers=headers,
            direct_passthrough=True,
        )

    @app.errorhandler(413)
    def request_too_large(_error):
        return api_error("请求体过大。", 413)

    @app.errorhandler(404)
    def not_found(_error):
        if request.path.startswith("/api/") or request.path.startswith("/media/photo-save/"):
            return api_error("接口不存在。", 404)
        return render_template("index.html"), 404

    return app


def configured_base_url(app: Flask) -> tuple[str | None, str | None]:
    value = str(app.config.get("APP_BASE_URL", "")).strip()
    if not value:
        return None, "APP_BASE_URL 未配置，暂时不能生成 iPhone 描述文件。"
    try:
        return validate_webclip_url(value, allow_http=not bool(app.config["PRODUCTION"])), None
    except MobileConfigError as exc:
        return None, str(exc)


def configured_photo_base_url(app: Flask) -> tuple[str | None, str | None]:
    base_url, error = configured_base_url(app)
    if not base_url:
        return None, error or "APP_BASE_URL 未配置。"
    parts = urlsplit(base_url)
    if parts.scheme.lower() == "https":
        return base_url.rstrip("/"), None
    allow_local_http = bool(app.config.get("PHOTO_SAVE_ALLOW_HTTP")) and not bool(
        app.config["PRODUCTION"]
    )
    if allow_local_http and is_local_development_host(parts.hostname):
        return base_url.rstrip("/"), None
    if allow_local_http:
        return None, "PHOTO_SAVE_ALLOW_HTTP 只允许局域网、localhost 或 Tailscale 测试地址。"
    return None, "iPhone 相册快捷指令需要可信 HTTPS 地址；当前 APP_BASE_URL 仍是 HTTP。"


def is_local_development_host(hostname: str | None) -> bool:
    host = str(hostname or "").strip().lower().rstrip(".")
    if host == "localhost" or host.endswith(".local"):
        return True
    try:
        address = ip_address(host)
    except ValueError:
        return False
    return bool(
        address.is_private
        or address.is_loopback
        or address.is_link_local
        or address in TAILSCALE_CGNAT_NETWORK
    )


def redacted_request_path(path: str) -> str:
    return PHOTO_PATH_TOKEN_RE.sub(lambda match: f"{match.group(1)}<redacted>", str(path or ""))


def sanitize_callback_text(value: object, *, maximum: int) -> str:
    text = re.sub(r"[\x00-\x1f\x7f]+", " ", str(value or ""))
    text = SENSITIVE_QUERY_RE.sub(lambda match: f"{match.group(1)}=<redacted>", text)
    return re.sub(r"\s+", " ", text).strip()[:maximum]


def media_referer(platform: str, source_page_url: str) -> str:
    host = normalized_host(source_page_url)
    if platform == "xiaohongshu":
        if host_matches(host, {"xiaohongshu.com", "rednote.com"}):
            return source_page_url
        return "https://www.xiaohongshu.com/"
    if platform == "douyin":
        if host == "douyin.com" or host.endswith(".douyin.com") or host.endswith(".iesdouyin.com"):
            return source_page_url
        return "https://www.douyin.com/"
    return source_page_url


def image_content_type_error(content_type: str) -> tuple[str, str] | None:
    if content_type in {"text/html", "application/xhtml+xml"}:
        return "MEDIA_UPSTREAM_HTML", "平台返回了验证页面，暂时无法加载图片"
    if content_type == "application/json" or content_type.endswith("+json"):
        return "MEDIA_INVALID_CONTENT_TYPE", "平台返回了 JSON 错误，而不是真实图片"
    allowed = {
        "image/jpeg",
        "image/jpg",
        "image/png",
        "image/webp",
        "image/avif",
        "image/gif",
        "image/apng",
    }
    if content_type not in allowed:
        return "MEDIA_INVALID_CONTENT_TYPE", "图片 Content-Type 不合法，已停止加载"
    return None


def normalized_content_type(value: str | None) -> str:
    return (value or "application/octet-stream").split(";", 1)[0].strip().lower()


def classify_url_rejection(error: URLValidationError) -> str:
    message = str(error)
    if "无法解析" in message or "没有可用网络地址" in message:
        return "dns_failed"
    if any(marker in message for marker in ("私网", "本机", "保留", "元数据", "网络地址")):
        return "dns_private_ip"
    if "官方 CDN" in message or "支持列表" in message or "域名" in message:
        return "host_not_allowed"
    if "重定向" in message:
        return "redirect_rejected"
    if "端口" in message:
        return "port_rejected"
    if "用户名" in message or "密码" in message:
        return "userinfo_rejected"
    if "http" in message or "scheme" in message:
        return "scheme_rejected"
    return "untrusted_candidate"


def iso_bmff_first_media_box(prefix: bytes) -> str | None:
    offset = 0
    checked = 0
    while offset + 8 <= len(prefix) and checked < 8:
        size = int.from_bytes(prefix[offset : offset + 4], "big")
        box_type_bytes = prefix[offset + 4 : offset + 8]
        if not all(32 <= byte <= 126 for byte in box_type_bytes):
            return None
        header_size = 8
        if size == 1:
            if offset + 16 > len(prefix):
                return None
            size = int.from_bytes(prefix[offset + 8 : offset + 16], "big")
            header_size = 16
        elif size == 0:
            size = len(prefix) - offset
        if size < header_size:
            return None
        box_type = box_type_bytes.decode("ascii")
        if box_type in {"ftyp", "styp"}:
            if offset + header_size + 4 > len(prefix):
                return None
            brand = prefix[offset + header_size : offset + header_size + 4]
            return box_type if all(32 <= byte <= 126 for byte in brand) else None
        if size > len(prefix) - offset:
            return None
        offset += size
        checked += 1
    return None


def is_iso_bmff(prefix: bytes) -> bool:
    return iso_bmff_first_media_box(prefix) is not None


def classify_iso_bmff_tracks(data: bytes, max_boxes: int = 256) -> str:
    """Bounded ISO-BMFF track inspection; incomplete prefixes stay unknown."""
    if not is_iso_bmff(data):
        return "invalid_media"
    handlers: set[bytes] = set()
    found_moov = False
    boxes_seen = 0
    stack: list[tuple[int, int]] = [(0, len(data))]
    containers = {b"moov", b"trak", b"mdia", b"minf", b"stbl", b"moof", b"traf"}
    while stack and boxes_seen < max_boxes:
        start, end = stack.pop()
        offset = start
        while offset + 8 <= end and boxes_seen < max_boxes:
            size = int.from_bytes(data[offset : offset + 4], "big")
            box_type = data[offset + 4 : offset + 8]
            header_size = 8
            if size == 1:
                if offset + 16 > end:
                    break
                size = int.from_bytes(data[offset + 8 : offset + 16], "big")
                header_size = 16
            elif size == 0:
                size = end - offset
            if size < header_size or offset + size > end:
                break
            payload_start = offset + header_size
            box_end = offset + size
            boxes_seen += 1
            if box_type == b"moov":
                found_moov = True
            if box_type in containers:
                stack.append((payload_start, box_end))
            elif box_type == b"hdlr" and payload_start + 12 <= box_end:
                handler = data[payload_start + 8 : payload_start + 12]
                if handler in {b"vide", b"soun"}:
                    handlers.add(handler)
            offset = box_end
    if not found_moov:
        return "fragmented_unknown"
    if handlers == {b"vide", b"soun"}:
        return "progressive_av"
    if handlers == {b"vide"}:
        return "video_only"
    if handlers == {b"soun"}:
        return "audio_only"
    return "fragmented_unknown"


def is_allowed_video_content_type(content_type: str) -> bool:
    return content_type.startswith("video/") or content_type in {
        "application/octet-stream",
        "application/vnd.apple.mpegurl",
        "application/x-mpegurl",
    }


def video_probe_validate(prefix: bytes, content_type: str) -> str | None:
    if content_type in {"text/html", "application/xhtml+xml"}:
        raise ValueError("VIDEO_UPSTREAM_HTML")
    if content_type == "application/json" or content_type.endswith("+json"):
        raise ValueError("VIDEO_UPSTREAM_JSON")
    if content_type in {"application/vnd.apple.mpegurl", "application/x-mpegurl"}:
        if not prefix.lstrip().startswith(b"#EXTM3U"):
            raise ValueError("VIDEO_INVALID_SIGNATURE")
        return "m3u8"
    if not is_allowed_video_content_type(content_type):
        raise ValueError("VIDEO_INVALID_CONTENT_TYPE")
    if content_type in {"video/mp4", "application/octet-stream"}:
        first_box = iso_bmff_first_media_box(prefix)
        if not first_box:
            raise ValueError("VIDEO_INVALID_SIGNATURE")
        return first_box
    return None


def read_response_prefix(response, max_bytes: int) -> bytes:
    body = bytearray()
    for chunk in response.iter_content(chunk_size=min(4096, max_bytes)):
        if not chunk:
            continue
        remaining = max_bytes - len(body)
        body.extend(chunk[:remaining])
        if len(body) >= max_bytes:
            break
    return bytes(body)


def video_head_response(headers: dict[str, str], content_type: str) -> Response:
    response_headers = {
        "Content-Type": content_type,
        "Cache-Control": "private, no-store, max-age=0",
        "Content-Disposition": "inline; filename=\"video.mp4\"",
    }
    if headers.get("Accept-Ranges"):
        response_headers["Accept-Ranges"] = headers["Accept-Ranges"]
    content_range = headers.get("Content-Range", "")
    if "/" in content_range:
        total = content_range.rsplit("/", 1)[-1]
        if total.isdigit():
            response_headers["Content-Length"] = total
    elif headers.get("Content-Length"):
        response_headers["Content-Length"] = headers["Content-Length"]
    return Response(status=200, headers=response_headers)


def image_http_error_details(exc: UpstreamHTTPError) -> tuple[int, str, str]:
    if exc.status_code in {401, 403}:
        return 502, "MEDIA_UPSTREAM_FORBIDDEN", "图片服务器拒绝访问，请重新解析后再试"
    if exc.status_code in {404, 410}:
        return 502, "MEDIA_UPSTREAM_NOT_FOUND", "图片服务器未找到该图片，请重新解析"
    if exc.status_code == 429:
        return 503, "MEDIA_UPSTREAM_RATE_LIMITED", "图片服务器请求过于频繁，请稍后重试"
    return 502, "MEDIA_CONNECTION_FAILED", f"图片服务器暂时异常（HTTP {exc.status_code}），请稍后重试"


def upstream_image_http_error(app: Flask, record, exc: UpstreamHTTPError):
    status = exc.status_code
    app.logger.warning(
        "Image proxy failed platform=%s status=%s",
        getattr(record, "platform", "unknown") or "unknown",
        status,
    )
    if status == 403:
        return api_error(
            "图片服务器拒绝访问，请重新解析后再试",
            502,
            "MEDIA_UPSTREAM_FORBIDDEN",
        )
    if status == 404:
        return api_error(
            "图片服务器未找到该图片，请重新解析",
            502,
            "MEDIA_UPSTREAM_NOT_FOUND",
        )
    if status == 429:
        return api_error(
            "图片服务器请求过于频繁，请稍后重试",
            503,
            "MEDIA_UPSTREAM_RATE_LIMITED",
        )
    return api_error(
        f"图片服务器暂时异常（HTTP {status}），请稍后重试",
        502,
        "MEDIA_CONNECTION_FAILED",
    )


def download_index(value: str | None) -> int:
    try:
        return max(1, min(int(value or "1"), 999))
    except ValueError:
        return 1


def image_extension(content_type: str) -> str:
    return {
        "image/jpeg": "jpg",
        "image/png": "png",
        "image/webp": "webp",
        "image/gif": "gif",
        "image/avif": "avif",
    }.get(normalized_content_type(content_type), "img")


def safe_filename(value: str, maximum: int = 80) -> str:
    cleaned = re.sub(r'[<>:"/\\|?*\x00-\x1f]+', "_", str(value or "")).strip(" ._")
    return cleaned[:maximum].strip(" ._")


def content_disposition(filename: str) -> str:
    safe = safe_filename(filename) or "download.bin"
    ascii_name = safe.encode("ascii", "ignore").decode() or "download.bin"
    return f'attachment; filename="{ascii_name}"; filename*=UTF-8\'\'{quote(safe)}'


def limited_stream(chunks, max_bytes: int):
    total = 0
    for chunk in chunks:
        total += len(chunk)
        if total > max_bytes:
            logging.getLogger(__name__).warning("Stopped oversized proxied media stream")
            return
        yield chunk


def api_error(
    message: str,
    status: int,
    error_code: str | None = None,
    *,
    retryable: bool | None = None,
    details: dict[str, object] | None = None,
):
    payload: dict[str, object] = {"success": False, "error": message}
    if error_code:
        payload["error_code"] = error_code
        if retryable is not None:
            payload["retryable"] = retryable
        if has_request_context():
            g.failure_code = error_code
            if error_code.startswith("TWITTER_"):
                payload["trace_id"] = getattr(g, "request_id", "unknown")
    if details:
        for key in ("job_id", "current_reads", "max_reads"):
            if key in details:
                payload[key] = details[key]
    return jsonify(payload), status


def classify_parse_error(error: Exception) -> str:
    explicit_code = getattr(error, "code", None)
    if isinstance(explicit_code, str) and explicit_code:
        return explicit_code
    message = str(error)
    if isinstance(error, URLValidationError):
        return "UNSUPPORTED_PLATFORM" if "只支持" in message or "支持列表" in message else "INVALID_INPUT_URL"
    if isinstance(error, HTTPClientError):
        if has_request_context() and getattr(g, "platform", "") == "xiaohongshu":
            if isinstance(error, UpstreamHTTPError) and error.status_code in {404, 410}:
                return "XHS_NOTE_UNAVAILABLE"
            return "XHS_PAGE_FETCH_FAILED"
        return "PAGE_UNAVAILABLE"
    if "ID" in message and ("不一致" in message or "不匹配" in message):
        return "NOTE_ID_MISMATCH"
    if "结构化" in message or "状态数据" in message:
        return "INITIAL_STATE_MISSING"
    if "图片或视频" in message or "媒体" in message or "候选" in message:
        return "NO_MEDIA_CANDIDATES"
    return "PAGE_UNAVAILABLE"


def parse_error_status(error: Exception) -> int:
    code = getattr(error, "code", None)
    if code in {"XHS_INVALID_URL", "XHS_REDIRECT_TARGET_REJECTED", "XHS_NOTE_ID_NOT_FOUND"}:
        return 400
    if code == "XHS_NOTE_UNAVAILABLE":
        return 404
    if code == "XHS_PAGE_PARSE_FAILED":
        return 422
    if code in {"XHS_SHORTLINK_RESOLVE_FAILED", "XHS_PAGE_FETCH_FAILED"}:
        return 502
    if code == "TWITTER_RATE_LIMITED":
        return 429
    if code == "TWITTER_PARSE_TIMEOUT":
        return 504
    if code == "TWITTER_POST_UNAVAILABLE":
        return 404
    if code == "TWITTER_LOGIN_REQUIRED":
        return 403
    if code in {"TWITTER_INVALID_URL", "TWITTER_DISABLED"}:
        return 400
    if code == "TWITTER_NO_VIDEO":
        return 422
    if code in {"TWITTER_ENGINE_MISSING", "TWITTER_ENGINE_TOO_OLD"}:
        return 503
    if isinstance(code, str) and code.startswith("TWITTER_"):
        return 502
    if isinstance(error, HTTPTimeoutError):
        return 504
    if (
        isinstance(error, UpstreamHTTPError)
        and has_request_context()
        and getattr(g, "platform", "") == "xiaohongshu"
        and error.status_code in {404, 410}
    ):
        return 404
    if isinstance(error, HTTPClientError) and has_request_context() and getattr(g, "platform", "") == "xiaohongshu":
        return 502
    return 400


def integer_header(value: str | None) -> int | None:
    try:
        return int(value) if value else None
    except ValueError:
        return None


def content_range_total(value: str | None) -> int | None:
    if not value or "/" not in value:
        return None
    total = value.rsplit("/", 1)[-1].strip()
    return int(total) if total.isdigit() else None


def video_download_filename(record, candidate, extension: str) -> str:
    if record.platform != "twitter":
        return f"video{extension}"
    parts = record.asset_id.split(":")
    post_id = parts[1] if len(parts) > 1 and parts[1].isdigit() else "post"
    position = int(parts[2]) + 1 if len(parts) > 2 and parts[2].isdigit() else 1
    quality = f"_{candidate.height}p" if candidate.height else ""
    return f"twitter_{post_id}_{position}{quality}{extension}"


def extension_for_content_type(content_type: str, fallback: str) -> str:
    mapping = {
        "video/mp4": ".mp4",
        "video/webm": ".webm",
        "application/vnd.apple.mpegurl": ".m3u8",
        "application/x-mpegurl": ".m3u8",
    }
    return mapping.get(content_type.lower(), fallback)


def local_ipv4() -> str | None:
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.connect(("8.8.8.8", 80))
        ip = sock.getsockname()[0]
        return ip if ip and not ip.startswith("127.") else None
    except OSError:
        return None
    finally:
        sock.close()


app = create_app()


if __name__ == "__main__":
    address = local_ipv4()
    port = int(app.config["PORT"])
    if address:
        print(f"请用手机访问：http://{address}:{port}")
    else:
        print(f"请查询电脑局域网 IP，然后用手机访问 http://局域网IP:{port}")
    app.run(
        host=str(app.config["HOST"]),
        port=port,
        debug=bool(app.config["DEBUG"]),
        use_reloader=False,
    )
