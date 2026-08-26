from __future__ import annotations

import json
import re
from typing import Any
from urllib.parse import parse_qs, urlsplit

from bs4 import BeautifulSoup

from utils.url_utils import is_xiaohongshu_shortlink

from utils.media_assets import (
    ImageAsset,
    MediaCandidate,
    VideoAsset,
    collect_urls_from_media_value,
    deduplicate_assets_preserve_order,
    deduplicate_candidate_mirrors,
    xhs_resource_token,
    xhs_named_token_candidates,
)

from .base import (
    BaseParser,
    ParseError,
    ParseResult,
    clean_text,
    extract_balanced_object,
    meta_content,
    url_list,
    walk_dicts,
)


NOTE_ID_RE = re.compile(r"/(?:explore|note|discovery/item)/([^/?#]+)", re.I)
PROFILE_NOTE_ID_RE = re.compile(r"/user/profile/[^/?#]+/([^/?#]+)", re.I)


class XiaohongshuParser(BaseParser):
    platform = "xiaohongshu"

    def parse(self, url: str) -> ParseResult:
        page = self.http.fetch_page(url, referer="https://www.xiaohongshu.com/")
        soup = BeautifulSoup(page.text, "lxml")
        states = self._embedded_states(soup, page.text)
        target_note_id = self.note_id_from_url(page.url)
        final_host = (urlsplit(page.url).hostname or "").lower().rstrip(".")
        if not target_note_id and not (final_host == "xhslink.com" or final_host.endswith(".xhslink.com")):
            if is_xiaohongshu_shortlink(url):
                raise ParseError(
                    "小红书短链接已展开，但没有得到有效的笔记地址，请重新复制分享链接。",
                    "XHS_SHORTLINK_RESOLVE_FAILED",
                )
            raise ParseError(
                "已确认是小红书链接，但没有从页面路径中取得笔记 ID。",
                "XHS_NOTE_ID_NOT_FOUND",
            )
        suspected_discovery = "/discovery/" in urlsplit(page.url).path.lower()

        title = ""
        assets: list[ImageAsset] = []
        images: list[str] = []
        video: str | None = None
        video_asset: VideoAsset | None = None
        saw_note_map = False
        for _, state in states:
            note, state_had_map = self._find_note_for_target(state, target_note_id)
            saw_note_map = saw_note_map or state_had_map
            if not note:
                continue
            title = self._title(note) or title
            video_asset = self._video_asset(note)
            assets = [] if video_asset else self._image_assets(
                note, suspected_discovery=suspected_discovery
            )
            video = video_asset.primary_url if video_asset else None
            if assets or video:
                break

        if target_note_id and saw_note_map and not (assets or video):
            raise ParseError(
                "页面结构化数据中的笔记 ID 与分享链接不一致，已停止解析以避免返回其他笔记。",
                "XHS_PAGE_PARSE_FAILED",
            )

        if not (assets or video_asset):
            if not states:
                raise ParseError(
                    "未找到小红书页面的结构化状态数据，请稍后重试。",
                    "XHS_PAGE_PARSE_FAILED",
                )
            raise ParseError(
                "已找到目标笔记，但没有取得可确认的图片或视频资产。",
                "XHS_PAGE_PARSE_FAILED",
            )

        title = title or meta_content(soup, "og:title", "twitter:title", "description")
        # Open Graph images are covers and never substitute for imageList.
        if not video and not assets:
            video = meta_content(soup, "og:video", "og:video:url", "twitter:player:stream") or None

        if not (assets or images or video):
            images = re.findall(r'https?:\\?/\\?/[^"\s]+?\.(?:jpe?g|png|webp)(?:\?[^"\s]*)?', page.text, re.I)
            videos = re.findall(r'https?:\\?/\\?/[^"\s]+?\.(?:mp4|m3u8)(?:\?[^"\s]*)?', page.text, re.I)
            video = videos[0] if videos else None

        return ParseResult(
            self.platform,
            "image",
            title,
            images,
            video,
            source_page_url=page.url,
            image_assets=assets,
            video_asset=video_asset,
            content_id=target_note_id or "",
            canonical_url=page.url,
            debug_summary={
                "source_strategy": "initial_state",
                "raw_item_count": len(assets),
                "parsed_item_count": len(assets),
                "candidate_count_after_dedupe": sum(len(asset.candidates) for asset in assets) + (len(video_asset.candidates) if video_asset else 0),
            },
        ).finalize()

    @staticmethod
    def note_id_from_url(url: str) -> str | None:
        try:
            parts = urlsplit(url)
            match = NOTE_ID_RE.search(parts.path) or PROFILE_NOTE_ID_RE.search(parts.path)
        except ValueError:
            return None
        if match:
            return match.group(1)
        return parse_qs(parts.query).get("noteId", [None])[0]

    @staticmethod
    def _embedded_states(soup: BeautifulSoup, source: str) -> list[tuple[str, Any]]:
        states: list[tuple[str, Any]] = []
        for script_id in ("__INITIAL_STATE__", "__NEXT_DATA__"):
            script = soup.find("script", id=script_id)
            if not script:
                continue
            try:
                states.append((script_id, json.loads(script.string or script.get_text())))
            except json.JSONDecodeError:
                continue
        for marker in ("window.__INITIAL_STATE__", "__INITIAL_STATE__="):
            raw = extract_balanced_object(source, marker)
            if not raw:
                continue
            try:
                states.append((marker, json.loads(_replace_js_undefined(raw))))
            except json.JSONDecodeError:
                continue
        return states

    @classmethod
    def _find_note_for_target(
        cls, state: Any, target_note_id: str | None
    ) -> tuple[dict[str, Any] | None, bool]:
        maps: list[dict[str, Any]] = []
        for item in walk_dicts(state):
            for key in ("noteDetailMap", "note_detail_map"):
                value = item.get(key)
                if isinstance(value, dict):
                    maps.append(value)
        if maps:
            if target_note_id:
                for note_map in maps:
                    direct = _unwrap_note(note_map.get(target_note_id))
                    if direct and _note_id(direct) in {None, target_note_id}:
                        return direct, True
                    for value in note_map.values():
                        note = _unwrap_note(value)
                        if note and _note_id(note) == target_note_id:
                            return note, True
                return None, True
            candidates = [_unwrap_note(value) for note_map in maps for value in note_map.values()]
            candidates = [note for note in candidates if note]
            if len(candidates) == 1:
                return candidates[0], True

        return cls._find_note(state), bool(maps)

    @staticmethod
    def _find_note(state: Any) -> dict[str, Any] | None:
        best: dict[str, Any] | None = None
        best_score = -1
        for item in walk_dicts(state):
            keys = set(item)
            score = 0
            if keys & {"noteId", "note_id", "id"}:
                score += 2
            if keys & {"title", "desc", "description"}:
                score += 1
            if keys & {"imageList", "image_list", "images", "video"}:
                score += 4
            if score > best_score:
                best, best_score = item, score
        return best if best_score >= 4 else None

    @staticmethod
    def _title(item: dict[str, Any]) -> str:
        title = clean_text(item.get("title"))
        desc = clean_text(item.get("desc") or item.get("description"))
        if title and desc and desc not in title:
            return f"{title}\n{desc}"
        return title or desc or clean_text(item.get("name") or item.get("headline"))

    @classmethod
    def _image_assets(
        cls, item: dict[str, Any], suspected_discovery: bool = False
    ) -> list[ImageAsset]:
        container = item.get("imageList") or item.get("image_list") or item.get("images")
        if not isinstance(container, list):
            return []
        assets: list[ImageAsset] = []
        for index, image in enumerate(container):
            asset = cls._asset_from_image(
                image, index, suspected_discovery=suspected_discovery
            )
            if asset and asset.candidates:
                assets.append(asset)
        assets = deduplicate_assets_preserve_order(assets, max_candidates=20)
        return assets

    @classmethod
    def _asset_from_image(
        cls, image: Any, index: int, suspected_discovery: bool = False
    ) -> ImageAsset | None:
        if not isinstance(image, dict):
            candidates = [
                MediaCandidate(
                    url,
                    "imageList.item",
                    priority=50,
                    is_known_watermarked_source=suspected_discovery,
                )
                for url in collect_urls_from_media_value(image, force_https=True)
            ]
            return ImageAsset(index, cls.platform, candidates=candidates, source_array="note.imageList") if candidates else None

        explicit_file_id = _first_text(image, "fileId", "file_id")
        resource_id = explicit_file_id
        width = _first_int(image, "width")
        height = _first_int(image, "height")
        candidates: list[MediaCandidate] = []
        info_list = image.get("infoList")
        if isinstance(info_list, list):
            for info in info_list:
                if not isinstance(info, dict):
                    continue
                scene = str(info.get("imageScene") or "unknown")
                upper_scene = scene.upper()
                if any(marker in upper_scene for marker in ("ORI", "ORIGINAL")):
                    priority = 5
                elif "RAW" in upper_scene:
                    priority = 7
                elif "DWN" in upper_scene:
                    priority = 10
                elif "DLD" in upper_scene:
                    priority = 12
                elif "DFT" in upper_scene or "H5_DTL" in upper_scene:
                    priority = 20
                elif "PRV" in upper_scene:
                    priority = 30
                else:
                    priority = 35
                for url in collect_urls_from_media_value(info.get("url"), force_https=True):
                    candidates.append(
                        MediaCandidate(
                            url,
                            f"infoList.{scene}",
                            width=_first_int(info, "width") or width,
                            height=_first_int(info, "height") or height,
                            data_size=_first_int(info, "fileSize", "data_size") or _first_int(image, "fileSize"),
                            resource_id=resource_id,
                            file_id=explicit_file_id,
                            is_known_watermarked_source=(
                                suspected_discovery or "H5_DTL" in upper_scene
                            ),
                            priority=priority,
                        )
                    )
        for field, priority in (("urlDefault", 40), ("urlPre", 50), ("url", 60), ("urlList", 65)):
            if field not in image:
                continue
            for url in collect_urls_from_media_value(image[field], force_https=True):
                candidates.append(
                    MediaCandidate(
                        url,
                        field,
                        width=width,
                        height=height,
                        data_size=_first_int(image, "fileSize", "data_size"),
                        resource_id=resource_id,
                        file_id=explicit_file_id,
                        is_known_watermarked_source=suspected_discovery,
                        priority=priority,
                    )
                )

        # Generated URLs are fallback candidates tied to a token observed in a public URL.
        # WB_DFT remains preferred when present; a token original can precede urlDefault.
        generated: list[MediaCandidate] = []
        seen_tokens: set[str] = set()
        resource_path: str | None = None
        for original in candidates:
            token = xhs_resource_token(original.url)
            if not token or token in seen_tokens:
                continue
            seen_tokens.add(token)
            resource_path = token
            generated_priorities = {
                "token.sns-img-bd": 110,
                "token.ci-jpeg": 120,
                "token.ci-png": 121,
            }
            for offset, (source_name, generated_url) in enumerate(xhs_named_token_candidates(token)):
                priority = generated_priorities.get(source_name, 65 + offset)
                controlled_resource_path = any(marker in token.split("/") for marker in (
                    "notes_pre_post", "note_pre_post", "spectrum", "notes_uhdr", "note_pre_post_uhdr"
                ))
                generated.append(
                    MediaCandidate(
                        generated_url,
                        source_name,
                        width=original.width,
                        height=original.height,
                        data_size=original.data_size,
                        resource_id=resource_id,
                        uri=token,
                        resource_path=token,
                        file_id=explicit_file_id,
                        is_original="-jpg" not in source_name and source_name.startswith("token.sns-img"),
                        is_known_watermarked_source=(suspected_discovery and not controlled_resource_path),
                        priority=priority,
                    )
                )
            # One reliable token represents this image asset. Generating two
            # derived URLs for every display variant would crowd out the
            # original page-returned candidates without adding useful mirrors.
            break
        if explicit_file_id and explicit_file_id != resource_path:
            for source_name, generated_url in xhs_named_token_candidates(explicit_file_id):
                generated.append(
                    MediaCandidate(
                        generated_url,
                        source_name.replace("token.", "file_id."),
                        width=width,
                        height=height,
                        resource_id=explicit_file_id,
                        file_id=explicit_file_id,
                        is_original=source_name == "token.sns-img-bd",
                        priority=115 if source_name == "token.sns-img-bd" else 125,
                    )
                )
        resource_id = resource_id or _first_text(image, "traceId", "id", "imageId", "urlId")
        for candidate in [*candidates, *generated]:
            candidate.resource_id = resource_id
        candidates = deduplicate_candidate_mirrors([*candidates, *generated], max_candidates=20)
        if not candidates:
            return None

        live_candidates: list[MediaCandidate] = []
        stream = image.get("stream")
        is_live_photo = (
            image.get("livePhoto") is True
            or str(image.get("livePhoto", "")).lower() == "true"
            or "livePhoto" not in image
        )
        if is_live_photo and isinstance(stream, dict):
            h264 = stream.get("h264")
            if isinstance(h264, list):
                for entry in h264:
                    if not isinstance(entry, dict):
                        continue
                    for url in collect_urls_from_media_value(entry.get("masterUrl") or entry.get("backupUrls")):
                        live_candidates.append(
                            MediaCandidate(url, "stream.h264.masterUrl", resource_id=resource_id, priority=30)
                        )
        return ImageAsset(
            index=index,
            platform=cls.platform,
            resource_id=resource_id,
            width=width,
            height=height,
            candidates=candidates,
            live_video_candidates=deduplicate_candidate_mirrors(live_candidates),
            source_array="note.imageList",
        )

    @classmethod
    def _video_asset(cls, item: dict[str, Any]) -> VideoAsset | None:
        video = item.get("video")
        if not isinstance(video, dict):
            return None
        media = video.get("media")
        if not isinstance(media, dict) or not isinstance(media.get("stream"), dict):
            return None
        stream = media["stream"]
        preview: list[MediaCandidate] = []
        download: list[MediaCandidate] = []
        consumer = video.get("consumer")
        resource_id = _first_text(video, "videoId", "video_id", "id") or _first_text(
            consumer, "originVideoKey"
        )
        group_specs = (
            ("h264", 10, 20, "h264"),
            ("origin", 20, 5, "origin"),
            ("h265", 60, 15, "h265"),
            ("av1", 70, 18, "av1"),
            ("h266", 80, 20, "h266"),
        )
        for group, preview_priority, download_priority, codec in group_specs:
            entries = stream.get(group)
            for entry in _stream_entries(entries):
                width = _first_int(entry, "width")
                height = _first_int(entry, "height")
                bitrate = _first_int(entry, "avgBitrate", "videoBitrate", "bitrate")
                data_size = _first_int(entry, "size", "data_size")
                quality = _first_text(entry, "qualityType", "streamDesc")
                entry_codec = _first_text(entry, "videoCodec", "codec") or codec
                ordered_values = (
                    ("masterUrl", entry.get("masterUrl") or entry.get("master_url") or entry.get("url")),
                    ("backupUrls", entry.get("backupUrls") or entry.get("backup_urls")),
                )
                for field, value in ordered_values:
                    for url in collect_urls_from_media_value(value):
                        common = dict(
                            kind="video",
                            width=width,
                            height=height,
                            bitrate=bitrate,
                            data_size=data_size,
                            resource_id=resource_id,
                            codec=entry_codec,
                            quality=quality,
                        )
                        preview.append(
                            MediaCandidate(url, f"video.media.stream.{group}.{field}", priority=preview_priority, **common)
                        )
                        download.append(
                            MediaCandidate(url, f"video.media.stream.{group}.{field}", priority=download_priority, **common)
                        )
        preview = deduplicate_candidate_mirrors(preview, max_candidates=24)
        download = deduplicate_candidate_mirrors(download, max_candidates=24)
        if not preview:
            return None

        posters: list[MediaCandidate] = []
        image = video.get("image")
        if isinstance(image, dict):
            for field, priority in (("urlDefault", 10), ("url", 20)):
                for url in collect_urls_from_media_value(image.get(field), force_https=True):
                    posters.append(MediaCandidate(url, f"video.image.{field}", priority=priority))
        first_frame = media.get("videoFirstFrame")
        for url in collect_urls_from_media_value(first_frame, force_https=True):
            posters.append(MediaCandidate(url, "video.media.videoFirstFrame", priority=15))
        image_list = item.get("imageList") or item.get("image_list")
        if isinstance(image_list, list):
            for image_index, gallery_image in enumerate(image_list):
                if not isinstance(gallery_image, dict):
                    continue
                before = len(posters)
                for field, priority in (("urlDefault", 30), ("urlPre", 40), ("url", 50)):
                    for url in collect_urls_from_media_value(gallery_image.get(field), force_https=True):
                        posters.append(MediaCandidate(url, f"imageList[{image_index}].{field}", priority=priority))
                if len(posters) > before:
                    break
        return VideoAsset(
            platform=cls.platform,
            resource_id=resource_id,
            candidates=preview,
            download_candidates=download,
            poster_candidates=deduplicate_candidate_mirrors(posters),
            duration=_first_int(video, "videoDuration", "duration"),
            width=max((candidate.width or 0 for candidate in preview), default=0) or None,
            height=max((candidate.height or 0 for candidate in preview), default=0) or None,
        )

    @staticmethod
    def _video(item: dict[str, Any]) -> str | None:
        video = item.get("video")
        if not isinstance(video, dict):
            return None
        media = video.get("media")
        if isinstance(media, dict):
            stream = media.get("stream")
            if isinstance(stream, dict):
                candidates: list[tuple[int, str]] = []
                for stream_group in stream.values():
                    if isinstance(stream_group, list):
                        for entry in stream_group:
                            if isinstance(entry, dict):
                                urls = url_list(entry.get("masterUrl") or entry.get("backupUrls") or entry.get("url"))
                                if urls:
                                    candidates.append((int(entry.get("bitrate") or 0), urls[0]))
                if candidates:
                    return max(candidates, key=lambda pair: pair[0])[1]
        for key in ("url", "masterUrl", "master_url", "originVideoKey"):
            values = url_list(video.get(key))
            if values:
                return values[0]
        return None

    @staticmethod
    def _json_ld_video(item: dict[str, Any]) -> str | None:
        for key in ("contentUrl", "embedUrl"):
            values = url_list(item.get(key))
            if values:
                return values[0]
        video = item.get("video")
        return XiaohongshuParser._json_ld_video(video) if isinstance(video, dict) else None


def _stream_entries(value: Any, max_depth: int = 5, max_nodes: int = 200):
    nodes = 0

    def walk(current: Any, depth: int):
        nonlocal nodes
        nodes += 1
        if nodes > max_nodes or depth > max_depth:
            return
        if isinstance(current, list):
            for child in current:
                yield from walk(child, depth + 1)
            return
        if not isinstance(current, dict):
            return
        media_keys = {"masterUrl", "master_url", "url", "backupUrls", "backup_urls"}
        if media_keys & set(current):
            yield current
            return
        for child in current.values():
            if isinstance(child, (dict, list)):
                yield from walk(child, depth + 1)

    yield from walk(value, 0)


def _replace_js_undefined(source: str) -> str:
    """Replace standalone JS undefined tokens, without touching quoted strings."""
    output: list[str] = []
    index = 0
    quote = ""
    escaped = False
    while index < len(source):
        char = source[index]
        if quote:
            output.append(char)
            if escaped:
                escaped = False
            elif char == "\\":
                escaped = True
            elif char == quote:
                quote = ""
            index += 1
            continue
        if char in {'"', "'"}:
            quote = char
            output.append(char)
            index += 1
            continue
        if source.startswith("undefined", index):
            before = source[index - 1] if index else ""
            after_index = index + len("undefined")
            after = source[after_index] if after_index < len(source) else ""
            if not (before.isalnum() or before in "_$") and not (after.isalnum() or after in "_$"):
                output.append("null")
                index = after_index
                continue
        output.append(char)
        index += 1
    return "".join(output)


def _unwrap_note(value: Any) -> dict[str, Any] | None:
    if not isinstance(value, dict):
        return None
    for key in ("note", "noteDetail", "note_detail"):
        if isinstance(value.get(key), dict):
            return value[key]
    return value


def _note_id(note: dict[str, Any]) -> str | None:
    return _first_text(note, "noteId", "note_id", "id")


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
