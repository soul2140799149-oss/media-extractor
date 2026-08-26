from __future__ import annotations

import io
import time
from concurrent.futures import Future
from pathlib import Path

import pytest
from PIL import Image

from services.ios_image_prepare import IOSImagePrepareError, IOSImagePreparer, PreparedIOSImage
from services.media_store import MediaStore, StoredMediaCandidate
from services.photo_save_jobs import PhotoSaveJobError, PhotoSaveJobStore


class ImageResponse:
    def __init__(self, body: bytes, content_type: str):
        self.body = body
        self.status_code = 200
        self.headers = {"Content-Type": content_type, "Content-Length": str(len(body))}
        self.closed = False

    def iter_content(self, chunk_size=65536):
        for offset in range(0, len(self.body), chunk_size):
            yield self.body[offset : offset + chunk_size]

    def close(self):
        self.closed = True


class ImageHTTP:
    def __init__(self, outcomes):
        self.outcomes = outcomes
        self.calls = []

    def stream_media(self, url, referer, media_kind=None, platform=None):
        self.calls.append((url, referer, media_kind, platform))
        outcome = self.outcomes[url]
        if isinstance(outcome, Exception):
            raise outcome
        return ImageResponse(*outcome)

    @staticmethod
    def iter_chunks(response, chunk_size=65536):
        try:
            yield from response.iter_content(chunk_size)
        finally:
            response.close()


def encoded_image(format_name: str, *, alpha: bool = False, color=(30, 80, 120)) -> bytes:
    mode = "RGBA" if alpha else "RGB"
    fill = (*color, 120) if alpha else color
    image = Image.new(mode, (32, 24), fill)
    output = io.BytesIO()
    image.save(output, format=format_name)
    return output.getvalue()


def add_image(media_store: MediaStore, url: str, index: int) -> str:
    return media_store.add_candidates(
        [StoredMediaCandidate(url, f"fixture.{index}")],
        "image",
        "https://www.douyin.com/",
        platform="douyin",
        asset_id=f"image:{index}:download",
        purpose="image_download_original",
    )


def real_store(tmp_path: Path, media_tokens: list[str], outcomes, **config):
    media_store = config.pop("media_store")
    preparer = IOSImagePreparer(
        ImageHTTP(outcomes),
        tmp_path,
        max_source_bytes=4 * 1024 * 1024,
    )
    store = PhotoSaveJobStore(media_store, preparer, tmp_path, **config)
    creation = store.create_jobs("fixture", media_tokens)
    store.wait_for_all()
    return store, creation


def test_mixed_jpeg_png_webp_are_prepared_on_disk_and_manifest_reads_are_bounded(tmp_path):
    media_store = MediaStore()
    sources = {
        "https://p3.douyinpic.com/a.jpg": (encoded_image("JPEG"), "image/jpeg"),
        "https://p3.douyinpic.com/b.png": (encoded_image("PNG", alpha=True), "image/png"),
        "https://p3.douyinpic.com/c.webp": (encoded_image("WEBP"), "image/webp"),
        "https://p3.douyinpic.com/d.webp": (encoded_image("WEBP", alpha=True), "image/webp"),
    }
    media_tokens = [add_image(media_store, url, index) for index, url in enumerate(sources, start=1)]
    store, creation = real_store(
        tmp_path,
        media_tokens,
        sources,
        media_store=media_store,
        max_manifest_reads=3,
    )
    status = store.status(creation.all_job_token)
    assert status["status"] == "ready"
    assert status["ready_count"] == 4
    assert len(creation.single_job_tokens) == 4

    manifest = store.read_manifest(creation.all_job_token)
    prepared = [store.lookup_image(token)[0] for token in manifest.image_tokens]
    assert [item.content_type for item in prepared] == [
        "image/jpeg",
        "image/png",
        "image/jpeg",
        "image/png",
    ]
    assert all(item.path.is_file() and item.size == item.path.stat().st_size for item in prepared)
    store.read_manifest(creation.all_job_token)
    store.read_manifest(creation.all_job_token)
    with pytest.raises(PhotoSaveJobError) as raised:
        store.read_manifest(creation.all_job_token)
    assert raised.value.code == "PHOTO_SAVE_MANIFEST_READ_LIMIT"
    assert raised.value.details == {
        "job_id": manifest.job_id,
        "current_reads": 3,
        "max_reads": 3,
    }
    assert f"job_id={manifest.job_id}" in str(raised.value)
    assert "当前读取次数=3" in str(raised.value)
    assert "最大读取次数=3" in str(raised.value)
    store.close()


def test_nine_image_job_and_each_single_job_are_generated(tmp_path):
    media_store = MediaStore()
    jpeg = encoded_image("JPEG")
    outcomes = {}
    tokens = []
    for index in range(1, 10):
        url = f"https://p3.douyinpic.com/{index}.jpg"
        outcomes[url] = (jpeg, "image/jpeg")
        tokens.append(add_image(media_store, url, index))
    store, creation = real_store(tmp_path, tokens, outcomes, media_store=media_store)
    assert store.status(creation.all_job_token)["ready_count"] == 9
    assert len(creation.single_job_tokens) == 9
    assert all(store.status(token)["total_count"] == 1 for token in creation.single_job_tokens)
    store.close()


class StubPreparer:
    def __init__(self, temp_dir: Path, *, fail_indexes=(), sizes=None):
        self.temp_dir = temp_dir
        self.fail_indexes = set(fail_indexes)
        self.sizes = sizes or {}

    def prepare(self, record, index):
        if index in self.fail_indexes:
            raise IOSImagePrepareError("fixture failure")
        size = self.sizes.get(index, 128)
        path = self.temp_dir / f"ios-photo-prepared-{index}.jpg"
        path.write_bytes(b"x" * size)
        return PreparedIOSImage(path, "image/jpeg", "jpg", size, 10, 10)


def test_partial_failed_and_total_size_limit_states(tmp_path):
    media_store = MediaStore()
    tokens = [
        add_image(media_store, f"https://p3.douyinpic.com/{index}.jpg", index)
        for index in range(1, 4)
    ]
    store = PhotoSaveJobStore(
        media_store,
        StubPreparer(tmp_path, fail_indexes={2}),
        tmp_path,
    )
    creation = store.create_jobs("partial", tokens)
    store.wait_for_all()
    status = store.status(creation.all_job_token)
    assert status["status"] == "ready_partial"
    assert (status["ready_count"], status["failed_count"]) == (2, 1)
    assert store.status(creation.single_job_tokens[1])["status"] == "failed"
    assert len(store.read_manifest(creation.all_job_token).image_tokens) == 2
    store.close()

    size_store = PhotoSaveJobStore(
        media_store,
        StubPreparer(tmp_path, sizes={1: 700_000, 2: 700_000, 3: 700_000}),
        tmp_path,
        max_total_bytes=1024 * 1024,
    )
    size_creation = size_store.create_jobs("bounded", tokens)
    size_store.wait_for_all()
    size_status = size_store.status(size_creation.all_job_token)
    assert size_status["status"] == "ready_partial"
    assert size_status["ready_count"] == 1
    size_store.close()


class DeferredExecutor:
    def __init__(self):
        self.future = Future()

    def submit(self, fn, *args, **kwargs):
        return self.future


def test_preparing_invalid_media_and_image_count_limit(tmp_path):
    media_store = MediaStore()
    token = add_image(media_store, "https://p3.douyinpic.com/1.jpg", 1)
    executor = DeferredExecutor()
    store = PhotoSaveJobStore(
        media_store,
        StubPreparer(tmp_path),
        tmp_path,
        executor=executor,
    )
    creation = store.create_jobs("preparing", [token])
    assert store.status(creation.all_job_token)["status"] == "preparing"
    with pytest.raises(PhotoSaveJobError) as preparing:
        store.read_manifest(creation.all_job_token)
    assert preparing.value.code == "PHOTO_SAVE_JOB_PREPARING"
    with pytest.raises(PhotoSaveJobError) as invalid:
        store.create_jobs("external", ["https://attacker.example/image.jpg"])
    assert invalid.value.code == "PHOTO_SAVE_INVALID_MEDIA_TOKEN"
    with pytest.raises(PhotoSaveJobError) as too_many:
        store.create_jobs("too-many", [token] * 51)
    assert too_many.value.code == "PHOTO_SAVE_TOO_MANY_IMAGES"
    executor.future.cancel()
    store.close()


def test_active_photo_jobs_are_bounded(tmp_path):
    media_store = MediaStore()
    token = add_image(media_store, "https://p3.douyinpic.com/1.jpg", 1)
    executor = DeferredExecutor()
    store = PhotoSaveJobStore(
        media_store,
        StubPreparer(tmp_path),
        tmp_path,
        executor=executor,
        max_active_jobs=10,
    )
    for _ in range(5):
        store.create_jobs("bounded", [token])
    with pytest.raises(PhotoSaveJobError) as busy:
        store.create_jobs("overflow", [token])
    assert busy.value.code == "PHOTO_SAVE_BUSY"
    assert busy.value.status_code == 429
    executor.future.cancel()
    store.close()


def test_expired_jobs_and_prepared_files_are_cleaned(tmp_path):
    now = [1_000.0]
    media_store = MediaStore()
    token = add_image(media_store, "https://p3.douyinpic.com/1.jpg", 1)
    store = PhotoSaveJobStore(
        media_store,
        StubPreparer(tmp_path),
        tmp_path,
        ttl_seconds=60,
        image_grace_seconds=60,
        clock=lambda: now[0],
    )
    creation = store.create_jobs("expiring", [token])
    store.wait_for_all()
    manifest = store.read_manifest(creation.all_job_token)
    image_token = manifest.image_tokens[0]
    prepared = store.lookup_image(image_token)[0]
    assert prepared.path.exists()

    now[0] += 61
    with pytest.raises(PhotoSaveJobError) as expired:
        store.status(creation.all_job_token)
    assert expired.value.code == "PHOTO_SAVE_JOB_EXPIRED"
    assert store.lookup_image(image_token)[0] is not None
    now[0] += 61
    store.cleanup_expired()
    assert store.lookup_image(image_token)[1] == "expired"
    assert not prepared.path.exists()
    store.close()


def test_expired_prepared_files_are_removed_by_the_maintenance_thread(tmp_path):
    now = [1_000.0]
    media_store = MediaStore()
    token = add_image(media_store, "https://p3.douyinpic.com/1.jpg", 1)
    store = PhotoSaveJobStore(
        media_store,
        StubPreparer(tmp_path),
        tmp_path,
        ttl_seconds=60,
        image_grace_seconds=60,
        clock=lambda: now[0],
        cleanup_interval_seconds=0.05,
    )
    creation = store.create_jobs("auto-cleanup", [token])
    store.wait_for_all()
    manifest = store.read_manifest(creation.all_job_token)
    prepared = store.lookup_image(manifest.image_tokens[0])[0]
    assert prepared.path.exists()

    now[0] += 121
    deadline = time.monotonic() + 1.0
    while prepared.path.exists() and time.monotonic() < deadline:
        time.sleep(0.02)
    assert not prepared.path.exists()
    store.close()


def test_preparer_streams_each_source_to_disk_without_collecting_the_job_in_memory():
    source = (Path(__file__).parents[1] / "services" / "ios_image_prepare.py").read_text(encoding="utf-8")
    jobs = (Path(__file__).parents[1] / "services" / "photo_save_jobs.py").read_text(encoding="utf-8")
    assert "for chunk in self.http_client.iter_chunks" in source
    assert 'source_path.open("wb")' in source
    assert "response.content" not in source
    assert "BytesIO" not in source
    assert "max_workers=self.prepare_workers" in jobs
    assert "min(int(prepare_workers), 2)" in jobs
