from __future__ import annotations

import secrets
import threading
import time
from dataclasses import dataclass
from typing import Iterable, Any


@dataclass(frozen=True)
class StoredMediaCandidate:
    url: str
    source_field: str = "parsed_url"
    referer: str | None = None
    candidate_id: str = ""
    watermark_risk: str = "unknown"
    status: str = "fallback_playback"
    source_strategy: str = "structured_unknown"
    watermark_state: str = "unknown"
    codec: str | None = None
    progressive: bool | None = None
    track_class: str = "fragmented_unknown"
    width: int | None = None
    height: int | None = None
    bitrate: int | None = None
    protocol: str | None = None
    extension: str | None = None


@dataclass
class MediaRecord:
    candidates: tuple[StoredMediaCandidate, ...]
    kind: str
    platform: str
    source_page_url: str
    referer: str
    created_at: float
    expires_at: float
    asset_id: str = ""
    algorithm_version: str = ""
    selected_index: int = 0
    purpose: str = ""
    candidate_version: str = ""
    plan_version: str = ""
    selected_format_id: str = ""

    @property
    def url(self) -> str:
        if not self.candidates:
            return ""
        return self.candidates[min(self.selected_index, len(self.candidates) - 1)].url

    def ordered_candidates(self) -> list[tuple[int, StoredMediaCandidate]]:
        if not self.candidates:
            return []
        selected = min(self.selected_index, len(self.candidates) - 1)
        order = [selected, *[index for index in range(len(self.candidates)) if index != selected]]
        return [(index, self.candidates[index]) for index in order]


@dataclass(frozen=True)
class TaskRecord:
    title: str
    image_tokens: tuple[str, ...]
    expires_at: float


class MediaStore:
    def __init__(
        self,
        ttl_seconds: int = 3600,
        max_entries: int = 5000,
        max_tasks: int = 1000,
    ):
        self.ttl_seconds = ttl_seconds
        self.max_entries = max(100, int(max_entries))
        self.max_tasks = max(10, int(max_tasks))
        self._media: dict[str, MediaRecord] = {}
        self._expired_tokens: dict[str, float] = {}
        self._tasks: dict[str, TaskRecord] = {}
        self._lock = threading.Lock()

    def _token(self) -> str:
        return secrets.token_urlsafe(24)

    def _purge_locked(self) -> None:
        now = time.time()
        for key, value in list(self._media.items()):
            if value.expires_at <= now:
                self._expired_tokens[key] = now
                self._media.pop(key, None)
        self._expired_tokens = {
            key: expired_at
            for key, expired_at in self._expired_tokens.items()
            if expired_at + self.ttl_seconds > now
        }
        self._tasks = {key: value for key, value in self._tasks.items() if value.expires_at > now}
        if len(self._media) > self.max_entries:
            oldest = sorted(self._media, key=lambda key: self._media[key].expires_at)
            for key in oldest[: len(self._media) - self.max_entries]:
                self._media.pop(key, None)
        if len(self._tasks) > self.max_tasks:
            oldest_tasks = sorted(self._tasks, key=lambda key: self._tasks[key].expires_at)
            for key in oldest_tasks[: len(self._tasks) - self.max_tasks]:
                self._tasks.pop(key, None)

    def add_media(
        self,
        url: str,
        kind: str,
        referer: str,
        platform: str = "",
        source_page_url: str | None = None,
    ) -> str:
        return self.add_candidates(
            [StoredMediaCandidate(url=url, source_field="parsed_url", referer=referer)],
            kind,
            referer,
            platform=platform,
            source_page_url=source_page_url,
        )

    def add_candidates(
        self,
        candidates: Iterable[Any],
        kind: str,
        referer: str,
        platform: str = "",
        source_page_url: str | None = None,
        asset_id: str = "",
        algorithm_version: str = "",
        purpose: str = "",
        candidate_version: str = "",
        plan_version: str = "",
        selected_format_id: str = "",
    ) -> str:
        if kind not in {"image", "video"}:
            raise ValueError("Unsupported media kind")
        stored: list[StoredMediaCandidate] = []
        seen: set[str] = set()
        for candidate in candidates:
            url = str(getattr(candidate, "url", "") or "").strip()
            if not url or url in seen:
                continue
            seen.add(url)
            stored.append(
                StoredMediaCandidate(
                    url=url,
                    source_field=str(getattr(candidate, "source_field", "parsed_url") or "parsed_url"),
                    referer=getattr(candidate, "referer", None) or referer,
                    candidate_id=str(getattr(candidate, "candidate_id", "") or ""),
                    watermark_risk=str(getattr(candidate, "watermark_risk", "unknown") or "unknown"),
                    status=str(getattr(candidate, "status", "fallback_playback") or "fallback_playback"),
                    source_strategy=str(getattr(candidate, "source_strategy", "structured_unknown") or "structured_unknown"),
                    watermark_state=str(getattr(candidate, "watermark_state", "unknown") or "unknown"),
                    codec=getattr(candidate, "codec", None),
                    progressive=getattr(candidate, "progressive", None),
                    track_class=str(getattr(candidate, "track_class", "fragmented_unknown") or "fragmented_unknown"),
                    width=getattr(candidate, "width", None),
                    height=getattr(candidate, "height", None),
                    bitrate=getattr(candidate, "bitrate", None),
                    protocol=getattr(candidate, "protocol", None),
                    extension=getattr(candidate, "extension", None),
                )
            )
        if not stored:
            raise ValueError("At least one media candidate is required")
        with self._lock:
            self._purge_locked()
            token = self._token()
            now = time.time()
            self._media[token] = MediaRecord(
                candidates=tuple(stored),
                kind=kind,
                platform=platform,
                source_page_url=source_page_url or referer,
                referer=referer,
                created_at=now,
                expires_at=now + self.ttl_seconds,
                asset_id=asset_id,
                algorithm_version=algorithm_version,
                purpose=purpose,
                candidate_version=candidate_version,
                plan_version=plan_version,
                selected_format_id=selected_format_id,
            )
            return token

    def mark_selected(self, token: str, candidate_index: int) -> None:
        with self._lock:
            record = self._media.get(token)
            if record and 0 <= candidate_index < len(record.candidates):
                record.selected_index = candidate_index

    def create_task(self, title: str, image_tokens: list[str]) -> str:
        with self._lock:
            self._purge_locked()
            token = self._token()
            self._tasks[token] = TaskRecord(title, tuple(image_tokens), time.time() + self.ttl_seconds)
            self._purge_locked()
            return token

    def get_media(self, token: str, expected_kind: str | None = None) -> MediaRecord | None:
        record, status = self.lookup_media(token, expected_kind)
        return record if status == "valid" else None

    def lookup_media(
        self, token: str, expected_kind: str | None = None
    ) -> tuple[MediaRecord | None, str]:
        with self._lock:
            self._purge_locked()
            record = self._media.get(token)
            if record and (not expected_kind or record.kind == expected_kind):
                return record, "valid"
            if token in self._expired_tokens:
                return None, "expired"
            return None, "not_found"

    def get_task(self, token: str) -> TaskRecord | None:
        with self._lock:
            self._purge_locked()
            return self._tasks.get(token)

    def consume_task(self, token: str) -> TaskRecord | None:
        """Return a one-shot batch task and immediately release its state."""
        with self._lock:
            self._purge_locked()
            return self._tasks.pop(token, None)

    def cleanup_expired(self) -> tuple[int, int]:
        with self._lock:
            media_before = len(self._media)
            tasks_before = len(self._tasks)
            self._purge_locked()
            return media_before - len(self._media), tasks_before - len(self._tasks)
