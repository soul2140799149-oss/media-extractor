from services.rate_limiter import SlidingWindowRateLimiter
from app import create_app


def test_sliding_window_rate_limit_and_expiry():
    now = [100.0]
    limiter = SlidingWindowRateLimiter(window_seconds=60, clock=lambda: now[0])

    assert limiter.check("parse:client", 2) == (True, 0)
    assert limiter.check("parse:client", 2) == (True, 0)
    allowed, retry_after = limiter.check("parse:client", 2)
    assert allowed is False
    assert retry_after == 60

    now[0] = 161.0
    assert limiter.check("parse:client", 2) == (True, 0)


def test_rate_limit_keys_are_isolated_and_bounded():
    limiter = SlidingWindowRateLimiter(window_seconds=60, max_keys=16)
    for index in range(24):
        assert limiter.check(f"parse:{index}", 1)[0] is True
    assert len(limiter._events) <= 16


def test_parse_api_returns_429_with_retry_after():
    app = create_app({"TESTING": True, "PARSE_RATE_LIMIT_PER_MINUTE": 2})
    client = app.test_client()
    assert client.post("/api/parse", json={}).status_code == 400
    assert client.post("/api/parse", json={}).status_code == 400
    response = client.post("/api/parse", json={})
    assert response.status_code == 429
    assert response.get_json()["error_code"] == "RATE_LIMITED"
    assert int(response.headers["Retry-After"]) >= 1
