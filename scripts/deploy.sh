#!/usr/bin/env bash
# Runs ON the EC2 instance (installed by Terraform user data, invoked via SSM Run Command).
# Pulls IMAGE, restarts the container, smoke-tests /health and rolls back to the previously
# deployed image if the smoke test fails. Exit code is non-zero when the deploy failed.
set -euo pipefail

IMAGE="${1:?usage: deploy.sh <image-uri>}"
# Paths are overridable only so tests/test_deploy.sh can run without touching /opt/app.
CONF="${DEPLOY_CONF:-/opt/app/deploy.conf}"
STATE_FILE="${DEPLOY_STATE_FILE:-/opt/app/current_image}"
CONTAINER="app"

export HOME="${HOME:-/root}"

# shellcheck source=/dev/null
source "$CONF"

start_container() {
  local image="$1"
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
  docker run -d --name "$CONTAINER" --restart unless-stopped \
    -p "${HOST_PORT}:${APP_PORT}" \
    --read-only --tmpfs /tmp --cap-drop ALL --security-opt no-new-privileges \
    --memory 256m --cpus 0.5 --pids-limit 200 \
    -e PORT="$APP_PORT" -e APP_ENV="$APP_ENV" -e LOG_LEVEL="$LOG_LEVEL" \
    --log-driver awslogs \
    --log-opt "awslogs-region=${AWS_REGION}" \
    --log-opt "awslogs-group=${LOG_GROUP}" \
    --log-opt "awslogs-stream=${INSTANCE_NAME}/app" \
    "$image" >/dev/null
}

smoke_test() {
  local _
  for _ in $(seq 1 30); do
    if curl -fsS --max-time 2 "http://127.0.0.1:${HOST_PORT}/health" >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  return 1
}

previous=""
if [[ -f "$STATE_FILE" ]]; then
  previous="$(cat "$STATE_FILE")"
fi

echo "Logging in to ECR ${ECR_REGISTRY}"
aws ecr get-login-password --region "$AWS_REGION" |
  docker login --username AWS --password-stdin "$ECR_REGISTRY" >/dev/null

echo "Pulling ${IMAGE}"
docker pull "$IMAGE" >/dev/null

echo "Deploying ${IMAGE} (previous: ${previous:-none})"
start_container "$IMAGE"

if smoke_test; then
  echo "$IMAGE" >"$STATE_FILE"
  docker image prune -f >/dev/null 2>&1 || true
  echo "Deploy OK: smoke test passed"
  exit 0
fi

echo "Smoke test FAILED for ${IMAGE}" >&2
docker logs --tail 50 "$CONTAINER" >&2 || true

if [[ -n "$previous" ]]; then
  echo "Rolling back to ${previous}" >&2
  start_container "$previous"
  if smoke_test; then
    echo "Rollback OK: ${previous} is healthy again" >&2
  else
    echo "ROLLBACK FAILED: ${previous} is not healthy" >&2
  fi
else
  echo "No previous image to roll back to" >&2
fi
exit 1
