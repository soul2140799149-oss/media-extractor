from __future__ import annotations

import json
import re
from typing import Any
from urllib.parse import parse_qs, unquote, urlsplit

from bs4 import BeautifulSoup

from utils.media_assets import (
    ImageAsset,
    MediaCandidate,
    VideoAsset,
    VideoFormat,
    collect_urls_from_media_value,
    deduplicate_assets_preserve_order,
    deduplicate_candidate_mirrors,
)

from .base import (
    BaseParser,
    ParseResult,
    clean_text,
    extract_balanced_object,
    json_ld_objects,
    meta_content,
    url_list,
    walk_dicts,
)


class DouyinParser(BaseParser):
    platform = "douyin"

    def parse(self, url: str) -> ParseResult:
        page = self.http.fetch_page(url, referer="https://www.douyin.com/")
        soup = BeautifulSoup(page.text, "lxml")
        states = self._embedded_states(soup)
        # The observed mobile slides landing page can be a client-only shell.
        # The official share/note route for the same public work exposes
        # window._ROUTER_DATA and is therefore a safer structured fallback.
        slide_id = self._share_slide_id(page.url)
        if not states and slide_id:
            alternate = f"https://www.iesdouyin.com/share/note/{slide_id}/"
            page = self.http.fetch_page(alternate, referer=page.url)
            soup = BeautifulSoup(page.text, "lxml")
            states = self._embedded_states(soup)
        target_work_id = self._work_id(page.url)

        title = ""
        assets: list[ImageAsset] = []
        images: list[str] = []
        video: str | None = None
        video_asset: VideoAsset | None = None
        for _, state in states:
            item = self._find_aweme(state, target_work_id)
            if not item:
                continue
            title = self._title(item) or title
            assets = self._image_assets(item)
            video_asset = None if assets else self._video_asset(item)
            video = video_asset.primary_url if video_asset else None
            if assets or video_asset:
                break

        if not (assets or video):
            for item in json_ld_objects(soup):
                if not isinstance(item, dict):
                    continue
                title = self._title(item) or title
                images = url_list(item.get("image"))
                video = self._json_ld_video(item)
                if images or video:
                    break

        title = title or meta_content(soup, "og:title", "twitter:title", "description")
        # A lone Open Graph image is usually a cover, never proof of a gallery.
        # Do not expose it as a one-item image post.
        if not video and not assets:
            video = meta_content(soup, "og:video", "og:video:url", "twitter:player:stream") or None

        if not (assets or images or video):
            images = re.findall(r'https?:\\?/\\?/[^"\s]+?\.(?:jpe?g|png|webp)(?:\?[^"\s]*)?', page.text, re.I)
            videos = re.findall(r'https?:\\?/\\?/[^"\s]+?\.(?:mp4|m3u8)(?:\?[^"\s]*)?', page.text, re.I)
            video = videos[0] if videos else None

        result = ParseResult(
            self.platform,
            "image",
            title,
            images,
            video,
            source_page_url=page.url,
            image_assets=assets,
            video_asset=video_asset,
            content_id=target_work_id or "",
            canonical_url=page.url,
            debug_summary={
                "source_strategy": "structured_page_state" if states else "metadata_fallback",
                "raw_item_count": len(assets),
                "parsed_item_count": len(assets),
                "candidate_count_after_dedupe": sum(len(asset.candidates) for asset in assets) + (len(video_asset.candidates) if video_asset else 0),
            },
        ).finalize()
        return result

    def _embedded_states(self, soup: BeautifulSoup) -> list[tuple[str, Any]]:
        states: list[tuple[str, Any]] = []
        for script_id in (
            "RENDER_DATA",
            "SIGI_STATE",
            "__INITIAL_STATE__",
            "__UNIVERSAL_DATA_FOR_REHYDRATION__",
        ):
            script = soup.find("script", id=script_id)
            if not script:
                continue
            raw = (script.string or script.get_text()).strip()
            if script_id == "RENDER_DATA":
                raw = unquote(raw)
            try:
                states.append((script_id, json.loads(raw)))
            except json.JSONDecodeError:
                continue
        for script in soup.find_all("script"):
            raw_script = script.string or script.get_text()
            if "window._ROUTER_DATA" not in raw_script:
                continue
            raw = extract_balanced_object(raw_script, "window._ROUTER_DATA")
            if not raw:
                continue
            try:
                states.append(("window._ROUTER_DATA", json.loads(raw)))
            except json.JSONDecodeError:
                continue
        return states

    @staticmethod
    def _share_slide_id(url: str) -> str | None:
        match = re.search(r"/share/slides/(\d+)", url)
        return match.group(1) if match else None

    @staticmethod
    def _work_id(url: str) -> str | None:
        match = re.search(r"/(?:video|note|slides)/(\d+)", url)
        if match:
            return match.group(1)
        query = parse_qs(urlsplit(url).query)
        for key in ("modal_id", "aweme_id"):
            value = query.get(key, [""])[0]
            if value:
                return str(value)
        return None

    @staticmethod
    def _find_aweme(state: Any, target_work_id: str | None = None) -> dict[str, Any] | None:
        best: dict[str, Any] | None = None
        best_score = -1
        for item in walk_dicts(state):
            item_id = _first_text(item, "aweme_id", "awemeId", "group_id")
            if target_work_id and item_id and item_id != target_work_id:
                continue
            keys = set(item)
            score = 0
            if keys & {"aweme_id", "awemeId", "group_id"}:
                score += 4
            if keys & {"desc", "description", "title"}:
                score += 1
            if keys & {"images", "image_list", "image_post_info", "imagePostInfo", "video"}:
                score += 3
            if score > best_score:
                best, best_score = item, score
        return best if best_score >= 3 else None

    @staticmethod
    def _title(item: Any) -> str:
        if not isinstance(item, dict):
            return ""
        for key in ("desc", "description", "title", "name", "headline"):
            if item.get(key):
                return clean_text(item[key])
        return ""

    @classmethod
    def _image_assets(cls, item: dict[str, Any]) -> list[ImageAsset]:
        galleries: list[tuple[str, list[Any]]] = []
        for key in ("images", "image_list", "imageList"):
            if isinstance(item.get(key), list) and item[key]:
                galleries.append((f"aweme_detail.{key}", item[key]))
        post_info = item.get("image_post_info") or item.get("imagePostInfo")
        if isinstance(post_info, dict):
            for key in ("images", "image_list", "imageList"):
                if isinstance(post_info.get(key), list) and post_info[key]:
                    galleries.append((f"aweme_detail.image_post_info.{key}", post_info[key]))
        if not galleries:
            return []

        parsed: list[tuple[tuple[int, int, int, int], str, list[ImageAsset], int]] = []
        for order, (path, values) in enumerate(galleries):
            candidate_assets = cls._assets_from_gallery(values, path)
            resource_count = sum(bool(asset.resource_id) for asset in candidate_assets)
            dimension_count = sum(bool(asset.width and asset.height) for asset in candidate_assets)
            candidate_count = sum(len(asset.candidates) for asset in candidate_assets)
            score = (len(candidate_assets), resource_count + dimension_count, candidate_count, -order)
            parsed.append((score, path, candidate_assets, len(values)))
        parsed.sort(key=lambda value: value[0], reverse=True)
        _, _, chosen, _ = parsed[0]

        # Merge mirrors from another representation only when both arrays clearly align.
        for _, _, other, _ in parsed[1:]:
            if len(other) != len(chosen):
                continue
            if not all(_assets_align(left, right) for left, right in zip(chosen, other)):
                continue
            for left, right in zip(chosen, other):
                left.candidates = deduplicate_candidate_mirrors([*left.candidates, *right.candidates])
                left.live_video_candidates = deduplicate_candidate_mirrors(
                    [*left.live_video_candidates, *right.live_video_candidates]
                )

        chosen = deduplicate_assets_preserve_order(chosen)
        return chosen

    @classmethod
    def _assets_from_gallery(cls, values: list[Any], path: str) -> list[ImageAsset]:
        assets: list[ImageAsset] = []
        for original_index, image in enumerate(values):
            asset = cls._asset_from_image(image, original_index, path)
            if asset and asset.candidates:
                assets.append(asset)
        return assets

    @classmethod
    def _asset_from_image(cls, image: Any, index: int, path: str) -> ImageAsset | None:
        if not isinstance(image, dict):
            candidates = [
                MediaCandidate(url=url, source_field="gallery_item", priority=40)
                for url in collect_urls_from_media_value(image)
            ]
            return ImageAsset(index, cls.platform, candidates=candidates, source_array=path) if candidates else None

        resource_id = _first_text(image, "resource_id", "resourceId", "uri", "url_key", "urlKey")
        width = _first_int(image, "width", "origin_width", "originWidth")
        height = _first_int(image, "height", "origin_height", "originHeight")
        data_size = _first_int(image, "data_size", "dataSize", "size")
        candidates: list[MediaCandidate] = []
        specs = (
            ("watermark_free_download_url_list", 10, True, False),
            ("origin_image", 20, True, None),
            ("display_image", 30, False, None),
            ("url_list", 35, False, None),
            ("urlList", 35, False, None),
            ("url", 35, False, None),
            ("download_url", 50, False, None),
            ("download_addr", 50, False, None),
            ("download_url_list", 50, False, None),
            ("owner_watermark_image", 90, False, True),
        )
        for field, priority, original, watermarked in specs:
            if field not in image:
                continue
            value = image[field]
            meta = value if isinstance(value, dict) else image
            for url in collect_urls_from_media_value(value):
                candidates.append(
                    MediaCandidate(
                        url=url,
                        source_field=field,
                        width=_first_int(meta, "width", "origin_width", "originWidth") or width,
                        height=_first_int(meta, "height", "origin_height", "originHeight") or height,
                        data_size=_first_int(meta, "data_size", "dataSize", "size") or data_size,
                        resource_id=resource_id,
                        uri=_first_text(meta, "uri") or _first_text(image, "uri"),
                        url_key=_first_text(meta, "url_key", "urlKey") or _first_text(image, "url_key", "urlKey"),
                        is_original=original,
                        is_watermarked=watermarked,
                        priority=priority,
                    )
                )
        live_candidates = cls._live_candidates(image, resource_id)
        candidates = deduplicate_candidate_mirrors(candidates)
        if not candidates:
            return None
        return ImageAsset(
            index=index,
            platform=cls.platform,
            resource_id=resource_id,
            width=width,
            height=height,
            candidates=candidates,
            live_video_candidates=live_candidates,
            source_array=path,
        )

    @classmethod
    def _live_candidates(cls, image: dict[str, Any], resource_id: str | None) -> list[MediaCandidate]:
        candidates: list[MediaCandidate] = []
        video = image.get("video")
        if isinstance(video, dict):
            live_asset = cls._video_asset({"video": video})
            if live_asset:
                candidates.extend(live_asset.candidates)
            stream = video.get("stream")
            if isinstance(stream, dict):
                for url in collect_urls_from_media_value(stream.get("h264")):
                    candidates.append(MediaCandidate(url, "video.stream.h264", resource_id=resource_id, priority=30))
        for field in ("video_play_addr", "video_download_addr"):
            if field in image:
                for url in collect_urls_from_media_value(image[field]):
                    candidates.append(MediaCandidate(url, field, resource_id=resource_id, priority=40))
        return deduplicate_candidate_mirrors(candidates)

    @staticmethod
    def _video(item: dict[str, Any]) -> str | None:
        asset = DouyinParser._video_asset(item)
        return asset.primary_url if asset else None

    @classmethod
    def _video_asset(cls, item: dict[str, Any]) -> VideoAsset | None:
        video = item.get("video")
        if not isinstance(video, dict):
            return None
        resource_id = _first_text(video, "vid", "video_id", "videoId", "uri")
        all_candidates: list[MediaCandidate] = []
        candidate_version = "douyin-video-formats-v5"

        def append_candidates(
            value: Any,
            *,
            field: str,
            priority: int,
            meta: dict[str, Any],
            quality_group: str,
            codec: str | None = None,
        ) -> None:
            source_path = f"video.{field}"
            urls = collect_urls_from_media_value(value)
            for mirror_index, url in enumerate(urls):
                status, risk, evidence, local_watermark, parent_watermark = _douyin_candidate_status(
                    field, url, value, video
                )
                uri = _first_text(value, "uri") if isinstance(value, dict) else None
                file_hash = _first_text(value, "file_hash", "fileHash", "md5") if isinstance(value, dict) else None
                data_size = _first_int(value, "data_size", "dataSize", "DataSize") if isinstance(value, dict) else None
                data_size = data_size or _first_int(meta, "data_size", "dataSize", "DataSize")
                effective_priority = priority + (
                    100 if status == "fallback_playback" else 200 if status == "explicit_watermarked" else 0
                )
                if data_size and data_size < 256 * 1024:
                    effective_priority += 50
                source_strategy = _douyin_source_strategy(field, url, evidence)
                all_candidates.append(
                    MediaCandidate(
                        url,
                        source_path,
                        kind="video",
                        width=_first_int(meta, "width") or _first_int(video, "width"),
                        height=_first_int(meta, "height") or _first_int(video, "height"),
                        bitrate=_first_int(meta, "bit_rate", "bitRate"),
                        fps=_first_int(meta, "FPS", "fps"),
                        data_size=data_size,
                        resource_id=resource_id,
                        uri=uri,
                        url_key=_first_text(value, "url_key", "urlKey", "UrlKey") if isinstance(value, dict) else None,
                        codec=codec,
                        quality=_first_text(meta, "gear_name", "gearName", "quality_type", "qualityType"),
                        is_direct_cdn=_is_direct_video_url(url),
                        priority=effective_priority,
                        candidate_id=f"dyv-{quality_group}-{field}-{mirror_index}",
                        source_path=source_path,
                        source_schema="douyin.public_page_state",
                        source_group="download" if "download" in field.lower() else "play",
                        watermark_risk=risk,
                        watermark_evidence=tuple(evidence),
                        visual_status="unverified",
                        mirror_group_id=f"{quality_group}:{field}",
                        quality_group_id=quality_group,
                        candidate_version=candidate_version,
                        file_hash=file_hash,
                        has_watermark_local=local_watermark,
                        has_watermark_parent=parent_watermark,
                        status=status,
                        # Only a complete-file SHA-256 may become content_identity.
                        # Metadata remains a non-authoritative hint for diagnostics.
                        content_identity="",
                        identity_hint="|".join(str(part or "") for part in (
                            uri,
                            file_hash,
                            data_size,
                            _first_int(meta, "width"),
                            _first_int(meta, "height"),
                            codec,
                        )),
                        watermark_state=(
                            "watermarked_hint" if status == "explicit_watermarked"
                            else "clean_hint" if {"endpoint_watermark_0", "explicit_watermark_free_field"} & set(evidence)
                            else "unknown"
                        ),
                        source_rank=effective_priority,
                        source_strategy=source_strategy,
                        progressive=not urlsplit(url).path.lower().endswith(".m3u8"),
                    )
                )

        rate_groups = (
            ("bit_rate", video.get("bit_rate") or video.get("bitRate") or video.get("bitrate")),
            ("bitrateInfo", video.get("bitrateInfo") or video.get("bitrate_info")),
        )
        for rate_path, bit_rates in rate_groups:
            if not isinstance(bit_rates, list):
                continue
            for entry_index, entry in enumerate(bit_rates):
                if not isinstance(entry, dict):
                    continue
                play_field = next((key for key in ("play_addr", "playAddr", "PlayAddr") if entry.get(key)), "")
                play = entry.get(play_field) if play_field else None
                width = _first_int(entry, "width") or _first_int(play, "width")
                height = _first_int(entry, "height") or _first_int(play, "height")
                bitrate = _first_int(entry, "bit_rate", "bitRate", "bitrate")
                data_size = _first_int(entry, "data_size", "dataSize") or _first_int(play, "data_size", "dataSize")
                uri = _first_text(play, "uri")
                codec = _first_text(entry, "codec_type", "codecType", "codec")
                if entry.get("is_bytevc1") or entry.get("isBytevc1"):
                    codec = "bytevc1"
                elif entry.get("is_h265") or entry.get("isH265"):
                    codec = "h265"
                codec_priority = 30 if codec and "byte" in codec.lower() else 20 if codec and "265" in codec else 10
                quality = _first_text(entry, "gear_name", "gearName", "quality_type", "qualityType")
                enriched = dict(entry)
                enriched.update({"width": width, "height": height, "bit_rate": bitrate, "data_size": data_size})
                if play:
                    append_candidates(
                        play,
                        field=f"{rate_path}[{entry_index}].{play_field}",
                        priority=codec_priority,
                        meta=enriched,
                        quality_group=f"{rate_path}-{entry_index}",
                        codec=codec,
                    )
                for h264_field in ("play_addr_h264", "playAddrH264", "PlayAddrH264"):
                    if entry.get(h264_field):
                        append_candidates(
                            entry[h264_field],
                            field=f"{rate_path}[{entry_index}].{h264_field}",
                            priority=max(5, codec_priority - 2),
                            meta=enriched,
                            quality_group=f"{rate_path}-{entry_index}",
                            codec="h264",
                        )
                for download_field in ("download_addr", "downloadAddr", "DownloadAddr"):
                    if entry.get(download_field):
                        append_candidates(
                            entry[download_field],
                            field=f"{rate_path}[{entry_index}].{download_field}",
                            priority=70,
                            meta=enriched,
                            quality_group=f"{rate_path}-{entry_index}",
                            codec=codec,
                        )

        root_specs = (
            ("play_addr_h264", 20, "h264"),
            ("playAddrH264", 20, "h264"),
            ("play_addr_265", 24, "h265"),
            ("playAddr265", 24, "h265"),
            ("PlayAddr265", 24, "h265"),
            ("play_addr_256", 26, "h256"),
            ("play_addr_bytevc1", 28, "bytevc1"),
            ("playAddrBytevc1", 28, "bytevc1"),
            ("play_addr", 30, None),
            ("playAddr", 30, None),
            ("PlayAddr", 30, None),
            ("download_addr", 60, None),
            ("downloadAddr", 60, None),
            ("DownloadAddr", 60, None),
            ("preview_addr", 75, None),
        )
        for field, priority, codec in root_specs:
            value = video.get(field)
            if not value:
                continue
            meta = value if isinstance(value, dict) else video
            append_candidates(
                value,
                field=field,
                priority=priority,
                meta=meta,
                quality_group="root",
                codec=codec,
            )

        diagnostics = deduplicate_candidate_mirrors(all_candidates, max_candidates=60)
        eligible = [candidate for candidate in diagnostics if candidate.status != "invalid"]
        candidates = sorted(eligible, key=_douyin_preview_sort_key)[:60]
        if not diagnostics:
            return None
        posters: list[MediaCandidate] = []
        for field, priority in (("origin_cover", 10), ("cover", 20), ("dynamic_cover", 30)):
            for url in collect_urls_from_media_value(video.get(field)):
                posters.append(MediaCandidate(url, f"video.{field}", priority=priority))
        download_candidates = sorted(eligible, key=_douyin_download_sort_key)[:60]
        return VideoAsset(
            platform=cls.platform,
            resource_id=resource_id,
            candidates=candidates,
            poster_candidates=deduplicate_candidate_mirrors(posters),
            download_candidates=download_candidates,
            diagnostic_candidates=diagnostics,
            duration=_first_int(video, "duration"),
            width=_first_int(video, "width"),
            height=_first_int(video, "height"),
            formats=_build_video_formats(candidates),
            structured_source_version=candidate_version,
        )

    @staticmethod
    def _json_ld_video(item: dict[str, Any]) -> str | None:
        for key in ("contentUrl", "embedUrl", "url"):
            values = url_list(item.get(key))
            if values:
                return values[0]
        video = item.get("video")
        return DouyinParser._json_ld_video(video) if isinstance(video, dict) else None


def _first_text(value: Any, *keys: str) -> str | None:
    if not isinstance(value, dict):
        return None
    for key in keys:
        item = value.get(key)
        if isinstance(item, (str, int)) and str(item).strip():
            return str(item).strip()
    return None


def _first_int(value: Any, *keys: str) -> int | None:
    text = _first_text(value, *keys)
    try:
        number = int(text) if text else 0
        return number if number > 0 else None
    except ValueError:
        return None


def _assets_align(left: ImageAsset, right: ImageAsset) -> bool:
    if left.resource_id and right.resource_id:
        return left.resource_id == right.resource_id
    left_ids = {(candidate.uri, candidate.url_key) for candidate in left.candidates if candidate.uri or candidate.url_key}
    right_ids = {(candidate.uri, candidate.url_key) for candidate in right.candidates if candidate.uri or candidate.url_key}
    if left_ids and right_ids:
        return bool(left_ids & right_ids)
    left_urls = {candidate.url for candidate in left.candidates}
    right_urls = {candidate.url for candidate in right.candidates}
    return bool(left_urls & right_urls)


def _is_direct_video_url(url: str) -> bool:
    try:
        host = (urlsplit(url).hostname or "").lower()
    except ValueError:
        return False
    roots = ("zjcdn.com", "douyinvod.com", "idouyinvod.com", "douyincdn.com")
    return any(host == root or host.endswith("." + root) for root in roots)


def _douyin_source_strategy(field: str, url: str, evidence: list[str]) -> str:
    lower = field.lower()
    if "endpoint_watermark_0" in evidence and "/aweme/v1/play" in urlsplit(url).path.lower():
        return "signed_play_endpoint"
    if lower.startswith("bitrateinfo[") or lower.startswith("bitrateinfo."):
        return "structured_web_bitrate"
    if lower.startswith("bit_rate[") or lower.startswith("bit_rate."):
        return "structured_bit_rate"
    if "download" in lower:
        return "structured_download"
    if lower in {"play_addr_h264", "playaddrh264"}:
        return "structured_root_h264"
    if lower in {"play_addr_265", "playaddr265", "play_addr_256"} or "bytevc" in lower:
        return "structured_root_h265"
    if "play" in lower or "preview" in lower:
        return "structured_root_play"
    return "structured_unknown"


def _build_video_formats(candidates: list[MediaCandidate]) -> list[VideoFormat]:
    formats: list[VideoFormat] = []
    positions: dict[tuple[str, str, int, int, str], int] = {}
    for candidate in candidates:
        key = (
            candidate.quality_group_id or candidate.quality or "root",
            (candidate.codec or "unknown").lower(),
            candidate.width or 0,
            candidate.height or 0,
            candidate.track_class,
        )
        if key not in positions:
            short_edge = min(value for value in (candidate.width or 0, candidate.height or 0) if value) if (candidate.width or candidate.height) else 0
            raw_id = "-".join(str(part) for part in key if part not in {0, ""})
            format_id = re.sub(r"[^a-zA-Z0-9_.-]+", "-", raw_id).strip("-") or f"format-{len(formats)}"
            codec = candidate.codec
            preview_compatible = bool(candidate.progressive and (not codec or codec.lower() in {"h264", "avc", "avc1"}))
            positions[key] = len(formats)
            formats.append(VideoFormat(
                format_id=format_id,
                label=f"{short_edge}p {codec or 'unknown'}" if short_edge else (codec or "unknown"),
                codec=codec,
                width=candidate.width,
                height=candidate.height,
                bitrate=candidate.bitrate,
                fps=candidate.fps,
                data_size=candidate.data_size,
                progressive=candidate.progressive,
                has_video_track=candidate.has_video_track,
                has_audio_track=candidate.has_audio_track,
                preview_compatible=preview_compatible,
                watermark_state=candidate.watermark_state,
                source_strategy=candidate.source_strategy,
                track_class=candidate.track_class,
                mirrors=[candidate],
            ))
        else:
            video_format = formats[positions[key]]
            if all(mirror.url != candidate.url for mirror in video_format.mirrors):
                video_format.mirrors.append(candidate)
            if video_format.watermark_state == "watermarked_hint" and candidate.watermark_state != "watermarked_hint":
                video_format.watermark_state = candidate.watermark_state
    return formats


def _douyin_preview_sort_key(candidate: MediaCandidate) -> tuple[Any, ...]:
    codec = (candidate.codec or "unknown").lower()
    track = candidate.track_class
    return (
        0 if candidate.probe_status == "valid" else 1,
        0 if track == "progressive_av" else 1 if track == "fragmented_unknown" else 2,
        0 if candidate.progressive else 1,
        0 if codec in {"h264", "avc", "avc1"} else 1 if codec == "unknown" else 2,
        0 if candidate.status == "eligible_playback" else 1 if candidate.status == "fallback_playback" else 2,
        -((candidate.width or 0) * (candidate.height or 0)),
        -(candidate.bitrate or 0),
        candidate.priority,
    )


def _douyin_download_sort_key(candidate: MediaCandidate) -> tuple[Any, ...]:
    track = candidate.track_class
    return (
        0 if candidate.probe_status == "valid" else 1,
        0 if track == "progressive_av" else 1 if track == "fragmented_unknown" else 2,
        -((candidate.width or 0) * (candidate.height or 0)),
        -(candidate.bitrate or 0),
        0 if candidate.watermark_state == "clean_hint" else 1 if candidate.watermark_state == "unknown" else 2,
        0 if candidate.status == "eligible_playback" else 1 if candidate.status == "fallback_playback" else 2,
        candidate.priority,
    )


def _douyin_candidate_status(
    field: str,
    url: str,
    local_container: Any,
    parent_container: Any,
) -> tuple[str, str, list[str], bool | None, bool | None]:
    """Classify availability separately from URL safety and visual confirmation."""
    evidence: list[str] = []
    lower_field = field.lower()
    local_watermark = _watermark_flag(local_container)
    parent_watermark = _watermark_flag(parent_container)
    explicitly_watermark_free = _watermark_free_flag(local_container)
    try:
        parts = urlsplit(url)
        path = unquote(parts.path).lower()
        query = parse_qs(parts.query, keep_blank_values=True)
    except ValueError:
        return "invalid", "high", ["invalid_url"], local_watermark, parent_watermark

    path_segments = {segment for segment in path.split("/") if segment}
    is_play = "play_addr" in lower_field or "playaddr" in lower_field
    is_download = "download_addr" in lower_field or "downloadaddr" in lower_field
    explicit_url_evidence: list[str] = []
    if "playwm" in path_segments:
        explicit_url_evidence.append("url_playwm")
    if any(value == "1" for value in query.get("watermark", [])):
        explicit_url_evidence.append("query_watermark_1")
    for marker, label in (
        ("tplv-dy-water", "tpl_water_template"),
        ("dy-water", "dy_water_path"),
        ("owner_watermark", "owner_watermark_path"),
        ("watermark_image", "watermark_image_path"),
    ):
        if marker in path:
            explicit_url_evidence.append(label)
    # A generic has_watermark flag is only authoritative for the download
    # address object it describes. It must not contaminate sibling play_addr.
    if local_watermark is True and is_download:
        evidence.append("explicit_has_watermark_local")
    evidence.extend(explicit_url_evidence)
    if (local_watermark is True and is_download) or explicit_url_evidence:
        return "explicit_watermarked", "high", evidence, local_watermark, parent_watermark
    if explicitly_watermark_free:
        evidence.append("explicit_watermark_free_field")

    if is_play:
        evidence.append("source_play_addr")
        if any(value == "0" for value in query.get("watermark", [])):
            evidence.append("endpoint_watermark_0")
        return "eligible_playback", "low", evidence, local_watermark, parent_watermark
    if is_download:
        if parent_watermark is True:
            evidence.append("explicit_has_watermark_parent_download")
            return "explicit_watermarked", "high", evidence, local_watermark, parent_watermark
        evidence.append("source_download_addr")
        if parent_watermark is False:
            evidence.append("parent_has_watermark_false")
        return "fallback_playback", "unknown", evidence, local_watermark, parent_watermark
    evidence.append("source_unclassified_playback")
    return "fallback_playback", "unknown", evidence, local_watermark, parent_watermark


def _watermark_flag(value: Any) -> bool | None:
    if not isinstance(value, dict):
        return None
    for key in ("has_watermark", "hasWatermark", "is_watermark", "isWatermark"):
        if key not in value:
            continue
        raw = value[key]
        if isinstance(raw, str):
            normalized = raw.strip().lower()
            if normalized in {"1", "true", "yes"}:
                return True
            if normalized in {"0", "false", "no"}:
                return False
            return None
        if isinstance(raw, (bool, int)):
            return bool(raw)
    return None


def _watermark_free_flag(value: Any) -> bool:
    if not isinstance(value, dict):
        return False
    for key in ("watermark_free", "watermarkFree", "is_watermark_free", "isWatermarkFree"):
        raw = value.get(key)
        if isinstance(raw, str) and raw.strip().lower() in {"1", "true", "yes"}:
            return True
        if raw is True or raw == 1:
            return True
    return False

