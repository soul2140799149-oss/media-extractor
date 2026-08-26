import pytest

from utils.media_assets import (
    ImageAsset,
    MediaCandidate,
    collect_urls_from_media_value,
    deduplicate_assets_preserve_order,
    normalize_media_url,
    xhs_resource_token,
    xhs_named_token_candidates,
    xhs_token_candidates,
)


def test_bounded_media_collector_keeps_all_ordered_urls():
    value = {"url_list": ["https://p3.douyinpic.com/first", "https://p9.douyinpic.com/second"]}
    assert collect_urls_from_media_value(value) == [
        "https://p3.douyinpic.com/first",
        "https://p9.douyinpic.com/second",
    ]


def test_media_collector_ignores_unrelated_text_urls():
    assert collect_urls_from_media_value({"description": "see https://evil.example/a.jpg"}) == []


def test_protocol_relative_and_xhs_http_are_normalized_once():
    assert normalize_media_url("//sns-webpic-qc.xhscdn.com/a&amp;x=1") == (
        "https://sns-webpic-qc.xhscdn.com/a&x=1"
    )
    assert normalize_media_url("http://sns-webpic-qc.xhscdn.com/a", force_https=True).startswith("https://")


def test_asset_dedup_keeps_query_distinct_and_preserves_order():
    assets = [
        ImageAsset(0, "douyin", candidates=[MediaCandidate("https://p3.douyinpic.com/a?item=1", "url")]),
        ImageAsset(1, "douyin", candidates=[MediaCandidate("https://p3.douyinpic.com/a?item=2", "url")]),
    ]
    assert [asset.primary_url for asset in deduplicate_assets_preserve_order(assets)] == [
        "https://p3.douyinpic.com/a?item=1",
        "https://p3.douyinpic.com/a?item=2",
    ]


def test_xhs_token_keeps_multilevel_spectrum_path_and_removes_transform():
    url = "https://sns-webpic-qc.xhscdn.com/202607/a/spectrum/1040g0abc/def!nd_dft_wlteh_webp_3"
    assert xhs_resource_token(url) == "spectrum/1040g0abc/def"


def test_xhs_token_keeps_notes_pre_post_path():
    url = "https://sns-webpic-qc.xhscdn.com/202607/a/notes_pre_post/1040g0abc!h5"
    assert xhs_resource_token(url) == "notes_pre_post/1040g0abc"


@pytest.mark.parametrize(
    ("path", "expected"),
    [
        ("/a/oss-sg/notes_pre_post/id!webp", "oss-sg/notes_pre_post/id"),
        ("/a/oss-sg/spectrum/id!webp", "oss-sg/spectrum/id"),
        ("/a/note_pre_post_uhdr/id!webp", "note_pre_post_uhdr/id"),
        ("/a/notes_uhdr/id!webp", "notes_uhdr/id"),
    ],
)
def test_xhs_extended_resource_paths_are_preserved(path, expected):
    assert xhs_resource_token("https://sns-webpic-qc.xhscdn.com" + path) == expected


def test_xhs_unknown_or_unsafe_token_is_not_guessed():
    assert xhs_resource_token("https://sns-webpic-qc.xhscdn.com/random/a.jpg") == "random/a.jpg"
    assert xhs_resource_token("https://evil.example/random/a.jpg") is None
    assert xhs_resource_token("https://sns-webpic-qc.xhscdn.com/spectrum/../secret") is None
    assert xhs_token_candidates("spectrum/../secret") == []
    assert xhs_resource_token("https://sns-webpic-qc.xhscdn.com/spectrum/%2e%2e/secret") is None
    assert xhs_token_candidates("spectrum\\secret") == []


def test_gallery_positions_are_never_merged_for_identical_urls():
    assets = [
        ImageAsset(0, "douyin", resource_id="same", candidates=[MediaCandidate("https://p3.douyinpic.com/same", "url")]),
        ImageAsset(1, "douyin", resource_id="same", candidates=[MediaCandidate("https://p3.douyinpic.com/same", "url")]),
    ]
    result = deduplicate_assets_preserve_order(assets)
    assert len(result) == 2
    assert [asset.index for asset in result] == [0, 1]


def test_xhs_token_generates_only_the_two_configured_official_candidates():
    assert xhs_token_candidates("notes_pre_post/abc") == [
        "https://sns-img-bd.xhscdn.com/notes_pre_post/abc",
        "https://ci.xiaohongshu.com/notes_pre_post/abc?imageView2/format/jpeg",
    ]


def test_xhs_named_matrix_is_small_and_does_not_guess_hw_or_qc_hosts():
    candidates = xhs_named_token_candidates("notes_pre_post/abc")
    assert [name for name, _ in candidates] == [
        "token.sns-img-bd",
        "token.ci-png",
        "token.ci-jpeg",
    ]
    assert all("sns-img-hw" not in url and "sns-img-qc" not in url for _, url in candidates)
