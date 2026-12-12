#!/usr/bin/env bash
# Reproducible kind demo: deploy v1.0.0, rolling update to v1.1.0 under constant traffic,
# then roll back. Output is saved to docs/evidence/k8s-rollout.txt for the README.
# Prereqs: docker, kind cluster from k8s/kind-config.yaml, ingress-nginx, metrics-server.
set -euo pipefail

CLUSTER="${CLUSTER:-devops-task}"
NS="devops-task"
OUT="docs/evidence/k8s-rollout.txt"
PROBE_FILE="$(mktemp)"

mkdir -p docs/evidence
exec > >(tee "$OUT") 2>&1

probe_pid=""
cleanup() {
  if [[ -n "$probe_pid" ]]; then
    kill "$probe_pid" 2>/dev/null || true
  fi
  rm -f "$PROBE_FILE"
}
trap cleanup EXIT

# After "rollout status" the ingress can still route a few requests to a terminating old pod.
# Poll until the expected version answers, so the printed response proves the change took effect.
wait_for_version() {
  local want="$1" body=""
  for _ in $(seq 1 60); do
    body="$(curl -s --max-time 2 http://localhost/ || true)"
    if grep -Eq "\"version\": ?\"${want}\"" <<<"$body"; then
      echo "$body"
      return 0
    fi
    sleep 1
  done
  echo "version ${want} not seen after 60s; last response: ${body}" >&2
  return 1
}

echo "### build and load images"
docker build -t devops-task:1.0.0 --build-arg APP_VERSION=1.0.0 .
docker build -t devops-task:1.1.0 --build-arg APP_VERSION=1.1.0 .
kind load docker-image devops-task:1.0.0 devops-task:1.1.0 --name "$CLUSTER"

echo "### create the app secret out-of-band (random value, never committed)"
kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -
kubectl -n "$NS" create secret generic app-secret \
  --from-literal=EXAMPLE_TOKEN="$(openssl rand -hex 16 2>/dev/null || date +%s%N)" \
  --dry-run=client -o yaml | kubectl apply -f -

echo "### apply manifests"
kubectl apply -k k8s/
kubectl -n "$NS" rollout status deployment/app --timeout=180s
kubectl -n "$NS" get pods,svc,ingress,hpa -o wide
wait_for_version "1.0.0"

echo "### start constant traffic (10 req/s) during the update"
(
  while true; do
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 http://localhost/ || true)"
    echo "${code:-000}" >>"$PROBE_FILE"
    sleep 0.1
  done
) &
probe_pid=$!
sleep 2

echo "### rolling update to 1.1.0"
echo "+ kubectl set image deployment/app app=devops-task:1.1.0"
kubectl -n "$NS" set image deployment/app app=devops-task:1.1.0
kubectl -n "$NS" rollout status deployment/app --timeout=180s
wait_for_version "1.1.0"
kubectl -n "$NS" rollout history deployment/app

echo "### rollback"
echo "+ kubectl rollout undo deployment/app"
kubectl -n "$NS" rollout undo deployment/app
kubectl -n "$NS" rollout status deployment/app --timeout=180s
wait_for_version "1.0.0"

sleep 2
kill "$probe_pid" 2>/dev/null || true
probe_pid=""

echo "### HTTP status codes observed during update + rollback (expect only 200)"
sort "$PROBE_FILE" | uniq -c
