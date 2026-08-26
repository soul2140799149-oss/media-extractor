from __future__ import annotations

import pytest

from utils.url_utils import (
    URLValidationError,
    extract_first_url,
    identify_platform,
    normalize_twitter_status_url,
    validate_url,
    xiaohongshu_redirect_path_target,
)


def test_extract_url_from_full_share_text():
    text = "8.71 还是发出来了 https://v.douyin.com/PVbEzog8jcw/ 复制此链接"
    assert extract_first_url(text) == "https://v.douyin.com/PVbEzog8jcw/"


def test_extract_prefers_supported_url_and_strips_chinese_and_quote_punctuation():
    text = (
        "说明 https://example.com/help 然后看小红书 "
        "https://www.xhslink.com/o/AbC123，。】）》\""
    )
    assert extract_first_url(text) == "https://www.xhslink.com/o/AbC123"


def test_xhslink_cn_share_text_is_extracted_and_identified_as_xiaohongshu():
    text = "糟糕.ᐟ.ᐟ被白到了 http://xhslink.cn/o/AQGa4zvC5pq"
    url = extract_first_url(text)

    assert url == "http://xhslink.cn/o/AQGa4zvC5pq"
    assert identify_platform(url) == "xiaohongshu"
    assert validate_url(url, resolve_dns=False) == url


def test_xhslink_cn_share_text_allows_title_emoji_and_newlines():
    text = "今日分享✨\n糟糕.ᐟ.ᐟ被白到了\nhttp://xhslink.cn/o/AQGa4zvC5pq\n复制后打开"
    assert extract_first_url(text) == "http://xhslink.cn/o/AQGa4zvC5pq"


@pytest.mark.parametrize(
    ("url", "platform"),
    [
        ("https://v.douyin.com/abc/", "douyin"),
        ("https://www.douyin.com/video/1", "douyin"),
        ("https://xhslink.com/a", "xiaohongshu"),
        ("https://xhslink.com/code", "xiaohongshu"),
        ("https://xhslink.com/o/code", "xiaohongshu"),
        ("https://www.xhslink.com/o/code", "xiaohongshu"),
        ("http://xhslink.cn/o/code", "xiaohongshu"),
        ("https://www.xhslink.cn/o/code", "xiaohongshu"),
        ("https://www.xiaohongshu.com/explore/1", "xiaohongshu"),
        ("https://www.xiaohongshu.com/discovery/item/1", "xiaohongshu"),
        ("https://www.xiaohongshu.com/note/1", "xiaohongshu"),
        ("https://www.xiaohongshu.com/user/profile/user/1", "xiaohongshu"),
        ("https://www.rednote.com/explore/1", "xiaohongshu"),
        ("https://rednote.com/discovery/item/1", "xiaohongshu"),
        ("https://x.com/example/status/1234567890123456789?s=20", "twitter"),
        ("https://twitter.com/example/status/1234567890123456789", "twitter"),
        ("https://mobile.twitter.com/example/status/1234567890123456789", "twitter"),
    ],
)
def test_supported_domain_identification(url, platform):
    assert identify_platform(url) == platform


def test_illegal_domain_is_rejected():
    with pytest.raises(URLValidationError, match="只支持"):
        identify_platform("https://example.com/watch/1")
    with pytest.raises(URLValidationError, match="支持列表"):
        validate_url("https://evil.example/watch/1", resolve_dns=False)


def test_private_ip_from_dns_is_rejected(monkeypatch):
    monkeypatch.setattr(
        "socket.getaddrinfo",
        lambda host, port, **kwargs: [(2, 1, 6, "", ("192.168.1.20", port))],
    )
    with pytest.raises(URLValidationError, match="私网"):
        validate_url("https://v.douyin.com/abc/")


def test_lookalike_domain_is_rejected():
    with pytest.raises(URLValidationError):
        validate_url("https://douyin.com.attacker.example/a", resolve_dns=False)


@pytest.mark.parametrize(
    "url",
    [
        "https://evilxiaohongshu.com/explore/1",
        "https://xiaohongshu.com.evil.example/explore/1",
        "https://rednote.com.evil.example/explore/1",
        "https://xhslink.cn.evil.example/o/1",
    ],
)
def test_xiaohongshu_lookalike_domains_are_rejected(url):
    with pytest.raises(URLValidationError):
        validate_url(url, resolve_dns=False)


def test_xiaohongshu_redirect_path_is_decoded_twice_and_keeps_token():
    encoded = (
        "https%253A%252F%252Fwww.rednote.com%252Fexplore%252Fabc123"
        "%253Fxsec_token%253Dsigned%2526xsec_source%253Dapp_share"
    )
    redirect = f"https://www.xiaohongshu.com/404?redirectPath={encoded}"
    target = xiaohongshu_redirect_path_target(redirect)
    assert target == (
        "https://www.rednote.com/explore/abc123"
        "?xsec_token=signed&xsec_source=app_share"
    )


@pytest.mark.parametrize("token_key", ["xsec_token", "XSEC_TOKEN"])
def test_xiaohongshu_hash_security_token_is_promoted_to_query(token_key):
    url = f"https://www.rednote.com/explore/abc#section?{token_key}=signed-value"
    normalized = validate_url(url, resolve_dns=False)
    assert normalized == f"https://www.rednote.com/explore/abc?{token_key}=signed-value"


def test_xiaohongshu_non_http_scheme_is_rejected():
    with pytest.raises(URLValidationError, match="http"):
        validate_url("ftp://www.rednote.com/explore/abc", resolve_dns=False)


def test_xiaohongshu_official_cdn_is_allowed_but_cross_platform_is_not(public_dns):
    url = "http://sns-webpic-qc.xhscdn.com/path/image.jpg?sign=a%2Fb&x=1"
    assert validate_url(url, purpose="media", platform="xiaohongshu") == url
    with pytest.raises(URLValidationError, match="官方 CDN"):
        validate_url(url, purpose="media", platform="douyin", resolve_dns=False)

    rednote_url = "https://sns-img-bd.rednotecdn.com/path/image.jpg"
    assert validate_url(rednote_url, purpose="media", platform="xiaohongshu") == rednote_url


def test_non_whitelist_media_domain_stays_blocked():
    with pytest.raises(URLValidationError, match="官方 CDN"):
        validate_url(
            "https://images.attacker.example/a.jpg",
            purpose="media",
            platform="xiaohongshu",
            resolve_dns=False,
        )


def test_twitter_full_share_text_and_canonical_status_url(public_dns):
    text = "看看这个 https://twitter.com/example/status/1234567890123456789?s=20 转发"
    url = extract_first_url(text)
    assert validate_url(url, purpose="page") == url
    assert normalize_twitter_status_url(url) == "https://x.com/example/status/1234567890123456789"


@pytest.mark.parametrize(
    "url",
    [
        "https://x.com/example",
        "https://x.com/search?q=video",
        "https://x.com/messages/1",
        "https://x.com/example/status/not-a-number",
        "https://x.com.evil.example/example/status/123",
    ],
)
def test_twitter_non_status_and_lookalike_urls_are_rejected(url):
    with pytest.raises(URLValidationError):
        validate_url(url, purpose="page", resolve_dns=False)


@pytest.mark.parametrize(
    "url",
    [
        "https://video.twimg.com/ext_tw_video/123/video.mp4",
        "https://pbs.twimg.com/media/cover.jpg",
    ],
)
def test_twitter_official_media_hosts_are_allowed(url, public_dns):
    assert validate_url(url, purpose="media", platform="twitter") == url


@pytest.mark.parametrize(
    "url",
    [
        "https://v3.zjcdn.com/video/tos/path",
        "https://v9.douyinvod.com/video/tos/path",
        "https://v1.idouyinvod.com/video/tos/path",
        "https://v1.douyincdn.com/video/tos/path",
        "https://aweme.snssdk.com/aweme/v1/play/?video_id=abc",
    ],
)
def test_observed_douyin_video_roots_are_allowed(url, public_dns):
    assert validate_url(url, purpose="media", platform="douyin") == url


@pytest.mark.parametrize(
    "url",
    [
        "https://evilzjcdn.com/video",
        "https://zjcdn.com.attacker.example/video",
        "https://api.bytedance.com/video",
        "https://user:pass@v3.zjcdn.com/video",
        "https://v3.zjcdn.com:444/video",
    ],
)
def test_douyin_lookalikes_broad_bytedance_and_unsafe_authority_are_rejected(url):
    with pytest.raises(URLValidationError):
        validate_url(url, purpose="media", platform="douyin", resolve_dns=False)
