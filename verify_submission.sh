#!/usr/bin/env bash
# verify_submission.sh - read-only check of the whole DevOps assessment submission.
# Run from anywhere:  bash verify_submission.sh   (the script moves to the repo root itself;
# put it in the repo root). It changes nothing. Exit code 1 if any check FAILs.
set -uo pipefail
cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" || exit 1

PASS=0
FAIL=0
WARN=0
pass() { printf '  [PASS] %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf '  [FAIL] %s\n' "$1"; FAIL=$((FAIL + 1)); }
warn() { printf '  [WARN] %s\n' "$1"; WARN=$((WARN + 1)); }
section() { printf '\n== %s ==\n' "$1"; }
check() { # check "description" command...
  local d="$1"
  shift
  if "$@" >/dev/null 2>&1; then pass "$d"; else fail "$d"; fi
}
have() { command -v "$1" >/dev/null 2>&1; }
env_get() {
  grep -E "^$1=" .env 2>/dev/null | tail -1 | cut -d= -f2- | sed -e 's/^"//' -e 's/"$//' || true
}

# ---------------------------------------------------------------- files
section "Required files"
REQUIRED=(
  Dockerfile .dockerignore docker-compose.yml README.md VERSION
  app/main.py tests/test_app.py requirements.txt
  .github/workflows/pr.yml .github/workflows/main.yml
  terraform/main.tf terraform/iam.tf terraform/variables.tf terraform/outputs.tf terraform/versions.tf
  terraform/envs/staging.tfvars terraform/envs/production.tfvars
  terraform/envs/staging.backend.hcl terraform/envs/production.backend.hcl
  terraform/bootstrap/main.tf terraform/tests/plan.tftest.hcl
  k8s/kustomization.yaml k8s/deployment.yaml k8s/service.yaml k8s/ingress.yaml
  k8s/configmap.yaml k8s/hpa.yaml
  monitoring/prometheus/prometheus.yml monitoring/prometheus/alerts.yml
  monitoring/loki/loki-config.yml monitoring/alloy/config.alloy
  monitoring/grafana/provisioning/datasources/datasources.yml
  monitoring/grafana/provisioning/dashboards/dashboards.yml
  monitoring/grafana/dashboards/application.json monitoring/grafana/dashboards/host.json
  monitoring/grafana/dashboards/containers.json
  system_health.sh systemd/system-health.service systemd/system-health.timer systemd/system_health.cron
)
for f in "${REQUIRED[@]}"; do
  if [ -s "$f" ]; then pass "$f"; else fail "missing or empty: $f"; fi
done

section "Screenshots and evidence"
SHOTS=(Application_Screenshot.png Host_Screenshot.png cAdvisor_Screenshot.png)
for name in "${SHOTS[@]}"; do
  f="docs/screenshots/${name}"
  if [ ! -s "$f" ]; then
    fail "$f missing"
  elif [ "$(wc -c <"$f")" -lt 30000 ]; then
    warn "$f is very small ($(wc -c <"$f") bytes): open it, it may be a login page or empty"
  else
    pass "$f ($(wc -c <"$f") bytes) - still open it once to confirm it shows data"
  fi
done
if [ -s docs/evidence/k8s-rollout.txt ]; then
  pass "docs/evidence/k8s-rollout.txt exists"
  codes="$(awk '/### HTTP status codes/{f=1;next} f && NF==2 {print $2}' docs/evidence/k8s-rollout.txt | sort -u)"
  if [ "$codes" = "200" ]; then
    pass "k8s demo: only HTTP 200 during rolling update + rollback (zero downtime)"
  else
    fail "k8s demo shows non-200 codes: ${codes:-none found}"
  fi
  for kw in "rolling update" "rollback" "rollout undo"; do
    if grep -qi "$kw" docs/evidence/k8s-rollout.txt; then pass "k8s evidence mentions '$kw'"; else warn "k8s evidence does not mention '$kw'"; fi
  done
else
  fail "docs/evidence/k8s-rollout.txt missing"
fi
check "docs/evidence/terraform-offline-test.txt shows 2 passed" grep -q '2 passed, 0 failed' docs/evidence/terraform-offline-test.txt
ci_found=0
for f in docs/evidence/*; do
  case "$(basename "$f" | tr '[:upper:]' '[:lower:]')" in
    *ci* | *workflow* | *actions* | *deploy*) ci_found=1 ;;
  esac
done
if [ "$ci_found" -eq 1 ]; then
  pass "CI/deploy run evidence present"
else
  warn "no CI/deploy run evidence in docs/evidence (needs a pushed workflow run; PR-check screenshots count)"
fi

# ---------------------------------------------------------------- README
section "README content"
for h in "Prerequisites" "Terraform" "CI/CD" "Kubernetes" "Observability" "Architecture" \
  "Design decisions" "Deployment & rollback" "Security considerations" "AWS cost" \
  "What I would improve" "Use of AI"; do
  if grep -qiE "^#+ .*${h}" README.md; then pass "section: $h"; else fail "README section missing: $h"; fi
done
if grep -q '____' README.md; then fail "README still has a '____' blank"; else pass "no blanks left in README"; fi
if grep -n 'Final image size' README.md | grep -q 'Record the exact number'; then
  fail "README line 34 still says 'Record the exact number' (fix: see the sed command in my message)"
else
  pass "image size line is finished"
fi
check "README states an image size in MB" grep -qE 'Final image size.*[0-9.]+ ?MB' README.md
check "README has the Terraform no-AWS validation note" grep -q 'Validation without an AWS account' README.md
check "README contains the captured k8s rollout output" grep -q 'Captured output' README.md
check "README k8s URLs are pinned (no ingress-nginx/main, no latest/download)" \
  bash -c '! grep -qE "ingress-nginx/main/|metrics-server/releases/latest" README.md'
for name in "${SHOTS[@]}"; do
  check "README links docs/screenshots/${name}" grep -q "docs/screenshots/${name}" README.md
done
check "README has an architecture diagram" grep -q 'mermaid' README.md

# ---------------------------------------------------------------- hygiene / security
section "Secrets and hygiene"
check ".env is git-ignored" grep -qxE '\.env' .gitignore
if grep -rIEn 'AKIA[0-9A-Z]{16}|aws_secret_access_key|BEGIN (RSA|OPENSSH|EC) PRIVATE KEY' \
  --exclude-dir=.git --exclude-dir=.terraform --exclude=.env \
  --exclude=verify_submission.sh --exclude=finish_submission.sh . >/dev/null 2>&1; then
  fail "possible hard-coded credential found (run: grep -rIEn 'AKIA|aws_secret_access_key' .)"
else
  pass "no AWS keys or private keys in files"
fi
gpass="$(env_get GRAFANA_ADMIN_PASSWORD)"
if [ "${#gpass}" -ge 6 ] && [ "$gpass" != "change-me-please" ]; then
  if grep -rIlF --exclude-dir=.git --exclude-dir=.terraform --exclude=.env --exclude=verify_submission.sh -e "$gpass" . 2>/dev/null | grep -q .; then
    fail "your real Grafana password appears in a file other than .env"
  else
    pass "real Grafana password exists only in .env"
  fi
else
  warn "could not check Grafana password reuse (no .env, or default password)"
fi
check "compose images are pinned (no :latest, every image has a tag)" \
  bash -c '! grep -E "^\s+image:" docker-compose.yml | grep -qE ":latest|image:\s*[^:]+$"'
for f in scripts/*.sh system_health.sh; do
  if [ -x "$f" ]; then pass "executable: $f"; else fail "not executable: $f (chmod +x $f)"; fi
done

# ---------------------------------------------------------------- Dockerfile
section "Dockerfile"
check "multi-stage build" bash -c "[ \"\$(grep -c '^FROM ' Dockerfile)\" -ge 2 ]"
check "base image pinned to a version" grep -qE '^FROM .*:[0-9]' Dockerfile
check "runs as non-root (USER)" grep -qE '^USER ' Dockerfile
check "HEALTHCHECK present" grep -q '^HEALTHCHECK' Dockerfile
check "OCI labels present" grep -q 'org.opencontainers.image' Dockerfile
check "compose has healthcheck, restart policy and limits" \
  bash -c 'grep -q healthcheck docker-compose.yml && grep -q "restart:" docker-compose.yml && grep -q "memory:" docker-compose.yml'

# ---------------------------------------------------------------- static checks
section "Static checks (tools that are installed)"
if python3 -c 'import pytest' 2>/dev/null; then
  if python3 -m pytest -q >/tmp/verify_pytest.txt 2>&1; then pass "pytest: $(tail -1 /tmp/verify_pytest.txt)"; else fail "pytest failed (see /tmp/verify_pytest.txt)"; fi
else
  warn "pytest not installed (pip install -r requirements-dev.txt)"
fi
if python3 -c 'import flake8' 2>/dev/null; then
  check "flake8 clean" python3 -m flake8 app tests gunicorn.conf.py
else
  warn "flake8 not installed"
fi
if have shellcheck; then
  check "shellcheck clean (system_health.sh and scripts/)" shellcheck system_health.sh scripts/*.sh
else
  warn "shellcheck not installed"
fi
if have hadolint; then check "hadolint clean" hadolint Dockerfile; else warn "hadolint not installed (CI runs it)"; fi
if have docker; then
  check "docker compose config valid" docker compose config -q
fi
python3 - <<'EOF' >/dev/null 2>&1
import glob, json, yaml
for f in glob.glob("k8s/*.yaml") + glob.glob("monitoring/**/*.yml", recursive=True) + ["docker-compose.yml"]:
    list(yaml.safe_load_all(open(f)))
for f in glob.glob("monitoring/grafana/dashboards/*.json"):
    json.load(open(f))
EOF
rc=$?
if [ "$rc" -eq 0 ]; then pass "all YAML and dashboard JSON parse"; else fail "a YAML/JSON file does not parse"; fi
n_alerts="$(grep -c '^\s*- alert:' monitoring/prometheus/alerts.yml)"
if [ "$n_alerts" -ge 4 ]; then pass "$n_alerts alert rules defined (need >= 4)"; else fail "only $n_alerts alert rules"; fi
check "Loki retention configured" grep -q 'retention_period' monitoring/loki/loki-config.yml
check "Prometheus retention configured" grep -q 'retention.time' docker-compose.yml
if kubectl kustomize k8s >/dev/null 2>&1; then pass "kustomize build k8s/ renders"; elif have kubectl; then fail "kustomize build failed"; else warn "kubectl not installed"; fi

section "system_health.sh"
check "--help works" bash ./system_health.sh --help
tmpd="$(mktemp -d)"
out="$(bash ./system_health.sh --json --log-file "$tmpd/h.txt" 2>/dev/null)"
rc=$?
if [ "$rc" -le 2 ]; then pass "exit code $rc is in 0/1/2"; else fail "unexpected exit code $rc"; fi
if python3 -c 'import json,sys; json.load(sys.stdin)' <<<"$out" 2>/dev/null; then pass "--json output is valid JSON"; else fail "--json output is not valid JSON"; fi
bash ./system_health.sh --disk 1 --log-file "$tmpd/h2.txt" >/dev/null 2>&1
rc=$?
if [ "$rc" -ge 1 ]; then pass "low threshold triggers warning/critical (exit $rc)"; else fail "threshold test did not trigger"; fi
rm -rf "$tmpd"

# ---------------------------------------------------------------- Terraform
section "Terraform"
if have terraform; then
  check "terraform fmt -check" terraform -chdir=terraform fmt -check -recursive
  if [ -d terraform/.terraform ]; then
    check "terraform validate (root)" terraform -chdir=terraform validate
    check "terraform test (offline, mocked provider)" terraform -chdir=terraform test -no-color
  else
    warn "run 'terraform -chdir=terraform init -backend=false' to enable validate/test"
  fi
  check "provider lock file present" test -s terraform/.terraform.lock.hcl
else
  warn "terraform not installed; skipped"
fi

# ---------------------------------------------------------------- live stack
section "Live stack (docker compose)"
if ! have docker; then
  warn "docker not installed; live checks skipped"
elif ! curl -fsS --max-time 3 http://localhost:8080/health >/dev/null 2>&1; then
  fail "app not reachable on localhost:8080 (docker compose up -d)"
else
  pass "GET /health returns 200"
  check "GET / has the required JSON" bash -c 'curl -fsS localhost:8080/ | python3 -c "import json,sys; d=json.load(sys.stdin); assert d[\"message\"]==\"Hello from DevOps Task!\" and d[\"status\"]==\"running\" and \"version\" in d"'
  m="$(curl -fsS localhost:8080/metrics 2>/dev/null)"
  for k in app_http_requests_total app_http_errors_total app_http_request_duration_seconds_bucket; do
    if grep -q "$k" <<<"$m"; then pass "metric present: $k"; else fail "metric missing: $k"; fi
  done
  uid="$(docker compose exec -T app id -u 2>/dev/null | tr -d '\r')"
  if [ "$uid" = "10001" ]; then pass "app container runs as non-root (uid $uid)"; else fail "app container uid is '${uid}'"; fi
  hs="$(docker inspect -f '{{.State.Health.Status}}' "$(docker compose ps -q app)" 2>/dev/null)"
  if [ "$hs" = "healthy" ]; then pass "app container healthcheck: healthy"; else fail "app container health: ${hs:-unknown}"; fi
  exposed="$(docker ps --format '{{.Names}} {{.Ports}}' | grep -E 'devops-task-(prometheus|loki|alloy|node-exporter|cadvisor)-1' | grep -- '->' || true)"
  if [ -z "$exposed" ]; then pass "only app and Grafana publish ports (others internal)"; else fail "internal services publish ports: $exposed"; fi

  tg="$(docker compose exec -T prometheus wget -qO- localhost:9090/api/v1/targets 2>/dev/null)"
  up="$(grep -o '"health":"up"' <<<"$tg" | wc -l)"
  down="$(grep -o '"health":"down"' <<<"$tg" | wc -l)"
  if [ "$up" -ge 3 ] && [ "$down" -eq 0 ]; then pass "Prometheus targets: $up up, $down down"; else fail "Prometheus targets: $up up, $down down"; fi
  nr="$(docker compose exec -T prometheus wget -qO- localhost:9090/api/v1/rules 2>/dev/null | grep -o '"type":"alerting"' | wc -l)"
  if [ "$nr" -ge 4 ]; then pass "Prometheus loaded $nr alert rules"; else fail "Prometheus loaded only $nr alert rules"; fi

  gu="$(env_get GRAFANA_ADMIN_USER)"
  gu="${gu:-admin}"
  if curl -fsS --max-time 3 http://localhost:3000/api/health >/dev/null 2>&1; then
    pass "Grafana is up"
    dsj="$(curl -fsS -u "${gu}:${gpass}" http://localhost:3000/api/datasources 2>/dev/null)"
    if [ -z "$dsj" ]; then
      fail "Grafana API login failed (check .env credentials)"
    else
      types="$(python3 -c 'import json,sys; print(" ".join(sorted(d["type"] for d in json.load(sys.stdin))))' <<<"$dsj" 2>/dev/null)"
      if [[ "$types" == *loki* && "$types" == *prometheus* ]]; then pass "Grafana datasources provisioned: $types"; else fail "datasources: ${types:-none}"; fi
      nd="$(curl -fsS -u "${gu}:${gpass}" 'http://localhost:3000/api/search?type=dash-db' 2>/dev/null | grep -o '"type":"dash-db"' | wc -l)"
      if [ "$nd" -ge 3 ]; then pass "$nd dashboards provisioned"; else fail "only $nd dashboards"; fi
      luid="$(python3 -c 'import json,sys; print(next((d["uid"] for d in json.load(sys.stdin) if d["type"]=="loki"),""))' <<<"$dsj" 2>/dev/null)"
      lv="$(curl -fsS -u "${gu}:${gpass}" "http://localhost:3000/api/datasources/proxy/uid/${luid}/loki/api/v1/label/level/values" 2>/dev/null)"
      if grep -qE 'INFO|ERROR|info|error' <<<"$lv"; then pass "Loki has app logs with a parsed 'level' label"; else fail "Loki has no 'level' label values (send some traffic, check Alloy)"; fi
    fi
  else
    fail "Grafana not reachable on localhost:3000"
  fi
fi

# ---------------------------------------------------------------- Kubernetes
section "Kubernetes (kind)"
if have kubectl && kubectl --context kind-devops-task cluster-info >/dev/null 2>&1; then
  rr="$(kubectl --context kind-devops-task -n devops-task get deploy app -o jsonpath='{.status.readyReplicas}' 2>/dev/null)"
  if [ "${rr:-0}" -ge 2 ]; then pass "deployment has $rr ready replicas"; else fail "deployment ready replicas: ${rr:-0}"; fi
  check "HPA exists" kubectl --context kind-devops-task -n devops-task get hpa
else
  warn "kind cluster not running; skipped (k8s evidence file was checked above)"
fi

# ---------------------------------------------------------------- git
section "Git"
if [ -d .git ] || git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  if git ls-files --error-unmatch .env >/dev/null 2>&1; then fail ".env is tracked by git! (git rm --cached .env)"; else pass ".env is not tracked"; fi
  nc="$(git rev-list --count HEAD 2>/dev/null || echo 0)"
  if [ "$nc" -ge 5 ]; then pass "$nc commits"; else warn "only $nc commits; the task wants clean, atomic history"; fi
  nb="$(git branch -a 2>/dev/null | wc -l)"
  if [ "$nb" -ge 2 ]; then pass "multiple branches present"; else warn "single branch; use a feature branch + PR"; fi
else
  warn "not a git repository here; copy these files into your GitHub clone and push a branch/PR"
fi

printf '\n================ SUMMARY ================\n'
printf 'PASS: %d   WARN: %d   FAIL: %d\n' "$PASS" "$WARN" "$FAIL"
if [ "$FAIL" -gt 0 ]; then
  printf 'Fix every [FAIL] above, then rerun. Paste the FAIL lines to me if you need help.\n'
  exit 1
fi
printf 'No failures. Review the [WARN] lines; the AWS-only items (real apply, CI run) are expected to be warnings.\n'
