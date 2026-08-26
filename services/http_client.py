from __future__ import annotations

import logging
import socket
import time
from dataclasses import dataclass
from typing import Iterator
from urllib.parse import urlsplit

import requests

from utils.url_utils import (
    URLValidationError,
    carry_xiaohongshu_security_token,
    extract_first_url,
    identify_platform,
    is_xiaohongshu_page_host,
    is_xiaohongshu_shortlink,
    normalized_host,
    validate_redirect,
    validate_url,
    xiaohongshu_redirect_path_target,
)


MOBILE_SAFARI_UA = (
    "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) "
    "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 "
    "Mobile/15E148 Safari/604.1"
)
IMAGE_ACCEPT = "image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8"


class HTTPClientError(RuntimeError):
    pass


class HTTPTimeoutError(HTTPClientError):
    pass


class HTTPConnectionError(HTTPClientError):
    pass


class UpstreamHTTPError(HTTPClientError):
    def __init__(self, status_code: int, content_type: str = ""):
        super().__init__(f"上游服务器返回 HTTP {status_code}。")
        self.status_code = status_code
        self.content_type = content_type


class XHSShortlinkResolveError(HTTPClientError):
    code = "XHS_SHORTLINK_RESOLVE_FAILED"


class XHSRedirectTargetError(URLValidationError):
    code = "XHS_REDIRECT_TARGET_REJECTED"


@dataclass
class PageResponse:
    url: str
    body: bytes
    content_type: str

    @property
    def text(self) -> str:
        content_type = self.content_type.lower()
        charset = "utf-8"
        if "charset=" in content_type:
            charset = content_type.split("charset=", 1)[1].split(";", 1)[0].strip()
        try:
            return self.body.decode(charset, errors="replace")
        except LookupError:
            return self.body.decode("utf-8", errors="replace")


class HTTPClient:
    def __init__(
        self,
        timeout: tuple[float, float] = (5.0, 15.0),
        max_redirects: int = 5,
        max_html_bytes: int = 5 * 1024 * 1024,
        proxy_url: str = "",
    ):
        self.timeout = timeout
        self.max_redirects = max_redirects
        self.max_html_bytes = max_html_bytes
        self.proxy_url = proxy_url
        self.session = requests.Session()
        self.session.trust_env = False
        if proxy_url:
            self.session.proxies.update({"http": proxy_url, "https": proxy_url})
        self.direct_session = requests.Session()
        self.direct_session.trust_env = False
        self._local_proxy_endpoint = self._loopback_proxy_endpoint(proxy_url)
        self._proxy_unavailable_reported = False
        self._curl_sessions = {}
        self.logger = logging.getLogger(__name__)

    @staticmethod
    def _loopback_proxy_endpoint(proxy_url: str) -> tuple[str, int] | None:
        if not proxy_url:
            return None
        try:
            parts = urlsplit(proxy_url)
            host = (parts.hostname or "").lower()
            port = parts.port or (443 if parts.scheme == "https" else 80)
        except ValueError:
            return None
        if host not in {"127.0.0.1", "localhost", "::1"}:
            return None
        return host, port

    def _local_proxy_available(self) -> bool:
        if self._local_proxy_endpoint is None:
            return True
        try:
            with socket.create_connection(self._local_proxy_endpoint, timeout=0.25):
                return True
        except OSError:
            return False

    @staticmethod
    def _is_douyin_page_url(url: str) -> bool:
        host = normalized_host(url)
        return (
            host == "douyin.com"
            or host.endswith(".douyin.com")
            or host == "iesdouyin.com"
            or host.endswith(".iesdouyin.com")
        )

    def _request_session(self, url: str, purpose: str, platform: str | None):
        # Douyin is reachable directly on this host.  Do not make it depend on
        # a desktop proxy application that the user may close at any time.
        if (purpose == "page" and self._is_douyin_page_url(url)) or platform == "douyin":
            return self.direct_session
        if self._local_proxy_endpoint and not self._local_proxy_available():
            if not self._proxy_unavailable_reported:
                self.logger.warning(
                    "Configured local outbound proxy is unavailable; using direct connection"
                )
                self._proxy_unavailable_reported = True
            return self.direct_session
        self._proxy_unavailable_reported = False
        return self.session

    def _douyin_browser_fallback(
        self,
        url: str,
        purpose: str,
        headers: dict[str, str],
        stream: bool,
        started: float,
    ):
        """Retry a reset Douyin page with a real browser TLS fingerprint."""
        if purpose != "page":
            return None
        if not self._is_douyin_page_url(url):
            return None

        try:
            from curl_cffi import requests as curl_requests

            effective_proxy = ""
            if effective_proxy not in self._curl_sessions:
                session_options = {
                    "impersonate": "safari18_4_ios",
                    "trust_env": False,
                }
                if effective_proxy:
                    session_options["proxy"] = effective_proxy
                self._curl_sessions[effective_proxy] = curl_requests.Session(**session_options)
            fallback_headers = dict(headers)
            fallback_headers.pop("User-Agent", None)
            response = self._curl_sessions[effective_proxy].get(
                url,
                headers=fallback_headers,
                timeout=self.timeout,
                allow_redirects=False,
                stream=stream,
            )
            response.is_redirect = response.status_code in {301, 302, 303, 307, 308}
            response.is_permanent_redirect = response.status_code in {301, 308}
            return response
        except curl_requests.exceptions.Timeout as exc:
            self.logger.warning(
                "Douyin browser fallback timed out elapsed_ms=%d",
                int((time.perf_counter() - started) * 1000),
            )
            raise HTTPTimeoutError("抖音页面响应超时，请稍后重试。") from exc
        except curl_requests.RequestsError as exc:
            self.logger.warning(
                "Douyin browser fallback connection failed elapsed_ms=%d",
                int((time.perf_counter() - started) * 1000),
            )
            raise HTTPConnectionError("无法连接抖音页面，请稍后重试。") from exc

    def _headers(
        self,
        referer: str | None = None,
        media_kind: str | None = None,
    ) -> dict[str, str]:
        accept = "text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8"
        if media_kind == "image":
            accept = IMAGE_ACCEPT
        elif media_kind == "video":
            accept = "video/*,*/*;q=0.8"
        headers = {
            "User-Agent": MOBILE_SAFARI_UA,
            "Accept-Language": "zh-CN,zh;q=0.9,en;q=0.8",
            "Accept": accept,
            "Connection": "keep-alive",
        }
        if referer:
            headers["Referer"] = referer
        return headers

    def _request_with_redirects(
        self,
        url: str,
        purpose: str,
        headers: dict[str, str],
        stream: bool,
        platform: str | None = None,
    ) -> requests.Response:
        started = time.perf_counter()
        current = validate_url(url, purpose=purpose, platform=platform)
        xhs_page_request = purpose == "page" and is_xiaohongshu_page_host(normalized_host(current))
        for hop in range(self.max_redirects + 1):
            if xhs_page_request:
                embedded_target = xiaohongshu_redirect_path_target(current)
                if embedded_target:
                    try:
                        target = validate_url(embedded_target, purpose="page")
                        if identify_platform(target) != "xiaohongshu":
                            raise URLValidationError("小红书 redirectPath 指向了不受支持的平台。")
                        target = validate_url(
                            carry_xiaohongshu_security_token(current, target),
                            purpose="page",
                        )
                    except URLValidationError as exc:
                        raise XHSRedirectTargetError("小红书 redirectPath 目标未通过安全校验。") from exc
                    current = target
            try:
                response = self._request_session(current, purpose, platform).get(
                    current,
                    headers=headers,
                    timeout=self.timeout,
                    allow_redirects=False,
                    stream=stream,
                )
            except requests.Timeout as exc:
                self.logger.warning(
                    "HTTP timeout purpose=%s elapsed_ms=%d",
                    purpose,
                    int((time.perf_counter() - started) * 1000),
                )
                raise HTTPTimeoutError("上游服务器响应超时。") from exc
            except requests.ConnectionError as exc:
                response = self._douyin_browser_fallback(
                    current,
                    purpose,
                    headers,
                    stream,
                    started,
                )
                if response is None:
                    self.logger.warning(
                        "HTTP connection failed purpose=%s elapsed_ms=%d",
                        purpose,
                        int((time.perf_counter() - started) * 1000),
                    )
                    raise HTTPConnectionError("无法连接上游服务器。") from exc
            except requests.RequestException as exc:
                raise HTTPClientError("连接平台服务器失败，请检查网络后重试。") from exc

            if response.is_redirect or response.is_permanent_redirect:
                if hop >= self.max_redirects:
                    response.close()
                    raise HTTPClientError("分享链接重定向次数过多。")
                try:
                    next_url = validate_redirect(
                        current,
                        response.headers.get("Location", ""),
                        purpose,
                        platform=platform,
                    )
                    if xhs_page_request and not is_xiaohongshu_page_host(normalized_host(next_url)):
                        raise URLValidationError("小红书分享链接跳转到了非小红书页面域名。")
                    if xhs_page_request:
                        next_url = validate_url(
                            carry_xiaohongshu_security_token(current, next_url),
                            purpose="page",
                        )
                except URLValidationError as exc:
                    response.close()
                    self.logger.warning(
                        "HTTP redirect blocked purpose=%s hop=%s",
                        purpose,
                        hop,
                    )
                    if xhs_page_request:
                        raise XHSRedirectTargetError("小红书重定向目标未通过安全校验。") from exc
                    raise
                response.close()
                current = next_url
                continue

            content_type = response.headers.get("Content-Type", "").split(";", 1)[0].lower()
            elapsed_ms = int((time.perf_counter() - started) * 1000)
            if response.status_code < 200 or response.status_code >= 300:
                status = response.status_code
                response.close()
                raise UpstreamHTTPError(status, content_type)
            response.resolved_url = current  # type: ignore[attr-defined]
            response.redirect_count = hop  # type: ignore[attr-defined]
            response.request_elapsed_ms = elapsed_ms  # type: ignore[attr-defined]
            return response
        raise HTTPClientError("无法完成网络请求。")

    def fetch_page(
        self,
        url: str,
        referer: str | None = None,
        *,
        _xiaohongshu_depth: int = 0,
    ) -> PageResponse:
        initial_shortlink = is_xiaohongshu_shortlink(url)
        try:
            response = self._request_with_redirects(
                url,
                "page",
                self._headers(referer),
                stream=True,
            )
        except (XHSRedirectTargetError, URLValidationError):
            raise
        except HTTPClientError as exc:
            if initial_shortlink:
                raise XHSShortlinkResolveError("小红书短链接无法展开，请重新复制分享链接。") from exc
            raise
        body = bytearray()
        try:
            content_length = int(response.headers.get("Content-Length", "0") or 0)
            if content_length > self.max_html_bytes:
                raise HTTPClientError("平台页面响应过大，已停止处理。")
            for chunk in response.iter_content(64 * 1024):
                if not chunk:
                    continue
                body.extend(chunk)
                if len(body) > self.max_html_bytes:
                    raise HTTPClientError("平台页面响应超过大小限制。")
            page = PageResponse(
                url=getattr(response, "resolved_url", response.url),
                body=bytes(body),
                content_type=response.headers.get("Content-Type", "text/html; charset=utf-8"),
            )
        finally:
            response.close()

        if initial_shortlink and is_xiaohongshu_shortlink(page.url):
            if _xiaohongshu_depth >= 1:
                raise XHSShortlinkResolveError("小红书短链接展开后仍指向短链接页面。")
            try:
                target = extract_first_url(page.text)
                target = validate_url(target, purpose="page")
                if identify_platform(target) != "xiaohongshu" or is_xiaohongshu_shortlink(target):
                    raise URLValidationError("短链接页面未包含有效的小红书笔记地址。")
                target = validate_url(
                    carry_xiaohongshu_security_token(page.url, target),
                    purpose="page",
                )
            except URLValidationError as exc:
                raise XHSShortlinkResolveError("小红书短链接页面中没有找到有效笔记地址。") from exc
            return self.fetch_page(
                target,
                referer=referer,
                _xiaohongshu_depth=_xiaohongshu_depth + 1,
            )
        return page

    def stream_media(
        self,
        url: str,
        referer: str,
        range_header: str | None = None,
        media_kind: str | None = None,
        platform: str | None = None,
        if_range: str | None = None,
    ) -> requests.Response:
        headers = self._headers(referer=referer, media_kind=media_kind)
        if range_header:
            headers["Range"] = range_header
        if if_range:
            headers["If-Range"] = if_range
        return self._request_with_redirects(
            url,
            "media",
            headers,
            stream=True,
            platform=platform,
        )

    @staticmethod
    def iter_chunks(response: requests.Response, chunk_size: int = 64 * 1024) -> Iterator[bytes]:
        try:
            for chunk in response.iter_content(chunk_size=chunk_size):
                if chunk:
                    yield chunk
        finally:
            response.close()
