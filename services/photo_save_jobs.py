from __future__ import annotations

import atexit
import logging
import secrets
import threading
import time
from concurrent.futures import Executor, Future, ThreadPoolExecutor
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable

from services.ios_image_prepare import IOSImagePrepareError, PreparedIOSImage


class PhotoSaveJobError(RuntimeError):
    def __init__(
        self,
        code: str,
        message: str,
        status_code: int,
        *,
        details: dict[str, object] | None = None,
    ) -> None:
        super().__init__(message)
        self.code = code
        self.status_code = status_code
        self.details = details or {}


@dataclass(frozen=True)
class PhotoSaveCreation:
    all_job_token: str
    single_job_tokens: tuple[str, ...]
    expires_at: float


@dataclass(frozen=True)
class PhotoSaveManifest:
    job_id: str
    status: str
    image_tokens: tuple[str, ...]
    total_count: int
    ready_count: int
    failed_count: int
    expires_at: float


@dataclass
class PreparedImageRecord:
    token: str
    source_media_token: str
    index: int
    expires_at: float
    status: str = "preparing"
    path: Path | None = None
    content_type: str = ""
    extension: str = ""
    size: int = 0
    width: int = 0
    height: int = 0
    error_code: str = ""


@dataclass
class PhotoJobRecord:
    token: str
    job_id: str
    title: str
    image_tokens: tuple[str, ...]
    expires_at: float
    manifest_reads: int = 0
    urls_text_reads: int = 0


class PhotoSaveJobStore:
    """Bounded in-process jobs backed by prepared image files on SSD."""

    def __init__(
        self,
        media_store: Any,
        preparer: Any,
        temp_dir: Path,
        *,
        ttl_seconds: int = 1800,
        image_grace_seconds: int = 300,
        max_manifest_reads: int = 3,
        max_images: int = 50,
        max_active_jobs: int = 1000,
        max_total_bytes: int = 500 * 1024 * 1024,
        prepare_workers: int = 2,
        clock: Callable[[], float] = time.time,
        executor: Executor | None = None,
        cleanup_interval_seconds: float | None = None,
    ) -> None:
        self.media_store = media_store
        self.preparer = preparer
        self.temp_dir = Path(temp_dir)
        self.temp_dir.mkdir(parents=True, exist_ok=True)
        self.ttl_seconds = max(60, int(ttl_seconds))
        self.image_grace_seconds = max(60, int(image_grace_seconds))
        self.max_manifest_reads = max(1, int(max_manifest_reads))
        self.max_images = max(1, int(max_images))
        self.max_active_jobs = max(10, int(max_active_jobs))
        self.max_total_bytes = max(1024 * 1024, int(max_total_bytes))
        self.prepare_workers = max(1, min(int(prepare_workers), 2))
        self.clock = clock
        self.logger = logging.getLogger(__name__)
        self._lock = threading.Lock()
        self._jobs: dict[str, PhotoJobRecord] = {}
        self._images: dict[str, PreparedImageRecord] = {}
        self._expired_jobs: dict[str, float] = {}
        self._expired_images: dict[str, float] = {}
        self._futures: set[Future[Any]] = set()
        self._executor = executor or ThreadPoolExecutor(
            max_workers=self.prepare_workers,
            thread_name_prefix="ios-photo-prepare",
        )
        self._owns_executor = executor is None
        self._closed = False
        self._cleanup_stop = threading.Event()
        self._cleanup_interval_seconds = max(
            0.05,
            float(cleanup_interval_seconds)
            if cleanup_interval_seconds is not None
            else min(60.0, self.ttl_seconds / 4),
        )
        self._remove_orphaned_files()
        self._cleanup_thread = threading.Thread(
            target=self._cleanup_loop,
            name="ios-photo-cleanup",
            daemon=True,
        )
        self._cleanup_thread.start()
        if self._owns_executor:
            atexit.register(self.close)

    def create_jobs(self, title: str, media_tokens: list[str]) -> PhotoSaveCreation:
        if not media_tokens:
            raise PhotoSaveJobError("PHOTO_SAVE_NO_IMAGES", "当前没有可保存到相册的图片。", 400)
        if len(media_tokens) > self.max_images:
            raise PhotoSaveJobError(
                "PHOTO_SAVE_TOO_MANY_IMAGES",
                f"相册任务最多支持 {self.max_images} 张图片。",
                413,
            )

        source_records: list[Any] = []
        for media_token in media_tokens:
            record = self.media_store.get_media(media_token, expected_kind="image")
            if record is None or record.purpose != "image_download_original":
                raise PhotoSaveJobError(
                    "PHOTO_SAVE_INVALID_MEDIA_TOKEN",
                    "相册任务只能引用本次解析得到的原图。",
                    403,
                )
            source_records.append(record)

        now = self.clock()
        expires_at = now + self.ttl_seconds
        image_expires_at = expires_at + self.image_grace_seconds
        with self._lock:
            self._purge_locked(now)
            required_jobs = len(media_tokens) + 1
            if len(self._jobs) + required_jobs > self.max_active_jobs:
                raise PhotoSaveJobError(
                    "PHOTO_SAVE_BUSY",
                    "当前相册任务较多，请稍后重新解析。",
                    429,
                )
            image_tokens: list[str] = []
            for index, source_media_token in enumerate(media_tokens, start=1):
                image_token = self._token()
                image_tokens.append(image_token)
                self._images[image_token] = PreparedImageRecord(
                    token=image_token,
                    source_media_token=source_media_token,
                    index=index,
                    expires_at=image_expires_at,
                )

            all_job_token = self._add_job_locked(title, tuple(image_tokens), expires_at)
            single_job_tokens = tuple(
                self._add_job_locked(title, (image_token,), expires_at)
                for image_token in image_tokens
            )

        work = list(zip(image_tokens, source_records, strict=True))
        try:
            future = self._executor.submit(self._prepare_batch, work)
        except Exception as exc:
            with self._lock:
                self._jobs.pop(all_job_token, None)
                for token in single_job_tokens:
                    self._jobs.pop(token, None)
                for token in image_tokens:
                    image = self._images.pop(token, None)
                    if image is not None and image.path is not None:
                        image.path.unlink(missing_ok=True)
            raise PhotoSaveJobError(
                "PHOTO_SAVE_PREPARE_UNAVAILABLE",
                "相册图片准备服务暂时不可用，请稍后再试。",
                503,
            ) from exc
        with self._lock:
            self._futures.add(future)
        future.add_done_callback(self._future_finished)
        return PhotoSaveCreation(all_job_token, single_job_tokens, expires_at)

    def status(self, job_token: str) -> dict[str, Any]:
        with self._lock:
            now = self.clock()
            self._purge_locked(now)
            job = self._jobs.get(job_token)
            if job is None:
                raise self._missing_job_error(job_token)
            images = [self._images.get(token) for token in job.image_tokens]
            return self._status_payload(job, images)

    def read_manifest(self, job_token: str) -> PhotoSaveManifest:
        return self._read_ready_job(job_token, counter="manifest")

    def read_urls_text(self, job_token: str) -> PhotoSaveManifest:
        return self._read_ready_job(job_token, counter="urls_text")

    def _read_ready_job(self, job_token: str, *, counter: str) -> PhotoSaveManifest:
        with self._lock:
            now = self.clock()
            self._purge_locked(now)
            job = self._jobs.get(job_token)
            if job is None:
                raise self._missing_job_error(job_token)
            images = [self._images.get(token) for token in job.image_tokens]
            payload = self._status_payload(job, images)
            if payload["status"] == "preparing":
                raise PhotoSaveJobError(
                    "PHOTO_SAVE_JOB_PREPARING",
                    "图片仍在准备，请稍后重试。",
                    409,
                )
            if payload["status"] == "failed":
                raise PhotoSaveJobError(
                    "PHOTO_SAVE_JOB_FAILED",
                    "图片准备全部失败，请重新解析。",
                    422,
                )
            is_urls_text = counter == "urls_text"
            current_reads = job.urls_text_reads if is_urls_text else job.manifest_reads
            if current_reads >= self.max_manifest_reads:
                error_code = (
                    "PHOTO_SAVE_URLS_TEXT_READ_LIMIT"
                    if is_urls_text
                    else "PHOTO_SAVE_MANIFEST_READ_LIMIT"
                )
                resource_name = "图片 URL 清单" if is_urls_text else "相册任务"
                raise PhotoSaveJobError(
                    error_code,
                    (
                        f"{resource_name}读取次数已用完，请重新解析。"
                        f" job_id={job.job_id}，当前读取次数={current_reads}，"
                        f"最大读取次数={self.max_manifest_reads}。"
                    ),
                    410,
                    details={
                        "job_id": job.job_id,
                        "current_reads": current_reads,
                        "max_reads": self.max_manifest_reads,
                    },
                )
            if is_urls_text:
                job.urls_text_reads += 1
            else:
                job.manifest_reads += 1
            ready_tokens = tuple(
                image.token
                for image in images
                if image is not None and image.status == "ready" and image.path is not None
            )
            return PhotoSaveManifest(
                job_id=job.job_id,
                status=str(payload["status"]),
                image_tokens=ready_tokens,
                total_count=int(payload["total_count"]),
                ready_count=int(payload["ready_count"]),
                failed_count=int(payload["failed_count"]),
                expires_at=job.expires_at,
            )

    def lookup_image(self, image_token: str) -> tuple[PreparedImageRecord | None, str]:
        with self._lock:
            now = self.clock()
            self._purge_locked(now)
            image = self._images.get(image_token)
            if image is not None:
                return image, "valid"
            if image_token in self._expired_images:
                return None, "expired"
            return None, "not_found"

    def cleanup_expired(self) -> int:
        with self._lock:
            before = len(self._images)
            self._purge_locked(self.clock())
            return before - len(self._images)

    def wait_for_all(self, timeout: float = 10.0) -> None:
        deadline = time.monotonic() + timeout
        while True:
            with self._lock:
                futures = tuple(self._futures)
            if not futures:
                return
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("iOS photo preparation did not finish in time")
            futures[0].result(timeout=remaining)

    def close(self) -> None:
        with self._lock:
            if self._closed:
                return
            self._closed = True
        self._cleanup_stop.set()
        if self._cleanup_thread is not threading.current_thread():
            self._cleanup_thread.join(timeout=1.0)
        if self._owns_executor:
            self._executor.shutdown(wait=False, cancel_futures=True)

    def _cleanup_loop(self) -> None:
        while not self._cleanup_stop.wait(self._cleanup_interval_seconds):
            try:
                self.cleanup_expired()
            except Exception as exc:
                self.logger.warning(
                    "iOS photo cleanup failed error_type=%s",
                    exc.__class__.__name__,
                )

    def _add_job_locked(self, title: str, image_tokens: tuple[str, ...], expires_at: float) -> str:
        token = self._token()
        self._jobs[token] = PhotoJobRecord(
            token=token,
            job_id=secrets.token_urlsafe(16),
            title=title,
            image_tokens=image_tokens,
            expires_at=expires_at,
        )
        return token

    def _prepare_batch(self, work: list[tuple[str, Any]]) -> None:
        total_bytes = 0
        for image_token, record in work:
            with self._lock:
                image = self._images.get(image_token)
                if self._closed or image is None or image.expires_at <= self.clock():
                    return
            try:
                prepared: PreparedIOSImage = self.preparer.prepare(record, self._image_index(image_token))
                if total_bytes + prepared.size > self.max_total_bytes:
                    prepared.path.unlink(missing_ok=True)
                    self._mark_failed(image_token, "total_size_limit")
                    continue
                total_bytes += prepared.size
                self._mark_ready(image_token, prepared)
            except IOSImagePrepareError as exc:
                self._mark_failed(image_token, "prepare_failed")
                self.logger.warning(
                    "iOS photo image preparation failed error_type=%s",
                    exc.__class__.__name__,
                )
            except Exception as exc:
                self._mark_failed(image_token, "prepare_failed")
                self.logger.error(
                    "iOS photo image preparation failed error_type=%s",
                    exc.__class__.__name__,
                )

    def _image_index(self, image_token: str) -> int:
        with self._lock:
            image = self._images.get(image_token)
            return image.index if image is not None else 0

    def _mark_ready(self, image_token: str, prepared: PreparedIOSImage) -> None:
        with self._lock:
            image = self._images.get(image_token)
            if image is None or image.expires_at <= self.clock():
                prepared.path.unlink(missing_ok=True)
                return
            image.status = "ready"
            image.path = prepared.path
            image.content_type = prepared.content_type
            image.extension = prepared.extension
            image.size = prepared.size
            image.width = prepared.width
            image.height = prepared.height

    def _mark_failed(self, image_token: str, error_code: str) -> None:
        with self._lock:
            image = self._images.get(image_token)
            if image is None:
                return
            image.status = "failed"
            image.error_code = error_code

    def _future_finished(self, future: Future[Any]) -> None:
        with self._lock:
            self._futures.discard(future)
        try:
            future.result()
        except Exception as exc:
            self.logger.error(
                "iOS photo preparation worker crashed error_type=%s",
                exc.__class__.__name__,
            )

    def _status_payload(
        self,
        job: PhotoJobRecord,
        images: list[PreparedImageRecord | None],
    ) -> dict[str, Any]:
        ready = sum(bool(image and image.status == "ready" and image.path) for image in images)
        failed = sum(bool(image is None or image.status == "failed") for image in images)
        preparing = len(images) - ready - failed
        if preparing:
            status = "preparing"
        elif ready == 0:
            status = "failed"
        elif failed:
            status = "ready_partial"
        else:
            status = "ready"
        return {
            "status": status,
            "total_count": len(images),
            "ready_count": ready,
            "failed_count": failed,
            "preparing_count": preparing,
            "expires_at": utc_iso(job.expires_at),
            "manifest_reads": job.manifest_reads,
            "manifest_reads_remaining": max(0, self.max_manifest_reads - job.manifest_reads),
            "urls_text_reads": job.urls_text_reads,
            "urls_text_reads_remaining": max(0, self.max_manifest_reads - job.urls_text_reads),
            "items": [
                {
                    "index": position,
                    "status": image.status if image is not None else "failed",
                    **(
                        {"error_code": image.error_code}
                        if image is not None and image.status == "failed"
                        else {}
                    ),
                }
                for position, image in enumerate(images, start=1)
            ],
        }

    def _missing_job_error(self, token: str) -> PhotoSaveJobError:
        if token in self._expired_jobs:
            code = "PHOTO_SAVE_JOB_EXPIRED"
        else:
            code = "PHOTO_SAVE_JOB_NOT_FOUND"
        return PhotoSaveJobError(code, "相册任务不存在或已失效，请重新解析。", 410)

    def _purge_locked(self, now: float) -> None:
        for token, job in list(self._jobs.items()):
            if job.expires_at <= now:
                self._jobs.pop(token, None)
                self._expired_jobs[token] = now
        for token, image in list(self._images.items()):
            if image.expires_at <= now:
                self._images.pop(token, None)
                self._expired_images[token] = now
                if image.path is not None:
                    image.path.unlink(missing_ok=True)
        retention = max(self.ttl_seconds, self.image_grace_seconds)
        self._expired_jobs = {
            token: expired_at
            for token, expired_at in self._expired_jobs.items()
            if expired_at + retention > now
        }
        self._expired_images = {
            token: expired_at
            for token, expired_at in self._expired_images.items()
            if expired_at + retention > now
        }

    def _remove_orphaned_files(self) -> None:
        cutoff = self.clock() - (self.ttl_seconds + self.image_grace_seconds)
        for path in self.temp_dir.glob("ios-photo-*"):
            try:
                if path.is_file() and path.stat().st_mtime < cutoff:
                    path.unlink(missing_ok=True)
            except OSError:
                continue

    @staticmethod
    def _token() -> str:
        # token_urlsafe(32) starts from 256 bits of cryptographically secure entropy.
        return secrets.token_urlsafe(32)


def abbreviated_token(token: str) -> str:
    value = str(token or "")
    if len(value) <= 8:
        return "<redacted>"
    return f"{value[:4]}...{value[-4:]}"


def utc_iso(timestamp: float) -> str:
    return datetime.fromtimestamp(timestamp, tz=timezone.utc).isoformat().replace("+00:00", "Z")
