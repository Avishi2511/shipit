import io
import json
import logging

import pytest
from fastapi.testclient import TestClient

from app.logging_config import JsonFormatter
from app.main import app


@pytest.fixture
def client():
    return TestClient(app)


@pytest.fixture
def crash_client():
    """Client that returns 500 responses instead of re-raising server errors."""

    @app.get("/_boom")
    def boom():
        raise RuntimeError("secret internal detail")

    yield TestClient(app, raise_server_exceptions=False)
    app.router.routes = [r for r in app.router.routes if getattr(r, "path", "") != "/_boom"]


def test_root(client):
    response = client.get("/")
    assert response.status_code == 200
    assert response.json() == {"app": "ShipIt", "message": "Welcome to ShipIt"}


def test_health(client):
    response = client.get("/health")
    assert response.status_code == 200
    assert response.json() == {"status": "healthy"}


def test_version_reads_git_sha(client, monkeypatch):
    monkeypatch.setenv("GIT_SHA", "abc123")
    response = client.get("/version")
    assert response.status_code == 200
    assert response.json() == {"version": "abc123"}


def test_version_defaults_to_unknown(client, monkeypatch):
    monkeypatch.delenv("GIT_SHA", raising=False)
    assert client.get("/version").json() == {"version": "unknown"}


def test_unknown_route_returns_json_404(client):
    response = client.get("/does-not-exist")
    assert response.status_code == 404
    assert response.headers["content-type"] == "application/json"
    assert response.json() == {"detail": "Not found"}


def test_unhandled_exception_returns_500_without_leaking(crash_client):
    response = crash_client.get("/_boom")
    assert response.status_code == 500
    assert response.json() == {"detail": "Internal server error"}
    assert "secret internal detail" not in response.text
    assert "Traceback" not in response.text


def test_request_is_logged_as_json(client):
    stream = io.StringIO()
    handler = logging.StreamHandler(stream)
    handler.setFormatter(JsonFormatter())
    logger = logging.getLogger("shipit")
    logger.addHandler(handler)
    try:
        client.get("/health")
    finally:
        logger.removeHandler(handler)

    entry = json.loads(stream.getvalue().splitlines()[-1])
    assert entry["level"] == "INFO"
    assert entry["method"] == "GET"
    assert entry["path"] == "/health"
    assert entry["status_code"] == 200
    assert entry["duration_ms"] >= 0
    assert "timestamp" in entry


def test_logger_is_configured():
    logger = logging.getLogger("shipit")
    assert logger.handlers and logger.propagate is False
