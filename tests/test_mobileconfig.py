from __future__ import annotations

import plistlib
import uuid
from pathlib import Path

import pytest
from PIL import Image

from app import create_app
from mobileconfig import generate_mobileconfig_bytes
from mobileconfig.generate_mobileconfig import MobileConfigError


ROOT = Path(__file__).resolve().parents[1]
ICON = ROOT / "static" / "icons" / "apple-touch-icon.png"


def parsed_profile(url="https://media.example.com"):
    data = generate_mobileconfig_bytes(url=url, icon_bytes=ICON.read_bytes())
    return plistlib.loads(data)


def test_mobileconfig_is_valid_single_webclip_plist():
    profile = parsed_profile()
    assert profile["PayloadType"] == "Configuration"
    assert len(profile["PayloadContent"]) == 1
    webclip = profile["PayloadContent"][0]
    assert webclip["PayloadType"] == "com.apple.webClip.managed"
    assert webclip["URL"] == "https://media.example.com"
    assert webclip["FullScreen"] is True
    assert webclip["IsRemovable"] is True
    uuid.UUID(profile["PayloadUUID"])
    uuid.UUID(webclip["PayloadUUID"])
    assert webclip["Icon"].startswith(b"\x89PNG\r\n\x1a\n")


def test_profile_contains_no_certificate_vpn_proxy_or_mdm_payload():
    profile = parsed_profile()
    payload_types = [profile["PayloadType"]] + [item["PayloadType"] for item in profile["PayloadContent"]]
    assert payload_types == ["Configuration", "com.apple.webClip.managed"]


def test_icon_is_readable_square_png():
    with Image.open(ICON) as icon:
        assert icon.format == "PNG"
        assert icon.width == icon.height == 180


def test_fake_png_header_is_rejected():
    with pytest.raises(MobileConfigError, match="PNG"):
        generate_mobileconfig_bytes(
            url="https://media.example.com",
            icon_bytes=b"\x89PNG\r\n\x1a\n" + b"not-a-real-png" * 3,
        )


def test_install_page_and_profile_download_headers():
    app = create_app(
        {
            "TESTING": True,
            "APP_BASE_URL": "https://media.example.com",
            "PRODUCTION": True,
        }
    )
    client = app.test_client()
    page = client.get("/install")
    assert page.status_code == 200
    assert "media.example.com" in page.get_data(as_text=True)

    response = client.get("/install/media-extractor.mobileconfig")
    assert response.status_code == 200
    assert response.content_type == "application/x-apple-aspen-config"
    assert response.headers["Content-Disposition"] == 'attachment; filename="media-extractor.mobileconfig"'
    assert response.headers["Cache-Control"] == "no-store"
    profile = plistlib.loads(response.data)
    assert profile["PayloadContent"][0]["URL"] == "https://media.example.com"


def test_missing_base_url_returns_clear_error():
    app = create_app({"TESTING": True, "APP_BASE_URL": "", "PRODUCTION": False})
    response = app.test_client().get("/install/media-extractor.mobileconfig")
    assert response.status_code == 503
    assert "APP_BASE_URL" in response.get_json()["error"]


def test_production_rejects_http_base_url():
    app = create_app(
        {
            "TESTING": True,
            "APP_BASE_URL": "http://192.168.1.10:5000",
            "PRODUCTION": True,
        }
    )
    response = app.test_client().get("/install/media-extractor.mobileconfig")
    assert response.status_code == 503
    assert "https" in response.get_json()["error"].lower()


def test_development_allows_lan_http_base_url():
    app = create_app(
        {
            "TESTING": True,
            "APP_BASE_URL": "http://192.168.1.10:5000",
            "PRODUCTION": False,
        }
    )
    response = app.test_client().get("/install/media-extractor.mobileconfig")
    assert response.status_code == 200
    profile = plistlib.loads(response.data)
    assert profile["PayloadContent"][0]["URL"] == "http://192.168.1.10:5000"
