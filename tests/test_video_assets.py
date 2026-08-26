import json

import pytest

from parsers import DouyinParser, ParseError, XiaohongshuParser
from services.http_client import PageResponse


class HTMLClient:
    def __init__(self, state, final_url):
        self.state = state
        self.final_url = final_url

    def fetch_page(self, url, referer=None):
        marker = "window._ROUTER_DATA" if "douyin.com" in self.final_url else "window.__INITIAL_STATE__"
        body = f"<script>{marker}={json.dumps(self.state)}</script>"
        return PageResponse(self.final_url, body.encode(), "text/html")


def douyin_state(video, aweme_type=68):
    aweme = {"aweme_id": "video123", "aweme_type": aweme_type, "desc": "video", "video": video}
    return {"loaderData": {"video_(id)/page": {"videoInfoRes": {"item_list": [aweme]}}}}


def test_douyin_video_collects_all_bitrate_mirrors_and_sorts_quality():
    video = {
        "vid": "vid123",
        "bit_rate": [
            {"bit_rate": 800, "width": 720, "height": 1280, "play_addr": {"url_list": ["https://v3.douyinvod.com/low-a", "https://v6.douyinvod.com/low-b"]}},
            {"bit_rate": 1600, "width": 1080, "height": 1920, "play_addr": {"url_list": ["https://v9.douyinvod.com/high-a", "https://v12.douyinvod.com/high-b"]}},
        ],
        "play_addr_h264": {"url_list": ["https://v3.douyinvod.com/root-h264"]},
        "play_addr": {"url_list": ["https://www.douyin.com/aweme/v1/play/?video_id=vid123"]},
    }
    result = DouyinParser(HTMLClient(douyin_state(video), "https://www.douyin.com/video/video123")).parse("x")
    assert result.content_type == "video"
    assert result.images == []
    assert result.video_asset.candidates[0].url.endswith("/root-h264")
    assert {candidate.url for candidate in result.video_asset.candidates} >= {
        "https://v9.douyinvod.com/high-a",
        "https://v12.douyinvod.com/high-b",
        "https://v3.douyinvod.com/low-a",
        "https://v6.douyinvod.com/low-b",
        "https://v3.douyinvod.com/root-h264",
    }
    assert all(candidate.kind == "video" for candidate in result.video_asset.candidates)
    assert sum(len(video_format.mirrors) for video_format in result.video_asset.formats) >= 5
    assert any(len(video_format.mirrors) == 2 for video_format in result.video_asset.formats)


def test_douyin_bitrate_h264_variant_is_collected_and_bytevc_is_not_preview_first():
    video = {
        "bit_rate": [{
            "bit_rate": 2000,
            "is_bytevc1": True,
            "play_addr": {"url_list": ["https://v3.douyinvod.com/bytevc"]},
            "play_addr_h264": {"url_list": ["https://v6.douyinvod.com/h264"]},
        }]
    }
    asset = DouyinParser._video_asset({"video": video})
    assert {candidate.codec for candidate in asset.candidates} == {"bytevc1", "h264"}
    assert asset.candidates[0].codec == "h264"
    assert asset.formats[0].preview_compatible is True


@pytest.mark.parametrize("field", ["play_addr_h264", "play_addr_265", "play_addr_256", "play_addr"])
def test_douyin_root_video_fields_work_without_images(field):
    video = {field: {"url_list": [f"https://v3.douyinvod.com/{field}"]}}
    result = DouyinParser(HTMLClient(douyin_state(video), "https://www.douyin.com/note/video123")).parse("x")
    assert result.content_type == "video"
    assert result.video_asset.primary_url.endswith(field)


def test_douyin_availability_keeps_play_then_uses_unmarked_download_as_fallback():
    video = {
        "play_addr_h264": {"url_list": ["https://v3.douyinvod.com/play-clean-family"]},
        "downloadAddr": {"url_list": ["https://v3.douyinvod.com/download-family"]},
        "download_addr": {"url_list": ["https://v3.douyinvod.com/download-snake"]},
    }
    asset = DouyinParser._video_asset({"video": video})
    assert [candidate.status for candidate in asset.candidates] == [
        "eligible_playback", "fallback_playback", "fallback_playback"
    ]
    statuses = {candidate.source_field: candidate.status for candidate in asset.diagnostic_candidates}
    assert statuses["video.play_addr_h264"] == "eligible_playback"
    assert statuses["video.downloadAddr"] == "fallback_playback"
    assert statuses["video.download_addr"] == "fallback_playback"
    assert asset.candidates[0].visual_status == "unverified"


def test_douyin_watermark_url_hint_overrides_play_family():
    asset = DouyinParser._video_asset({"video": {
        "play_addr": {"url_list": ["https://v3.douyinvod.com/playwm?id=1"]}
    }})
    assert asset.candidates[0].status == "explicit_watermarked"
    assert asset.candidates[0].watermark_state == "watermarked_hint"


@pytest.mark.parametrize("url", [
    "https://v3.douyinvod.com/video?id=1",
    "https://v3.douyinvod.com/video?watermark=0&logo_name=douyin",
    "https://v3.douyinvod.com/watermark-folder/video?my_watermark_setting=abc",
])
def test_douyin_playback_does_not_require_watermark_zero(url):
    asset = DouyinParser._video_asset({"video": {
        "has_watermark": True,
        "play_addr": {"url_list": [url]},
    }})
    assert asset.candidates[0].status == "eligible_playback"
    assert asset.candidates[0].has_watermark_parent is True


@pytest.mark.parametrize("url", [
    "https://v3.douyinvod.com/playwm/video",
    "https://v3.douyinvod.com/video?watermark=1",
    "https://v3.douyinvod.com/tplv-dy-water/video",
])
def test_douyin_precise_url_evidence_is_explicit_watermarked(url):
    asset = DouyinParser._video_asset({"video": {"play_addr": {"url_list": [url]}}})
    assert asset.candidates[0].status == "explicit_watermarked"
    assert asset.candidates[0].watermark_state == "watermarked_hint"


def test_douyin_parent_watermark_only_marks_related_download_candidate():
    asset = DouyinParser._video_asset({"video": {
        "has_watermark": True,
        "play_addr": {"url_list": ["https://v3.douyinvod.com/play"], "has_watermark": True},
        "download_addr": {"url_list": ["https://v3.douyinvod.com/download"]},
    }})
    statuses = {candidate.source_field: candidate.status for candidate in asset.candidates}
    assert statuses["video.play_addr"] == "eligible_playback"
    assert statuses["video.download_addr"] == "explicit_watermarked"


def test_douyin_collects_web_case_variants_and_retains_same_size_mirrors():
    asset = DouyinParser._video_asset({"video": {
        "bitrate_info": [{
            "bitrate": 2400,
            "width": 1080,
            "height": 1920,
            "PlayAddr": {
                "UrlList": [
                    "https://v3.douyinvod.com/a?sig=one",
                    "https://v6.douyinvod.com/a?sig=two",
                ],
                "UrlKey": "key-1",
                "DataSize": 1234567,
            },
            "PlayAddrH264": {"UrlList": ["https://v9.douyinvod.com/h264"]},
        }],
        "playAddr265": {"UrlList": ["https://v12.douyinvod.com/h265"]},
    }})
    assert asset is not None
    urls = {candidate.url for candidate in asset.candidates}
    assert urls >= {
        "https://v3.douyinvod.com/a?sig=one",
        "https://v6.douyinvod.com/a?sig=two",
        "https://v9.douyinvod.com/h264",
        "https://v12.douyinvod.com/h265",
    }
    web = [candidate for candidate in asset.candidates if candidate.source_strategy == "structured_web_bitrate"]
    assert len(web) == 3
    assert all(candidate.content_identity == "" for candidate in asset.candidates)
    assert next(candidate for candidate in asset.candidates if candidate.url.endswith("/h265")).source_strategy == "structured_root_h265"


def test_douyin_watermark_free_field_is_only_an_unverified_clean_hint():
    asset = DouyinParser._video_asset({"video": {
        "play_addr": {
            "url_list": ["https://v3.douyinvod.com/clean-hint"],
            "watermark_free": True,
        }
    }})
    candidate = asset.candidates[0]
    assert candidate.watermark_state == "clean_hint"
    assert candidate.visual_status == "unverified"


def test_video_formats_do_not_merge_different_track_classes():
    asset = DouyinParser._video_asset({"video": {"bit_rate": [{
        "width": 1080,
        "height": 1920,
        "play_addr": {"url_list": ["https://v3.douyinvod.com/a", "https://v6.douyinvod.com/b"]},
    }]}})
    asset.candidates[0].track_class = "progressive_av"
    asset.candidates[1].track_class = "video_only"
    from parsers.douyin import _build_video_formats
    formats = _build_video_formats(asset.candidates)
    assert {item.track_class for item in formats} == {"progressive_av", "video_only"}


def test_douyin_all_mirrors_and_signed_queries_are_retained():
    asset = DouyinParser._video_asset({"video": {"bit_rate": [{
        "bit_rate": 1000,
        "playAddr": {"urlList": [
            "https://v3.douyinvod.com/same?sign=one",
            "https://v3.douyinvod.com/same?sign=two",
        ]},
    }]}})
    assert [candidate.url for candidate in asset.candidates] == [
        "https://v3.douyinvod.com/same?sign=one",
        "https://v3.douyinvod.com/same?sign=two",
    ]
    assert len({candidate.mirror_group_id for candidate in asset.candidates}) == 1


def xhs_video_note():
    return {
        "noteId": "wanted",
        "type": "video",
        "title": "xhs video",
        "imageList": [{"urlDefault": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/cover!webp"}],
        "video": {"media": {"stream": {
            "origin": [{"masterUrl": "https://sns-video-bd.xhscdn.com/origin", "width": 1080, "height": 1920, "avgBitrate": 2200}],
            "h264": [{"masterUrl": "https://sns-video-bd.xhscdn.com/h264", "backupUrls": ["https://sns-video-qc.xhscdn.com/h264-backup"], "width": 1080, "height": 1920, "avgBitrate": 2000}],
            "h265": [{"masterUrl": "https://sns-video-bd.xhscdn.com/h265"}],
            "av1": [{"masterUrl": "https://sns-video-bd.xhscdn.com/av1"}],
            "h266": [{"masterUrl": "https://sns-video-bd.xhscdn.com/h266"}],
        }}},
    }


def test_xhs_root_video_wins_over_image_list_and_keeps_poster_separate():
    state = {"note": {"noteDetailMap": {"wanted": {"note": xhs_video_note()}}}}
    result = XiaohongshuParser(HTMLClient(state, "https://www.xiaohongshu.com/explore/wanted")).parse("x")
    assert result.content_type == "video"
    assert result.images == []
    assert result.image_assets == []
    assert result.video_asset.candidates[0].codec == "h264"
    assert result.video_asset.download_candidates[0].codec == "origin"
    assert any(candidate.source_field.endswith("backupUrls") for candidate in result.video_asset.candidates)
    assert result.video_asset.poster_candidates[0].source_field == "imageList[0].urlDefault"


def test_xhs_explicit_non_live_image_stream_is_not_live_photo():
    image = {"livePhoto": False, "urlDefault": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/static", "stream": {"h264": [{"masterUrl": "https://sns-video-bd.xhscdn.com/not-live"}]}}
    assert XiaohongshuParser._asset_from_image(image, 0).live_video_candidates == []


def test_xhs_file_id_precedes_trace_id_and_resource_path():
    image = {"fileId": "file-primary", "traceId": "trace-last", "urlDefault": "https://sns-webpic-qc.xhscdn.com/oss-sg/notes_pre_post/path!webp"}
    asset = XiaohongshuParser._asset_from_image(image, 0)
    assert asset.resource_id == "file-primary"
    file_candidate = next(candidate for candidate in asset.candidates if candidate.source_field == "file_id.sns-img-bd")
    assert file_candidate.url == "https://sns-img-bd.xhscdn.com/file-primary"
    assert "notes_pre_post/file-primary" not in file_candidate.url


def test_xhs_discovery_display_urls_are_marked_but_constructed_candidates_are_not():
    image = {"urlDefault": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/path!webp"}
    asset = XiaohongshuParser._asset_from_image(image, 0, suspected_discovery=True)
    original = next(candidate for candidate in asset.candidates if candidate.source_field == "urlDefault")
    generated = next(candidate for candidate in asset.candidates if candidate.source_field == "token.sns-img-bd")
    assert original.is_known_watermarked_source is True
    assert generated.is_known_watermarked_source is False


def test_xhs_h5_detail_is_known_display_source():
    image = {"infoList": [{"imageScene": "H5_DTL", "url": "https://sns-webpic-qc.xhscdn.com/notes_pre_post/path!webp"}]}
    asset = XiaohongshuParser._asset_from_image(image, 0)
    assert asset.candidates[0].is_known_watermarked_source is True


def test_xhs_nested_stream_dicts_and_snake_case_backups_are_collected():
    note = xhs_video_note()
    note["video"]["media"]["stream"]["h264"] = {
        "levels": [{"master_url": "https://sns-video-bd.xhscdn.com/nested", "backup_urls": ["https://sns-video-qc.xhscdn.com/nested-backup"], "videoCodec": "h264"}]
    }
    state = {"note": {"noteDetailMap": {"wanted": {"note": note}}}}
    result = XiaohongshuParser(HTMLClient(state, "https://www.xiaohongshu.com/explore/wanted")).parse("x")
    urls = {candidate.url for candidate in result.video_asset.candidates}
    assert "https://sns-video-bd.xhscdn.com/nested" in urls
    assert "https://sns-video-qc.xhscdn.com/nested-backup" in urls


def test_xhs_does_not_fall_back_to_og_image_without_structured_state():
    class OGClient:
        def fetch_page(self, url, referer=None):
            return PageResponse(
                "https://www.xiaohongshu.com/explore/wanted",
                b'<meta property="og:image" content="https://sns-webpic-qc.xhscdn.com/cover">',
                "text/html",
            )

    with pytest.raises(ParseError, match="结构化状态"):
        XiaohongshuParser(OGClient()).parse("x")
