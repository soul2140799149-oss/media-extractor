from __future__ import annotations

import threading
import time
from collections import deque
from typing import Callable


class SlidingWindowRateLimiter:
    """Small bounded in-process limiter for a single-user deployment."""

    def __init__(
        self,
        *,
        window_seconds: int = 60,
        max_keys: int = 2048,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        self.window_seconds = max(1, int(window_seconds))
        self.max_keys = max(16, int(max_keys))
        self.clock = clock
        self._events: dict[str, deque[float]] = {}
        self._lock = threading.Lock()

    def check(self, key: str, limit: int) -> tuple[bool, int]:
        if limit <= 0:
            return True, 0
        now = self.clock()
        cutoff = now - self.window_seconds
        with self._lock:
            self._purge_locked(cutoff)
            events = self._events.setdefault(str(key), deque())
            while events and events[0] <= cutoff:
                events.popleft()
            if len(events) >= limit:
                retry_after = max(1, int(self.window_seconds - (now - events[0]) + 0.999))
                return False, retry_after
            events.append(now)
            if len(self._events) > self.max_keys:
                oldest_keys = sorted(
                    self._events,
                    key=lambda item: self._events[item][-1] if self._events[item] else cutoff,
                )
                for old_key in oldest_keys[: len(self._events) - self.max_keys]:
                    self._events.pop(old_key, None)
            return True, 0

    def _purge_locked(self, cutoff: float) -> None:
        for key, events in list(self._events.items()):
            while events and events[0] <= cutoff:
                events.popleft()
            if not events:
                self._events.pop(key, None)
