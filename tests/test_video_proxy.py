from __future__ import annotations

import pytest

from app import create_app, classify_iso_bmff_tracks, iso_bmff_first_media_box, video_probe_validate
from services.http_client import UpstreamHTTPError
from services.media_store import MediaStore, StoredMediaCandidate


MP4 = b"\x00\x00\x00\x18ftypisom\x00\x00\x02\x00isomiso2" + b"x" * 5000


class FakeResponse:
    def __init__(self, body=MP4, content_type="video/mp4", status_code=206, range_headers=True):
        self.body = body
        self.status_code = status_code
        self.headers = {"Content-Type": content_type, "Content-Length": str(len(body))}
        if range_headers:
            self.headers.update({"Content-Range": f"bytes 0-{len(body)-1}/{len(body)}", "Accept-Ranges": "bytes"})

    def iter_content(self, chunk_size=65536):
        for offset in range(0, len(self.body), chunk_size):
            yield self.body[offset : offset + chunk_size]

    def close(self):
        pass


class VideoHTTP:
    def __init__(self, outcomes):
        self.outcomes = outcomes
        self.calls = []

    def stream_media(self, url, referer, range_header=None, media_kind=None, platform=None):
        self.calls.append((url, range_header, media_kind))
        outcome = self.outcomes[url]
        if isinstance(outcome, Exception):
            raise outcome
        return outcome() if callable(outcome) else outcome

    @staticmethod
    def iter_chunks(response, chunk_size=65536):
        try:
            yield from response.iter_content(chunk_size)
        finally:
            response.close()


def make_video_client(outcomes):
    store = MediaStore(ttl_seconds=3600)
    candidates = [StoredMediaCandidate("https://v3.douyinvod.com/first", "bitrate.first"), StoredMediaCandidate("https://v6.douyinvod.com/second", "bitrate.second")]
    token = store.add_candidates(candidates, "video", "https://www.douyin.com/video/1", platform="douyin", purpose="video_preview")
    http = VideoHTTP(outcomes)
    app = create_app({"TESTING": True, "MEDIA_STORE": store, "HTTP_CLIENT": http, "VIDEO_PROBE_BYTES": 16384})
    return app.test_client(), store, token, http


def test_video_first_403_falls_back_and_preserves_range_headers():
    client, store, token, http = make_video_client({"https://v3.douyinvod.com/first": UpstreamHTTPError(403, "text/html"), "https://v6.douyinvod.com/second": lambda: FakeResponse()})
    response = client.get(f"/api/media/video?token={token}", headers={"Range": "bytes=0-4095"})
    assert response.status_code == 206
    assert response.content_type == "video/mp4"
    assert response.headers["Content-Range"].startswith("bytes 0-")
    assert store.get_media(token).url.endswith("/second")
    assert http.calls[0][2] == "video"


def test_old_douyin_candidate_version_token_is_rejected_before_upstream():
    store = MediaStore(ttl_seconds=3600)
    token = store.add_candidates(
        [StoredMediaCandidate("https://v3.douyinvod.com/first", "video.play_addr")],
        "video",
        "https://www.douyin.com/video/1",
        platform="douyin",
        purpose="video_download",
        candidate_version="douyin-video-risk-v1",
    )
    http = VideoHTTP({"https://v3.douyinvod.com/first": lambda: FakeResponse()})
    app = create_app({"TESTING": True, "MEDIA_STORE": store, "HTTP_CLIENT": http})
    response = app.test_client().get(f"/api/media/video?token={token}&download=1")
    assert response.status_code == 410
    assert response.get_json()["error_code"] == "MEDIA_TOKEN_VERSION_EXPIRED"
    assert http.calls == []


def test_old_douyin_download_plan_version_is_rejected_before_upstream():
    store = MediaStore()
    token = store.add_candidates(
        [StoredMediaCandidate("https://v3.douyinvod.com/first", "video.play_addr")],
        "video",
        "https://www.douyin.com/video/1",
        platform="douyin",
        purpose="video_preview",
        candidate_version="douyin-video-formats-v5",
        plan_version="douyin-download-plan-v1",
    )
    http = VideoHTTP({})
    app = create_app({"TESTING": True, "MEDIA_STORE": store, "HTTP_CLIENT": http})
    response = app.test_client().get(f"/api/media/video?token={token}")
    assert response.status_code == 410
    assert response.get_json()["error_code"] == "CACHE_VERSION_MISMATCH"
    assert http.calls == []


def test_preview_token_cannot_be_escalated_to_download():
    client, _, token, http = make_video_client({})
    response = client.get(f"/api/media/video?token={token}&download=1")
    assert response.status_code == 403
    assert response.get_json()["error_code"] == "TOKEN_INVALID"
    assert http.calls == []


def test_octet_stream_with_real_ftyp_is_accepted_without_mp4_suffix():
    client, _, token, _ = make_video_client({"https://v3.douyinvod.com/first": lambda: FakeResponse(content_type="application/octet-stream"), "https://v6.douyinvod.com/second": lambda: FakeResponse()})
    response = client.get(f"/api/media/video?token={token}")
    assert response.status_code in {200, 206}
    assert response.content_type == "application/octet-stream"
    assert response.data.startswith(b"\x00\x00\x00\x18ftyp")


def _box(box_type: bytes, payload: bytes) -> bytes:
    return (8 + len(payload)).to_bytes(4, "big") + box_type + payload


def _track(handler: bytes) -> bytes:
    return _box(b"trak", _box(b"mdia", _box(b"hdlr", b"\x00" * 8 + handler + b"\x00" * 4)))


@pytest.mark.parametrize(("handlers", "expected"), [
    ([b"vide", b"soun"], "progressive_av"),
    ([b"vide"], "video_only"),
    ([b"soun"], "audio_only"),
])
def test_bounded_mp4_track_classification(handlers, expected):
    body = _box(b"ftyp", b"isom\x00\x00\x00\x00") + _box(b"moov", b"".join(_track(item) for item in handlers))
    assert classify_iso_bmff_tracks(body) == expected


def test_preview_skips_confirmed_video_only_candidate():
    video_only = _box(b"ftyp", b"isom\x00\x00\x00\x00") + _box(b"moov", _track(b"vide"))
    client, store, token, _ = make_video_client({
        "https://v3.douyinvod.com/first": lambda: FakeResponse(body=video_only),
        "https://v6.douyinvod.com/second": lambda: FakeResponse(),
    })
    response = client.get(f"/api/media/video?token={token}")
    assert response.status_code in {200, 206}
    assert store.get_media(token).url.endswith("/second")


@pytest.mark.parametrize("content_type,body", [("text/html", b"<html>captcha</html>"), ("application/json", b'{"error":1}')])
def test_video_html_and_json_are_rejected(content_type, body):
    client, _, token, _ = make_video_client({"https://v3.douyinvod.com/first": lambda: FakeResponse(body=body, content_type=content_type), "https://v6.douyinvod.com/second": lambda: FakeResponse(body=body, content_type=content_type)})
    response = client.get(f"/api/media/video?token={token}")
    assert response.status_code == 502
    assert response.get_json()["error_code"] == "CONTENT_TYPE_MISMATCH"


def test_video_token_kind_cannot_be_used_by_image_proxy():
    client, _, token, _ = make_video_client({"https://v3.douyinvod.com/first": lambda: FakeResponse(), "https://v6.douyinvod.com/second": lambda: FakeResponse()})
    assert client.get(f"/api/media/image?token={token}").status_code == 404


def test_video_head_returns_metadata_after_get_probe():
    client, _, token, http = make_video_client({
        "https://v3.douyinvod.com/first": lambda: FakeResponse(),
        "https://v6.douyinvod.com/second": lambda: FakeResponse(),
    })
    response = client.head(f"/api/media/video?token={token}")
    assert response.status_code == 200
    assert response.headers["Accept-Ranges"] == "bytes"
    assert response.headers["Content-Type"].startswith("video/mp4")
    assert http.calls[0][1] == "bytes=0-16383"


def test_iso_bmff_parser_accepts_structured_ftyp_and_styp_not_arbitrary_text():
    assert iso_bmff_first_media_box(MP4) == "ftyp"
    styp = b"\x00\x00\x00\x18stypmsdh\x00\x00\x00\x00msdhmsix"
    assert iso_bmff_first_media_box(styp) == "styp"
    assert iso_bmff_first_media_box(b"garbage before ftypisom") is None
    with pytest.raises(ValueError, match="VIDEO_INVALID_SIGNATURE"):
        video_probe_validate(b"garbage before ftypisom", "application/octet-stream")


def test_probe_416_retries_small_get_and_does_not_forge_accept_ranges():
    class Range416HTTP(VideoHTTP):
        def __init__(self):
            super().__init__({})

        def stream_media(self, url, referer, range_header=None, media_kind=None, platform=None):
            self.calls.append((url, range_header, media_kind))
            if len(self.calls) == 1:
                raise UpstreamHTTPError(416, "video/mp4")
            return FakeResponse(status_code=200, range_headers=False)

    store = MediaStore(ttl_seconds=3600)
    token = store.add_candidates(
        [StoredMediaCandidate("https://v3.douyinvod.com/no-extension", "bitrate")],
        "video",
        "https://www.douyin.com/video/1",
        platform="douyin",
    )
    http = Range416HTTP()
    app = create_app({"TESTING": True, "MEDIA_STORE": store, "HTTP_CLIENT": http, "VIDEO_PROBE_BYTES": 16384})
    response = app.test_client().get(f"/api/media/video?token={token}")
    assert response.status_code == 200
    assert "Accept-Ranges" not in response.headers
    assert [call[1] for call in http.calls[:3]] == ["bytes=0-16383", None, None]


@pytest.mark.parametrize("value", ["bytes=-", "bytes=0-1,2-3", "items=0-1"])
def test_video_proxy_rejects_invalid_or_multiple_ranges(value):
    client, _, token, _ = make_video_client({
        "https://v3.douyinvod.com/first": lambda: FakeResponse(),
        "https://v6.douyinvod.com/second": lambda: FakeResponse(),
    })
    assert client.get(f"/api/media/video?token={token}", headers={"Range": value}).status_code == 416


class TwitterVideoHTTP(VideoHTTP):
    def stream_media(
        self,
        url,
        referer,
        range_header=None,
        media_kind=None,
        platform=None,
        if_range=None,
    ):
        self.calls.append((url, range_header, media_kind, if_range))
        outcome = self.outcomes[url]
        if isinstance(outcome, Exception):
            raise outcome
        return outcome() if callable(outcome) else outcome


def make_twitter_video_client(response_factory, **config):
    store = MediaStore(ttl_seconds=3600)
    candidate = StoredMediaCandidate(
        "https://video.twimg.com/ext_tw_video/123/1080.mp4",
        "yt_dlp.formats.1080",
        candidate_id="twitter-123-0-1080",
        source_strategy="twitter_provider_mp4",
        height=1080,
        protocol="https",
        extension="mp4",
    )
    token = store.add_candidates(
        [candidate],
        "video",
        "https://x.com/example/status/123",
        platform="twitter",
        source_page_url="https://x.com/example/status/123",
        asset_id="video:123:0:download",
        purpose="video_download",
        candidate_version="twitter-provider-v2",
    )
    http = TwitterVideoHTTP({candidate.url: response_factory})
    app_config = {
        "TESTING": True,
        "MEDIA_STORE": store,
        "HTTP_CLIENT": http,
        "VIDEO_PROBE_BYTES": 16384,
        "MAX_VIDEO_BYTES": 8 * 1024 * 1024 * 1024,
        "VIDEO_STREAM_CHUNK_BYTES": 1024 * 1024,
    }
    app_config.update(config)
    app = create_app(app_config)
    return app.test_client(), token, http


def test_twitter_video_forwards_if_range_and_uses_safe_download_filename():
    client, token, http = make_twitter_video_client(lambda: FakeResponse())
    response = client.get(
        f"/api/media/video?token={token}&download=1",
        headers={"Range": "bytes=0-4095", "If-Range": '"etag-1"'},
    )
    assert response.status_code == 206
    assert http.calls[-1][3] == '"etag-1"'
    assert "twitter_123_1_1080p.mp4" in response.headers["Content-Disposition"]


def test_twitter_video_rejects_oversized_total_before_streaming():
    def response_factory():
        response = FakeResponse()
        response.headers["Content-Range"] = "bytes 0-4095/9000000000"
        return response

    client, token, _ = make_twitter_video_client(response_factory, MAX_VIDEO_BYTES=8_000_000_000)
    response = client.get(f"/api/media/video?token={token}&download=1", headers={"Range": "bytes=0-4095"})
    assert response.status_code == 413
    assert response.get_json()["error_code"] == "VIDEO_TOO_LARGE"


def test_twitter_stream_closes_upstream_when_client_stops_reading():
    responses = []

    def response_factory():
        response = FakeResponse(body=MP4 * 1000, status_code=200, range_headers=False)
        response.closed = False
        original_close = response.close

        def close():
            response.closed = True
            original_close()

        response.close = close
        responses.append(response)
        return response

    client, token, _ = make_twitter_video_client(response_factory)
    response = client.get(f"/api/media/video?token={token}&download=1", buffered=False)
    next(iter(response.response))
    response.close()
    assert responses[-1].closed is True


@pytest.mark.parametrize("status_code", [401, 403])
def test_twitter_tag_authorization_failure_falls_back_to_tagless_candidate(status_code):
    raw = "https://video.twimg.com/ext_tw_video/123/720.mp4?tag=12&token=keep"
    tagless = "https://video.twimg.com/ext_tw_video/123/720.mp4?token=keep"
    store = MediaStore(ttl_seconds=3600)
    token = store.add_candidates(
        [
            StoredMediaCandidate(raw, "provider.formats.720"),
            StoredMediaCandidate(tagless, "provider.formats.720.without_tag"),
        ],
        "video",
        "https://x.com/example/status/123",
        platform="twitter",
        purpose="video_download",
    )
    http = TwitterVideoHTTP({raw: UpstreamHTTPError(status_code, "text/html"), tagless: lambda: FakeResponse()})
    app = create_app({"TESTING": True, "MEDIA_STORE": store, "HTTP_CLIENT": http})
    response = app.test_client().get(f"/api/media/video?token={token}&download=1")
    assert response.status_code == 206
    assert [call[0] for call in http.calls[:2]] == [raw, tagless]


@pytest.mark.parametrize("status_code", [404, 410, 429, 500])
def test_twitter_tagless_candidate_is_not_used_for_non_authorization_http_errors(status_code):
    raw = "https://video.twimg.com/ext_tw_video/123/720.mp4?tag=12&token=keep"
    tagless = "https://video.twimg.com/ext_tw_video/123/720.mp4?token=keep"
    store = MediaStore(ttl_seconds=3600)
    token = store.add_candidates(
        [
            StoredMediaCandidate(raw, "provider.formats.720"),
            StoredMediaCandidate(tagless, "provider.formats.720.without_tag"),
        ],
        "video",
        "https://x.com/example/status/123",
        platform="twitter",
        purpose="video_download",
    )
    http = TwitterVideoHTTP({raw: UpstreamHTTPError(status_code, "text/html")})
    app = create_app({"TESTING": True, "MEDIA_STORE": store, "HTTP_CLIENT": http})
    response = app.test_client().get(f"/api/media/video?token={token}&download=1")
    assert response.status_code == 502
    assert [call[0] for call in http.calls] == [raw]


def test_twitter_metadata_success_but_proxy_failure_has_separate_error_code():
    client, token, _ = make_twitter_video_client(UpstreamHTTPError(403, "text/html"))
    response = client.get(f"/api/media/video?token={token}&download=1")
    payload = response.get_json()
    assert response.status_code == 502
    assert payload["error_code"] == "TWITTER_MEDIA_PROXY_FAILED"
    assert payload["trace_id"]
