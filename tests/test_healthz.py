from app import create_app


def test_healthz_is_read_only_and_no_store():
    app = create_app({"TESTING": True, "PRODUCTION": True})
    response = app.test_client().get("/healthz")
    assert response.status_code == 200
    assert response.get_json() == {
        "status": "ok",
        "service": "media-extractor",
        "version": "2026.07-deploy-v1",
        "environment": "production",
    }
    assert response.headers["Cache-Control"] == "no-store"
    assert response.headers["X-Request-ID"]
    assert response.headers["X-Frame-Options"] == "DENY"
    assert response.headers["Referrer-Policy"] == "no-referrer"
    assert "camera=()" in response.headers["Permissions-Policy"]
