"""Gunicorn settings. All values come from environment variables."""
import os

LOG_LEVEL = os.environ.get("LOG_LEVEL", "INFO").upper()

bind = "0.0.0.0:" + os.environ.get("PORT", "8080")
# One worker keeps Prometheus metrics in a single process (no multiprocess mode needed);
# concurrency comes from threads.
workers = 1
worker_class = "gthread"
threads = int(os.environ.get("GUNICORN_THREADS", "4"))
timeout = 30
graceful_timeout = 30  # on SIGTERM: finish in-flight requests, then exit
keepalive = 5
worker_tmp_dir = "/dev/shm"  # works with a read-only root filesystem

accesslog = None  # the app emits its own structured request logs
logconfig_dict = {
    "version": 1,
    "disable_existing_loggers": False,
    "formatters": {"json": {"()": "app.logging_config.JsonFormatter"}},
    "handlers": {
        "stdout": {
            "class": "logging.StreamHandler",
            "stream": "ext://sys.stdout",
            "formatter": "json",
        }
    },
    "root": {"level": LOG_LEVEL, "handlers": ["stdout"]},
    "loggers": {
        "gunicorn.error": {
            "level": LOG_LEVEL,
            "handlers": ["stdout"],
            "propagate": False,
        },
        "gunicorn.access": {
            "level": "WARNING",
            "handlers": ["stdout"],
            "propagate": False,
        },
    },
}


def on_exit(server):
    server.log.info("gunicorn master exiting")


def worker_exit(server, worker):
    server.log.info("worker %s exited after graceful shutdown", worker.pid)
