#!/usr/bin/env bash
# Tests scripts/deploy.sh in isolation with stubbed docker, aws, curl and sleep.
# Covers: successful deploy, failed deploy with rollback, failed deploy with nothing to roll
# back to, and recovery with a later good release.
# Run:  make test-deploy   (or: bash tests/test_deploy.sh)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/bin"
export STUB_DIR="$WORK"
export DEPLOY_CONF="$WORK/deploy.conf"
export DEPLOY_STATE_FILE="$WORK/current_image"
export PATH="$WORK/bin:$PATH"

cat >"$DEPLOY_CONF" <<'CONF'
HOST_PORT=8080
APP_PORT=8080
APP_ENV=test
LOG_LEVEL=INFO
AWS_REGION=us-east-1
LOG_GROUP=/test/app
INSTANCE_NAME=test-instance
ECR_REGISTRY=123456789012.dkr.ecr.us-east-1.amazonaws.com
CONF

# docker stub: records every call; "run" remembers which image is now running.
cat >"$WORK/bin/docker" <<'STUB'
#!/usr/bin/env bash
echo "docker $*" >>"$STUB_DIR/calls.log"
case "${1:-}" in
  login) cat >/dev/null ;;
  run)
    for arg in "$@"; do image="$arg"; done
    echo "$image" >"$STUB_DIR/running_image"
    echo "$image" >>"$STUB_DIR/run_images.log"
    ;;
esac
exit 0
STUB

cat >"$WORK/bin/aws" <<'STUB'
#!/usr/bin/env bash
echo "aws $*" >>"$STUB_DIR/calls.log"
echo "fake-ecr-token"
STUB

# curl stub: /health succeeds unless the running image name contains "bad".
cat >"$WORK/bin/curl" <<'STUB'
#!/usr/bin/env bash
running="$(cat "$STUB_DIR/running_image" 2>/dev/null || true)"
[[ "$running" == *bad* ]] && exit 22
exit 0
STUB

printf '#!/usr/bin/env bash\nexit 0\n' >"$WORK/bin/sleep"
chmod +x "$WORK/bin/"*

FAILURES=0
reset_state() { rm -f "$WORK/calls.log" "$WORK/running_image" "$WORK/run_images.log" "$DEPLOY_STATE_FILE"; }
ok() { echo "  PASS: $1"; }
ko() { echo "  FAIL: $1"; FAILURES=$((FAILURES + 1)); }
assert() { # assert "description" command...
  local d="$1"
  shift
  if "$@"; then ok "$d"; else ko "$d"; fi
}
expect() { # expect "description" actual expected
  if [[ "$2" == "$3" ]]; then ok "$1"; else ko "$1 (expected '$3', got '$2')"; fi
}
run_deploy() {
  local rc=0
  bash "$ROOT/scripts/deploy.sh" "$1" >"$WORK/out.log" 2>&1 || rc=$?
  echo "$rc"
}

GOOD1="registry/app:sha-good1"
GOOD2="registry/app:sha-good2"
BAD="registry/app:sha-bad"

echo "1. successful deploy records the image and exits 0"
reset_state
rc="$(run_deploy "$GOOD1")"
expect "exit code" "$rc" "0"
expect "state file holds new image" "$(cat "$DEPLOY_STATE_FILE")" "$GOOD1"
expect "container started once" "$(wc -l <"$WORK/run_images.log" | tr -d ' ')" "1"
assert "logged in to ECR with password-stdin" grep -q 'password-stdin' "$WORK/calls.log"

echo "2. failed deploy rolls back to the previous image and exits 1"
reset_state
echo "$GOOD1" >"$DEPLOY_STATE_FILE"
rc="$(run_deploy "$BAD")"
expect "exit code" "$rc" "1"
expect "container started twice (new, then rollback)" "$(wc -l <"$WORK/run_images.log" | tr -d ' ')" "2"
expect "last container is the previous image" "$(tail -1 "$WORK/run_images.log")" "$GOOD1"
expect "state file still holds the previous image" "$(cat "$DEPLOY_STATE_FILE")" "$GOOD1"
assert "rollback reported healthy" grep -q 'Rollback OK' "$WORK/out.log"

echo "3. failed first deploy has nothing to roll back to"
reset_state
rc="$(run_deploy "$BAD")"
expect "exit code" "$rc" "1"
expect "container started once" "$(wc -l <"$WORK/run_images.log" | tr -d ' ')" "1"
assert "state file not written" test ! -e "$DEPLOY_STATE_FILE"
assert "reported no previous image" grep -q 'No previous image' "$WORK/out.log"

echo "4. a later good release recovers and updates the state"
rc="$(run_deploy "$GOOD2")"
expect "exit code" "$rc" "0"
expect "state file holds the recovered image" "$(cat "$DEPLOY_STATE_FILE")" "$GOOD2"

echo "5. missing argument is rejected"
rc=0
bash "$ROOT/scripts/deploy.sh" >/dev/null 2>&1 || rc=$?
assert "non-zero exit without an image argument" test "$rc" -ne 0

echo
if [[ "$FAILURES" -eq 0 ]]; then
  echo "All deploy.sh tests passed"
else
  echo "$FAILURES check(s) failed"
  exit 1
fi
