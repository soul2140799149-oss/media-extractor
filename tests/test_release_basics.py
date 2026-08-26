from __future__ import annotations

from pathlib import Path

from app import create_app


ROOT = Path(__file__).resolve().parents[1]


def test_home_page_opens_without_platform_network_access():
    app = create_app({"TESTING": True})
    response = app.test_client().get("/")
    assert response.status_code == 200
    assert "媒体提取器" in response.get_data(as_text=True)


def test_required_public_routes_are_registered():
    app = create_app({"TESTING": True})
    rules = {rule.rule for rule in app.url_map.iter_rules()}
    assert {
        "/",
        "/healthz",
        "/api/parse",
        "/api/media/image",
        "/api/media/video",
        "/api/download-all",
    }.issubset(rules)


def test_invalid_share_text_returns_a_json_error_without_network_access():
    app = create_app({"TESTING": True})
    response = app.test_client().post("/api/parse", json={"text": "这不是媒体链接"})
    payload = response.get_json()
    assert response.status_code == 400
    assert payload["success"] is False
    assert payload["error"]


def test_release_config_and_download_placeholder_are_portable():
    example = (ROOT / ".env.example").read_text(encoding="utf-8")
    assert "HOST=0.0.0.0" in example
    assert "PORT=5000" in example
    assert "APP_DOWNLOAD_DIR=downloads" in example
    assert "SECRET_KEY=\n" in example
    assert "C:\\Users\\" not in example
    assert "D:\\" not in example
    assert (ROOT / "downloads" / ".gitkeep").is_file()
