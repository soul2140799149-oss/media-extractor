from __future__ import annotations

import io
import time
from pathlib import Path
from urllib.parse import urlsplit

from PIL import Image

from app import create_app
from services.http_client import PageResponse


FIXTURES = Path(__file__).parent / "fixtures"


class UpstreamImage:
    def __init__(self, body: bytes):
        self.status_code = 200
        self.body = body
        self.headers = {"Content-Type": "image/jpeg", "Content-Length": str(len(body))}

    def iter_content(self, chunk_size=65536):
        for offset in range(0, len(self.body), chunk_size):
            yield self.body[offset : offset + chunk_size]

    def close(self):
        pass


class PhotoAPIHTTP:
    def __init__(self):
        output = io.BytesIO()
        Image.new("RGB", (24, 18), (20, 90, 160)).save(output, format="JPEG")
        self.image = output.getvalue()

    def fetch_page(self, url, referer=None):
        return PageResponse(url, (FIXTURES / "douyin.html").read_bytes(), "text/html; charset=utf-8")

    def stream_media(self, url, referer, range_header=None, media_kind=None, platform=None):
        return UpstreamImage(self.image)

    @staticmethod
    def iter_chunks(response, chunk_size=65536):
        try:
            yield from response.iter_content(chunk_size)
        finally:
            response.close()


def make_photo_app(
    tmp_path,
    *,
    base_url="https://media.example",
    allow_http=False,
    production=False,
    manifest_read_limit=20,
):
    app = create_app(
        {
            "TESTING": True,
            "HTTP_CLIENT": PhotoAPIHTTP(),
            "APP_BASE_URL": base_url,
            "PHOTO_SAVE_ALLOW_HTTP": allow_http,
            "PHOTO_SAVE_MANIFEST_READ_LIMIT": manifest_read_limit,
            "PRODUCTION": production,
            "IOS_PHOTO_TEMP_DIR": tmp_path,
            "IOS_PHOTO_JOB_TTL_SECONDS": 1800,
            "IOS_PHOTO_IMAGE_GRACE_SECONDS": 300,
        }
    )
    return app


def parse_gallery(app):
    response = app.test_client().post(
        "/api/parse",
        json={"text": "https://v.douyin.com/fixture/"},
    )
    assert response.status_code == 200
    return response.get_json()


def test_parse_precreates_absolute_https_jobs_and_manifest_serves_prepared_images(
    tmp_path, public_dns, caplog
):
    app = make_photo_app(tmp_path)
    payload = parse_gallery(app)
    photo = payload["photo_save"]
    assert photo["available"] is True
    assert photo["status"] == "preparing"
    assert photo["all_job_url"].startswith("https://media.example/api/photo-save-job/")
    assert photo["all_job_text_url"] == f'{photo["all_job_url"]}/urls.txt'
    assert len(photo["single_job_urls"]) == len(payload["images"]) == 3
    assert len(photo["single_job_text_urls"]) == 3
    assert all(url.endswith("/urls.txt") for url in photo["single_job_text_urls"])
    assert all(url.startswith("https://media.example/") for url in photo["single_job_urls"])

    store = app.extensions["photo_save_jobs"]
    store.wait_for_all()
    client = app.test_client()
    status_path = urlsplit(photo["all_job_status_url"]).path
    status = client.get(status_path).get_json()
    assert status["status"] == "ready"
    assert (status["ready_count"], status["failed_count"]) == (3, 0)

    manifest_path = urlsplit(photo["all_job_url"]).path
    manifest_response = client.get(manifest_path)
    manifest = manifest_response.get_json()
    assert manifest_response.status_code == 200
    assert manifest["version"] == 1
    assert manifest["count"] == 3
    assert all(url.startswith("https://media.example/media/photo-save/") for url in manifest["images"])
    assert all("douyinpic.com" not in url for url in manifest["images"])

    image_path = urlsplit(manifest["images"][0]).path
    image_response = client.get(image_path)
    assert image_response.status_code == 200
    assert image_response.content_type == "image/jpeg"
    assert image_response.headers["Content-Disposition"] == 'inline; filename="image_001.jpg"'
    assert image_response.headers["Cache-Control"].startswith("private, no-store")
    assert image_response.headers["X-Content-Type-Options"] == "nosniff"
    assert Image.open(io.BytesIO(image_response.data)).format == "JPEG"
    head_response = client.head(image_path)
    assert head_response.status_code == 200
    assert head_response.data == b""

    job_token = manifest_path.rsplit("/", 1)[-1]
    image_token = image_path.rsplit("/", 1)[-1]
    assert job_token not in caplog.text
    assert image_token not in caplog.text
    store.close()


def test_urls_text_is_three_absolute_lines_and_status_does_not_consume_reads(
    tmp_path, public_dns
):
    app = make_photo_app(tmp_path)
    photo = parse_gallery(app)["photo_save"]
    store = app.extensions["photo_save_jobs"]
    store.wait_for_all()
    client = app.test_client(use_cookies=False)
    status_path = urlsplit(photo["all_job_status_url"]).path

    for _ in range(5):
        status = client.get(status_path)
        assert status.status_code == 200
        status_payload = status.get_json()
        assert status_payload["manifest_reads"] == 0
        assert status_payload["urls_text_reads"] == 0

    text_path = urlsplit(photo["all_job_text_url"]).path
    response = client.get(text_path)
    assert response.status_code == 200
    assert response.headers["Content-Type"] == "text/plain; charset=utf-8"
    assert response.headers["Cache-Control"] == "private, no-store"
    assert "Location" not in response.headers
    body = response.get_data(as_text=True)
    assert not body.endswith("\n")
    assert all(symbol not in body for symbol in ('"', "'", "[", "]", "{", "}", ","))
    lines = body.split("\n")
    assert len(lines) == 3
    assert all(line and line == line.strip() for line in lines)
    assert all(
        line.startswith("https://media.example/media/photo-save/")
        for line in lines
    )

    after = client.get(status_path).get_json()
    assert after["manifest_reads"] == 0
    assert after["urls_text_reads"] == 1
    for line in lines:
        image_response = client.get(urlsplit(line).path)
        assert image_response.status_code == 200
        assert image_response.content_type == "image/jpeg"
        assert Image.open(io.BytesIO(image_response.data)).format == "JPEG"
    store.close()


def test_urls_text_expired_job_returns_clear_error(tmp_path, public_dns):
    app = make_photo_app(tmp_path)
    photo = parse_gallery(app)["photo_save"]
    store = app.extensions["photo_save_jobs"]
    store.wait_for_all()
    store.clock = lambda: time.time() + 10_000
    response = app.test_client(use_cookies=False).get(urlsplit(photo["all_job_text_url"]).path)
    assert response.status_code == 410
    assert response.is_json
    assert response.get_json()["error_code"] == "PHOTO_SAVE_JOB_EXPIRED"
    assert "失效" in response.get_json()["error"]
    store.close()


def test_development_manifest_allows_twenty_reads_then_reports_debug_limit_details(
    tmp_path, public_dns
):
    app = make_photo_app(tmp_path)
    photo = parse_gallery(app)["photo_save"]
    app.extensions["photo_save_jobs"].wait_for_all()
    path = urlsplit(photo["all_job_url"]).path
    client = app.test_client()
    successful = [client.get(path) for _ in range(20)]
    assert all(response.status_code == 200 for response in successful)
    job_id = successful[0].get_json()["job_id"]
    rejected = client.get(path)
    assert rejected.status_code == 410
    error = rejected.get_json()
    assert error["error_code"] == "PHOTO_SAVE_MANIFEST_READ_LIMIT"
    assert error["job_id"] == job_id
    assert error["current_reads"] == 20
    assert error["max_reads"] == 20
    assert f"job_id={job_id}" in error["error"]
    assert "当前读取次数=20" in error["error"]
    assert "最大读取次数=20" in error["error"]
    app.extensions["photo_save_jobs"].close()


def test_production_manifest_limit_remains_configurable_at_three(tmp_path, public_dns):
    app = make_photo_app(tmp_path, manifest_read_limit=3)
    photo = parse_gallery(app)["photo_save"]
    app.extensions["photo_save_jobs"].wait_for_all()
    path = urlsplit(photo["all_job_url"]).path
    client = app.test_client()
    assert [client.get(path).status_code for _ in range(3)] == [200, 200, 200]
    rejected = client.get(path)
    assert rejected.status_code == 410
    assert rejected.get_json()["max_reads"] == 3
    app.extensions["photo_save_jobs"].close()


def test_photo_image_needs_no_cookie_and_unknown_tokens_never_fetch_external_urls(tmp_path, public_dns):
    app = make_photo_app(tmp_path)
    photo = parse_gallery(app)["photo_save"]
    app.extensions["photo_save_jobs"].wait_for_all()
    manifest = app.test_client().get(urlsplit(photo["all_job_url"]).path).get_json()
    image_path = urlsplit(manifest["images"][0]).path
    no_cookie_client = app.test_client(use_cookies=False)
    assert no_cookie_client.get(image_path).status_code == 200
    unknown = no_cookie_client.get("/media/photo-save/https%3A%2F%2Fattacker.example%2Fa.jpg")
    assert unknown.status_code in {404, 410}
    assert unknown.is_json
    app.extensions["photo_save_jobs"].close()


def test_http_base_does_not_create_shortcut_jobs(tmp_path, public_dns):
    app = make_photo_app(tmp_path, base_url="http://192.168.1.20:5000")
    photo = parse_gallery(app)["photo_save"]
    assert photo["available"] is False
    assert photo["status"] == "https_required"
    assert photo["error_code"] == "PHOTO_SAVE_HTTPS_REQUIRED"
    assert "HTTPS" in photo["reason"]
    app.extensions["photo_save_jobs"].close()


def test_local_http_mode_creates_shortcut_jobs_and_displays_warning(tmp_path, public_dns):
    app = make_photo_app(
        tmp_path,
        base_url="http://192.168.1.20:5000",
        allow_http=True,
    )
    payload = parse_gallery(app)
    photo = payload["photo_save"]
    assert photo["available"] is True
    assert photo["local_http_test_mode"] is True
    assert photo["notice"] == "当前为局域网测试模式，正式部署需要 HTTPS。"
    assert photo["all_job_url"].startswith(
        "http://192.168.1.20:5000/api/photo-save-job/"
    )
    assert photo["all_job_text_url"].startswith(
        "http://192.168.1.20:5000/api/photo-save-job/"
    )
    assert photo["all_job_text_url"].endswith("/urls.txt")

    app.extensions["photo_save_jobs"].wait_for_all()
    text_lines = app.test_client(use_cookies=False).get(
        urlsplit(photo["all_job_text_url"]).path
    ).get_data(as_text=True).split("\n")
    assert len(text_lines) == 3
    assert all(
        url.startswith("http://192.168.1.20:5000/media/photo-save/")
        for url in text_lines
    )
    manifest = app.test_client().get(urlsplit(photo["all_job_url"]).path).get_json()
    assert all(
        url.startswith("http://192.168.1.20:5000/media/photo-save/")
        for url in manifest["images"]
    )
    install = app.test_client().get("/install-shortcut").get_data(as_text=True)
    assert "当前为局域网测试模式，正式部署需要 HTTPS。" in install
    app.extensions["photo_save_jobs"].close()


def test_production_still_rejects_http_even_when_development_flag_is_on(tmp_path, public_dns):
    app = make_photo_app(
        tmp_path,
        base_url="http://192.168.1.20:5000",
        allow_http=True,
        production=True,
    )
    photo = parse_gallery(app)["photo_save"]
    assert photo["available"] is False
    assert photo["status"] == "https_required"
    assert "https" in photo["reason"].lower()
    app.extensions["photo_save_jobs"].close()


def test_http_mode_rejects_public_hosts(tmp_path, public_dns):
    app = make_photo_app(
        tmp_path,
        base_url="http://media.example",
        allow_http=True,
    )
    photo = parse_gallery(app)["photo_save"]
    assert photo["available"] is False
    assert "只允许局域网" in photo["reason"]
    app.extensions["photo_save_jobs"].close()


def test_callback_reports_success_cancel_and_sanitized_error(tmp_path):
    app = make_photo_app(tmp_path)
    client = app.test_client()
    success = client.get("/ios-photo-callback?photo_save=success&result=saved%3D9%26total%3D9")
    assert success.status_code == 200
    assert "已保存 9/9 张图片" in success.get_data(as_text=True)
    assert success.headers["Cache-Control"] == "no-store"
    cancel = client.get("/ios-photo-callback?photo_save=cancel")
    assert "已取消保存" in cancel.get_data(as_text=True)
    error = client.get(
        "/ios-photo-callback?photo_save=error&errorMessage=bad%0Aline%20token%3Dsecret-value"
    )
    text = error.get_data(as_text=True)
    assert "bad line token=&lt;redacted&gt;" in text
    assert "secret-value" not in text
    assert "错误编号" in text
    app.extensions["photo_save_jobs"].close()
