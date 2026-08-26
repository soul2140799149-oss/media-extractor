from __future__ import annotations

import json

from app import create_app
from services.http_client import PageResponse


class EmptyHTTPClient:
    def fetch_page(self, url, referer=None):
        return PageResponse(url=url, body=b"<html></html>", content_type="text/html; charset=utf-8")


def make_client(http_client=None):
    app = create_app({"TESTING": True, "HTTP_CLIENT": http_client or EmptyHTTPClient()})
    return app.test_client()


def test_api_rejects_missing_json():
    response = make_client().post("/api/parse", data="not-json", content_type="text/plain")
    assert response.status_code == 400
    assert response.get_json() == {"success": False, "error": "请提交包含 text 字段的 JSON。"}


def test_api_rejects_empty_text():
    response = make_client().post("/api/parse", json={"text": "   "})
    assert response.status_code == 400
    assert response.get_json()["success"] is False


def test_api_returns_parser_failure_as_json(public_dns):
    response = make_client().post("/api/parse", json={"text": "看看 https://v.douyin.com/no-media/"})
    payload = response.get_json()
    assert response.status_code == 400
    assert payload["success"] is False
    assert "没有可靠解析到" in payload["error"]


def test_api_xhs_video_has_no_gallery_and_exposes_poster(public_dns):
    note = {
        "noteId": "wanted",
        "type": "video",
        "title": "video",
        "imageList": [{"urlDefault": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/cover"}],
        "video": {"media": {"stream": {"h264": [{"masterUrl": "https://sns-video-bd.xhscdn.com/video", "backupUrls": ["https://sns-video-qc.xhscdn.com/video-backup"]}]}}},
    }
    html = f'<script>window.__INITIAL_STATE__={json.dumps({"note": {"noteDetailMap": {"wanted": {"note": note}}}})}</script>'

    class XHSVideoHTTP:
        def fetch_page(self, url, referer=None):
            return PageResponse("https://www.xiaohongshu.com/explore/wanted", html.encode(), "text/html")

    response = make_client(XHSVideoHTTP()).post("/api/parse", json={"text": "https://www.xiaohongshu.com/explore/wanted"})
    payload = response.get_json()
    assert response.status_code == 200
    assert payload["content_type"] == "video"
    assert payload["images"] == []
    assert payload["video"]["proxy_url"].startswith("/api/media/video?token=")
    assert payload["video"]["download_proxy_url"].endswith("&download=1")
    assert payload["video"]["poster_proxy_url"].startswith("/api/media/image?token=")


def test_api_rednote_share_text_reaches_xiaohongshu_parser_without_logging_url(public_dns, caplog):
    note = {
        "noteId": "wanted",
        "title": "rednote entry",
        "imageList": [{"urlDefault": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/image"}],
    }
    html = f'<script>window.__INITIAL_STATE__={json.dumps({"note": {"noteDetailMap": {"wanted": {"note": note}}}})}</script>'

    class RednoteHTTP:
        def fetch_page(self, url, referer=None):
            return PageResponse("https://www.rednote.com/note/wanted", html.encode(), "text/html")

    response = make_client(RednoteHTTP()).post(
        "/api/parse",
        json={
            "text": (
                "说明 https://example.com/help，真正的小红书链接是 "
                "https://www.rednote.com/note/wanted，复制后打开。"
            )
        },
    )
    payload = response.get_json()

    assert response.status_code == 200
    assert payload["platform"] == "xiaohongshu"
    assert payload["title"] == "rednote entry"
    assert "https://www.rednote.com/note/wanted" not in caplog.text
    assert "extracted_url=" not in caplog.text


def test_api_xhslink_cn_share_text_reaches_existing_xiaohongshu_parser(public_dns):
    note = {
        "noteId": "wanted",
        "title": "xhslink.cn entry",
        "imageList": [{"urlDefault": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/image"}],
    }
    html = f'<script>window.__INITIAL_STATE__={json.dumps({"note": {"noteDetailMap": {"wanted": {"note": note}}}})}</script>'

    class XhslinkCnHTTP:
        def fetch_page(self, url, referer=None):
            assert url == "http://xhslink.cn/o/AQGa4zvC5pq"
            return PageResponse(
                "https://www.xiaohongshu.com/explore/wanted",
                html.encode(),
                "text/html",
            )

    response = make_client(XhslinkCnHTTP()).post(
        "/api/parse",
        json={"text": "糟糕.ᐟ.ᐟ被白到了 http://xhslink.cn/o/AQGa4zvC5pq"},
    )
    payload = response.get_json()

    assert response.status_code == 200
    assert payload["platform"] == "xiaohongshu"
    assert payload["title"] == "xhslink.cn entry"


def test_api_xiaohongshu_page_without_note_id_has_specific_error(public_dns):
    response = make_client().post(
        "/api/parse",
        json={"text": "https://www.rednote.com/user/profile/only-user"},
    )
    payload = response.get_json()

    assert response.status_code == 400
    assert payload["error_code"] == "XHS_NOTE_ID_NOT_FOUND"


def test_api_rejects_discovery_when_only_known_display_image_exists(public_dns):
    note = {
        "noteId": "wanted",
        "imageList": [{"urlDefault": "https://sns-webpic-qc.xhscdn.com/unknown/display.webp"}],
    }
    html = f'<script>window.__INITIAL_STATE__={json.dumps({"note": {"noteDetailMap": {"wanted": {"note": note}}}})}</script>'

    class DiscoveryHTTP:
        def fetch_page(self, url, referer=None):
            return PageResponse("https://www.xiaohongshu.com/discovery/item/wanted", html.encode(), "text/html")

    response = make_client(DiscoveryHTTP()).post(
        "/api/parse", json={"text": "https://www.xiaohongshu.com/discovery/item/wanted"}
    )
    assert response.status_code == 400
    assert "未取得可确认的原始图片候选" in response.get_json()["error"]


def _douyin_video_client(video):
    aweme = {"aweme_id": "video123", "aweme_type": 68, "desc": "video", "video": video}
    state = {"loaderData": {"video_(id)/page": {"videoInfoRes": {"item_list": [aweme]}}}}
    html = f"<script>window._ROUTER_DATA={json.dumps(state)}</script>"

    class DouyinVideoHTTP:
        def fetch_page(self, url, referer=None):
            return PageResponse("https://www.douyin.com/video/video123", html.encode(), "text/html")

    return make_client(DouyinVideoHTTP())


def test_api_douyin_parent_watermark_does_not_block_playback_and_tokens_are_separate(public_dns):
    client = _douyin_video_client({
        "has_watermark": True,
        "play_addr": {"url_list": ["https://v3.douyinvod.com/playback"]},
    })
    response = client.post("/api/parse", json={"text": "https://www.douyin.com/video/video123"})
    payload = response.get_json()
    assert response.status_code == 200
    assert payload["content_type"] == "video"
    assert payload["video"]["proxy_url"] != payload["video"]["download_proxy_url"].replace("&download=1", "")
    assert "url" not in payload["video"]
    assert payload["video"]["candidate_algorithm_version"] == "douyin-video-formats-v5"
    assert payload["video"]["download_plan_version"] == "douyin-download-plan-v2"
    assert payload["video"]["watermark_verdict"] == "not_checked"


def test_api_douyin_only_watermarked_hint_candidates_still_returns_download(public_dns):
    client = _douyin_video_client({
        "downloadAddr": {
            "hasWatermark": True,
            "urlList": ["https://v3.douyinvod.com/download"],
        }
    })
    response = client.post("/api/parse", json={"text": "https://www.douyin.com/video/video123"})
    assert response.status_code == 200
    payload = response.get_json()
    assert payload["video"]["watermark_state"] == "watermarked_hint"
    assert payload["video"]["download_proxy_url"].endswith("&download=1")
