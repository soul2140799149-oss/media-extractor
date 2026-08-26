from pathlib import Path

from config import PROJECT_ROOT, _env_path, load_environment_config


def test_config_creates_only_configured_application_directories(monkeypatch, tmp_path):
    data = tmp_path / "data"
    monkeypatch.setenv("APP_DATA_DIR", str(data))
    monkeypatch.setenv("APP_TEMP_DIR", str(data / "tmp"))
    monkeypatch.setenv("APP_CACHE_DIR", str(data / "cache"))
    monkeypatch.setenv("APP_DOWNLOAD_DIR", str(data / "downloads"))
    monkeypatch.setenv("APP_LOG_DIR", str(data / "logs"))
    config = load_environment_config()
    assert Path(config["APP_DATA_DIR"]) == data
    assert Path(config["APP_TEMP_DIR"]).is_dir()
    assert Path(config["APP_CACHE_DIR"]).is_dir()
    assert Path(config["APP_DOWNLOAD_DIR"]).is_dir()
    assert Path(config["IOS_PHOTO_TEMP_DIR"]).is_dir()
    assert Path(config["APP_LOG_DIR"]).is_dir()
    assert not (data / "app.db").exists()


def test_ios_photo_limits_have_safe_defaults(monkeypatch, tmp_path):
    monkeypatch.setenv("APP_DATA_DIR", str(tmp_path))
    monkeypatch.delenv("IOS_PHOTO_JOB_MAX_IMAGES", raising=False)
    monkeypatch.delenv("IOS_PHOTO_JOB_MAX_TOTAL_BYTES", raising=False)
    monkeypatch.delenv("IOS_PHOTO_JOB_TTL_SECONDS", raising=False)
    monkeypatch.delenv("PHOTO_SAVE_ALLOW_HTTP", raising=False)
    monkeypatch.delenv("PHOTO_SAVE_MANIFEST_READ_LIMIT", raising=False)
    monkeypatch.delenv("IOS_PHOTO_JOB_MAX_MANIFEST_READS", raising=False)
    config = load_environment_config()
    assert config["IOS_PHOTO_SAVE_ENABLED"] is True
    assert config["PHOTO_SAVE_ALLOW_HTTP"] is False
    assert config["IOS_PHOTO_JOB_MAX_IMAGES"] == 50
    assert config["IOS_PHOTO_JOB_MAX_TOTAL_BYTES"] == 500 * 1024 * 1024
    assert config["IOS_PHOTO_JOB_TTL_SECONDS"] == 1800
    assert config["PHOTO_SAVE_MANIFEST_READ_LIMIT"] == 20
    assert config["IOS_PHOTO_JOB_MAX_MANIFEST_READS"] == 20
    assert config["IOS_PHOTO_PREPARE_WORKERS"] == 2


def test_photo_save_http_mode_is_explicitly_opt_in(monkeypatch, tmp_path):
    monkeypatch.setenv("APP_DATA_DIR", str(tmp_path))
    monkeypatch.setenv("PHOTO_SAVE_ALLOW_HTTP", "true")
    assert load_environment_config()["PHOTO_SAVE_ALLOW_HTTP"] is True


def test_debug_is_configurable_only_outside_production(monkeypatch, tmp_path):
    monkeypatch.setenv("APP_DATA_DIR", str(tmp_path))
    monkeypatch.setenv("DEBUG", "true")
    monkeypatch.setenv("FLASK_ENV", "development")
    assert load_environment_config()["DEBUG"] is True
    monkeypatch.setenv("FLASK_ENV", "production")
    assert load_environment_config()["DEBUG"] is False


def test_photo_manifest_limit_defaults_to_three_in_production_and_is_configurable(
    monkeypatch, tmp_path
):
    monkeypatch.setenv("APP_DATA_DIR", str(tmp_path))
    monkeypatch.setenv("FLASK_ENV", "production")
    monkeypatch.delenv("PHOTO_SAVE_MANIFEST_READ_LIMIT", raising=False)
    monkeypatch.delenv("IOS_PHOTO_JOB_MAX_MANIFEST_READS", raising=False)
    assert load_environment_config()["PHOTO_SAVE_MANIFEST_READ_LIMIT"] == 3

    monkeypatch.setenv("PHOTO_SAVE_MANIFEST_READ_LIMIT", "7")
    configured = load_environment_config()
    assert configured["PHOTO_SAVE_MANIFEST_READ_LIMIT"] == 7
    assert configured["IOS_PHOTO_JOB_MAX_MANIFEST_READS"] == 7


def test_integer_and_boolean_environment_values_are_safely_parsed(monkeypatch, tmp_path):
    monkeypatch.setenv("APP_DATA_DIR", str(tmp_path))
    monkeypatch.setenv("TEMP_FILE_TTL_HOURS", "not-an-integer")
    monkeypatch.setenv("TRUST_PROXY_HEADERS", "yes")
    config = load_environment_config()
    assert config["TEMP_FILE_TTL_HOURS"] == 24
    assert config["TRUST_PROXY_HEADERS"] is True


def test_relative_runtime_paths_are_resolved_from_project_root(monkeypatch, tmp_path):
    monkeypatch.setenv("TEST_RELATIVE_PATH", ".runtime-test")
    resolved = _env_path("TEST_RELATIVE_PATH", tmp_path)
    assert resolved == PROJECT_ROOT / ".runtime-test"


def test_production_example_secret_emits_warning(monkeypatch, tmp_path, caplog):
    monkeypatch.setenv("APP_DATA_DIR", str(tmp_path))
    monkeypatch.setenv("FLASK_ENV", "production")
    monkeypatch.setenv("SECRET_KEY", "change-me")
    load_environment_config()
    assert "example value" in caplog.text
