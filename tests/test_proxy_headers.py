from flask import request
from werkzeug.middleware.proxy_fix import ProxyFix

from app import create_app


def _proxy_app(production: bool, trust: bool):
    app = create_app({"TESTING": True, "PRODUCTION": production, "TRUST_PROXY_HEADERS": trust})

    @app.get("/_proxy-test")
    def proxy_test():
        return {"scheme": request.scheme, "host": request.host, "remote": request.remote_addr}

    return app


def test_proxy_headers_are_trusted_only_in_production_when_enabled():
    headers = {
        "X-Forwarded-For": "203.0.113.10",
        "X-Forwarded-Proto": "https",
        "X-Forwarded-Host": "example.com",
    }
    trusted = _proxy_app(True, True)
    assert isinstance(trusted.wsgi_app, ProxyFix)
    payload = trusted.test_client().get("/_proxy-test", headers=headers).get_json()
    assert payload == {"scheme": "https", "host": "example.com", "remote": "203.0.113.10"}


def test_proxy_headers_are_ignored_outside_production():
    app = _proxy_app(False, True)
    assert not isinstance(app.wsgi_app, ProxyFix)
    payload = app.test_client().get(
        "/_proxy-test",
        headers={"X-Forwarded-Proto": "https", "X-Forwarded-Host": "example.com"},
    ).get_json()
    assert payload["scheme"] == "http"
    assert payload["host"] == "localhost"
