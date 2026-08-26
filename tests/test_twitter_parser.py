from __future__ import annotations

import json
from pathlib import Path

import pytest

from app import create_app
from parsers import ParseError, TwitterParser
from services.twitter_provider_base import TwitterProviderFailure


FIXTURES = Path(__file__).parent / "fixtures" / "twitter"


class FixtureSource:
    def __init__(self, filename: str):
        self.filename = filename
        self.urls: list[str] = []

    def parse(self, post_id: str, canonical_url: str, trace_id: str):
        self.urls.append(canonical_url)
        return json.loads((FIXTURES / self.filename).read_text(encoding="utf-8"))


@pytest.mark.parametrize(
    ("filename", "count"),
    [
        ("single_video.json", 1),
        ("multi_video.json", 2),
        ("quoted_video.json", 1),
        ("hls_only.json", 1),
    ],
)
def test_twitter_parser_supports_single_multi_quoted_and_hls(filename, count):
    source = FixtureSource(filename)
    result = TwitterParser(source).parse("https://twitter.com/example/status/1234567890123456789?s=20")
    assert result.platform == "twitter"
    assert result.content_type == "video"
    assert len(result.video_assets) == count
    assert source.urls == ["https://x.com/example/status/1234567890123456789"]


def test_twitter_parser_prefers_highest_complete_mp4_and_filters_video_only():
    result = TwitterParser(FixtureSource("single_video.json")).parse(
        "https://x.com/example/status/1234567890123456789"
    )
    asset = result.video_assets[0]
    assert asset.candidates[0].height == 1080
    assert asset.candidates[0].protocol == "https"
    assert asset.formats[0].label == "1080p · MP4 · H.264 · 4.2 Mbps"
    assert all("video-only" not in candidate.url for candidate in asset.candidates)
    assert asset.candidates[-1].protocol == "hls"


def test_twitter_animated_gif_remains_looping_mp4():
    result = TwitterParser(FixtureSource("animated_gif.json")).parse(
        "https://x.com/example/status/3234567890123456789"
    )
    asset = result.video_assets[0]
    assert asset.animated_gif is True
    assert asset.candidates[0].extension == "mp4"
    assert asset.candidates[0].has_audio_track is False


def test_twitter_tagged_mp4_keeps_original_then_only_removes_tag():
    class TaggedSource:
        def parse(self, post_id, canonical_url, trace_id):
            return {
                "id": "1",
                "formats": [{
                    "format_id": "720",
                    "url": "https://video.twimg.com/ext_tw_video/1/720.mp4?tag=12&token=keep%2Fme",
                    "ext": "mp4",
                    "protocol": "https",
                    "height": 720,
                    "vcodec": "h264",
                    "acodec": "aac",
                }],
            }

    result = TwitterParser(TaggedSource()).parse("https://x.com/example/status/1")
    urls = [candidate.url for candidate in result.video_assets[0].candidates]
    assert urls[0].endswith("?tag=12&token=keep%2Fme")
    assert urls[1].endswith("?token=keep%2Fme")
    assert "tag=" not in urls[1]


def test_twitter_image_only_or_empty_formats_returns_stable_error():
    with pytest.raises(ParseError) as raised:
        TwitterParser(FixtureSource("unavailable.json")).parse(
            "https://x.com/example/status/6234567890123456789"
        )
    assert raised.value.code == "TWITTER_NO_VIDEO"


def test_twitter_provider_failure_is_sanitized_to_parse_error():
    class FailedSource:
        def parse(self, post_id, canonical_url, trace_id):
            raise TwitterProviderFailure(
                "TWITTER_RATE_LIMITED",
                "X/Twitter 暂时限流，请稍后再试。",
                provider="test",
                retryable=True,
            )

    with pytest.raises(ParseError) as raised:
        TwitterParser(FailedSource()).parse("https://x.com/example/status/1")
    assert raised.value.code == "TWITTER_RATE_LIMITED"
    assert raised.value.retryable is True


def test_twitter_api_returns_backward_compatible_video_and_multi_video_array(public_dns):
    source = FixtureSource("multi_video.json")
    app = create_app({"TESTING": True, "TWITTER_PROVIDER_CHAIN": source})
    response = app.test_client().post(
        "/api/parse",
        json={"text": "分享 https://x.com/example/status/2234567890123456789?s=20"},
    )
    payload = response.get_json()
    assert response.status_code == 200
    assert payload["platform"] == "twitter"
    assert payload["content_id"] == "2234567890123456789"
    assert len(payload["videos"]) == 2
    assert payload["video"] == payload["videos"][0]
    assert payload["videos"][0]["formats"][0]["protocol"] == "https"
    assert payload["videos"][0]["proxy_url"].startswith("/api/media/video?token=")


def test_twitter_api_returns_stable_rate_limit_error(public_dns):
    class FailedSource:
        def parse(self, post_id, canonical_url, trace_id):
            raise TwitterProviderFailure(
                "TWITTER_RATE_LIMITED",
                "X/Twitter 暂时限流，请稍后再试。",
                provider="test",
                retryable=True,
            )

    app = create_app({"TESTING": True, "TWITTER_PROVIDER_CHAIN": FailedSource()})
    response = app.test_client().post(
        "/api/parse", json={"text": "https://x.com/example/status/1234567890123456789"}
    )
    assert response.status_code == 429
    assert response.get_json()["error_code"] == "TWITTER_RATE_LIMITED"
    assert response.get_json()["retryable"] is True
    assert response.get_json()["trace_id"]
