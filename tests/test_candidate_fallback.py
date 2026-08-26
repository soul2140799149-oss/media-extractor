import io

from PIL import Image

from app import create_app
from services.http_client import UpstreamHTTPError
from services.media_store import MediaStore, StoredMediaCandidate


class Response:
    def __init__(self, body: bytes, content_type: str):
        self.body = body
        self.status_code = 200
        self.headers = {"Content-Type": content_type, "Content-Length": str(len(body))}

    def iter_content(self, chunk_size=65536):
        yield self.body

    def close(self):
        pass


class CandidateClient:
    def __init__(self, outcomes):
        self.outcomes = outcomes
        self.calls = []

    def stream_media(self, url, *args, **kwargs):
        self.calls.append(url)
        outcome = self.outcomes[url]
        if isinstance(outcome, Exception):
            raise outcome
        return outcome


def jpeg_bytes():
    output = io.BytesIO()
    Image.new("RGB", (8, 8), "green").save(output, "JPEG")
    return output.getvalue()


def fallback_client(outcomes):
    store = MediaStore(ttl_seconds=3600)
    candidates = [StoredMediaCandidate(url, source) for source, url in (
        ("first", "https://p3.douyinpic.com/first"),
        ("second", "https://p3.douyinpic.com/second"),
    )]
    token = store.add_candidates(candidates, "image", "https://www.douyin.com/", platform="douyin")
    http = CandidateClient(outcomes)
    app = create_app({"TESTING": True, "MEDIA_STORE": store, "HTTP_CLIENT": http, "CANDIDATE_RETRY_BACKOFF_MS": 0})
    return app.test_client(), store, token, http


def test_403_candidate_falls_back_and_success_is_remembered():
    good = Response(jpeg_bytes(), "image/jpeg")
    client, store, token, http = fallback_client({
        "https://p3.douyinpic.com/first": UpstreamHTTPError(403, "text/html"),
        "https://p3.douyinpic.com/second": good,
    })
    response = client.get(f"/api/media/image?token={token}")
    assert response.status_code == 200
    assert http.calls == ["https://p3.douyinpic.com/first", "https://p3.douyinpic.com/second"]
    assert store.get_media(token).url.endswith("/second")


def test_html_candidate_falls_back_to_decodable_image():
    client, _, token, http = fallback_client({
        "https://p3.douyinpic.com/first": Response(b"<html>captcha</html>", "text/html"),
        "https://p3.douyinpic.com/second": Response(jpeg_bytes(), "image/jpeg"),
    })
    assert client.get(f"/api/media/image?token={token}").status_code == 200
    assert len(http.calls) == 2


def test_fake_image_content_that_cannot_decode_falls_back():
    client, _, token, http = fallback_client({
        "https://p3.douyinpic.com/first": Response(b"not a real image" * 4, "image/jpeg"),
        "https://p3.douyinpic.com/second": Response(jpeg_bytes(), "image/jpeg"),
    })
    assert client.get(f"/api/media/image?token={token}&download=1").status_code == 200
    assert len(http.calls) == 2


def test_all_candidates_failed_has_distinct_error():
    client, _, token, _ = fallback_client({
        "https://p3.douyinpic.com/first": UpstreamHTTPError(404, "text/html"),
        "https://p3.douyinpic.com/second": UpstreamHTTPError(403, "text/html"),
    })
    response = client.get(f"/api/media/image?token={token}")
    assert response.status_code == 502
    assert response.get_json()["error_code"] == "MEDIA_ALL_CANDIDATES_FAILED"

