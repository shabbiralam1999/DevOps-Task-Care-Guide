import json
import logging

import pytest

from app.config import Settings
from app.logging_config import JsonFormatter
from app.main import create_app


def make_settings(**overrides):
    base = dict(
        port=8080, log_level="DEBUG", app_env="test", version="9.9.9", fault_endpoint=False
    )
    base.update(overrides)
    return Settings(**base)


@pytest.fixture()
def client():
    return create_app(make_settings()).test_client()


@pytest.fixture()
def fault_client():
    return create_app(make_settings(fault_endpoint=True)).test_client()


def test_root_returns_expected_payload(client):
    resp = client.get("/")
    assert resp.status_code == 200
    assert resp.get_json() == {
        "message": "Hello from DevOps Task!",
        "status": "running",
        "version": "9.9.9",
    }


def test_health_ok(client):
    resp = client.get("/health")
    assert resp.status_code == 200
    assert resp.get_json() == {"status": "ok"}


def test_unknown_route_is_json_404_and_bounded_label(client):
    assert client.get("/does-not-exist-123").status_code == 404
    body = client.get("/metrics").get_data(as_text=True)
    assert 'path="other"' in body
    assert "does-not-exist-123" not in body


def test_metrics_expose_count_errors_and_histogram(client):
    client.get("/")
    resp = client.get("/metrics")
    body = resp.get_data(as_text=True)
    assert resp.status_code == 200
    assert resp.content_type.startswith("text/plain")
    assert 'app_http_requests_total{method="GET",path="/",status="200"} 1.0' in body
    assert "app_http_request_duration_seconds_bucket" in body
    assert "app_http_errors_total" in body
    assert 'app_info{env="test",version="9.9.9"} 1.0' in body


def test_fault_endpoint_disabled_by_default(client):
    assert client.get("/boom").status_code == 404


def test_fault_endpoint_counts_errors(fault_client):
    resp = fault_client.get("/boom")
    assert resp.status_code == 500
    assert resp.get_json()["status"] == 500
    body = fault_client.get("/metrics").get_data(as_text=True)
    assert 'app_http_errors_total{method="GET",path="/boom"} 1.0' in body


def test_request_logs_are_json_on_stdout(capsys):
    app = create_app(make_settings())
    app.test_client().get("/")
    line = capsys.readouterr().out.strip().splitlines()[-1]
    data = json.loads(line)
    assert data["level"] == "INFO"
    assert data["path"] == "/"
    assert data["status"] == 200
    assert "duration_ms" in data


def test_error_logs_have_error_level(capsys):
    app = create_app(make_settings(fault_endpoint=True))
    app.test_client().get("/boom")
    lines = [json.loads(x) for x in capsys.readouterr().out.strip().splitlines()]
    assert any(x["level"] == "ERROR" and x["message"] == "unhandled exception" for x in lines)
    assert any(x["level"] == "ERROR" and x.get("status") == 500 for x in lines)


def test_json_formatter_includes_extras_and_exceptions():
    try:
        raise ValueError("bad")
    except ValueError:
        import sys

        record = logging.LogRecord("t", 30, __file__, 1, "hi %s", ("there",), sys.exc_info())
    record.custom = "x"
    data = json.loads(JsonFormatter().format(record))
    assert data["message"] == "hi there"
    assert data["level"] == "WARNING"
    assert data["custom"] == "x"
    assert "ValueError" in data["exc_info"]


def test_settings_defaults_and_overrides():
    s = Settings.from_env({})
    assert (s.port, s.log_level, s.app_env, s.version, s.fault_endpoint) == (
        8080, "INFO", "local", "1.0.0", False,
    )
    s = Settings.from_env(
        {"PORT": "9000", "LOG_LEVEL": "debug", "APP_ENV": "prod", "ENABLE_FAULT_ENDPOINT": "TRUE"}
    )
    assert (s.port, s.log_level, s.app_env, s.fault_endpoint) == (9000, "DEBUG", "prod", True)


@pytest.mark.parametrize("bad", ["abc", "0", "70000"])
def test_settings_reject_bad_port(bad):
    with pytest.raises(ValueError):
        Settings.from_env({"PORT": bad})
