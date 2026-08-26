from __future__ import annotations

from collections import OrderedDict
from typing import Any
from urllib.parse import parse_qsl, urlencode, urlsplit, urlunsplit

from parsers.base import ParseError, ParseResult, clean_text
from parsers.twitter_models import TwitterResult
from services.twitter_provider_base import TwitterProviderFailure
from utils.media_assets import MediaCandidate, VideoAsset, VideoFormat, deduplicate_candidate_mirrors
from utils.url_utils import normalize_twitter_status_url, twitter_status_parts


class TwitterParser:
    platform = "twitter"

    def __init__(self, source: Any):
        self.source = source

    def parse(self, url: str, *, trace_id: str = "unknown") -> ParseResult:
        normalized_url = normalize_twitter_status_url(url)
        _, post_id = twitter_status_parts(normalized_url)
        provider = "custom"
        try:
            provider_output = self.source.parse(post_id, normalized_url, trace_id)
            if isinstance(provider_output, TwitterResult):
                payload = _twitter_result_payload(provider_output)
                provider = provider_output.provider
            else:
                payload = provider_output
                provider = str(getattr(provider_output, "provider", "custom"))
        except TwitterProviderFailure as exc:
            raise ParseError(str(exc), exc.code, exc.retryable) from exc

        video_assets: list[VideoAsset] = []
        for index, entry in enumerate(self._video_entries(payload)[:8]):
            asset = self._video_asset(entry, index=index, top_level=payload, post_id=post_id)
            if asset:
                video_assets.append(asset)
        if not video_assets:
            raise ParseError(
                "该 X/Twitter 帖子中没有可直接播放和下载的公开视频。",
                "TWITTER_NO_VIDEO",
            )

        description = clean_text(payload.get("description"))
        title = clean_text(payload.get("title") or video_assets[0].title or description)
        return ParseResult(
            platform=self.platform,
            content_type="video",
            title=title or f"X 帖子 {post_id}",
            video=video_assets[0].primary_url,
            source_page_url=normalized_url,
            video_asset=video_assets[0],
            video_assets=video_assets,
            content_id=str(post_id),
            canonical_url=normalized_url,
            author=clean_text(payload.get("uploader") or payload.get("uploader_id")) or None,
            debug_summary={
                "source_strategy": "twitter_provider_metadata",
                "provider": provider,
                "parsed_item_count": len(video_assets),
                "candidate_count_after_dedupe": sum(len(asset.candidates) for asset in video_assets),
            },
        ).finalize()

    @classmethod
    def _video_entries(cls, payload: dict[str, Any]) -> list[dict[str, Any]]:
        found: list[dict[str, Any]] = []

        def visit(value: Any, depth: int = 0) -> None:
            if len(found) >= 8 or depth > 4 or not isinstance(value, dict):
                return
            if isinstance(value.get("formats"), list):
                found.append(value)
                return
            if isinstance(value.get("entries"), list):
                for entry in value["entries"]:
                    visit(entry, depth + 1)

        visit(payload)
        return found

    @classmethod
    def _video_asset(
        cls,
        entry: dict[str, Any],
        *,
        index: int,
        top_level: dict[str, Any],
        post_id: str,
    ) -> VideoAsset | None:
        ranked: list[tuple[tuple[int, int, int, int, int, int], MediaCandidate]] = []
        media_type = str(entry.get("media_type") or entry.get("type") or "").lower()
        animated_gif = bool(entry.get("animated_gif") or media_type == "animated_gif")
        for source_index, raw in enumerate(entry.get("formats") or []):
            if not isinstance(raw, dict):
                continue
            url = raw.get("url")
            if not isinstance(url, str) or urlsplit(url).scheme not in {"http", "https"}:
                continue
            vcodec = str(raw.get("vcodec") or "").lower()
            acodec = str(raw.get("acodec") or "").lower()
            if vcodec == "none" or (acodec == "none" and not animated_gif):
                continue
            protocol = str(raw.get("protocol") or "https").lower()
            ext = str(raw.get("ext") or "").lower()
            media_path = urlsplit(url).path.lower()
            is_hls = "m3u8" in protocol or ext == "m3u8" or media_path.endswith(".m3u8")
            is_direct_mp4 = protocol in {"http", "https"} and (ext == "mp4" or media_path.endswith(".mp4"))
            if not (is_direct_mp4 or is_hls):
                continue
            height = _positive_int(raw.get("height"))
            bitrate = _bitrate(raw.get("tbr") or raw.get("vbr"))
            codec = _codec_label(vcodec)
            for mirror_index, candidate_url in enumerate(_twitter_media_url_variants(url)):
                rank = (
                    1 if is_hls else 0,
                    -(height or 0),
                    -(bitrate or 0),
                    int(not (_is_h264(vcodec) and _is_aac(acodec))),
                    source_index,
                    mirror_index,
                )
                candidate = MediaCandidate(
                    url=candidate_url,
                    source_field=(
                        f"provider.formats.{raw.get('format_id', source_index)}"
                        + (".without_tag" if mirror_index else "")
                    ),
                    kind="video",
                    width=_positive_int(raw.get("width")),
                    height=height,
                    data_size=_positive_int(raw.get("filesize") or raw.get("filesize_approx")),
                    bitrate=bitrate,
                    fps=_positive_int(raw.get("fps")),
                    priority=source_index,
                    content_type="application/vnd.apple.mpegurl" if is_hls else "video/mp4",
                    codec=codec,
                    quality=str(raw.get("format_note") or raw.get("resolution") or ""),
                    candidate_id=(
                        f"twitter-{post_id}-{index}-{raw.get('format_id', source_index)}-{mirror_index}"
                    ),
                    source_path="provider.formats",
                    source_schema="twitter_provider_json",
                    source_group="hls" if is_hls else "progressive_mp4",
                    format_note=str(raw.get("format_note") or ""),
                    status="fallback_playback" if is_hls or mirror_index else "preferred_playback",
                    source_strategy=(
                        "twitter_provider_hls" if is_hls else "twitter_provider_mp4_tagless"
                        if mirror_index else "twitter_provider_mp4"
                    ),
                    has_audio=acodec != "none",
                    progressive=not is_hls,
                    has_video_track=True,
                    has_audio_track=acodec != "none",
                    track_class="fragmented_unknown" if is_hls else "video_only" if acodec == "none" else "progressive_av",
                    candidate_version="twitter-provider-v2",
                    protocol="hls" if is_hls else protocol,
                    extension="m3u8" if is_hls else "mp4",
                )
                ranked.append((rank, candidate))

        ordered_candidates = [candidate for _, candidate in sorted(ranked, key=lambda item: item[0])]
        for priority, candidate in enumerate(ordered_candidates):
            candidate.priority = priority
        candidates = deduplicate_candidate_mirrors(ordered_candidates, max_candidates=8)
        if not candidates:
            return None

        grouped: OrderedDict[tuple[object, ...], list[MediaCandidate]] = OrderedDict()
        for candidate in candidates:
            key = (candidate.protocol, candidate.width, candidate.height, candidate.bitrate, candidate.codec)
            grouped.setdefault(key, []).append(candidate)

        formats: list[VideoFormat] = []
        for format_index, mirrors in enumerate(grouped.values()):
            primary = mirrors[0]
            formats.append(
                VideoFormat(
                    format_id=f"twitter-{index}-{format_index}",
                    label=_format_label(primary),
                    codec=primary.codec,
                    width=primary.width,
                    height=primary.height,
                    bitrate=primary.bitrate,
                    fps=primary.fps,
                    data_size=primary.data_size,
                    progressive=primary.progressive,
                    has_video_track=True,
                    has_audio_track=primary.has_audio_track,
                    preview_compatible=True,
                    source_strategy=primary.source_strategy,
                    track_class=primary.track_class,
                    protocol=primary.protocol,
                    extension=primary.extension,
                    mirrors=mirrors,
                )
            )

        return VideoAsset(
            platform=cls.platform,
            resource_id=str(entry.get("id") or entry.get("display_id") or f"{post_id}-{index}"),
            candidates=candidates,
            download_candidates=list(candidates),
            poster_candidates=cls._poster_candidates(entry, top_level, index),
            duration=_positive_float(entry.get("duration")),
            width=candidates[0].width,
            height=candidates[0].height,
            formats=formats,
            structured_source_version="twitter-provider-v2",
            index=index,
            title=clean_text(entry.get("title") or top_level.get("title")),
            description=clean_text(entry.get("description") or top_level.get("description")),
            uploader=clean_text(entry.get("uploader") or entry.get("uploader_id") or top_level.get("uploader")),
            animated_gif=animated_gif,
        )

    @staticmethod
    def _poster_candidates(
        entry: dict[str, Any], top_level: dict[str, Any], index: int
    ) -> list[MediaCandidate]:
        values: list[tuple[int, str]] = []
        thumbnails = entry.get("thumbnails") or top_level.get("thumbnails") or []
        if isinstance(thumbnails, list):
            for item in thumbnails:
                if isinstance(item, dict) and isinstance(item.get("url"), str):
                    area = (_positive_int(item.get("width")) or 0) * (_positive_int(item.get("height")) or 0)
                    values.append((area, item["url"]))
        for value in (entry.get("thumbnail"), top_level.get("thumbnail")):
            if isinstance(value, str):
                values.append((0, value))
        result: list[MediaCandidate] = []
        seen: set[str] = set()
        for _, url in sorted(values, key=lambda item: -item[0]):
            if url in seen:
                continue
            seen.add(url)
            result.append(
                MediaCandidate(
                    url=url,
                    source_field="provider.thumbnail",
                    priority=len(result),
                    candidate_id=f"twitter-poster-{index}-{len(result)}",
                    source_strategy="twitter_provider_thumbnail",
                )
            )
        return result[:4]


def _positive_int(value: Any) -> int | None:
    try:
        number = int(float(value))
        return number if number > 0 else None
    except (TypeError, ValueError):
        return None


def _twitter_result_payload(result: TwitterResult) -> dict[str, Any]:
    entries: list[dict[str, Any]] = []
    for video_index, video in enumerate(result.videos):
        formats: list[dict[str, Any]] = []
        for variant_index, variant in enumerate(video.variants):
            container = (variant.container or "").lower()
            formats.append(
                {
                    "format_id": f"{result.provider}-{video_index}-{variant_index}",
                    "url": variant.url,
                    "ext": container or "mp4",
                    "protocol": "m3u8_native" if container == "m3u8" else "https",
                    "vcodec": variant.codec or "unknown",
                    "acodec": "none" if video.animated_gif else "unknown",
                    "bitrate": variant.bitrate,
                    "tbr": variant.bitrate / 1000 if variant.bitrate else None,
                    "width": variant.width,
                    "height": variant.height,
                }
            )
        entries.append(
            {
                "id": video.id or f"{result.post_id}-{video_index}",
                "title": result.title,
                "description": result.description,
                "thumbnail": video.thumbnail_url,
                "duration": video.duration,
                "media_type": "animated_gif" if video.animated_gif else "video",
                "formats": formats,
            }
        )
    return {
        "_type": "playlist",
        "id": result.post_id,
        "title": result.title,
        "description": result.description,
        "uploader": result.author or "",
        "entries": entries,
    }


def _twitter_media_url_variants(url: str) -> list[str]:
    """Keep the signed URL first, then retry only without Twitter's optional tag."""
    parts = urlsplit(url)
    if (parts.hostname or "").lower() != "video.twimg.com":
        return [url]
    query = parse_qsl(parts.query, keep_blank_values=True)
    if not any(key == "tag" for key, _ in query):
        return [url]
    tagless_query = urlencode([(key, value) for key, value in query if key != "tag"], doseq=True)
    tagless = urlunsplit((parts.scheme, parts.netloc, parts.path, tagless_query, parts.fragment))
    return [url, tagless] if tagless != url else [url]


def _positive_float(value: Any) -> float | None:
    try:
        number = float(value)
        return number if number > 0 else None
    except (TypeError, ValueError):
        return None


def _bitrate(value: Any) -> int | None:
    try:
        number = float(value)
        return int(number * 1000) if number > 0 else None
    except (TypeError, ValueError):
        return None


def _is_h264(codec: str) -> bool:
    return codec.startswith(("avc", "h264"))


def _is_aac(codec: str) -> bool:
    return codec.startswith(("mp4a", "aac")) or codec in {"", "unknown"}


def _codec_label(codec: str) -> str:
    if _is_h264(codec):
        return "H.264"
    if codec.startswith(("hevc", "h265")):
        return "H.265"
    return codec.upper() if codec else "未知编码"


def _format_label(candidate: MediaCandidate) -> str:
    resolution = f"{candidate.height}p" if candidate.height else "自动"
    protocol = "HLS" if candidate.protocol == "hls" else "MP4"
    parts = [resolution, protocol, candidate.codec or "未知编码"]
    if candidate.bitrate:
        parts.append(f"{candidate.bitrate / 1_000_000:.1f} Mbps")
    return " · ".join(parts)
