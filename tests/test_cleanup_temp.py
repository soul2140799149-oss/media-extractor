import os
import time
from pathlib import Path

import pytest

from scripts.cleanup_temp import cleanup_expired_files
from services.maintenance import MaintenanceService


def _age(path: Path, hours: int) -> None:
    timestamp = time.time() - hours * 3600
    os.utime(path, (timestamp, timestamp))


def test_cleanup_keeps_new_files_and_removes_expired_files(tmp_path):
    root = tmp_path / "tmp"
    root.mkdir()
    fresh = root / "fresh.zip"
    expired = root / "expired.zip"
    fresh.write_bytes(b"fresh")
    expired.write_bytes(b"old")
    _age(expired, 8)
    examined, removed = cleanup_expired_files([root], ttl_hours=6)
    assert examined == 2
    assert removed == 1
    assert fresh.exists()
    assert not expired.exists()


def test_cleanup_dry_run_and_expired_part_files_are_deleted(tmp_path):
    root = tmp_path / "cache"
    root.mkdir()
    old = root / "old.cache"
    active = root / "active.part"
    old.write_bytes(b"old")
    active.write_bytes(b"in-progress")
    _age(old, 8)
    _age(active, 8)
    _, matched = cleanup_expired_files([root], ttl_hours=6, dry_run=True)
    assert matched == 2
    assert old.exists() and active.exists()
    cleanup_expired_files([root], ttl_hours=6)
    assert not old.exists()
    assert not active.exists()


def test_cleanup_does_not_touch_files_outside_allowed_roots(tmp_path):
    root = tmp_path / "tmp"
    root.mkdir()
    outside = tmp_path / "outside.zip"
    outside.write_bytes(b"outside")
    _age(outside, 8)
    cleanup_expired_files([root], ttl_hours=6)
    assert outside.exists()


def test_cleanup_does_not_follow_symlinks(tmp_path):
    root = tmp_path / "tmp"
    outside_dir = tmp_path / "outside"
    root.mkdir()
    outside_dir.mkdir()
    outside = outside_dir / "keep.zip"
    outside.write_bytes(b"outside")
    _age(outside, 8)
    link = root / "linked-outside"
    try:
        link.symlink_to(outside_dir, target_is_directory=True)
    except OSError as exc:
        pytest.skip(f"symlink creation unavailable: {exc.__class__.__name__}")
    cleanup_expired_files([root], ttl_hours=6)
    assert outside.exists()


def test_cleanup_command_includes_ios_photo_temp_root():
    source = (Path(__file__).parents[1] / "scripts" / "cleanup_temp.py").read_text(encoding="utf-8")
    assert 'Path(config["IOS_PHOTO_TEMP_DIR"])' in source
    assert 'Path(config["APP_DOWNLOAD_DIR"])' in source
    assert 'Path(config["APP_LOG_DIR"])' in source


def test_background_maintenance_runs_cleanup_and_callbacks(tmp_path):
    root = tmp_path / "tmp"
    root.mkdir()
    expired = root / "expired.part"
    expired.write_bytes(b"old")
    _age(expired, 25)
    callbacks = []
    service = MaintenanceService(
        [root],
        ttl_hours=24,
        interval_seconds=3600,
        cleanup_callbacks=(lambda: callbacks.append("ran"),),
    )
    try:
        assert callbacks == ["ran"]
        assert not expired.exists()
    finally:
        service.close()


def test_cleanup_preserves_current_bounded_log(tmp_path):
    root = tmp_path / "logs"
    root.mkdir()
    active = root / "service.active.log"
    rotated = root / "service.active.log.1"
    active.write_text("current", encoding="utf-8")
    rotated.write_text("old", encoding="utf-8")
    _age(active, 25)
    _age(rotated, 25)
    cleanup_expired_files([root], ttl_hours=24)
    assert active.exists()
    assert not rotated.exists()


def test_cleanup_preserves_gitkeep_placeholder(tmp_path):
    root = tmp_path / "downloads"
    root.mkdir()
    placeholder = root / ".gitkeep"
    expired = root / "expired.bin"
    placeholder.write_bytes(b"")
    expired.write_bytes(b"old")
    _age(placeholder, 25)
    _age(expired, 25)
    cleanup_expired_files([root], ttl_hours=24)
    assert placeholder.exists()
    assert not expired.exists()
