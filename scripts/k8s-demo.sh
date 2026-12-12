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

echo "### build and load images"
docker build -t devops-task:1.0.0 --build-arg APP_VERSION=1.0.0 .
docker build -t devops-task:1.1.0 --build-arg APP_VERSION=1.1.0 .
kind load docker-image devops-task:1.0.0 devops-task:1.1.0 --name "$CLUSTER"

echo "### apply manifests"
kubectl apply -k k8s/
kubectl -n "$NS" rollout status deployment/app --timeout=180s
kubectl -n "$NS" get pods,svc,ingress,hpa -o wide
curl -s http://localhost/ && echo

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
kubectl -n "$NS" set image deployment/app app=devops-task:1.1.0
kubectl -n "$NS" rollout status deployment/app --timeout=180s
curl -s http://localhost/ && echo
kubectl -n "$NS" rollout history deployment/app

echo "### rollback"
kubectl -n "$NS" rollout undo deployment/app
kubectl -n "$NS" rollout status deployment/app --timeout=180s
curl -s http://localhost/ && echo

sleep 2
kill "$probe_pid" 2>/dev/null || true
probe_pid=""

echo "### HTTP status codes observed during update + rollback (expect only 200)"
sort "$PROBE_FILE" | uniq -c
