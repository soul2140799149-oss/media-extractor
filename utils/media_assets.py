from __future__ import annotations

import html
from dataclasses import dataclass, field
from typing import Any, Iterable
from urllib.parse import unquote, urlsplit, urlunsplit


MAX_MEDIA_RECURSION_DEPTH = 5
MAX_MEDIA_RECURSION_NODES = 200
MAX_CANDIDATES_PER_ASSET = 12
XHS_RESOURCE_PREFIXES = (
    ("oss-sg", "notes_pre_post"),
    ("oss-sg", "spectrum"),
    ("note_pre_post_uhdr",),
    ("notes_uhdr",),
    ("notes_pre_post",),
    ("note_pre_post",),
    ("spectrum",),
)
XHS_RESOURCE_CDNS = (
    ("token.sns-img-bd", "https://sns-img-bd.xhscdn.com/{token}"),
    ("token.ci-png", "https://ci.xiaohongshu.com/{token}?imageView2/format/png"),
    ("token.ci-jpeg", "https://ci.xiaohongshu.com/{token}?imageView2/format/jpeg"),
)


@dataclass
class MediaCandidate:
    url: str
    source_field: str
    kind: str = "image"
    width: int | None = None
    height: int | None = None
    data_size: int | None = None
    bitrate: int | None = None
    fps: int | None = None
    resource_id: str | None = None
    uri: str | None = None
    url_key: str | None = None
    is_original: bool = False
    is_watermarked: bool | None = None
    priority: int = 100
    referer: str | None = None
    content_type: str | None = None
    codec: str | None = None
    quality: str | None = None
    resource_path: str | None = None
    file_id: str | None = None
    is_known_watermarked_source: bool = False
    is_direct_cdn: bool = False
    candidate_id: str = ""
    source_path: str = ""
    source_schema: str = ""
    source_group: str = ""
    format_note: str = ""
    watermark_risk: str = "unknown"
    watermark_evidence: tuple[str, ...] = ()
    visual_status: str = "unverified"
    mirror_group_id: str = ""
    quality_group_id: str = ""
    candidate_version: str = ""
    file_hash: str | None = None
    has_watermark_local: bool | None = None
    has_watermark_parent: bool | None = None
    status: str = "fallback_playback"
    content_identity: str = ""
    identity_hint: str = ""
    watermark_state: str = "unknown"
    source_rank: int = 100
    mime_hint: str | None = None
    has_audio: bool | None = None
    progressive: bool | None = None
    probe_status: str = "not_probed"
    probe_reason: str | None = None
    final_url: str | None = None
    source_strategy: str = "structured_unknown"
    has_video_track: bool | None = None
    has_audio_track: bool | None = None
    track_class: str = "fragmented_unknown"
    sha256: str | None = None
    required_headers: tuple[str, ...] = ("User-Agent", "Referer", "Accept")
    protocol: str | None = None
    extension: str | None = None


@dataclass
class VideoFormat:
    format_id: str
    label: str
    codec: str | None = None
    width: int | None = None
    height: int | None = None
    bitrate: int | None = None
    fps: int | None = None
    data_size: int | None = None
    progressive: bool | None = None
    has_video_track: bool | None = None
    has_audio_track: bool | None = None
    preview_compatible: bool | None = None
    watermark_state: str = "unknown"
    source_strategy: str = "structured_unknown"
    track_class: str = "fragmented_unknown"
    protocol: str | None = None
    extension: str | None = None
    mirrors: list[MediaCandidate] = field(default_factory=list)


@dataclass
class ImageAsset:
    index: int
    platform: str
    resource_id: str | None = None
    width: int | None = None
    height: int | None = None
    candidates: list[MediaCandidate] = field(default_factory=list)
    live_video_candidates: list[MediaCandidate] = field(default_factory=list)
    source_array: str | None = None

    @property
    def primary_url(self) -> str:
        return self.candidates[0].url if self.candidates else ""


@dataclass
class VideoAsset:
    platform: str
    resource_id: str | None = None
    candidates: list[MediaCandidate] = field(default_factory=list)
    poster_candidates: list[MediaCandidate] = field(default_factory=list)
    download_candidates: list[MediaCandidate] = field(default_factory=list)
    diagnostic_candidates: list[MediaCandidate] = field(default_factory=list)
    duration: float | None = None
    width: int | None = None
    height: int | None = None
    formats: list[VideoFormat] = field(default_factory=list)
    structured_source_version: str = ""
    capture_source_version: str = "capture-unavailable-v1"
    index: int = 0
    title: str = ""
    description: str = ""
    uploader: str = ""
    animated_gif: bool = False

    @property
    def primary_url(self) -> str:
        return self.candidates[0].url if self.candidates else ""


def _integer(value: Any) -> int | None:
    try:
        number = int(value)
        return number if number > 0 else None
    except (TypeError, ValueError):
        return None


def normalize_media_url(value: Any, *, force_https: bool = False) -> str:
    if not isinstance(value, str):
        return ""
    url = html.unescape(value.strip()).replace("\\u002F", "/").replace("\\/", "/")
    if url.startswith("//"):
        url = "https:" + url
    try:
        parts = urlsplit(url)
    except ValueError:
        return ""
    if parts.scheme.lower() not in {"http", "https"} or not parts.hostname:
        return ""
    scheme = "https" if force_https and parts.scheme.lower() == "http" else parts.scheme.lower()
    return urlunsplit((scheme, parts.netloc, parts.path or "/", parts.query, ""))


def collect_urls_from_media_value(
    value: Any,
    *,
    max_depth: int = MAX_MEDIA_RECURSION_DEPTH,
    max_nodes: int = MAX_MEDIA_RECURSION_NODES,
    force_https: bool = False,
) -> list[str]:
    """Collect URLs from a bounded media container, never from arbitrary text keys."""
    found: list[str] = []
    seen: set[str] = set()
    nodes = 0
    allowed_keys = {
        "url", "url_list", "urlList", "UrlList", "src", "backup_url", "backupUrls",
        "master_url", "masterUrl", "play_addr", "playAddr", "download_addr",
        "downloadAddr", "uri", "data", "value",
    }

    def visit(current: Any, depth: int) -> None:
        nonlocal nodes
        nodes += 1
        if nodes > max_nodes or depth > max_depth:
            return
        if isinstance(current, str):
            url = normalize_media_url(current, force_https=force_https)
            if url and url not in seen:
                seen.add(url)
                found.append(url)
            return
        if isinstance(current, list):
            for child in current:
                visit(child, depth + 1)
            return
        if isinstance(current, dict):
            for key in allowed_keys:
                if key in current:
                    visit(current[key], depth + 1)

    visit(value, 0)
    return found


def rank_media_candidates(candidates: Iterable[MediaCandidate]) -> list[MediaCandidate]:
    enumerated = list(enumerate(candidates))
    enumerated.sort(
        key=lambda pair: (
            pair[1].priority,
            -((pair[1].width or 0) * (pair[1].height or 0)),
            -(pair[1].bitrate or 0),
            -(pair[1].data_size or 0),
            pair[0],
        )
    )
    return [candidate for _, candidate in enumerated]


def deduplicate_candidate_mirrors(
    candidates: Iterable[MediaCandidate], max_candidates: int = MAX_CANDIDATES_PER_ASSET
) -> list[MediaCandidate]:
    result: list[MediaCandidate] = []
    seen_urls: set[str] = set()
    # Identical URLs are redundant. Different CDN URLs with the same uri/url_key are
    # intentionally retained as ordered mirrors for fallback.
    for candidate in rank_media_candidates(candidates):
        url = normalize_media_url(candidate.url)
        if not url or url in seen_urls:
            continue
        candidate.url = url
        seen_urls.add(url)
        result.append(candidate)
        if len(result) >= max_candidates:
            break
    return result


def stable_resource_path(url: str) -> str:
    try:
        path = urlsplit(url).path.rstrip("/")
    except ValueError:
        return ""
    return path if len(path) >= 8 else ""


def _asset_identity(asset: ImageAsset) -> tuple[str, str] | None:
    if asset.resource_id:
        return ("resource", asset.resource_id)
    for candidate in asset.candidates:
        for kind, value in (("uri", candidate.uri), ("url_key", candidate.url_key)):
            if value:
                return kind, value
    if asset.candidates:
        # Query parameters can be part of a signed resource identity. Do not
        # strip them when deciding whether two gallery positions are duplicates.
        return "url", asset.candidates[0].url
    return None


def deduplicate_assets_preserve_order(
    assets: Iterable[ImageAsset], max_candidates: int = MAX_CANDIDATES_PER_ASSET
) -> list[ImageAsset]:
    result: list[ImageAsset] = []
    for asset in assets:
        if not asset.candidates:
            continue
        # Gallery positions are user-visible ordering, not content identities.
        # Never merge across indexes even when two positions currently share a URL.
        asset.index = len(result)
        asset.candidates = deduplicate_candidate_mirrors(asset.candidates, max_candidates=max_candidates)
        asset.live_video_candidates = deduplicate_candidate_mirrors(asset.live_video_candidates)
        result.append(asset)
    return result


def xhs_resource_token(url: str) -> str | None:
    normalized = normalize_media_url(url, force_https=True)
    if not normalized:
        return None
    parts_url = urlsplit(normalized)
    host = (parts_url.hostname or "").lower()
    if not (host == "xiaohongshu.com" or host.endswith(".xiaohongshu.com") or host == "xhscdn.com" or host.endswith(".xhscdn.com")):
        return None
    path = unquote(parts_url.path).lstrip("/").split("!", 1)[0].strip("/")
    if not _safe_resource_token(path):
        return None
    parts = [part for part in path.split("/") if part]
    for prefix in XHS_RESOURCE_PREFIXES:
        limit = len(parts) - len(prefix) + 1
        for index in range(max(0, limit)):
            if tuple(parts[index : index + len(prefix)]) == prefix:
                token = "/".join(parts[index:])
                return token if token and "://" not in token else None
    # Unknown official path layouts are retained only as a safe fallback token.
    return path if len(parts) >= 2 and _safe_resource_token(path) else None


def xhs_token_candidates(token: str | None) -> list[str]:
    if not _safe_resource_token(token):
        return []
    # Backward-compatible compact helper. The parser uses the named matrix
    # below when it needs all controlled variants.
    return [
        f"https://sns-img-bd.xhscdn.com/{token}",
        f"https://ci.xiaohongshu.com/{token}?imageView2/format/jpeg",
    ]


def xhs_named_token_candidates(token: str | None) -> list[tuple[str, str]]:
    if not _safe_resource_token(token):
        return []
    return [(name, template.format(token=token)) for name, template in XHS_RESOURCE_CDNS]


def _safe_resource_token(token: str | None) -> bool:
    if not token or token.startswith(("/", "\\")) or "\\" in token:
        return False
    decoded = unquote(token)
    if "://" in decoded or any(char in decoded for char in "?#"):
        return False
    parts = decoded.split("/")
    return bool(parts) and all(part not in {"", ".", ".."} for part in parts)
