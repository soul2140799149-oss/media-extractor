from __future__ import annotations

import atexit
import logging
import os
import threading
import time
from pathlib import Path
from typing import Callable, Iterable


LOGGER = logging.getLogger(__name__)


def cleanup_expired_files(
    roots: Iterable[Path],
    *,
    ttl_hours: int,
    dry_run: bool = False,
    now: float | None = None,
) -> tuple[int, int]:
    """Remove old files only from explicitly configured application directories."""
    cutoff = (time.time() if now is None else now) - max(1, int(ttl_hours)) * 3600
    examined = 0
    removed = 0
    for configured_root in roots:
        root = Path(configured_root)
        if not _safe_cleanup_root(root):
            continue
        root_resolved = root.resolve()
        for current_dir, directory_names, file_names in os.walk(
            root, topdown=True, followlinks=False
        ):
            current = Path(current_dir)
            directory_names[:] = [
                name for name in directory_names if not (current / name).is_symlink()
            ]
            for name in file_names:
                candidate = current / name
                examined += 1
                try:
                    if candidate.is_symlink() or candidate.name in {
                        ".gitkeep",
                        "service.active.log",
                    }:
                        continue
                    resolved = candidate.resolve(strict=True)
                    if root_resolved not in resolved.parents:
                        continue
                    stat = candidate.stat()
                    if not candidate.is_file() or stat.st_mtime > cutoff:
                        continue
                    if not dry_run:
                        candidate.unlink()
                    removed += 1
                except OSError as exc:
                    LOGGER.warning(
                        "Temporary-file cleanup failed error_type=%s",
                        exc.__class__.__name__,
                    )
        if not dry_run:
            _remove_empty_directories(root)
    return examined, removed


class MaintenanceService:
    """Periodically expires in-memory tasks and application-owned files."""

    def __init__(
        self,
        roots: Iterable[Path],
        *,
        ttl_hours: int,
        interval_seconds: int,
        cleanup_callbacks: Iterable[Callable[[], object]] = (),
    ) -> None:
        self.roots = tuple(Path(root) for root in roots)
        self.ttl_hours = max(1, int(ttl_hours))
        self.interval_seconds = max(60, int(interval_seconds))
        self.cleanup_callbacks = tuple(cleanup_callbacks)
        self._stop = threading.Event()
        self._thread = threading.Thread(
            target=self._run,
            name="media-maintenance",
            daemon=True,
        )
        self.run_once()
        self._thread.start()
        atexit.register(self.close)

    def run_once(self) -> tuple[int, int]:
        for callback in self.cleanup_callbacks:
            try:
                callback()
            except Exception as exc:
                LOGGER.warning(
                    "In-memory task cleanup failed error_type=%s",
                    exc.__class__.__name__,
                )
        return cleanup_expired_files(self.roots, ttl_hours=self.ttl_hours)

    def close(self) -> None:
        self._stop.set()
        if self._thread is not threading.current_thread():
            self._thread.join(timeout=1.0)

    def _run(self) -> None:
        while not self._stop.wait(self.interval_seconds):
            self.run_once()


def _safe_cleanup_root(root: Path) -> bool:
    try:
        if not root.exists() or root.is_symlink() or not root.is_dir():
            return False
        resolved = root.resolve()
    except OSError:
        return False
    anchor = Path(resolved.anchor)
    return resolved != anchor and len(resolved.parts) >= 3


def _remove_empty_directories(root: Path) -> None:
    for current_dir, directory_names, _ in os.walk(root, topdown=False, followlinks=False):
        current = Path(current_dir)
        for name in directory_names:
            candidate = current / name
            try:
                if not candidate.is_symlink() and not any(candidate.iterdir()):
                    candidate.rmdir()
            except OSError:
                continue
