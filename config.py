from __future__ import annotations

import logging
import os
import secrets
import tempfile
from pathlib import Path

from dotenv import load_dotenv


PROJECT_ROOT = Path(__file__).resolve().parent

# Keep documented local/deployment .env files functional while allowing real
# process environment variables to take precedence.
load_dotenv(PROJECT_ROOT / ".env", override=False)


def _env_int(name: str, default: int, minimum: int, maximum: int) -> int:
    raw = os.getenv(name)
    if raw is None or not raw.strip():
        return default
    try:
        value = int(raw)
    except ValueError:
        logging.getLogger(__name__).warning("Invalid integer for %s; using default", name)
        return default
    return max(minimum, min(value, maximum))


def _env_bool(name: str, default: bool = False) -> bool:
    raw = os.getenv(name)
    if raw is None:
        return default
    return raw.strip().lower() in {"1", "true", "yes", "on"}


def _env_path(name: str, default: Path) -> Path:
    raw = os.getenv(name, "").strip()
    if not raw:
        return default
    path = Path(raw).expanduser()
    return path if path.is_absolute() else PROJECT_ROOT / path


def load_environment_config() -> dict[str, object]:
    flask_env = os.getenv("FLASK_ENV", "development").strip().lower()
    manifest_read_default = 3 if flask_env == "production" else 20
    legacy_manifest_read_limit = _env_int(
        "IOS_PHOTO_JOB_MAX_MANIFEST_READS",
        manifest_read_default,
        1,
        100,
    )
    manifest_read_limit = _env_int(
        "PHOTO_SAVE_MANIFEST_READ_LIMIT",
        legacy_manifest_read_limit,
        1,
        100,
    )
    secret_key = os.getenv("SECRET_KEY", "").strip()
    if not secret_key:
        secret_key = secrets.token_hex(32)
        message = "SECRET_KEY is not configured; using an ephemeral key for this process"
        if flask_env == "production":
            message += "; configure a persistent random value before public deployment"
        logging.getLogger(__name__).warning(message)
    elif flask_env == "production" and secret_key.lower() in {
        "change-me", "replace-me", "replace-with-a-long-random-value"
    }:
        logging.getLogger(__name__).warning(
            "SECRET_KEY still uses an example value; replace it before public deployment"
        )
    default_data_dir = Path(tempfile.gettempdir()) / "media-extractor"
    data_dir = _env_path("APP_DATA_DIR", default_data_dir)
    temp_dir = _env_path("APP_TEMP_DIR", data_dir / "tmp")
    cache_dir = _env_path("APP_CACHE_DIR", data_dir / "cache")
    download_dir = _env_path("APP_DOWNLOAD_DIR", data_dir / "downloads")
    ios_photo_temp_dir = _env_path("IOS_PHOTO_TEMP_DIR", data_dir / "ios-photo-tmp")
    log_dir = _env_path("APP_LOG_DIR", data_dir / "logs")
    for directory in (
        data_dir,
        temp_dir,
        cache_dir,
        download_dir,
        ios_photo_temp_dir,
        log_dir,
    ):
        directory.mkdir(parents=True, exist_ok=True)
    return {
        "APP_BASE_URL": os.getenv("APP_BASE_URL", "").strip(),
        "SECRET_KEY": secret_key,
        "HOST": os.getenv("HOST", "0.0.0.0").strip() or "0.0.0.0",
        "PORT": _env_int("PORT", 5000, 1, 65535),
        "LOG_LEVEL": os.getenv("LOG_LEVEL", "WARNING").strip().upper() or "WARNING",
        "LOG_TO_FILE": _env_bool("LOG_TO_FILE", False),
        "LOG_FILE_MAX_BYTES": _env_int("LOG_FILE_MAX_BYTES", 2 * 1024 * 1024, 64 * 1024, 50 * 1024 * 1024),
        "LOG_FILE_BACKUP_COUNT": _env_int("LOG_FILE_BACKUP_COUNT", 1, 0, 5),
        "TRUST_PROXY_HEADERS": _env_bool("TRUST_PROXY_HEADERS", False),
        # Optional administrator-controlled outbound HTTP(S) proxy. It is never
        # accepted from a browser request.
        "OUTBOUND_PROXY_URL": os.getenv("OUTBOUND_PROXY_URL", "").strip(),
        "APP_DATA_DIR": data_dir,
        "APP_TEMP_DIR": temp_dir,
        "APP_CACHE_DIR": cache_dir,
        "APP_DOWNLOAD_DIR": download_dir,
        "IOS_PHOTO_TEMP_DIR": ios_photo_temp_dir,
        "APP_LOG_DIR": log_dir,
        "TEMP_FILE_TTL_HOURS": _env_int("TEMP_FILE_TTL_HOURS", 24, 1, 720),
        "TEMP_CLEANUP_INTERVAL_SECONDS": _env_int(
            "TEMP_CLEANUP_INTERVAL_SECONDS", 3600, 60, 86400
        ),
        "MEDIA_TOKEN_TTL": _env_int("MEDIA_TOKEN_TTL", 3600, 60, 86400),
        "MEDIA_STORE_MAX_ENTRIES": _env_int("MEDIA_STORE_MAX_ENTRIES", 5000, 100, 20000),
        "MEDIA_STORE_MAX_TASKS": _env_int("MEDIA_STORE_MAX_TASKS", 1000, 10, 10000),
        "PARSE_RATE_LIMIT_PER_MINUTE": _env_int(
            "PARSE_RATE_LIMIT_PER_MINUTE", 30, 1, 600
        ),
        "DOWNLOAD_RATE_LIMIT_PER_MINUTE": _env_int(
            "DOWNLOAD_RATE_LIMIT_PER_MINUTE", 10, 1, 300
        ),
        "MAX_IMAGES_PER_POST": _env_int("MAX_IMAGES_PER_POST", 100, 1, 200),
        "MAX_CANDIDATES_PER_IMAGE": _env_int("MAX_CANDIDATES_PER_IMAGE", 12, 1, 30),
        "MAX_CANDIDATES_PER_VIDEO": _env_int("MAX_CANDIDATES_PER_VIDEO", 60, 1, 60),
        "VIDEO_PROBE_BYTES": _env_int("VIDEO_PROBE_BYTES", 64 * 1024, 16 * 1024, 64 * 1024),
        "MEDIA_CANDIDATE_ALGORITHM_VERSION": os.getenv(
            "MEDIA_CANDIDATE_ALGORITHM_VERSION", "2026-07-v3"
        ).strip() or "2026-07-v3",
        "IMAGE_PREVIEW_ALGORITHM_VERSION": os.getenv(
            "IMAGE_PREVIEW_ALGORITHM_VERSION", "2026-07-preview-v1"
        ).strip() or "2026-07-preview-v1",
        "IMAGE_PREVIEW_MAX_EDGE": _env_int("IMAGE_PREVIEW_MAX_EDGE", 1080, 480, 2048),
        "IMAGE_PREVIEW_JPEG_QUALITY": _env_int("IMAGE_PREVIEW_JPEG_QUALITY", 88, 70, 95),
        "DOUYIN_VIDEO_CANDIDATE_VERSION": os.getenv(
            "DOUYIN_VIDEO_CANDIDATE_VERSION", "douyin-video-formats-v5"
        ).strip() or "douyin-video-formats-v5",
        "DOUYIN_DOWNLOAD_PLAN_VERSION": os.getenv(
            "DOUYIN_DOWNLOAD_PLAN_VERSION", "douyin-download-plan-v2"
        ).strip() or "douyin-download-plan-v2",
        "DOUYIN_CAPTURE_VERSION": os.getenv(
            "DOUYIN_CAPTURE_VERSION", "capture-unavailable-v1"
        ).strip() or "capture-unavailable-v1",
        "MEDIA_RECURSION_DEPTH": _env_int("MEDIA_RECURSION_DEPTH", 5, 1, 10),
        "MEDIA_RECURSION_NODES": _env_int("MEDIA_RECURSION_NODES", 200, 20, 2000),
        "CANDIDATE_RETRY_BACKOFF_MS": _env_int("CANDIDATE_RETRY_BACKOFF_MS", 150, 0, 2000),
        "MAX_IMAGE_SIZE": _env_int(
            "MAX_IMAGE_SIZE", 30 * 1024 * 1024, 1024 * 1024, 200 * 1024 * 1024
        ),
        "MAX_VIDEO_SIZE": _env_int(
            "MAX_VIDEO_SIZE", 2 * 1024 * 1024 * 1024, 10 * 1024 * 1024, 10 * 1024 * 1024 * 1024
        ),
        # Twitter uses a separate large-transfer ceiling. This does not allocate RAM.
        "MAX_VIDEO_BYTES": _env_int(
            "MAX_VIDEO_BYTES", 8 * 1024 * 1024 * 1024, 10 * 1024 * 1024, 10 * 1024 * 1024 * 1024
        ),
        "VIDEO_STREAM_CHUNK_BYTES": _env_int(
            "VIDEO_STREAM_CHUNK_BYTES", 1024 * 1024, 64 * 1024, 2 * 1024 * 1024
        ),
        "MAX_CONCURRENT_VIDEO_STREAMS": _env_int("MAX_CONCURRENT_VIDEO_STREAMS", 2, 1, 16),
        "TWITTER_ENABLED": _env_bool("TWITTER_ENABLED", True),
        "TWITTER_SYNDICATION_PROVIDER_ENABLED": _env_bool(
            "TWITTER_SYNDICATION_PROVIDER_ENABLED", True
        ),
        "TWITTER_SYNDICATION_TIMEOUT_SECONDS": _env_int(
            "TWITTER_SYNDICATION_TIMEOUT_SECONDS", 15, 2, 30
        ),
        "FXTWITTER_PROVIDER_ENABLED": _env_bool("FXTWITTER_PROVIDER_ENABLED", True),
        "FXTWITTER_TIMEOUT_SECONDS": _env_int("FXTWITTER_TIMEOUT_SECONDS", 15, 2, 30),
        "FXTWITTER_MAX_ATTEMPTS": _env_int("FXTWITTER_MAX_ATTEMPTS", 2, 1, 2),
        "TWITTER_PLAYWRIGHT_PROVIDER_ENABLED": _env_bool(
            "TWITTER_PLAYWRIGHT_PROVIDER_ENABLED", True
        ),
        "TWITTER_PLAYWRIGHT_TIMEOUT_SECONDS": _env_int(
            "TWITTER_PLAYWRIGHT_TIMEOUT_SECONDS", 25, 10, 45
        ),
        "MAX_TOTAL_DOWNLOAD_SIZE": _env_int(
            "MAX_TOTAL_DOWNLOAD_SIZE", 250 * 1024 * 1024, 10 * 1024 * 1024, 2 * 1024 * 1024 * 1024
        ),
        "BATCH_DOWNLOAD_TIMEOUT_SECONDS": _env_int(
            "BATCH_DOWNLOAD_TIMEOUT_SECONDS", 300, 30, 1800
        ),
        "IOS_PHOTO_SAVE_ENABLED": _env_bool("IOS_PHOTO_SAVE_ENABLED", True),
        "PHOTO_SAVE_ALLOW_HTTP": _env_bool("PHOTO_SAVE_ALLOW_HTTP", False),
        "IOS_PHOTO_JOB_MAX_IMAGES": _env_int("IOS_PHOTO_JOB_MAX_IMAGES", 50, 1, 200),
        "IOS_PHOTO_JOB_MAX_ACTIVE_JOBS": _env_int(
            "IOS_PHOTO_JOB_MAX_ACTIVE_JOBS", 1000, 10, 10000
        ),
        "IOS_PHOTO_JOB_MAX_TOTAL_BYTES": _env_int(
            "IOS_PHOTO_JOB_MAX_TOTAL_BYTES",
            500 * 1024 * 1024,
            10 * 1024 * 1024,
            2 * 1024 * 1024 * 1024,
        ),
        "IOS_PHOTO_JOB_TTL_SECONDS": _env_int("IOS_PHOTO_JOB_TTL_SECONDS", 1800, 300, 86400),
        "IOS_PHOTO_IMAGE_GRACE_SECONDS": _env_int("IOS_PHOTO_IMAGE_GRACE_SECONDS", 300, 60, 3600),
        "PHOTO_SAVE_MANIFEST_READ_LIMIT": manifest_read_limit,
        # Compatibility alias for existing deployments; the new variable wins.
        "IOS_PHOTO_JOB_MAX_MANIFEST_READS": manifest_read_limit,
        "IOS_PHOTO_PREPARE_WORKERS": _env_int("IOS_PHOTO_PREPARE_WORKERS", 2, 1, 2),
        "FLASK_ENV": flask_env,
        "PRODUCTION": flask_env == "production",
        "DEBUG": _env_bool("DEBUG", False) and flask_env != "production",
        "SESSION_COOKIE_SECURE": _env_bool("SESSION_COOKIE_SECURE", flask_env == "production"),
        "SESSION_COOKIE_HTTPONLY": True,
        "SESSION_COOKIE_SAMESITE": "Lax",
        "MAX_CONTENT_LENGTH": 64 * 1024,
        "JSON_AS_ASCII": False,
    }
