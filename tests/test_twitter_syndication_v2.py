from __future__ import annotations

import httpx
import pytest

from parsers.twitter_models import TwitterResult, TwitterVariant, TwitterVideo
from services.twitter_chain import TwitterProviderChain
from services.twitter_provider_base import TwitterProviderFailure
from services.twitter_syndication import (
    SYNDICATION_ENDPOINT,
    TwitterSyndicationProvider,
    extract_twitter_post_id,
    parse_syndication_payload,
    syndication_token,
)


class FakeClient:
    def __init__(self, responses):
        self.responses = list(responses)
        self.calls = []

    def get(self, url, **kwargs):
        self.calls.append((url, kwargs))
        return self.responses.pop(0)

    def close(self):
        pass


def response(status, payload):
    return httpx.Response(
        status,
        json=payload,
        request=httpx.Request("GET", SYNDICATION_ENDPOINT),
    )


def syndication_payload():
    variants = [
        {"content_type": "application/x-mpegURL", "url": "https://video.twimg.com/stream.m3u8"},
        {"content_type": "video/mp4", "bitrate": 256000, "url": "https://video.twimg.com/480x270/a.mp4?tag=12"},
        {"content_type": "video/mp4", "bitrate": 2176000, "url": "https://video.twimg.com/1280x720/b.mp4?tag=12"},
    ]
    return {
        "id_str": "1841206275088290279",
        "text": "top post",
        "user": {"name": "Author", "screen_name": "author"},
        "mediaDetails": [
            {
                "id_str": "video-1",
                "type": "video",
                "media_url_https": "https://pbs.twimg.com/poster.jpg",
                "video_info": {"duration_millis": 29626, "variants": variants},
            },
            {"id_str": "photo-1", "type": "photo", "media_url_https": "https://pbs.twimg.com/photo.jpg"},
        ],
        "quoted_tweet": {
            "text": "quoted",
            "mediaDetails": [
                {
                    "id_str": "gif-1",
                    "type": "animated_gif",
                    "media_url_https": "https://pbs.twimg.com/gif.jpg",
                    "video_info": {
                        "variants": [
                            {"content_type": "video/mp4", "url": "https://video.twimg.com/640x360/loop.mp4"}
                        ]
                    },
                }
            ],
        },
    }


def test_syndication_token_and_status_id_match_upstream_formula():
    assert syndication_token("1964084223871971826") == "4recoxg3yfh"
    assert extract_twitter_post_id("https://x.com/user/status/1841206275088290279?s=20") == "1841206275088290279"
    assert extract_twitter_post_id("https://example.com/status/1") is None


def test_syndication_parses_top_quote_gif_all_mp4_bitrates_and_photo_orig():
    result = parse_syndication_payload(syndication_payload(), "1841206275088290279")
    assert result.provider == "syndication"
    assert result.author == "Author"
    assert len(result.videos) == 2
    assert result.videos[0].variants[0].height == 720
    assert len(result.videos[0].variants) == 2
    assert result.videos[1].animated_gif is True
    assert result.images == ["https://pbs.twimg.com/photo.jpg?format=jpg&name=orig"]


def test_syndication_legacy_video_field_is_supported():
    result = parse_syndication_payload(
        {
            "text": "legacy",
            "video": {
                "poster": "https://pbs.twimg.com/poster.jpg",
                "durationMs": 1000,
                "videoId": {"id": "v1"},
                "variants": [
                    {"type": "application/x-mpegURL", "src": "https://video.twimg.com/a.m3u8"},
                    {"type": "video/mp4", "src": "https://video.twimg.com/640x360/a.mp4"},
                ],
            },
        },
        "1",
    )
    assert len(result.videos) == 1
    assert result.videos[0].id == "v1"
    assert result.videos[0].duration == 1.0
    assert len(result.videos[0].variants) == 1


def test_syndication_request_uses_real_computed_token():
    payload = syndication_payload()
    client = FakeClient([response(200, payload)])
    provider = TwitterSyndicationProvider(client=client)
    result = provider.parse("1841206275088290279", trace_id="trace-syndication")
    assert result.videos
    assert client.calls[0][0] == SYNDICATION_ENDPOINT
    assert client.calls[0][1]["params"] == {
        "id": "1841206275088290279",
        "token": syndication_token("1841206275088290279"),
    }


class StubProvider:
    def __init__(self, name, outcome):
        self.name = name
        self.outcome = outcome
        self.calls = 0

    def parse(self, post_id, canonical_url="", trace_id="unknown"):
        self.calls += 1
        if isinstance(self.outcome, Exception):
            raise self.outcome
        return self.outcome


def result(provider):
    return TwitterResult(
        post_id="1",
        title="video",
        description="",
        author=None,
        videos=[TwitterVideo(variants=[TwitterVariant("https://video.twimg.com/a.mp4", "mp4", "h264")])],
        provider=provider,
    )


def test_chain_stops_at_syndication_before_fxtwitter():
    syndication = StubProvider("syndication", result("syndication"))
    fxtwitter = StubProvider("fxtwitter", result("fxtwitter"))
    actual = TwitterProviderChain([syndication, fxtwitter]).parse("1", trace_id="chain-1")
    assert actual.provider == "syndication"
    assert syndication.calls == 1
    assert fxtwitter.calls == 0


def test_chain_falls_back_from_syndication_to_fxtwitter():
    syndication = StubProvider(
        "syndication",
        TwitterProviderFailure(
            "TWITTER_SYNDICATION_FAILED", "failed", provider="syndication", detail="HTTP 503"
        ),
    )
    fxtwitter = StubProvider("fxtwitter", result("fxtwitter"))
    actual = TwitterProviderChain([syndication, fxtwitter]).parse("1", trace_id="chain-2")
    assert actual.provider == "fxtwitter"
    assert syndication.calls == fxtwitter.calls == 1


def test_chain_all_failed_preserves_trace_id():
    providers = [
        StubProvider(
            name,
            TwitterProviderFailure(code, "failed", provider=name, detail="actual upstream error"),
        )
        for name, code in (
            ("syndication", "TWITTER_SYNDICATION_FAILED"),
            ("fxtwitter", "TWITTER_FXTWITTER_FAILED"),
        )
    ]
    with pytest.raises(TwitterProviderFailure) as raised:
        TwitterProviderChain(providers).parse("1", trace_id="trace-all")
    assert raised.value.code == "TWITTER_ALL_PROVIDERS_FAILED"
    assert "trace-all" in str(raised.value)

