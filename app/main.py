"""Small Flask service: /, /health and /metrics with Prometheus instrumentation."""
import logging
import signal
import threading
import time

from flask import Flask, Response, abort, g, jsonify, request
from prometheus_client import (
    CONTENT_TYPE_LATEST,
    CollectorRegistry,
    Counter,
    Gauge,
    Histogram,
    generate_latest,
)
from werkzeug.exceptions import HTTPException
from werkzeug.serving import make_server

from app.config import Settings
from app.logging_config import setup_logging

QUIET_PATHS = {"/health", "/metrics"}  # probes/scrapes: logged at DEBUG to cut noise


def create_app(settings=None):
    settings = settings or Settings.from_env()
    log = setup_logging(settings.log_level)
    app = Flask(__name__)
    app.config["SETTINGS"] = settings

    # A registry per app instance keeps tests isolated (no duplicate-metric errors).
    registry = CollectorRegistry()
    requests_total = Counter(
        "app_http_requests_total",
        "Total HTTP requests",
        ["method", "path", "status"],
        registry=registry,
    )
    errors_total = Counter(
        "app_http_errors_total",
        "Total HTTP responses with status >= 500",
        ["method", "path"],
        registry=registry,
    )
    latency = Histogram(
        "app_http_request_duration_seconds",
        "HTTP request latency in seconds",
        ["method", "path"],
        buckets=(0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0),
        registry=registry,
    )
    info = Gauge(
        "app_info", "Build/runtime info", ["version", "env"], registry=registry
    )
    info.labels(version=settings.version, env=settings.app_env).set(1)

    @app.before_request
    def _start_timer():
        g.start = time.perf_counter()

    @app.after_request
    def _record(response):
        # Use the route template (or "other") as label to keep cardinality bounded.
        path = request.url_rule.rule if request.url_rule else "other"
        duration = time.perf_counter() - g.get("start", time.perf_counter())
        status = response.status_code
        requests_total.labels(request.method, path, str(status)).inc()
        latency.labels(request.method, path).observe(duration)
        if status >= 500:
            errors_total.labels(request.method, path).inc()
            level = 40  # ERROR
        elif request.path in QUIET_PATHS:
            level = 10  # DEBUG
        else:
            level = 20  # INFO
        log.log(
            level,
            "request",
            extra={
                "method": request.method,
                "path": request.path[:200],
                "route": path,
                "status": status,
                "duration_ms": round(duration * 1000, 2),
                "env": settings.app_env,
                "version": settings.version,
            },
        )
        return response

    @app.get("/")
    def index():
        return jsonify(
            message="Hello from DevOps Task!",
            status="running",
            version=settings.version,
        )

    @app.get("/health")
    def health():
        return jsonify(status="ok")

    @app.get("/metrics")
    def metrics():
        return Response(generate_latest(registry), content_type=CONTENT_TYPE_LATEST)

    @app.get("/boom")
    def boom():
        # Fault injection for demoing alerts/dashboards. Disabled unless enabled via env.
        if not settings.fault_endpoint:
            abort(404)
        raise RuntimeError("simulated failure")

    @app.errorhandler(HTTPException)
    def _http_error(exc):
        return jsonify(error=exc.name, status=exc.code), exc.code

    @app.errorhandler(Exception)
    def _unexpected_error(exc):
        log.error("unhandled exception", exc_info=exc)
        return jsonify(error="Internal Server Error", status=500), 500

    return app


def run(flask_app, port):  # pragma: no cover - exercised manually / in container
    """Dev server with graceful SIGTERM/SIGINT handling (prod uses gunicorn)."""
    log = setup_logging(flask_app.config["SETTINGS"].log_level)
    logging.getLogger("werkzeug").setLevel(logging.WARNING)  # keep stdout pure JSON
    server = make_server("0.0.0.0", port, flask_app, threaded=True)

    def _stop(signum, _frame):
        log.info("signal received, shutting down gracefully", extra={"signal": signum})
        threading.Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)
    log.info("starting server", extra={"port": port})
    server.serve_forever()
    server.server_close()
    log.info("server stopped")


app = create_app()

if __name__ == "__main__":  # pragma: no cover
    run(app, app.config["SETTINGS"].port)
