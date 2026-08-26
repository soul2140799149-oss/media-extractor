from __future__ import annotations

import pytest

from app import create_app
from services.http_client import HTTPConnectionError, HTTPTimeoutError, UpstreamHTTPError
from utils.url_utils import URLValidationError
from services.media_store import MediaStore


class RaisingHTTPClient:
    def __init__(self, error):
        self.error = error

    def stream_media(self, *args, **kwargs):
        raise self.error


def client_with_error(error):
    store = MediaStore(ttl_seconds=3600)
    token = store.add_media(
        "https://sns-webpic-qc.xhscdn.com/test.jpg",
        "image",
        "https://www.xiaohongshu.com/explore/abc",
        platform="xiaohongshu",
        source_page_url="https://www.xiaohongshu.com/explore/abc",
    )
    app = create_app({"TESTING": True, "MEDIA_STORE": store, "HTTP_CLIENT": RaisingHTTPClient(error)})
    return app.test_client(), token


@pytest.mark.parametrize(
    ("status", "expected_status", "code"),
    [
        (403, 502, "MEDIA_UPSTREAM_FORBIDDEN"),
        (404, 502, "MEDIA_UPSTREAM_NOT_FOUND"),
        (429, 503, "MEDIA_UPSTREAM_RATE_LIMITED"),
        (500, 502, "MEDIA_CONNECTION_FAILED"),
    ],
)
def test_upstream_status_has_specific_error(status, expected_status, code):
    client, token = client_with_error(UpstreamHTTPError(status, "text/html"))
    response = client.get(f"/api/media/image?token={token}")
    assert response.status_code == expected_status
    assert response.get_json()["error_code"] == code
    assert not response.data.startswith(b"\xff\xd8\xff")


def test_timeout_and_connection_have_specific_errors():
    client, token = client_with_error(HTTPTimeoutError("timeout"))
    response = client.get(f"/api/media/image?token={token}")
    assert response.status_code == 504
    assert response.get_json()["error_code"] == "MEDIA_UPSTREAM_TIMEOUT"

    client, token = client_with_error(HTTPConnectionError("connection"))
    response = client.get(f"/api/media/image?token={token}")
    assert response.status_code == 502
    assert response.get_json()["error_code"] == "MEDIA_CONNECTION_FAILED"


def test_blocked_redirect_domain_has_specific_error():
    client, token = client_with_error(URLValidationError("blocked"))
    response = client.get(f"/api/media/image?token={token}")
    assert response.status_code == 403
    assert response.get_json()["error_code"] == "MEDIA_DOMAIN_BLOCKED"


def test_missing_token_returns_404_and_error_code():
    app = create_app({"TESTING": True, "MEDIA_STORE": MediaStore(ttl_seconds=3600)})
    response = app.test_client().get("/api/media/image?token=does-not-exist")
    assert response.status_code == 404
    assert response.get_json() == {
        "success": False,
        "error_code": "MEDIA_TOKEN_NOT_FOUND",
        "error": "图片链接不存在，请重新解析",
    }


def test_expired_token_returns_410_and_error_code(monkeypatch):
    clock = {"now": 1000.0}
    monkeypatch.setattr("services.media_store.time.time", lambda: clock["now"])
    store = MediaStore(ttl_seconds=3600)
    token = store.add_media(
        "https://sns-webpic-qc.xhscdn.com/test.jpg",
        "image",
        "https://www.xiaohongshu.com/",
        platform="xiaohongshu",
    )
    clock["now"] = 4601.0
    app = create_app({"TESTING": True, "MEDIA_STORE": store})
    response = app.test_client().get(f"/api/media/image?token={token}")
    assert response.status_code == 410
    assert response.get_json()["error_code"] == "MEDIA_TOKEN_EXPIRED"
