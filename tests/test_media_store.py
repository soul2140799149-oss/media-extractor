from app import media_referer
from config import load_environment_config
from services.media_store import MediaStore, StoredMediaCandidate


def test_token_is_readable_after_creation_and_has_metadata():
    store = MediaStore(ttl_seconds=3600)
    token = store.add_media(
        "https://sns-webpic-qc.xhscdn.com/a.jpg?x=1",
        "image",
        "https://www.xiaohongshu.com/explore/note",
        platform="xiaohongshu",
        source_page_url="https://www.xiaohongshu.com/explore/note",
    )
    record, status = store.lookup_media(token, "image")
    assert status == "valid"
    assert record is not None
    assert record.platform == "xiaohongshu"
    assert record.source_page_url.endswith("/explore/note")
    assert record.created_at < record.expires_at
    assert record.expires_at - record.created_at == 3600

    # Creating another token must not clear the first one.
    store.add_media("https://sns-webpic-qc.xhscdn.com/b.jpg", "image", record.referer)
    assert store.lookup_media(token, "image")[1] == "valid"


def test_default_token_ttl_is_3600(monkeypatch):
    monkeypatch.delenv("MEDIA_TOKEN_TTL", raising=False)
    assert load_environment_config()["MEDIA_TOKEN_TTL"] == 3600
    assert MediaStore().ttl_seconds == 3600


def test_xiaohongshu_referer_prefers_note_page_and_falls_back_to_official_root():
    note = "https://www.xiaohongshu.com/explore/abc?xsec_token=signed"
    assert media_referer("xiaohongshu", note) == note
    assert media_referer("xiaohongshu", "https://xhslink.com/a") == "https://www.xiaohongshu.com/"


def test_token_record_keeps_asset_and_candidate_algorithm_version():
    store = MediaStore(ttl_seconds=3600)
    token = store.add_candidates(
        [StoredMediaCandidate("https://v3.douyinvod.com/video", "bit_rate")],
        "video",
        "https://www.douyin.com/video/1",
        platform="douyin",
        asset_id="video:preview",
        algorithm_version="2026-07-v2",
        candidate_version="douyin-video-formats-v5",
        plan_version="douyin-download-plan-v2",
        selected_format_id="1080p-h264",
    )
    record = store.get_media(token, "video")
    assert record.asset_id == "video:preview"
    assert record.algorithm_version == "2026-07-v2"
    assert record.candidate_version == "douyin-video-formats-v5"
    assert record.plan_version == "douyin-download-plan-v2"
    assert record.selected_format_id == "1080p-h264"


def test_batch_task_is_one_shot_and_task_store_is_bounded():
    store = MediaStore(ttl_seconds=3600, max_tasks=10)
    tokens = [store.create_task(f"task-{index}", []) for index in range(12)]
    assert store.get_task(tokens[0]) is None
    newest = tokens[-1]
    assert store.consume_task(newest) is not None
    assert store.consume_task(newest) is None
