from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def test_docker_and_gunicorn_configs_keep_single_process_token_store():
    dockerfile = (ROOT / "Dockerfile").read_text(encoding="utf-8")
    compose = (ROOT / "docker-compose.yml").read_text(encoding="utf-8")
    env_example = (ROOT / ".env.example").read_text(encoding="utf-8")
    gunicorn = (ROOT / "gunicorn.conf.py").read_text(encoding="utf-8")
    assert "gunicorn" in dockerfile.lower()
    assert "8000" in dockerfile
    assert "env_file" in compose
    assert "WORKERS=1" in env_example
    assert '127.0.0.1:' in gunicorn
    assert "requested_workers != 1" in gunicorn
    assert "workers" in gunicorn
    assert "threads" in gunicorn
    assert "ffmpeg" in dockerfile.lower()
    assert "media-extractor-data" in compose
    assert "GUNICORN_THREADS=8" in env_example
    assert "TIMEOUT=3600" in env_example
    assert "IOS_PHOTO_TEMP_DIR=" in env_example
    assert "PHOTO_SAVE_ALLOW_HTTP=true" in env_example
    assert "IOS_PHOTO_JOB_MAX_IMAGES=50" in env_example
    assert "PHOTO_SAVE_MANIFEST_READ_LIMIT=20" in env_example
    assert "FLASK_ENV=development" in env_example
    assert "IOS_PHOTO_JOB_MAX_TOTAL_BYTES=524288000" in env_example
    assert "IOS_PHOTO_PREPARE_WORKERS=2" in env_example


def test_nginx_forwards_range_and_disables_api_media_cache():
    nginx = (ROOT / "deploy" / "nginx-media-extractor.conf").read_text(encoding="utf-8")
    assert "Range" in nginx
    assert "If-Range" in nginx
    assert "proxy_cache off" in nginx
    assert "X-Forwarded-Proto" in nginx
    assert "location = /api/media/video" in nginx
    video_location = nginx[nginx.index("location = /api/media/video"):nginx.index("location = /api/media/image")]
    assert "proxy_buffering off" in video_location
    photo_location = nginx[nginx.index("location ~ ^/(api/photo-save-job|media/photo-save)/"):nginx.index("location = /ios-photo-callback")]
    assert "proxy_cache off" in photo_location
    assert "proxy_buffering off" in photo_location
    assert "access_log off" in photo_location
    assert 'Cache-Control "private, no-store"' in photo_location


def test_systemd_runs_unprivileged_and_limits_writable_paths():
    service = (ROOT / "deploy" / "media-extractor.service").read_text(encoding="utf-8")
    assert "User=mediaapp" in service
    assert "Group=mediaapp" in service
    assert "ReadWritePaths=/var/lib/media-extractor" in service
    assert "NoNewPrivileges=true" in service
    assert "wsgi:app" in service
