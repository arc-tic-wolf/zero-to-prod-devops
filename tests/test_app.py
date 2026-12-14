"""Unit tests for /, /health, /metrics, error handling and environment configuration."""

import json
import logging

from fastapi.testclient import TestClient

from app.config import Settings, load_settings
from app.logging_config import JsonFormatter
from app.main import create_app


def _make_client(**overrides: object) -> TestClient:
    defaults: dict[str, object] = {
        "port": 8080,
        "log_level": "INFO",
        "environment": "test",
        "app_version": "1.2.3",
        "service_name": "devops-task-api",
    }
    defaults.update(overrides)
    settings = Settings(**defaults)  # type: ignore[arg-type]
    return TestClient(create_app(settings))


def test_root_endpoint() -> None:
    with _make_client() as client:
        response = client.get("/")
        assert response.status_code == 200
        assert response.json() == {
            "message": "Hello from DevOps Task!",
            "status": "running",
            "version": "1.2.3",
        }


def test_health_endpoint_healthy() -> None:
    with _make_client() as client:
        response = client.get("/health")
        assert response.status_code == 200
        body = response.json()
        assert body["status"] == "healthy"
        assert body["environment"] == "test"
        assert body["version"] == "1.2.3"


def test_health_endpoint_during_graceful_shutdown() -> None:
    app = create_app(
        Settings(port=8080, log_level="INFO", environment="test", app_version="1.2.3")
    )
    with TestClient(app) as client:
        app.state.shutting_down = True
        response = client.get("/health")
        assert response.status_code == 503
        assert response.json()["status"] == "shutting_down"


def test_metrics_endpoint_exposes_prometheus_metrics() -> None:
    with _make_client() as client:
        client.get("/")
        client.get("/does-not-exist")
        client.get("/simulate-error")

        response = client.get("/metrics")
        assert response.status_code == 200
        assert "text/plain" in response.headers["content-type"]
        body = response.text
        assert "http_requests_total" in body
        assert "http_errors_total" in body
        assert "http_request_duration_seconds_bucket" in body


def test_simulate_error_returns_500() -> None:
    with _make_client() as client:
        response = client.get("/simulate-error")
        assert response.status_code == 500
        assert "Simulated upstream dependency failure" in response.json()["detail"]


def test_load_settings_from_env(monkeypatch: object) -> None:
    monkeypatch.setenv("PORT", "9090")  # type: ignore[attr-defined]
    monkeypatch.setenv("LOG_LEVEL", "debug")  # type: ignore[attr-defined]
    monkeypatch.setenv("ENVIRONMENT", "staging")  # type: ignore[attr-defined]
    monkeypatch.setenv("APP_VERSION", "2.0.0")  # type: ignore[attr-defined]

    cfg = load_settings()
    assert cfg.port == 9090
    assert cfg.log_level == "DEBUG"
    assert cfg.environment == "staging"
    assert cfg.app_version == "2.0.0"


def test_json_log_formatter_outputs_valid_json() -> None:
    formatter = JsonFormatter(service="devops-task-api", environment="test")
    record = logging.LogRecord(
        name="devops-task-api",
        level=logging.INFO,
        pathname=__file__,
        lineno=1,
        msg="Request handled",
        args=(),
        exc_info=None,
    )
    record.method = "GET"
    record.path = "/"
    record.status_code = 200
    record.duration_ms = 1.25

    parsed = json.loads(formatter.format(record))
    assert parsed["level"] == "INFO"
    assert parsed["service"] == "devops-task-api"
    assert parsed["method"] == "GET"
    assert parsed["path"] == "/"
    assert parsed["status_code"] == 200
    assert parsed["duration_ms"] == 1.25
