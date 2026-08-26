from __future__ import annotations

import pytest
import requests

from services.http_client import (
    HTTPClient,
    IMAGE_ACCEPT,
    XHSRedirectTargetError,
    XHSShortlinkResolveError,
)
from utils.url_utils import URLValidationError


class FakeRedirectResponse:
    status_code = 302
    is_redirect = True
    is_permanent_redirect = False
    headers = {"Location": "https://www.douyin.com/video/123"}

    def close(self):
        pass


class FakeSession:
    trust_env = False

    def get(self, *args, **kwargs):
        return FakeRedirectResponse()


class StubResponse:
    is_permanent_redirect = False

    def __init__(self, status_code=200, *, location=None, body=b"<html></html>", url=""):
        self.status_code = status_code
        self.is_redirect = status_code in {301, 302, 303, 307, 308}
        self.headers = {"Content-Type": "text/html; charset=utf-8", "Content-Length": str(len(body))}
        if location:
            self.headers["Location"] = location
        self.body = body
        self.url = url

    def iter_content(self, chunk_size):
        yield self.body

    def close(self):
        pass


class SequenceSession:
    trust_env = False

    def __init__(self, responses):
        self.responses = list(responses)
        self.requested_urls = []

    def get(self, url, **kwargs):
        self.requested_urls.append(url)
        return self.responses.pop(0)


class ConnectionResetSession:
    trust_env = False

    def get(self, url, **kwargs):
        raise requests.ConnectionError("simulated upstream reset")


def test_douyin_page_connection_reset_uses_browser_fallback(public_dns):
    fallback = SequenceSession(
        [StubResponse(url="https://v.douyin.com/code/", body=b"<html>douyin</html>")]
    )
    client = HTTPClient()
    client.session = ConnectionResetSession()
    client.direct_session = ConnectionResetSession()
    client._curl_sessions[""] = fallback

    page = client.fetch_page("https://v.douyin.com/code/")

    assert page.body == b"<html>douyin</html>"
    assert fallback.requested_urls == ["https://v.douyin.com/code/"]


def test_unavailable_loopback_proxy_falls_back_to_direct_session(public_dns, monkeypatch):
    direct = SequenceSession(
        [StubResponse(url="https://www.xiaohongshu.com/explore/code", body=b"<html>direct</html>")]
    )
    client = HTTPClient(proxy_url="http://127.0.0.1:7890")
    client.direct_session = direct
    monkeypatch.setattr(client, "_local_proxy_available", lambda: False)

    page = client.fetch_page("https://www.xiaohongshu.com/explore/code")

    assert page.body == b"<html>direct</html>"
    assert direct.requested_urls == ["https://www.xiaohongshu.com/explore/code"]


def test_douyin_page_never_depends_on_configured_desktop_proxy(public_dns):
    proxied = SequenceSession([])
    direct = SequenceSession(
        [StubResponse(url="https://www.douyin.com/video/1", body=b"<html>direct</html>")]
    )
    client = HTTPClient(proxy_url="http://127.0.0.1:7890")
    client.session = proxied
    client.direct_session = direct

    page = client.fetch_page("https://www.douyin.com/video/1")

    assert page.body == b"<html>direct</html>"
    assert proxied.requested_urls == []
    assert direct.requested_urls == ["https://www.douyin.com/video/1"]


def test_redirect_target_is_validated_again(monkeypatch):
    def fake_getaddrinfo(host, port, *args, **kwargs):
        ip = "93.184.216.34" if host == "v.douyin.com" else "127.0.0.1"
        return [(2, 1, 6, "", (ip, port))]

    monkeypatch.setattr("socket.getaddrinfo", fake_getaddrinfo)
    client = HTTPClient()
    client.session = FakeSession()
    client.direct_session = FakeSession()
    with pytest.raises(URLValidationError, match="本机"):
        client.fetch_page("https://v.douyin.com/abc/")


def test_xiaohongshu_image_headers_use_image_accept_and_official_referer():
    client = HTTPClient()
    headers = client._headers(
        referer="https://www.xiaohongshu.com/explore/abc",
        media_kind="image",
    )
    assert headers["Accept"] == IMAGE_ACCEPT
    assert headers["Accept-Language"] == "zh-CN,zh;q=0.9,en;q=0.8"
    assert headers["Referer"] == "https://www.xiaohongshu.com/explore/abc"
    assert "iPhone" in headers["User-Agent"]


@pytest.mark.parametrize(
    "shortlink",
    ["https://www.xhslink.com/o/code", "http://xhslink.cn/o/code"],
)
def test_xhs_shortlink_can_resolve_from_non_redirect_html(public_dns, shortlink):
    target = "https://www.rednote.com/explore/abc?xsec_token=signed"
    first = StubResponse(body=f'<a href="{target.replace("&", "&amp;")}">open</a>'.encode())
    final = StubResponse(url=target, body=b"<html>note</html>")
    session = SequenceSession([first, final])
    client = HTTPClient()
    client.session = session

    page = client.fetch_page(shortlink)

    assert page.url == target
    assert session.requested_urls == [shortlink, target]


def test_xhs_404_redirect_path_is_unwrapped_before_fetch(public_dns):
    encoded = "https%253A%252F%252Fwww.rednote.com%252Fnote%252Fabc%253FXSEC_TOKEN%253Dsigned"
    location = f"https://www.xiaohongshu.com/404?redirectPath={encoded}"
    first = StubResponse(status_code=302, location=location)
    target = "https://www.rednote.com/note/abc?XSEC_TOKEN=signed"
    final = StubResponse(url=target, body=b"<html>note</html>")
    session = SequenceSession([first, final])
    client = HTTPClient()
    client.session = session

    page = client.fetch_page("https://xhslink.com/code")

    assert page.url == target
    assert session.requested_urls == ["https://xhslink.com/code", target]


def test_xhs_original_security_token_survives_standard_redirect(public_dns):
    target_without_token = "https://www.xiaohongshu.com/explore/abc"
    first = StubResponse(status_code=302, location=target_without_token)
    target = f"{target_without_token}?xsec_token=from-source"
    final = StubResponse(url=target, body=b"<html>note</html>")
    session = SequenceSession([first, final])
    client = HTTPClient()
    client.session = session

    page = client.fetch_page("https://xhslink.com/code#xsec_token=from-source")

    assert page.url == target
    assert session.requested_urls[-1] == target


def test_xhs_private_redirect_path_is_rejected(public_dns):
    encoded = "http%253A%252F%252F192.168.1.20%252Fprivate"
    location = f"https://www.xiaohongshu.com/404?redirectPath={encoded}"
    client = HTTPClient()
    client.session = SequenceSession([StubResponse(status_code=302, location=location)])

    with pytest.raises(XHSRedirectTargetError) as caught:
        client.fetch_page("https://xhslink.com/code")

    assert caught.value.code == "XHS_REDIRECT_TARGET_REJECTED"


def test_xhs_shortlink_without_redirect_or_embedded_target_is_clear_error(public_dns):
    client = HTTPClient()
    client.session = SequenceSession([StubResponse(body=b"<html>no target</html>")])

    with pytest.raises(XHSShortlinkResolveError) as caught:
        client.fetch_page("https://xhslink.com/o/code")

    assert caught.value.code == "XHS_SHORTLINK_RESOLVE_FAILED"
