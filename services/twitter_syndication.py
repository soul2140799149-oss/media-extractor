from __future__ import annotations

import logging
import math
import re
import time
from collections import deque
from typing import Any
from urllib.parse import urlencode, urlsplit, urlunsplit

import httpx

from parsers.twitter_models import TwitterResult, TwitterVariant, TwitterVideo
from services.twitter_provider_base import TwitterProviderFailure


# Flow and response fields are adapted from guiyumin/vget's Apache-2.0
# tauri/src-tauri/src/extractor/twitter.rs. The computed token replaces vget's
# fixed token=x behavior.
SYNDICATION_ENDPOINT = "https://cdn.syndication.twimg.com/tweet-result"
MAX_SYNDICATION_JSON_BYTES = 8 * 1024 * 1024
STATUS_ID_RE = re.compile(r"(?:twitter\.com|x\.com)/[^/]+/status/(\d+)", re.IGNORECASE)
RESOLUTION_RE = re.compile(r"/(\d+)x(\d+)/")


class TwitterSyndicationProvider:
    name = "syndication"

    def __init__(
        self,
        *,
        timeout_seconds: float = 15,
        proxy_url: str = "",
        client: httpx.Client | None = None,
    ):
        self.timeout_seconds = max(1.0, min(float(timeout_seconds), 30.0))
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
                "TWITTER_SYNDICATION_FAILED",
                "X/Twitter 帖子 ID 无效。",
                provider=self.name,
            )
        started = time.monotonic()
        try:
            response = self.client.get(
                SYNDICATION_ENDPOINT,
                params={"id": post_id, "token": syndication_token(post_id)},
                headers={
                    "Accept": "application/json",
                    "User-Agent": (
                        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
                        "AppleWebKit/537.36 Chrome/132.0.0.0 Safari/537.36"
                    ),
                },
            )
        except httpx.TimeoutException as exc:
            raise self._failure(
                trace_id, started, "Syndication 响应超时。", detail=type(exc).__name__, retryable=True
            ) from exc
        except httpx.HTTPError as exc:
            raise self._failure(
                trace_id,
                started,
                "无法连接 X/Twitter Syndication 接口。",
                detail=type(exc).__name__,
                retryable=True,
            ) from exc

        excerpt = " ".join(response.text[:500].split())
        if not 200 <= response.status_code < 300:
            raise self._failure(
                trace_id,
                started,
                f"Syndication 返回 HTTP {response.status_code}。",
                status_code=response.status_code,
                detail=excerpt,
                retryable=response.status_code == 429 or response.status_code >= 500,
            )
        if not response.content or len(response.content) > MAX_SYNDICATION_JSON_BYTES:
            raise self._failure(
                trace_id,
                started,
                "Syndication 返回了空响应或超出安全上限的数据。",
                detail=excerpt,
            )
        try:
            payload = response.json()
        except ValueError as exc:
            raise self._failure(
                trace_id, started, "Syndication 返回了损坏的 JSON。", detail=excerpt
            ) from exc
        return parse_syndication_payload(payload, post_id)

    def close(self) -> None:
        if self._owns_client:
            self.client.close()

    def _failure(
        self,
        trace_id: str,
        started: float,
        message: str,
        *,
        status_code: int | None = None,
        detail: str = "",
        retryable: bool = False,
    ) -> TwitterProviderFailure:
        self.logger.warning(
            "Twitter provider failed trace_id=%s provider=%s status=%s code=%s elapsed_ms=%s",
            trace_id,
            self.name,
            status_code if status_code is not None else "none",
            "TWITTER_SYNDICATION_FAILED",
            int((time.monotonic() - started) * 1000),
        )
        return TwitterProviderFailure(
            "TWITTER_SYNDICATION_FAILED",
            message,
            provider=self.name,
            retryable=retryable,
            status_code=status_code,
            detail=detail,
        )


def extract_twitter_post_id(value: str) -> str | None:
    match = STATUS_ID_RE.search(value or "")
    return match.group(1) if match else None


def syndication_token(post_id: str) -> str:
    value = (int(post_id) / 1e15) * math.pi
    return _js_number_to_base36(value).replace("0", "").replace(".", "")


def parse_syndication_payload(payload: Any, post_id: str) -> TwitterResult:
    if not isinstance(payload, dict):
        raise TwitterProviderFailure(
            "TWITTER_SYNDICATION_FAILED",
            "Syndication JSON 顶层结构无效。",
            provider="syndication",
        )
    statuses: deque[dict[str, Any]] = deque([payload])
    videos: list[TwitterVideo] = []
    images: list[str] = []
    seen_statuses = 0
    while statuses and seen_statuses < 4:
        status = statuses.popleft()
        seen_statuses += 1
        for key in ("quoted_tweet", "retweeted_status"):
            if isinstance(status.get(key), dict):
                statuses.append(status[key])
        media_details = status.get("mediaDetails") or status.get("media_details") or []
        if not isinstance(media_details, list):
            media_details = []
        for media_index, media in enumerate(media_details):
            if not isinstance(media, dict):
                continue
            media_type = str(media.get("type") or "").lower()
            if media_type == "photo":
                image = _orig_image_url(media.get("media_url_https") or media.get("media_url"))
                if image and image not in images:
                    images.append(image)
                continue
            if media_type not in {"video", "animated_gif"}:
                continue
            info = media.get("video_info") or media.get("videoInfo") or {}
            variants = _syndication_variants(info.get("variants") if isinstance(info, dict) else [])
            if not variants:
                continue
            videos.append(
                TwitterVideo(
                    id=str(media.get("id_str") or media.get("id") or f"{post_id}-{media_index}"),
                    thumbnail_url=_string(media.get("media_url_https") or media.get("media_url")),
                    duration=_duration_seconds(info.get("duration_millis")),
                    animated_gif=media_type == "animated_gif",
                    variants=variants,
                )
            )

        # Some syndication payloads expose only the legacy top-level video object.
        if status is payload and not videos and isinstance(status.get("video"), dict):
            video = status["video"]
            variants = _legacy_video_variants(video.get("variants"))
            if variants:
                video_id = video.get("videoId") if isinstance(video.get("videoId"), dict) else {}
                videos.append(
                    TwitterVideo(
                        id=str(video_id.get("id") or post_id),
                        thumbnail_url=_string(video.get("poster")),
                        duration=_duration_seconds(video.get("durationMs")),
                        variants=variants,
                    )
                )

    user = payload.get("user") if isinstance(payload.get("user"), dict) else {}
    text = _string(payload.get("text")) or ""
    return TwitterResult(
        post_id=str(payload.get("id_str") or payload.get("id") or post_id),
        title=text or f"X 帖子 {post_id}",
        description=text,
        author=_string(user.get("name") or user.get("screen_name")),
        videos=videos,
        provider="syndication",
        images=images,
    )


def _syndication_variants(raw_variants: Any) -> list[TwitterVariant]:
    if not isinstance(raw_variants, list):
        return []
    result: list[TwitterVariant] = []
    seen: set[str] = set()
    for raw in raw_variants:
        if not isinstance(raw, dict) or raw.get("content_type") != "video/mp4":
            continue
        url = _string(raw.get("url"))
        if not url or url in seen:
            continue
        seen.add(url)
        width, height = _resolution(url)
        result.append(
            TwitterVariant(
                url=url,
                container="mp4",
                codec="h264",
                bitrate=_positive_int(raw.get("bitrate")),
                width=width,
                height=height,
            )
        )
    result.sort(key=lambda item: (-((item.width or 0) * (item.height or 0)), -(item.bitrate or 0)))
    return result


def _legacy_video_variants(raw_variants: Any) -> list[TwitterVariant]:
    if not isinstance(raw_variants, list):
        return []
    converted = [
        {"url": raw.get("src"), "content_type": raw.get("type")}
        for raw in raw_variants
        if isinstance(raw, dict)
    ]
    return _syndication_variants(converted)


def _orig_image_url(value: Any) -> str | None:
    url = _string(value)
    if not url:
        return None
    parts = urlsplit(url)
    extension = parts.path.rsplit(".", 1)[-1].lower() if "." in parts.path else "jpg"
    if extension not in {"jpg", "jpeg", "png", "webp"}:
        extension = "jpg"
    return urlunsplit((parts.scheme, parts.netloc, parts.path, urlencode({"format": extension, "name": "orig"}), ""))


def _duration_seconds(value: Any) -> float | None:
    try:
        number = float(value) / 1000
        return number if number > 0 else None
    except (TypeError, ValueError):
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


def _js_number_to_base36(value: float) -> str:
    alphabet = "0123456789abcdefghijklmnopqrstuvwxyz"
    fraction, integer = math.modf(abs(value))
    delta = max(math.nextafter(0.0, math.inf), math.ulp(value) / 2)
    fractional_digits: list[str] = []
    while fraction >= delta:
        delta *= 36
        fraction, digit = math.modf(fraction * 36)
        fractional_digits.append(alphabet[int(digit)])
        needs_rounding = fraction > 0.5 or (fraction == 0.5 and int(digit) & 1)
        if needs_rounding and fraction + delta > 1:
            for index in reversed(range(len(fractional_digits))):
                next_digit = alphabet.index(fractional_digits[index]) + 1
                if next_digit < 36:
                    fractional_digits[index] = alphabet[next_digit]
                    break
                fractional_digits.pop()
            else:
                integer += 1
            break
    integer_value = int(integer)
    integer_digits: list[str] = []
    while True:
        integer_value, digit = divmod(integer_value, 36)
        integer_digits.append(alphabet[digit])
        if not integer_value:
            break
    return "".join(reversed(integer_digits)) + (
        "." + "".join(fractional_digits) if fractional_digits else ""
    )
