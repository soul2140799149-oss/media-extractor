from __future__ import annotations

from dataclasses import dataclass, field


@dataclass(frozen=True)
class TwitterVariant:
    url: str
    container: str | None = None
    codec: str | None = None
    bitrate: int | None = None
    width: int | None = None
    height: int | None = None


@dataclass
class TwitterVideo:
    id: str | None = None
    thumbnail_url: str | None = None
    duration: float | None = None
    animated_gif: bool = False
    variants: list[TwitterVariant] = field(default_factory=list)


@dataclass
class TwitterResult:
    post_id: str
    title: str
    description: str
    author: str | None
    videos: list[TwitterVideo]
    provider: str
    images: list[str] = field(default_factory=list)

