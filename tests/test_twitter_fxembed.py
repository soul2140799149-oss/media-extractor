from __future__ import annotations

import json
from pathlib import Path

import httpx
import pytest

from services.twitter_fxembed import FXTWITTER_STATUS_ENDPOINT, FxTwitterProvider, parse_fx_payload
from services.twitter_provider_base import TwitterProviderFailure


FIXTURE = Path(__file__).parent / "fixtures" / "twitter" / "fxembed_video_response.json"


class FakeClient:
    def __init__(self, responses):
        self.responses = list(responses)
        self.calls = []

    def get(self, url, **kwargs):
        self.calls.append((url, kwargs))
        return self.responses.pop(0)

    def close(self):
        pass


def response(status: int, payload=None, text: str | None = None):
    request = httpx.Request("GET", "https://api.fxtwitter.com/2/status/1")
    if text is not None:
        return httpx.Response(status, text=text, request=request)
    return httpx.Response(status, json=payload, request=request)


def test_fxembed_fixture_contains_video_urls_and_all_formats():
    payload = json.loads(FIXTURE.read_text(encoding="utf-8"))
    result = parse_fx_payload(payload, "1234567890123456789")
    assert result.provider == "fxtwitter"
    assert result.author == "Example Creator"
    assert len(result.videos) == 1
    variants = result.videos[0].variants
    assert len(variants) == 4
    assert variants[0].container == "mp4"
    assert variants[0].codec == "h264"
    assert variants[0].height == 720
    assert variants[-1].container == "m3u8"
    assert all("video.twimg.com" in variant.url for variant in variants)


def test_fxembed_accepts_data_tweet_media_all_gif_and_formats():
    payload = {
        "data": {
            "tweet": {
                "id": "2",
                "text": "loop",
                "author": {"screen_name": "author"},
                "media": {
                    "all": [
                        {"type": "photo", "url": "https://pbs.twimg.com/a.jpg"},
                        {
                            "id": "gif-1",
                            "type": "gif",
                            "duration": 1.5,
                            "formats": [
                                {"url": "https://video.twimg.com/loop.webm", "container": "webm", "codec": "vp9"},
                                {"url": "https://video.twimg.com/640x360/loop.mp4", "container": "mp4", "codec": "h264"},
                            ],
                        },
                    ]
                },
            }
        }
    }
    result = parse_fx_payload(payload, "2")
    assert len(result.videos) == 1
    assert result.videos[0].animated_gif is True
    assert [item.container for item in result.videos[0].variants] == ["mp4", "webm"]


def test_fxembed_uses_fixed_endpoint_and_retries_at_most_twice():
    payload = json.loads(FIXTURE.read_text(encoding="utf-8"))
    client = FakeClient([response(503, {"message": "busy"}), response(200, payload)])
    provider = FxTwitterProvider(client=client)
    result = provider.parse("1234567890123456789", trace_id="trace-fx")
    assert result.videos
    assert len(client.calls) == 2
    assert client.calls[0][0] == FXTWITTER_STATUS_ENDPOINT.format(
        post_id="1234567890123456789"
    )
    assert client.calls[0][1]["headers"]["Accept"] == "application/json"


def test_fxembed_404_keeps_real_status_and_is_not_post_not_found():
    client = FakeClient([response(404, text='{"code":404,"message":"NOT_FOUND"}')])
    provider = FxTwitterProvider(client=client)
    with pytest.raises(TwitterProviderFailure) as raised:
        provider.parse("1", trace_id="trace-404")
    assert raised.value.code == "FXTWITTER_HTTP_404"
    assert raised.value.status_code == 404
    assert "NOT_FOUND" in raised.value.detail
    assert len(client.calls) == 1


def test_fxembed_rejects_unsupported_media_containers():
    result = parse_fx_payload(
        {
            "tweet": {
                "id": "3",
                "media": {
                    "videos": [
                        {
                            "type": "video",
                            "formats": [
                                {"url": "https://video.twimg.com/video.mov", "container": "mov"},
                                {"url": "blob:https://x.com/id", "container": "mp4"},
                            ],
                        }
                    ]
                },
            }
        },
        "3",
    )
    assert result.videos == []
