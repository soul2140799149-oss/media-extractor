from __future__ import annotations

import atexit
import logging
import re
import threading
import time
from concurrent.futures import Future, ThreadPoolExecutor, TimeoutError as FutureTimeoutError
from typing import Any, Callable
from urllib.parse import urlsplit

from parsers.twitter_models import TwitterResult, TwitterVariant, TwitterVideo
from services.twitter_provider_base import TwitterProviderFailure


# Browser extraction flow is adapted from nirholas/XActions (Apache-2.0),
# api/services/videoExtractor.js, extractViaPuppeteer and its JSON helper.
RESOLUTION_RE = re.compile(r"/(\d+)x(\d+)/")
GRAPHQL_MARKERS = ("TweetDetail", "TweetResultByRestId")
MEDIA_SUFFIXES = (".mp4", ".m3u8", ".webm")


class TwitterPlaywrightProvider:
    name = "playwright"

    def __init__(
        self,
        *,
        timeout_seconds: float = 25,
        proxy_url: str = "",
        browser_factory: Callable[[str], Any] | None = None,
    ):
        self.timeout_seconds = max(5.0, min(float(timeout_seconds), 45.0))
        self.proxy_url = proxy_url
        self.browser_factory = browser_factory
        self.logger = logging.getLogger(__name__)
        self._slot = threading.BoundedSemaphore(1)
        self._state_lock = threading.Lock()
        self._executor: ThreadPoolExecutor | None = None
        self._playwright: Any = None
        self._browser: Any = None
        self._closed = False

    def parse(
        self,
        post_id: str,
        canonical_url: str = "",
        trace_id: str = "unknown",
    ) -> TwitterResult:
        if not post_id.isdigit():
            raise TwitterProviderFailure(
                "TWITTER_BROWSER_FAILED",
                "X/Twitter 帖子 ID 无效。",
                provider=self.name,
            )
        if not self._slot.acquire(timeout=self.timeout_seconds):
            raise TwitterProviderFailure(
                "TWITTER_BROWSER_FAILED",
                "浏览器解析器当前正忙，请稍后重试。",
                provider=self.name,
                retryable=True,
                detail="browser concurrency slot timeout",
            )
        started = time.monotonic()
        try:
            executor = self._ensure_executor()
            future: Future[TwitterResult] = executor.submit(
                self._extract_on_browser_thread,
                post_id,
                canonical_url,
                trace_id,
            )
            try:
                result = future.result(timeout=self.timeout_seconds + 5)
            except FutureTimeoutError as exc:
                future.cancel()
                raise TwitterProviderFailure(
                    "TWITTER_BROWSER_FAILED",
                    "Playwright 浏览器解析超时。",
                    provider=self.name,
                    retryable=True,
                    detail="browser worker timeout",
                ) from exc
            return result
        except TwitterProviderFailure:
            raise
        except Exception as exc:
            self.logger.warning(
                "Twitter provider failed trace_id=%s provider=%s code=%s elapsed_ms=%s error_type=%s",
                trace_id,
                self.name,
                "TWITTER_BROWSER_FAILED",
                int((time.monotonic() - started) * 1000),
                exc.__class__.__name__,
            )
            raise TwitterProviderFailure(
                "TWITTER_BROWSER_FAILED",
                "Playwright 浏览器未能取得公开视频。",
                provider=self.name,
                retryable=True,
                detail=f"{type(exc).__name__}: {exc}",
            ) from exc
        finally:
            self._slot.release()

    def close(self) -> None:
        with self._state_lock:
            if self._closed:
                return
            self._closed = True
            executor = self._executor
        if executor is None:
            return
        try:
            executor.submit(self._close_on_browser_thread).result(timeout=8)
        except Exception as exc:
            self.logger.warning(
                "Could not close Playwright browser error_type=%s",
                exc.__class__.__name__,
            )
        executor.shutdown(wait=False, cancel_futures=True)

    def _ensure_executor(self) -> ThreadPoolExecutor:
        with self._state_lock:
            if self._closed:
                raise RuntimeError("Playwright provider is closed")
            if self._executor is None:
                self._executor = ThreadPoolExecutor(
                    max_workers=1,
                    thread_name_prefix="twitter-playwright",
                )
                atexit.register(self.close)
            return self._executor

    def _ensure_browser_on_worker(self) -> Any:
        if self._browser is not None and self._browser.is_connected():
            return self._browser
        if self.browser_factory is not None:
            self._browser = self.browser_factory(self.proxy_url)
            return self._browser
        try:
            from playwright.sync_api import sync_playwright
        except ImportError as exc:
            raise RuntimeError("playwright Python package is not installed") from exc
        if self._playwright is None:
            self._playwright = sync_playwright().start()
        launch_options: dict[str, Any] = {
            "headless": True,
            "args": [
                "--no-sandbox",
                "--disable-setuid-sandbox",
                "--disable-dev-shm-usage",
                "--disable-gpu",
                "--disable-blink-features=AutomationControlled",
                "--window-size=1280,900",
            ],
        }
        if self.proxy_url:
            launch_options["proxy"] = {"server": self.proxy_url}
        self._browser = self._playwright.chromium.launch(**launch_options)
        return self._browser

    def _extract_on_browser_thread(
        self,
        post_id: str,
        canonical_url: str,
        trace_id: str,
    ) -> TwitterResult:
        browser = self._ensure_browser_on_worker()
        context = browser.new_context(
            viewport={"width": 1280, "height": 900},
            user_agent=(
                "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
                "AppleWebKit/537.36 (KHTML, like Gecko) "
                "Chrome/132.0.0.0 Safari/537.36"
            ),
            locale="zh-CN",
        )
        page = context.new_page()
        captured: list[dict[str, Any]] = []
        metadata: dict[str, Any] = {
            "title": "",
            "author": "",
            "thumbnail": "",
            "duration": None,
        }

        def on_response(response: Any) -> None:
            try:
                if not any(marker in response.url for marker in GRAPHQL_MARKERS):
                    return
                if response.status != 200:
                    return
                payload = response.json()
                _extract_video_info_from_json(payload, captured, metadata)
            except Exception:
                return

        def on_request(request: Any) -> None:
            url = request.url
            parts = urlsplit(url)
            if (parts.hostname or "").lower() != "video.twimg.com":
                return
            if any(suffix in parts.path.lower() for suffix in MEDIA_SUFFIXES):
                captured.append({"url": url, "source": "network"})

        page.on("response", on_response)
        page.on("request", on_request)
        target_url = canonical_url or f"https://x.com/i/status/{post_id}"
        try:
            page.goto(
                target_url,
                wait_until="domcontentloaded",
                timeout=min(int(self.timeout_seconds * 1000), 20_000),
            )
            page.wait_for_timeout(2000)
            for selector in ('[data-testid="playButton"]', '[aria-label="Play"]'):
                try:
                    locator = page.locator(selector).first
                    if locator.count() and locator.is_visible():
                        locator.click(timeout=1000)
                        page.wait_for_timeout(1500)
                        break
                except Exception:
                    continue

            dom_data = page.evaluate(
                r"""
                () => {
                  const videos = [];
                  document.querySelectorAll('video').forEach((element) => {
                    if (element.src && !element.src.startsWith('blob:')) {
                      videos.push({url: element.src, source: 'dom_video'});
                    }
                    element.querySelectorAll('source').forEach((source) => {
                      if (source.src && !source.src.startsWith('blob:')) {
                        videos.push({url: source.src, source: 'dom_source'});
                      }
                    });
                  });
                  const html = document.documentElement.innerHTML;
                  const matches = html.match(/https:\/\/video\.twimg\.com\/[^"'\\s\\]+(?:\.mp4|\.m3u8|\.webm)[^"'\\s\\]*/g) || [];
                  matches.forEach((url) => videos.push({
                    url: url.replace(/\\u002F/g, '/').replace(/\\/g, ''),
                    source: 'html_scan'
                  }));
                  const video = document.querySelector('video');
                  return {videos, poster: video?.poster || ''};
                }
                """
            )
            if isinstance(dom_data, dict):
                if isinstance(dom_data.get("videos"), list):
                    captured.extend(item for item in dom_data["videos"] if isinstance(item, dict))
                if not metadata["thumbnail"] and isinstance(dom_data.get("poster"), str):
                    metadata["thumbnail"] = dom_data["poster"]
        finally:
            page.close()
            context.close()

        variants = _browser_variants(captured)
        if not variants:
            raise RuntimeError("No video URL was captured from the public page")
        return TwitterResult(
            post_id=post_id,
            title=metadata["title"] or f"X 帖子 {post_id}",
            description=metadata["title"] or "",
            author=metadata["author"] or None,
            videos=[
                TwitterVideo(
                    id=post_id,
                    thumbnail_url=metadata["thumbnail"] or None,
                    duration=metadata["duration"],
                    variants=variants,
                )
            ],
            provider="playwright",
        )

    def _close_on_browser_thread(self) -> None:
        if self._browser is not None:
            try:
                self._browser.close()
            finally:
                self._browser = None
        if self._playwright is not None:
            try:
                self._playwright.stop()
            finally:
                self._playwright = None


def _extract_video_info_from_json(
    value: Any,
    captured: list[dict[str, Any]],
    metadata: dict[str, Any],
    depth: int = 0,
) -> None:
    if depth > 20:
        return
    if isinstance(value, dict):
        if not metadata["title"] and isinstance(value.get("full_text"), str):
            metadata["title"] = value["full_text"]
        if not metadata["author"] and isinstance(value.get("name"), str):
            metadata["author"] = value["name"]
        if not metadata["thumbnail"]:
            for key in ("thumbnail_url", "preview_image_url", "media_url_https"):
                if isinstance(value.get(key), str):
                    metadata["thumbnail"] = value[key]
                    break
        info = value.get("video_info")
        if isinstance(info, dict) and isinstance(info.get("variants"), list):
            if not metadata["duration"]:
                try:
                    duration = float(info.get("duration_millis")) / 1000
                    metadata["duration"] = duration if duration > 0 else None
                except (TypeError, ValueError):
                    pass
            for variant in info["variants"]:
                if isinstance(variant, dict) and isinstance(variant.get("url"), str):
                    captured.append(
                        {
                            "url": variant["url"],
                            "bitrate": variant.get("bitrate"),
                            "content_type": variant.get("content_type"),
                            "source": "graphql",
                        }
                    )
        for child in value.values():
            _extract_video_info_from_json(child, captured, metadata, depth + 1)
    elif isinstance(value, list):
        for child in value:
            _extract_video_info_from_json(child, captured, metadata, depth + 1)


def _browser_variants(values: list[dict[str, Any]]) -> list[TwitterVariant]:
    result: list[TwitterVariant] = []
    seen_base: set[str] = set()
    for value in values:
        url = value.get("url")
        if not isinstance(url, str) or url.startswith("blob:"):
            continue
        parts = urlsplit(url)
        if parts.scheme not in {"http", "https"} or (parts.hostname or "").lower() != "video.twimg.com":
            continue
        container = _container(value.get("content_type"), parts.path)
        if container is None:
            continue
        base_url = f"{parts.scheme}://{parts.netloc}{parts.path}"
        if base_url in seen_base:
            continue
        seen_base.add(base_url)
        match = RESOLUTION_RE.search(parts.path)
        width = int(match.group(1)) if match else None
        height = int(match.group(2)) if match else None
        try:
            bitrate = int(value.get("bitrate")) if value.get("bitrate") else None
        except (TypeError, ValueError):
            bitrate = None
        result.append(
            TwitterVariant(
                url=url,
                container=container,
                codec="h264" if container == "mp4" or "avc1" in url.lower() else None,
                bitrate=bitrate,
                width=width,
                height=height,
            )
        )
    result.sort(
        key=lambda item: (
            {"mp4": 0, "webm": 1, "m3u8": 2}.get(item.container or "", 3),
            -((item.width or 0) * (item.height or 0)),
            -(item.bitrate or 0),
        )
    )
    return result


def _container(content_type: Any, path: str) -> str | None:
    value = str(content_type or "").lower()
    path = path.lower()
    if "mpegurl" in value or ".m3u8" in path:
        return "m3u8"
    if "webm" in value or ".webm" in path:
        return "webm"
    if "mp4" in value or ".mp4" in path:
        return "mp4"
    return None
