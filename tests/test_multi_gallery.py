import json
from urllib.parse import quote

import pytest

from parsers import DouyinParser, ParseError, XiaohongshuParser
from services.http_client import PageResponse


class HTMLClient:
    def __init__(self, html: str, final_url: str):
        self.html = html
        self.final_url = final_url

    def fetch_page(self, url, referer=None):
        return PageResponse(self.final_url, self.html.encode(), "text/html; charset=utf-8")


def douyin_html(aweme):
    return f'<script id="RENDER_DATA">{quote(json.dumps({"aweme_detail": aweme}))}</script>'


def test_douyin_router_data_is_parsed_from_observed_share_note_entry():
    aweme = {
        "aweme_id": "7658947007893963685",
        "desc": "router gallery",
        "images": [
            {"uri": str(index), "url_list": [f"https://p3.douyinpic.com/{index}"]}
            for index in range(4)
        ],
    }
    state = {"loaderData": {"note_(id)/page": {"videoInfoRes": {"item_list": [aweme]}}}}
    html = f"<script>window._ROUTER_DATA = {json.dumps(state)}</script>"
    result = DouyinParser(HTMLClient(html, "https://www.iesdouyin.com/share/note/7658947007893963685/")).parse("x")
    assert len(result.image_assets) == 4
    assert result.title == "router gallery"


def test_content_ids_are_read_from_modal_aweme_and_note_query_parameters():
    assert DouyinParser._work_id("https://www.douyin.com/?modal_id=123456") == "123456"
    assert DouyinParser._work_id("https://www.douyin.com/?aweme_id=654321") == "654321"
    assert XiaohongshuParser.note_id_from_url(
        "https://www.xiaohongshu.com/page?noteId=note-query"
    ) == "note-query"


def test_douyin_slides_shell_refetches_observed_official_note_route():
    aweme = {"aweme_id": "123456", "images": [{"url_list": ["https://p3.douyinpic.com/full"]}]}
    state = {"loaderData": {"note_(id)/page": {"videoInfoRes": {"item_list": [aweme]}}}}

    class SequentialClient:
        def __init__(self):
            self.urls = []

        def fetch_page(self, url, referer=None):
            self.urls.append(url)
            if len(self.urls) == 1:
                return PageResponse("https://www.iesdouyin.com/share/slides/123456/", b"<html></html>", "text/html")
            body = f"<script>window._ROUTER_DATA = {json.dumps(state)}</script>".encode()
            return PageResponse(url, body, "text/html")

    client = SequentialClient()
    result = DouyinParser(client).parse("https://v.douyin.com/sample/")
    assert client.urls[1] == "https://www.iesdouyin.com/share/note/123456/"
    assert result.images == ["https://p3.douyinpic.com/full"]


@pytest.mark.parametrize(
    "path",
    ["images", "image_list", "image_post_info.images", "image_post_info.image_list"],
)
def test_douyin_all_supported_gallery_paths_return_every_item(path):
    gallery = [
        {"resource_id": "one", "url_list": ["https://p3.douyinpic.com/1"]},
        {"resource_id": "two", "url_list": ["https://p3.douyinpic.com/2"]},
        {"resource_id": "three", "url_list": ["https://p3.douyinpic.com/3"]},
    ]
    aweme = {"aweme_id": "123", "desc": "three"}
    if "." in path:
        _, child = path.split(".")
        aweme["image_post_info"] = {child: gallery}
    else:
        aweme[path] = gallery
    result = DouyinParser(HTMLClient(douyin_html(aweme), "https://www.douyin.com/note/123")).parse("x")
    assert result.images == [f"https://p3.douyinpic.com/{n}" for n in (1, 2, 3)]
    assert len(result.image_assets) == 3


def test_douyin_selects_gallery_with_more_valid_assets():
    aweme = {
        "aweme_id": "123",
        "images": [{"url_list": ["https://p3.douyinpic.com/cover"]}],
        "image_post_info": {
            "images": [
                {"resource_id": "1", "url_list": ["https://p3.douyinpic.com/1"]},
                {"resource_id": "2", "url_list": ["https://p3.douyinpic.com/2"]},
            ]
        },
    }
    result = DouyinParser(HTMLClient(douyin_html(aweme), "https://www.douyin.com/note/123")).parse("x")
    assert result.images == ["https://p3.douyinpic.com/1", "https://p3.douyinpic.com/2"]
    assert all(asset.source_array.endswith("image_post_info.images") for asset in result.image_assets)


def test_douyin_aligned_arrays_merge_candidates_without_doubling_assets():
    aweme = {
        "aweme_id": "123",
        "images": [{"resource_id": "same", "display_image": {"url_list": ["https://p3.douyinpic.com/display"]}}],
        "image_post_info": {
            "images": [{"resource_id": "same", "origin_image": {"url_list": ["https://p9.douyinpic.com/origin"]}}]
        },
    }
    result = DouyinParser(HTMLClient(douyin_html(aweme), "https://www.douyin.com/note/123")).parse("x")
    assert len(result.image_assets) == 1
    assert [candidate.source_field for candidate in result.image_assets[0].candidates] == ["origin_image", "display_image"]


def test_douyin_candidate_priorities_and_live_photo_are_separate():
    aweme = {
        "aweme_id": "123",
        "aweme_type": 999,
        "images": [{
            "owner_watermark_image": {"url_list": ["https://p3.douyinpic.com/watermarked"]},
            "display_image": {"url_list": ["https://p3.douyinpic.com/display"]},
            "origin_image": {"url_list": ["https://p3.douyinpic.com/origin"]},
            "watermark_free_download_url_list": ["https://p3.douyinpic.com/free"],
            "video": {"play_addr": {"url_list": ["https://v3.douyinvod.com/live.mp4"]}},
        }],
    }
    result = DouyinParser(HTMLClient(douyin_html(aweme), "https://www.douyin.com/note/123")).parse("x")
    asset = result.image_assets[0]
    assert [candidate.source_field for candidate in asset.candidates] == [
        "watermark_free_download_url_list", "origin_image", "display_image", "owner_watermark_image"
    ]
    assert len(asset.live_video_candidates) == 1
    assert len(result.images) == 1
    assert result.video is None


def xhs_html(state):
    return f"<script>window.__INITIAL_STATE__={json.dumps(state, ensure_ascii=False)}</script>"


def test_xhs_note_map_selects_exact_target_and_returns_full_ordered_list():
    target = {
        "noteId": "wanted",
        "title": "target",
        "imageList": [
            {"urlDefault": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/one!webp"},
            {"urlDefault": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/two!webp"},
        ],
    }
    state = {"note": {"noteDetailMap": {"other": {"note": {"noteId": "other", "imageList": []}}, "wanted": {"note": target}}}}
    result = XiaohongshuParser(HTMLClient(xhs_html(state), "https://www.xiaohongshu.com/explore/wanted?xsec_token=redacted")).parse("x")
    assert result.title == "target"
    assert len(result.image_assets) == 2
    assert [asset.resource_id for asset in result.image_assets] == [None, None]
    assert result.images[0].endswith("/notes_pre_post/one!webp")
    assert result.images[1].endswith("/notes_pre_post/two!webp")


def test_xhs_note_id_mismatch_is_rejected():
    state = {"note": {"noteDetailMap": {"other": {"note": {"noteId": "other", "imageList": [{"url": "https://sns-webpic-qc.xhscdn.com/a"}]}}}}}
    parser = XiaohongshuParser(HTMLClient(xhs_html(state), "https://www.xiaohongshu.com/explore/wanted"))
    with pytest.raises(ParseError, match="笔记 ID"):
        parser.parse("x")


def test_xhs_collects_all_fields_but_one_asset_and_separates_live_video():
    note = {
        "noteId": "wanted",
        "imageList": [{
            "infoList": [
                {"imageScene": "WB_DFT", "url": "//sns-webpic-qc.xhscdn.com/notes_pre_post/dft!webp"},
                {"imageScene": "WB_PRV", "url": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/prv!webp"},
            ],
            "urlDefault": "http://sns-webpic-qc.xhscdn.com/notes_pre_post/default!webp",
            "urlPre": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/pre!webp",
            "url": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/plain!webp",
            "stream": {"h264": [{"masterUrl": "https://sns-video-bd.xhscdn.com/live.mp4"}]},
        }],
    }
    result = XiaohongshuParser(HTMLClient(xhs_html({"note": note}), "https://www.xiaohongshu.com/explore/wanted")).parse("x")
    asset = result.image_assets[0]
    fields = [candidate.source_field for candidate in asset.candidates]
    assert fields[0] == "infoList.WB_DFT"
    assert {"infoList.WB_PRV", "urlDefault", "urlPre", "url", "token.sns-img-bd", "token.ci-jpeg"} <= set(fields)
    assert all(candidate.url.startswith("https://") for candidate in asset.candidates)
    assert len(asset.live_video_candidates) == 1
    assert len(result.image_assets) == 1


def test_xhs_each_gallery_item_uses_its_own_available_fields():
    note = {
        "noteId": "wanted",
        "imageList": [
            {"urlDefault": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/default!webp"},
            {"url": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/plain!webp"},
            {"urlPre": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/preview!webp"},
        ],
    }
    result = XiaohongshuParser(
        HTMLClient(xhs_html({"note": note}), "https://www.xiaohongshu.com/explore/wanted")
    ).parse("x")
    assert len(result.image_assets) == 3
    assert [asset.candidates[0].source_field for asset in result.image_assets] == [
        "urlDefault", "url", "urlPre"
    ]


def test_undefined_inside_xhs_string_is_not_changed():
    html = '<script>window.__INITIAL_STATE__={"note":{"noteId":"x","title":"undefined word","imageList":[{"url":"https://sns-webpic-qc.xhscdn.com/a"}],"extra":undefined}}</script>'
    result = XiaohongshuParser(HTMLClient(html, "https://www.xiaohongshu.com/explore/x")).parse("x")
    assert result.title == "undefined word"
