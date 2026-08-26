from __future__ import annotations

import logging
import re
import time
from typing import Any
from urllib.parse import urlsplit

import httpx

from parsers.twitter_models import TwitterResult, TwitterVariant, TwitterVideo
from services.twitter_provider_base import TwitterProviderFailure


# Response-shape handling is adapted from FxEmbed/FxEmbed (MIT), especially
# packages/atmosphere/src/helpers/media.ts and src/types/api-schemas.ts.
FXTWITTER_STATUS_ENDPOINT = "https://api.fxtwitter.com/2/status/{post_id}"
MAX_FXTWITTER_JSON_BYTES = 8 * 1024 * 1024
ALLOWED_CONTAINERS = {"mp4", "webm", "m3u8"}
RESOLUTION_RE = re.compile(r"/(\d+)x(\d+)/")


class FxTwitterProvider:
    name = "fxtwitter"

    def __init__(
        self,
        *,
        timeout_seconds: float = 15,
        max_attempts: int = 2,
        proxy_url: str = "",
        client: httpx.Client | None = None,
    ):
        self.timeout_seconds = max(1.0, min(float(timeout_seconds), 30.0))
        self.max_attempts = max(1, min(int(max_attempts), 2))
        self.logger = logging.getLogger(__name__)
        self._owns_client = client is None
        self.client = client or httpx.Client(
            timeout=httpx.Timeout(self.timeout_seconds),
            follow_redirects=False,
            proxy=proxy_url or None,
            trust_env=False,
        )

    def parse(
        self,
        post_id: str,
        canonical_url: str = "",
        trace_id: str = "unknown",
    ) -> TwitterResult:
        if not post_id.isdigit():
            raise TwitterProviderFailure(
                "TWITTER_FXTWITTER_FAILED",
                "X/Twitter 帖子 ID 无效。",
                provider=self.name,
            )

        endpoint = FXTWITTER_STATUS_ENDPOINT.format(post_id=post_id)
        last_failure: TwitterProviderFailure | None = None
        for attempt in range(1, self.max_attempts + 1):
            started = time.monotonic()
            try:
                response = self.client.get(
                    endpoint,
                    headers={
                        "Accept": "application/json",
                        "User-Agent": (
                            "MediaExtractor/2026.07 "
                            "(+local public-post parser; FxTwitter fallback)"
                        ),
                    },
                )
            except httpx.TimeoutException as exc:
                last_failure = TwitterProviderFailure(
                    "TWITTER_FXTWITTER_FAILED",
                    "FxTwitter 解析服务响应超时。",
                    provider=self.name,
                    retryable=True,
                    detail=type(exc).__name__,
                )
                self._log_failure(trace_id, attempt, None, started, last_failure)
                continue
            except httpx.HTTPError as exc:
                last_failure = TwitterProviderFailure(
                    "TWITTER_FXTWITTER_FAILED",
                    "无法连接 FxTwitter 解析服务。",
                    provider=self.name,
                    retryable=True,
                    detail=type(exc).__name__,
                )
                self._log_failure(trace_id, attempt, None, started, last_failure)
                continue

            excerpt = _response_excerpt(response)

            if response.status_code == 404:
                raise TwitterProviderFailure(
                    "FXTWITTER_HTTP_404",
                    "FxTwitter 返回 HTTP 404，已保留真实状态供排障。",
                    provider=self.name,
                    status_code=404,
                    detail=excerpt,
                )
            if not 200 <= response.status_code < 300:
                last_failure = TwitterProviderFailure(
                    "TWITTER_FXTWITTER_FAILED",
                    f"FxTwitter 返回 HTTP {response.status_code}。",
                    provider=self.name,
                    retryable=response.status_code == 429 or response.status_code >= 500,
                    status_code=response.status_code,
                    detail=excerpt,
                )
                self._log_failure(trace_id, attempt, response.status_code, started, last_failure)
                if not last_failure.retryable:
                    raise last_failure
                continue

            if not response.content or len(response.content) > MAX_FXTWITTER_JSON_BYTES:
                raise TwitterProviderFailure(
                    "TWITTER_FXTWITTER_FAILED",
                    "FxTwitter 返回了空响应或超出安全上限的数据。",
                    provider=self.name,
                    detail=excerpt,
                )
            try:
                payload = response.json()
            except ValueError as exc:
                raise TwitterProviderFailure(
                    "TWITTER_FXTWITTER_FAILED",
                    "FxTwitter 返回了损坏的 JSON。",
                    provider=self.name,
                    detail=excerpt,
                ) from exc
            return parse_fx_payload(payload, post_id)

        if last_failure is not None:
            raise last_failure
        raise TwitterProviderFailure(
            "TWITTER_FXTWITTER_FAILED",
            "FxTwitter 未返回可用结果。",
            provider=self.name,
            retryable=True,
        )

    def close(self) -> None:
        if self._owns_client:
            self.client.close()

    def _log_failure(
        self,
        trace_id: str,
        attempt: int,
        status_code: int | None,
        started: float,
        failure: TwitterProviderFailure,
    ) -> None:
        self.logger.warning(
            "Twitter provider failed trace_id=%s provider=%s attempt=%s status=%s code=%s elapsed_ms=%s",
            trace_id,
            self.name,
            attempt,
            status_code if status_code is not None else "none",
            failure.code,
            int((time.monotonic() - started) * 1000),
        )


def parse_fx_payload(payload: Any, post_id: str) -> TwitterResult:
    if not isinstance(payload, dict):
        raise TwitterProviderFailure(
            "TWITTER_FXTWITTER_FAILED",
            "FxTwitter JSON 顶层结构无效。",
            provider="fxtwitter",
        )
    data = payload.get("data") if isinstance(payload.get("data"), dict) else {}
    tweet = data.get("tweet") or payload.get("tweet") or payload.get("status")
    if not isinstance(tweet, dict):
        raise TwitterProviderFailure(
            "TWITTER_FXTWITTER_FAILED",
            "FxTwitter JSON 中没有 tweet/status 数据。",
            provider="fxtwitter",
        )

    media = tweet.get("media") if isinstance(tweet.get("media"), dict) else {}
    raw_items: list[dict[str, Any]] = []
    for key in ("videos", "all"):
        values = media.get(key)
        if not isinstance(values, list):
            continue
        for value in values:
            if isinstance(value, dict) and str(value.get("type") or "").lower() in {"video", "gif"}:
                raw_items.append(value)

    videos: list[TwitterVideo] = []
    seen_media: set[str] = set()
    for index, item in enumerate(raw_items):
        media_key = str(item.get("id") or item.get("url") or index)
        if media_key in seen_media:
            continue
        seen_media.add(media_key)
        variants = _fx_variants(item)
        if not variants:
            continue
        videos.append(
            TwitterVideo(
                id=str(item.get("id")) if item.get("id") is not None else None,
                thumbnail_url=_string(item.get("thumbnail_url")),
                duration=_positive_float(item.get("duration")),
                animated_gif=str(item.get("type") or "").lower() == "gif",
                variants=variants,
            )
        )

    author = tweet.get("author") if isinstance(tweet.get("author"), dict) else {}
    text = _string(tweet.get("text")) or ""
    return TwitterResult(
        post_id=str(tweet.get("id") or post_id),
        title=text or f"X 帖子 {post_id}",
        description=text,
        author=_string(author.get("name") or author.get("screen_name")),
        videos=videos,
        provider="fxtwitter",
    )


def _fx_variants(item: dict[str, Any]) -> list[TwitterVariant]:
    raw_variants: list[dict[str, Any]] = []
    if isinstance(item.get("url"), str):
        raw_variants.append(
            {
                "url": item["url"],
                "container": item.get("container") or item.get("format"),
                "codec": item.get("codec"),
                "bitrate": item.get("bitrate"),
                "width": item.get("width"),
                "height": item.get("height"),
            }
        )
    formats = item.get("formats")
    if isinstance(formats, list):
        raw_variants.extend(value for value in formats if isinstance(value, dict))

    variants: list[TwitterVariant] = []
    seen: set[str] = set()
    for raw in raw_variants:
        url = _string(raw.get("url"))
        if not url or url in seen or urlsplit(url).scheme not in {"http", "https"}:
            continue
        container = _container(raw, url)
        if container not in ALLOWED_CONTAINERS:
            continue
        seen.add(url)
        inferred_width, inferred_height = _resolution(url)
        variants.append(
            TwitterVariant(
                url=url,
                container=container,
                codec=_codec(raw.get("codec"), url, container),
                bitrate=_positive_int(raw.get("bitrate")),
                width=inferred_width or _positive_int(raw.get("width")),
                height=inferred_height or _positive_int(raw.get("height")),
            )
        )
    variants.sort(key=_iphone_variant_rank)
    return variants


def _iphone_variant_rank(variant: TwitterVariant) -> tuple[int, int, int, int, int]:
    container_rank = {"mp4": 0, "webm": 1, "m3u8": 2}.get(variant.container or "", 3)
    codec_rank = 0 if variant.codec == "h264" else 1 if not variant.codec else 2
    pixels = (variant.width or 0) * (variant.height or 0)
    return (container_rank, codec_rank, -pixels, -(variant.height or 0), -(variant.bitrate or 0))


def _container(raw: dict[str, Any], url: str) -> str | None:
    value = str(raw.get("container") or raw.get("format") or raw.get("content_type") or "").lower()
    if "mpegurl" in value or "m3u8" in value or ".m3u8" in urlsplit(url).path.lower():
        return "m3u8"
    if "webm" in value or urlsplit(url).path.lower().endswith(".webm"):
        return "webm"
    if "mp4" in value or urlsplit(url).path.lower().endswith(".mp4"):
        return "mp4"
    return None


def _codec(value: Any, url: str, container: str) -> str | None:
    raw = str(value or "").lower()
    if raw in {"h264", "hevc", "vp9", "av1"}:
        return raw
    lowered = url.lower()
    if "hevc" in lowered or "h265" in lowered:
        return "hevc"
    if "vp9" in lowered:
        return "vp9"
    if "av1" in lowered:
        return "av1"
    if "avc1" in lowered or container == "mp4":
        return "h264"
    return None


def _resolution(url: str) -> tuple[int | None, int | None]:
    match = RESOLUTION_RE.search(urlsplit(url).path)
    return (int(match.group(1)), int(match.group(2))) if match else (None, None)


def _string(value: Any) -> str | None:
    return value.strip() if isinstance(value, str) and value.strip() else None


def _positive_int(value: Any) -> int | None:
    try:
        number = int(float(value))
        return number if number > 0 else None
    except (TypeError, ValueError):
        return None


def _positive_float(value: Any) -> float | None:
    try:
        number = float(value)
        return number if number > 0 else None
    except (TypeError, ValueError):
        return None


def _response_excerpt(response: httpx.Response) -> str:
    return " ".join(response.text[:500].split())
