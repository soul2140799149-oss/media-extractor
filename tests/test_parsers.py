from __future__ import annotations

from pathlib import Path

import pytest

from parsers import DouyinParser, ParseError, XiaohongshuParser
from parsers.base import decode_url, deduplicate_urls
from services.http_client import PageResponse


FIXTURES = Path(__file__).parent / "fixtures"


class FixtureClient:
    def __init__(self, filename: str):
        self.filename = filename

    def fetch_page(self, url: str, referer: str | None = None) -> PageResponse:
        body = (FIXTURES / self.filename).read_bytes()
        return PageResponse(url=url, body=body, content_type="text/html; charset=utf-8")


def test_douyin_gallery_positions_are_preserved_even_when_urls_repeat():
    result = DouyinParser(FixtureClient("douyin.html")).parse("https://v.douyin.com/abc/")
    assert result.title == "测试图文"
    assert result.images == [
        "https://p3.douyinpic.com/a.jpg",
        "https://p3.douyinpic.com/a.jpg",
        "https://p3.douyinpic.com/b.jpg",
    ]
    assert result.content_type == "image"


def test_xiaohongshu_initial_state_fixture():
    result = XiaohongshuParser(FixtureClient("xiaohongshu.html")).parse("https://xhslink.com/a")
    assert result.title == "本地夹具\n不访问真实平台"
    assert result.images == [
        "https://sns-webpic-qc.xhscdn.com/one.webp",
        "https://sns-webpic-qc.xhscdn.com/two.webp",
    ]


@pytest.mark.parametrize(
    ("url", "note_id"),
    [
        ("https://www.xiaohongshu.com/explore/abc", "abc"),
        ("https://www.xiaohongshu.com/discovery/item/abc", "abc"),
        ("https://www.xiaohongshu.com/note/abc", "abc"),
        ("https://www.xiaohongshu.com/user/profile/user-id/abc", "abc"),
        ("https://www.rednote.com/explore/abc", "abc"),
        ("https://www.rednote.com/discovery/item/abc", "abc"),
    ],
)
def test_xiaohongshu_note_id_paths(url, note_id):
    assert XiaohongshuParser.note_id_from_url(url) == note_id


def test_xiaohongshu_note_data_state_path_is_supported():
    state = {
        "noteData": {
            "data": {
                "noteData": {
                    "noteId": "wanted",
                    "title": "noteData path",
                    "imageList": [{"urlDefault": "https://sns-webpic-qc.xhscdn.com/a.webp"}],
                }
            }
        }
    }
    html = f"<script>window.__INITIAL_STATE__={__import__('json').dumps(state)}</script>"

    class NoteDataClient:
        def fetch_page(self, url, referer=None):
            return PageResponse(
                "https://www.rednote.com/note/wanted",
                html.encode(),
                "text/html; charset=utf-8",
            )

    result = XiaohongshuParser(NoteDataClient()).parse("https://www.rednote.com/note/wanted")
    assert result.title == "noteData path"
    assert len(result.image_assets) == 1


def test_xiaohongshu_expired_shortlink_does_not_become_note_id_error():
    class HomeRedirectClient:
        def fetch_page(self, url, referer=None):
            return PageResponse(
                "https://www.xiaohongshu.com/",
                b"<html></html>",
                "text/html; charset=utf-8",
            )

    with pytest.raises(ParseError) as caught:
        XiaohongshuParser(HomeRedirectClient()).parse("https://xhslink.com/o/expired")

    assert caught.value.code == "XHS_SHORTLINK_RESOLVE_FAILED"


def test_unparseable_page_returns_clear_failure(tmp_path):
    empty = tmp_path / "empty.html"
    empty.write_text("<html><head><title>nothing</title></head><body></body></html>", encoding="utf-8")

    class EmptyClient:
        def fetch_page(self, url, referer=None):
            return PageResponse(url=url, body=empty.read_bytes(), content_type="text/html; charset=utf-8")

    with pytest.raises(ParseError, match="没有可靠解析到"):
        DouyinParser(EmptyClient()).parse("https://v.douyin.com/no-media/")


def test_signed_url_encoding_and_distinct_query_parameters_are_preserved():
    first = "https://sns-webpic-qc.xhscdn.com/a.jpg?sign=a%2Fb&amp;size=1080"
    second = "https://sns-webpic-qc.xhscdn.com/a.jpg?sign=a%2Fb&amp;size=720"
    assert decode_url(first) == "https://sns-webpic-qc.xhscdn.com/a.jpg?sign=a%2Fb&size=1080"
    assert deduplicate_urls([first, second, first]) == [
        "https://sns-webpic-qc.xhscdn.com/a.jpg?sign=a%2Fb&size=1080",
        "https://sns-webpic-qc.xhscdn.com/a.jpg?sign=a%2Fb&size=720",
    ]
