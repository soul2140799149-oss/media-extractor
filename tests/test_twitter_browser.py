from __future__ import annotations

import pytest

from app import create_app
from parsers.twitter_models import TwitterResult, TwitterVariant, TwitterVideo
from services.twitter_browser import TwitterPlaywrightProvider
from services.twitter_chain import TwitterProviderChain
from services.twitter_provider_base import TwitterProviderFailure


class FakeGraphQLResponse:
    url = "https://x.com/i/api/graphql/id/TweetResultByRestId"
    status = 200

    def json(self):
        return {
            "data": {
                "tweetResult": {
                    "result": {
                        "legacy": {
                            "full_text": "browser title",
                            "extended_entities": {
                                "media": [
                                    {
                                        "media_url_https": "https://pbs.twimg.com/poster.jpg",
                                        "video_info": {
                                            "duration_millis": 2500,
                                            "variants": [
                                                {
                                                    "content_type": "video/mp4",
                                                    "bitrate": 2176000,
                                                    "url": "https://video.twimg.com/1280x720/video.mp4?tag=12",
                                                },
                                                {
                                                    "content_type": "application/x-mpegURL",
                                                    "url": "https://video.twimg.com/master.m3u8?tag=12",
                                                },
                                            ],
                                        },
                                    }
                                ]
                            },
                        }
                    }
                }
            }
        }


class FakeRequest:
    def __init__(self, url):
        self.url = url


class FakeLocator:
    @property
    def first(self):
        return self

    def count(self):
        return 0

    def is_visible(self):
        return False


class FakePage:
    def __init__(self, fail=False):
        self.handlers = {}
        self.fail = fail
        self.closed = False

    def on(self, name, callback):
        self.handlers[name] = callback

    def goto(self, *args, **kwargs):
        if self.fail:
            raise RuntimeError("page navigation failed")
        self.handlers["response"](FakeGraphQLResponse())
        self.handlers["request"](
            FakeRequest("https://video.twimg.com/1280x720/video.mp4?tag=99")
        )
        self.handlers["request"](FakeRequest("https://example.com/not-twitter.mp4"))

    def wait_for_timeout(self, milliseconds):
        pass

    def locator(self, selector):
        return FakeLocator()

    def evaluate(self, script):
        return {
            "videos": [
                {"url": "blob:https://x.com/blob", "source": "dom_video"},
                {"url": "https://video.twimg.com/640x360/video.webm", "source": "dom_source"},
                {"url": "https://video.twimg.com/master.m3u8?tag=99", "source": "html_scan"},
            ],
            "poster": "https://pbs.twimg.com/dom-poster.jpg",
        }

    def close(self):
        self.closed = True


class FakeContext:
    def __init__(self, page):
        self.page = page
        self.closed = False

    def new_page(self):
        return self.page

    def close(self):
        self.closed = True


class FakeBrowser:
    def __init__(self, fail=False):
        self.fail = fail
        self.contexts = []
        self.closed = False

    def is_connected(self):
        return not self.closed

    def new_context(self, **kwargs):
        context = FakeContext(FakePage(self.fail))
        self.contexts.append(context)
        return context

    def close(self):
        self.closed = True


def test_playwright_captures_graphql_network_dom_and_reuses_shared_browser():
    browser = FakeBrowser()
    factory_calls = []

    def factory(proxy_url):
        factory_calls.append(proxy_url)
        return browser

    provider = TwitterPlaywrightProvider(
        proxy_url="http://127.0.0.1:7890",
        browser_factory=factory,
    )
    first = provider.parse("1", "https://x.com/user/status/1", "browser-1")
    second = provider.parse("1", "https://x.com/user/status/1", "browser-2")
    assert first.provider == second.provider == "playwright"
    assert first.title == "browser title"
    assert first.videos[0].duration == 2.5
    assert [variant.container for variant in first.videos[0].variants] == ["mp4", "webm", "m3u8"]
    assert len(first.videos[0].variants) == 3
    assert all(not item.url.startswith("blob:") for item in first.videos[0].variants)
    assert factory_calls == ["http://127.0.0.1:7890"]
    assert len(browser.contexts) == 2
    assert all(context.closed and context.page.closed for context in browser.contexts)
    provider.close()
    assert browser.closed is True


def test_playwright_failure_has_stable_code_and_actual_error():
    browser = FakeBrowser(fail=True)
    provider = TwitterPlaywrightProvider(browser_factory=lambda proxy: browser)
    with pytest.raises(TwitterProviderFailure) as raised:
        provider.parse("1", "https://x.com/user/status/1", "browser-fail")
    assert raised.value.code == "TWITTER_BROWSER_FAILED"
    assert "page navigation failed" in raised.value.detail
    provider.close()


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


def success(provider):
    return TwitterResult(
        post_id="1",
        title="ok",
        description="",
        author=None,
        videos=[TwitterVideo(variants=[TwitterVariant("https://video.twimg.com/a.mp4", "mp4", "h264")])],
        provider=provider,
    )


def failed(name, code):
    return TwitterProviderFailure(code, "failed", provider=name, detail=f"{name} real error")


def test_three_layer_chain_reaches_playwright_only_after_first_two_fail():
    providers = [
        StubProvider("syndication", failed("syndication", "TWITTER_SYNDICATION_FAILED")),
        StubProvider("fxtwitter", failed("fxtwitter", "TWITTER_FXTWITTER_FAILED")),
        StubProvider("playwright", success("playwright")),
    ]
    result = TwitterProviderChain(providers).parse("1", trace_id="three-layer")
    assert result.provider == "playwright"
    assert [provider.calls for provider in providers] == [1, 1, 1]


def test_three_layer_chain_all_failed_message_contains_trace_id():
    providers = [
        StubProvider("syndication", failed("syndication", "TWITTER_SYNDICATION_FAILED")),
        StubProvider("fxtwitter", failed("fxtwitter", "TWITTER_FXTWITTER_FAILED")),
        StubProvider("playwright", failed("playwright", "TWITTER_BROWSER_FAILED")),
    ]
    with pytest.raises(TwitterProviderFailure) as raised:
        TwitterProviderChain(providers).parse("1", trace_id="trace-three")
    assert raised.value.code == "TWITTER_ALL_PROVIDERS_FAILED"
    assert str(raised.value) == "三个解析方式都没有找到视频。错误编号：trace-three"


def test_three_layer_failure_reaches_api_with_same_trace_id(public_dns):
    providers = [
        StubProvider("syndication", failed("syndication", "TWITTER_SYNDICATION_FAILED")),
        StubProvider("fxtwitter", failed("fxtwitter", "TWITTER_FXTWITTER_FAILED")),
        StubProvider("playwright", failed("playwright", "TWITTER_BROWSER_FAILED")),
    ]
    app = create_app({"TESTING": True, "TWITTER_PROVIDER_CHAIN": TwitterProviderChain(providers)})
    response = app.test_client().post(
        "/api/parse",
        json={"text": "https://x.com/example/status/1"},
    )
    payload = response.get_json()
    assert response.status_code == 502
    assert payload["error_code"] == "TWITTER_ALL_PROVIDERS_FAILED"
    assert payload["trace_id"] in payload["error"]
    assert "帖子不存在" not in payload["error"]
    assert [provider.calls for provider in providers] == [1, 1, 1]
