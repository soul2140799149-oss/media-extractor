from __future__ import annotations

import html
import json
import re
from abc import ABC, abstractmethod
from dataclasses import dataclass, field
from typing import Any, Iterable

from bs4 import BeautifulSoup

from utils.media_assets import ImageAsset, VideoAsset


class ParseError(Exception):
    """An expected parsing failure safe to describe to an end user."""

    def __init__(self, message: str, code: str | None = None, retryable: bool = False):
        super().__init__(message)
        self.code = code
        self.retryable = retryable


@dataclass
class ParseResult:
    platform: str
    content_type: str
    title: str
    images: list[str] = field(default_factory=list)
    video: str | None = None
    source_page_url: str = ""
    image_assets: list[ImageAsset] = field(default_factory=list)
    video_asset: VideoAsset | None = None
    video_assets: list[VideoAsset] = field(default_factory=list)
    content_id: str = ""
    canonical_url: str = ""
    author: str | None = None
    warnings: list[str] = field(default_factory=list)
    debug_summary: dict[str, Any] = field(default_factory=dict)

    def finalize(self) -> "ParseResult":
        self.canonical_url = self.canonical_url or self.source_page_url
        self.title = clean_text(self.title) or "未命名内容"
        if self.image_assets:
            self.image_assets.sort(key=lambda asset: asset.index)
            self.images = [asset.primary_url for asset in self.image_assets if asset.primary_url]
        else:
            self.images = deduplicate_urls(self.images)
        if self.video_assets and not self.video_asset:
            self.video_asset = self.video_assets[0]
        elif self.video_asset and not self.video_assets:
            self.video_assets = [self.video_asset]
        if self.video_asset and self.video_asset.primary_url:
            self.video = self.video_asset.primary_url
        else:
            self.video = decode_url(self.video) if self.video else None
        if self.video_assets:
            # Normal video poster images never become gallery pages.
            self.images = []
            self.image_assets = []
            self.content_type = "video"
        elif self.images and self.video:
            self.content_type = "mixed"
        elif self.images:
            self.content_type = "image"
        elif self.video:
            self.content_type = "video"
        else:
            raise ParseError("页面已打开，但没有可靠解析到公开图片或视频，平台页面结构可能已变化。")
        return self


class BaseParser(ABC):
    platform: str

    def __init__(self, http_client: Any):
        self.http = http_client

    @abstractmethod
    def parse(self, url: str) -> ParseResult:
        raise NotImplementedError


def clean_text(value: Any) -> str:
    if value is None:
        return ""
    text = html.unescape(str(value))
    try:
        text = bytes(text, "utf-8").decode("unicode_escape") if "\\u" in text else text
    except UnicodeError:
        pass
    return re.sub(r"[ \t\r\f\v]+", " ", text).strip()


def decode_url(value: Any) -> str:
    if not isinstance(value, str):
        return ""
    decoded = html.unescape(value).replace("\\u002F", "/").replace("\\/", "/")
    # Preserve URL percent-encoding and signed query parameters exactly.
    return decoded.strip()


def deduplicate_urls(urls: Iterable[Any]) -> list[str]:
    result: list[str] = []
    seen: set[str] = set()
    for raw in urls:
        url = decode_url(raw)
        if url.startswith(("http://", "https://")) and url not in seen:
            seen.add(url)
            result.append(url)
    return result


def meta_content(soup: BeautifulSoup, *names: str) -> str:
    for name in names:
        tag = soup.find("meta", attrs={"property": name}) or soup.find("meta", attrs={"name": name})
        if tag and tag.get("content"):
            return clean_text(tag["content"])
    return ""


def json_ld_objects(soup: BeautifulSoup) -> list[Any]:
    objects: list[Any] = []
    for script in soup.find_all("script", attrs={"type": "application/ld+json"}):
        try:
            objects.append(json.loads(script.string or script.get_text()))
        except (json.JSONDecodeError, TypeError):
            continue
    return objects


def walk_dicts(value: Any) -> Iterable[dict[str, Any]]:
    if isinstance(value, dict):
        yield value
        for child in value.values():
            yield from walk_dicts(child)
    elif isinstance(value, list):
        for child in value:
            yield from walk_dicts(child)


def url_list(value: Any) -> list[str]:
    """Extract ordered HTTP URLs from common nested URL containers."""
    found: list[str] = []
    if isinstance(value, str):
        if decode_url(value).startswith(("http://", "https://")):
            found.append(value)
    elif isinstance(value, list):
        for item in value:
            found.extend(url_list(item))
    elif isinstance(value, dict):
        preferred = ("url_list", "urlList", "url", "src", "master_url", "backup_url")
        for key in preferred:
            if key in value:
                found.extend(url_list(value[key]))
        if not found:
            for child in value.values():
                found.extend(url_list(child))
    return deduplicate_urls(found)


def extract_balanced_object(source: str, marker: str) -> str | None:
    position = source.find(marker)
    if position < 0:
        return None
    start = source.find("{", position + len(marker))
    if start < 0:
        return None
    depth = 0
    in_string = False
    escaped = False
    quote = ""
    for index in range(start, len(source)):
        char = source[index]
        if in_string:
            if escaped:
                escaped = False
            elif char == "\\":
                escaped = True
            elif char == quote:
                in_string = False
        elif char in ('"', "'"):
            in_string = True
            quote = char
        elif char == "{":
            depth += 1
        elif char == "}":
            depth -= 1
            if depth == 0:
                return source[start : index + 1]
    return None
