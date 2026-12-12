"""Runtime configuration, read only from environment variables."""
import os
from dataclasses import dataclass

_TRUE = {"1", "true", "yes", "on"}


@dataclass(frozen=True)
class Settings:
    port: int
    log_level: str
    app_env: str
    version: str
    fault_endpoint: bool

    @classmethod
    def from_env(cls, environ=None):
        env = os.environ if environ is None else environ
        raw_port = env.get("PORT", "8080")
        try:
            port = int(raw_port)
        except ValueError as exc:
            raise ValueError(f"PORT must be an integer, got {raw_port!r}") from exc
        if not 1 <= port <= 65535:
            raise ValueError(f"PORT must be between 1 and 65535, got {port}")
        return cls(
            port=port,
            log_level=env.get("LOG_LEVEL", "INFO").upper(),
            app_env=env.get("APP_ENV", "local"),
            version=env.get("APP_VERSION", "1.0.0"),
            fault_endpoint=env.get("ENABLE_FAULT_ENDPOINT", "false").strip().lower()
            in _TRUE,
        )
