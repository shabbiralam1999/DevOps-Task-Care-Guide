# syntax=docker/dockerfile:1.7

# ---- build stage: resolve and install dependencies into a venv ----
FROM python:3.12.11-alpine3.22 AS builder
WORKDIR /build
RUN python -m venv /opt/venv
ENV PATH="/opt/venv/bin:$PATH"
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# ---- runtime stage: minimal, non-root ----
FROM python:3.12.11-alpine3.22

ARG APP_VERSION=1.0.0
ARG VCS_REF=unknown
ARG BUILD_DATE=unknown

LABEL org.opencontainers.image.title="devops-task" \
      org.opencontainers.image.description="Small observable web service for the DevOps assessment" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.revision="${VCS_REF}" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      org.opencontainers.image.source="https://github.com/shabbiralam1999/DevOps-Task-Care-Guide" \
      org.opencontainers.image.licenses="MIT"

RUN addgroup -g 10001 -S app && adduser -S -u 10001 -G app -h /app -s /sbin/nologin app

COPY --from=builder /opt/venv /opt/venv
WORKDIR /app
COPY --chown=10001:10001 app/ ./app/
COPY --chown=10001:10001 gunicorn.conf.py ./

ENV PATH="/opt/venv/bin:$PATH" \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PORT=8080 \
    LOG_LEVEL=INFO \
    APP_ENV=production \
    APP_VERSION="${APP_VERSION}"

USER 10001:10001
EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=3s --start-period=10s --retries=3 \
  CMD ["python", "-c", "import os, urllib.request; urllib.request.urlopen('http://127.0.0.1:%s/health' % os.environ.get('PORT', '8080'), timeout=2)"]

# exec form => gunicorn is PID 1 and receives SIGTERM directly (graceful shutdown)
CMD ["gunicorn", "-c", "gunicorn.conf.py", "app.main:app"]
