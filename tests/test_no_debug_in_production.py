from app import create_app


def test_production_never_enables_flask_debug():
    app = create_app({"TESTING": True, "PRODUCTION": True, "DEBUG": True})
    assert app.debug is False
