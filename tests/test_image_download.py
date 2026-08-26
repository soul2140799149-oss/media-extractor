from __future__ import annotations

import io
import json
import zipfile

from PIL import Image

from app import create_app
from services.media_store import MediaStore


class FakeUpstreamResponse:
    def __init__(self, body: bytes, content_type: str, status_code: int = 200):
        self.body = body
        self.status_code = status_code
        self.headers = {
            "Content-Type": content_type,
            "Content-Length": str(len(body)),
        }
        self.closed = False

    def iter_content(self, chunk_size=65536):
        for offset in range(0, len(self.body), chunk_size):
            yield self.body[offset : offset + chunk_size]

    def close(self):
        self.closed = True


class FakeImageHTTPClient:
    def __init__(self, body: bytes, content_type: str, status_code: int = 200):
        self.body = body
        self.content_type = content_type
        self.status_code = status_code

    def stream_media(self, url, referer, range_header=None, media_kind=None, platform=None):
        return FakeUpstreamResponse(self.body, self.content_type, self.status_code)

    @staticmethod
    def iter_chunks(response, chunk_size=65536):
        try:
            yield from response.iter_content(chunk_size)
        finally:
            response.close()


def encoded_image(fmt: str, mode: str = "RGB", color=(30, 120, 220)) -> bytes:
    image = Image.new(mode, (12, 10), color)
    output = io.BytesIO()
    image.save(output, format=fmt)
    return output.getvalue()


def image_client(body: bytes, content_type: str):
    store = MediaStore(ttl_seconds=600)
    token = store.add_media(
        "https://p3.douyinpic.com/test",
        "image",
        "https://www.douyin.com/",
        platform="douyin",
    )
    app = create_app(
        {
            "TESTING": True,
            "HTTP_CLIENT": FakeImageHTTPClient(body, content_type),
            "MEDIA_STORE": store,
        }
    )
    return app.test_client(), token


def test_jpeg_download_has_exact_name_and_headers():
    client, token = image_client(encoded_image("JPEG"), "image/jpeg")
    response = client.get(f"/api/media/image?token={token}&index=1&download=1")
    assert response.status_code == 200
    assert response.content_type == "image/jpeg"
    assert response.headers["Content-Disposition"].startswith('attachment; filename="image_001.jpg"')
    assert "filename*=UTF-8''image_001.jpg" in response.headers["Content-Disposition"]
    assert response.data.startswith(b"\xff\xd8\xff")
    assert Image.open(io.BytesIO(response.data)).format == "JPEG"


def test_webp_is_reencoded_as_real_jpeg():
    client, token = image_client(encoded_image("WEBP"), "image/webp")
    response = client.get(f"/api/media/image?token={token}&index=2&download=1")
    assert response.status_code == 200
    assert response.headers["Content-Disposition"].startswith('attachment; filename="image_002.jpg"')
    assert Image.open(io.BytesIO(response.data)).format == "JPEG"


def test_transparent_png_is_flattened_on_white():
    body = encoded_image("PNG", mode="RGBA", color=(0, 0, 0, 0))
    client, token = image_client(body, "image/png")
    response = client.get(f"/api/media/image?token={token}&index=3&download=1")
    converted = Image.open(io.BytesIO(response.data)).convert("RGB")
    red, green, blue = converted.getpixel((0, 0))
    assert min(red, green, blue) >= 250


def test_html_response_is_not_saved_as_jpeg():
    client, token = image_client(b"<html><title>captcha</title></html>", "text/html")
    response = client.get(f"/api/media/image?token={token}&index=1&download=1")
    assert response.status_code == 502
    assert response.is_json
    assert response.get_json()["success"] is False
    assert response.get_json()["error_code"] == "MEDIA_UPSTREAM_HTML"
    assert "验证页面" in response.get_json()["error"]
    assert not response.data.startswith(b"\xff\xd8\xff")


def test_preview_preserves_original_image_formats():
    for fmt, content_type in (("JPEG", "image/jpeg"), ("WEBP", "image/webp"), ("PNG", "image/png")):
        body = encoded_image(fmt)
        client, token = image_client(body, content_type)
        response = client.get(f"/api/media/image?token={token}&index=1")
        assert response.status_code == 200
        assert response.content_type == content_type
        assert response.data == body


def test_json_response_is_not_returned_as_image():
    client, token = image_client(b'{"code":403}', "application/json")
    response = client.get(f"/api/media/image?token={token}&index=1")
    assert response.status_code == 502
    assert response.get_json()["error_code"] == "MEDIA_INVALID_CONTENT_TYPE"


def test_preview_token_downsizes_and_is_privately_cacheable():
    image = Image.new("RGB", (3000, 2000), (20, 100, 180))
    output = io.BytesIO()
    image.save(output, format="PNG")
    body = output.getvalue()
    store = MediaStore(ttl_seconds=600)
    token = store.add_candidates(
        [type("Candidate", (), {"url": "https://p3.douyinpic.com/test", "source_field": "test", "referer": None})()],
        "image",
        "https://www.douyin.com/",
        platform="douyin",
        purpose="image_preview",
    )
    app = create_app({
        "TESTING": True,
        "HTTP_CLIENT": FakeImageHTTPClient(body, "image/png"),
        "MEDIA_STORE": store,
        "IMAGE_PREVIEW_MAX_EDGE": 1080,
    })
    response = app.test_client().get(f"/api/media/image?token={token}&index=1")
    preview = Image.open(io.BytesIO(response.data))
    assert response.status_code == 200
    assert response.content_type == "image/jpeg"
    assert max(preview.size) == 1080
    assert response.headers["Cache-Control"] == "private, max-age=300"
    assert response.headers["ETag"].startswith('"')


def test_original_download_token_preserves_source_format_and_extension():
    body = encoded_image("WEBP")
    store = MediaStore(ttl_seconds=600)
    candidate = type("Candidate", (), {
        "url": "https://p3.douyinpic.com/source",
        "source_field": "origin_image",
        "referer": None,
    })()
    token = store.add_candidates(
        [candidate], "image", "https://www.douyin.com/", platform="douyin",
        purpose="image_download_original",
    )
    app = create_app({"TESTING": True, "HTTP_CLIENT": FakeImageHTTPClient(body, "image/webp"), "MEDIA_STORE": store})
    response = app.test_client().get(f"/api/media/image?token={token}&index=4&download=1")
    assert response.status_code == 200
    assert response.content_type == "image/webp"
    assert response.data == body
    assert 'filename="image_004.webp"' in response.headers["Content-Disposition"]


def test_download_all_streams_zip_with_source_images_and_manifest():
    body = encoded_image("PNG")
    store = MediaStore(ttl_seconds=600)
    candidate = type("Candidate", (), {
        "url": "https://p3.douyinpic.com/source",
        "source_field": "origin_image",
        "referer": None,
    })()
    image_token = store.add_candidates(
        [candidate], "image", "https://www.douyin.com/", platform="douyin",
        purpose="image_download_original",
    )
    task_token = store.create_task("测试标题", [image_token])
    app = create_app({"TESTING": True, "HTTP_CLIENT": FakeImageHTTPClient(body, "image/png"), "MEDIA_STORE": store})
    response = app.test_client().post("/api/download-all", data={"task_token": task_token})
    assert response.status_code == 200
    assert response.content_type == "application/zip"
    with zipfile.ZipFile(io.BytesIO(response.data)) as archive:
        assert "image_001.png" in archive.namelist()
        manifest = json.loads(archive.read("manifest.json"))
        assert manifest["success"][0]["content_type"] == "image/png"
    retry = app.test_client().post("/api/download-all", data={"task_token": task_token})
    assert retry.status_code == 410
