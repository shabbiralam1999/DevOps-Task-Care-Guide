# DevOps Engineer Assessment: build, ship, deploy and monitor a small web service

A Flask service taken from source to a containerized, CI/CD-delivered, Terraform-provisioned, Kubernetes-ready and fully observable state.

| Step | Where |
|---|---|
| 1. App and container | `app/`, `tests/`, `Dockerfile`, `docker-compose.yml` |
| 2. CI/CD | `.github/workflows/pr.yml`, `.github/workflows/main.yml`, `scripts/` |
| 3. Terraform | `terraform/` (env stack) and `terraform/bootstrap/` (state bucket, ECR, OIDC) |
| 4. Kubernetes | `k8s/` |
| 5. Observability | `monitoring/`, services in `docker-compose.yml` |
| 6. Automation script | `system_health.sh`, `systemd/` |

## Contents
1. [Prerequisites](#1-prerequisites) · 2. [Run locally](#2-run-locally-app--observability) · 3. [Tests](#3-tests-and-linting) · 4. [Health script](#4-health-script) · 5. [Terraform](#5-terraform) · 6. [CI/CD](#6-cicd) · 7. [Kubernetes](#7-kubernetes-kind) · 8. [Observability](#8-observability) · 9. [Architecture](#9-architecture) · 10. [Design decisions](#10-design-decisions) · 11. [Deployment and rollback](#11-deployment--rollback-strategy) · 12. [Security](#12-security-considerations) · 13. [Cost](#13-monthly-aws-cost-estimate) · 14. [Improvements](#14-what-i-would-improve-with-more-time) · 15. [AI usage](#15-use-of-ai-tools)

---

## 1. Prerequisites
Docker 24+ with Compose v2, Python 3.12 (for tests), `shellcheck`, `kind` + `kubectl` (Step 4), Terraform 1.10+ and AWS credentials (Step 3).

## 2. Run locally (app + observability)
```bash
cp .env.example .env            # then set GRAFANA_ADMIN_PASSWORD (required; no default is baked in)
docker compose up -d --build    # app + Prometheus + Grafana + Loki + Alloy + Node Exporter + cAdvisor
curl localhost:8080/            # {"message":"Hello from DevOps Task!","status":"running","version":"1.0.0"}
curl localhost:8080/health
curl localhost:8080/metrics | head
```
- App only: `docker compose up -d --build app`.
- Grafana: <http://localhost:3000> (user/password from `.env`). Dashboards are in the **Dashboards** menu: *Application*, *Host (Node Exporter)*, *Containers (cAdvisor)*.
- Only the app (`8080`) and Grafana (`3000`) are published. Everything else lives on an `internal: true` Docker network.
- To demo an error spike set `ENABLE_FAULT_ENDPOINT=true` in `.env`, run `docker compose up -d`, then `for i in $(seq 50); do curl -s -o /dev/null localhost:8080/boom; done`.
- Final image size: `devops-task:1.0.0` = **66.7 MB** (Alpine + venv, multi-stage; re-check with `make size`).

## 3. Tests and linting
```bash
pip install -r requirements-dev.txt
make lint      # flake8 + shellcheck
make test      # pytest, coverage must stay >= 80%
```

## 4. Health script
```bash
./system_health.sh                          # text entry + warnings, appended to ./health_log.txt
./system_health.sh --json --disk 80 --cpu 90 --mem 85
./system_health.sh --help
echo $?                                     # 0 healthy | 1 warning | 2 critical | 3 usage error
```
Critical is `threshold + 10` (configurable with `--crit-offset`). The log rotates at 1 MB (`--max-size`, `--keep`). Optional: set `HEALTH_WEBHOOK_URL` to post Slack/Discord alerts. Schedule it with systemd (`systemd/system-health.{service,timer}` copied to `/etc/systemd/system/`, then `systemctl enable --now system-health.timer`) or cron (`systemd/system_health.cron`).

## 5. Terraform
Two stacks. The bootstrap stack uses local state (chicken-and-egg) and creates the S3 state bucket, the ECR repo and the GitHub OIDC role.
```bash
# 5a. one time
cd terraform/bootstrap
terraform init && terraform apply -var state_bucket_name=<globally-unique-bucket>
# note the outputs: github_actions_role_arn, ecr_repository, state_bucket

# 5b. per environment (same code, different tfvars + state key)
cd ..
terraform init -backend-config=envs/staging.backend.hcl -backend-config="bucket=<STATE_BUCKET>"
terraform plan  -var-file=envs/staging.tfvars
terraform apply -var-file=envs/staging.tfvars
# production: use envs/production.backend.hcl / production.tfvars (use `terraform init -reconfigure` when switching)

terraform destroy -var-file=envs/staging.tfvars   # when done testing
```
What it creates per environment: EC2 (Amazon Linux 2023, IMDSv2, encrypted gp3) in the default VPC, a security group with only the app port in and 443 out (no SSH; use SSM Session Manager), an IAM instance profile limited to ECR pull on one repo + CloudWatch log writes to one log group + SSM core, a CloudWatch log group with explicit retention, and user data that installs Docker and drops the deploy script. State is in S3 with native locking (`use_lockfile`).
> Add `-var initial_image=<ecr-uri>` only if an image already exists; otherwise the first CI deploy starts the container.

**Validation without an AWS account.** `terraform apply` was not executed because no AWS account was available. The code was checked with `terraform fmt`, `terraform validate` (both stacks) and an offline `terraform test` that plans staging and production against a mocked AWS provider (`terraform/tests/plan.tftest.hcl`, result in `docs/evidence/terraform-offline-test.txt`: 2 passed). Run the bootstrap stack and a real `plan` in a sandbox account before first use.

## 6. CI/CD
> **Note:** the deploy workflow (`main.yml`) runs only when the repository variable `AWS_ROLE_ARN` is set. In a fork or an account without AWS access its jobs are skipped instead of failing; the pull-request workflow (`pr.yml`) always runs.

**Pull requests** (`pr.yml`): flake8 + pytest with coverage (fails < 80%, summary in the job page), hadolint, shellcheck, `terraform fmt/validate`, kubeconform, then build the image and run Trivy (fails on CRITICAL).

**Push to main** (`main.yml`): assume the AWS role via OIDC, build `linux/amd64,linux/arm64` with GitHub Actions layer cache, tag `sha-<7 chars>` and `<VERSION>.<run number>` (for example `1.0.17`), push to ECR, deploy to **staging**, smoke-test `/health`, auto-rollback on failure, then deploy to **production** (put required reviewers on the `production` GitHub environment for a manual gate).

**No secrets are stored in GitHub.** Configure *Settings → Secrets and variables → Actions → Variables*:

| Variable | Value |
|---|---|
| `AWS_REGION` | e.g. `us-east-1` |
| `AWS_ROLE_ARN` | `github_actions_role_arn` output of the bootstrap stack |
| `ECR_REPOSITORY` | `ecr_repository` output (default `devops-task`) |

Also create the `staging` and `production` environments. **Evidence without an AWS account.** No AWS account was available, so the ECR/OIDC/EC2 jobs in `main.yml` are skipped unless the `AWS_ROLE_ARN` Actions variable is set. To still demonstrate the build/tag/push/smoke-test flow, `build-ghcr.yml` runs on every push to `main`: multi-arch (amd64 + arm64) build with layer cache, `sha-<7 chars>` and `<VERSION>.<run number>` tags, push to GHCR with the built-in `GITHUB_TOKEN`, and a `/health` smoke test on the pushed image. See the Actions tab for runs. The EC2 deploy and automatic rollback logic lives in `scripts/deploy.sh` (tested with stubs, see Section 11) and the Terraform code was validated offline (Section 5).

## 7. Kubernetes (kind)
```bash
kind create cluster --name devops-task --config k8s/kind-config.yaml
# ingress controller (kind flavour) and metrics-server (for the HPA)
kubectl apply -f https://raw.githubusercontent.com/kubernetes/ingress-nginx/controller-v1.12.0/deploy/static/provider/kind/deploy.yaml
kubectl wait -n ingress-nginx --for=condition=ready pod -l app.kubernetes.io/component=controller --timeout=120s
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.7.2/components.yaml
kubectl -n kube-system patch deploy metrics-server --type=json -p '[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'

docker build -t devops-task:1.0.0 . && kind load docker-image devops-task:1.0.0 --name devops-task
kubectl apply -k k8s/
curl http://localhost/
```
Manifests: Deployment (2 replicas, `maxUnavailable: 0`, startup/readiness/liveness on `/health`, requests/limits, non-root, read-only root FS, dropped capabilities, `RuntimeDefault` seccomp, `preStop` sleep), Service, Ingress, ConfigMap, HPA (CPU 70%, 2-5 replicas), PodDisruptionBudget.

**Secrets:** the Deployment reads an optional `app-secret`. Nothing sensitive is committed; create it out-of-band:
`kubectl -n devops-task create secret generic app-secret --from-literal=EXAMPLE_TOKEN="$(openssl rand -hex 16)"`.
`k8s/secret.example.yaml` is a ready-to-edit Secret template. It is deliberately not listed in `kustomization.yaml`, so `kubectl apply -k k8s/` never creates a placeholder secret; `scripts/k8s-demo.sh` creates a random one automatically.
(In production use External Secrets Operator or the Secrets Store CSI driver backed by AWS Secrets Manager.)

**Zero-downtime rolling update and rollback:** `./scripts/k8s-demo.sh` builds 1.0.0 and 1.1.0, sends 10 requests/second through the ingress, runs `kubectl set image` to 1.1.0, then `kubectl rollout undo`, waits until each version actually answers through the ingress (so the printed response proves the change took effect), and prints a histogram of HTTP status codes seen. The full command output is saved to `docs/evidence/k8s-rollout.txt`. The core commands are:
```bash
kubectl -n devops-task set image deployment/app app=devops-task:1.1.0
kubectl -n devops-task rollout status deployment/app
kubectl -n devops-task rollout history deployment/app
kubectl -n devops-task rollout undo deployment/app
```
**On EKS this would change:** AWS Load Balancer Controller (ALB Ingress) instead of ingress-nginx on kind, ECR images with `imagePullPolicy: Always`/immutable tags, External Secrets/Secrets Store CSI + IRSA (or EKS Pod Identity) instead of plain Secrets and node roles, Cluster Autoscaler or Karpenter alongside the HPA, topology spread constraints across AZs, NetworkPolicies, and Helm/Argo CD for releases.


**Captured output** (full log: `docs/evidence/k8s-rollout.txt`):

```text
### apply manifests
namespace/devops-task configured
configmap/app-config unchanged
service/app unchanged
deployment.apps/app unchanged
poddisruptionbudget.policy/app configured
horizontalpodautoscaler.autoscaling/app unchanged
ingress.networking.k8s.io/app unchanged
deployment "app" successfully rolled out
NAME                       READY   STATUS    RESTARTS      AGE     IP           NODE                        NOMINATED NODE   READINESS GATES
pod/app-77b984d5fb-66jpl   1/1     Running   1 (50m ago)   5h57m   10.244.0.8   devops-task-control-plane   <none>           <none>
pod/app-77b984d5fb-b5l76   1/1     Running   1 (50m ago)   5h56m   10.244.0.4   devops-task-control-plane   <none>           <none>

NAME          TYPE        CLUSTER-IP      EXTERNAL-IP   PORT(S)   AGE     SELECTOR
service/app   ClusterIP   10.96.154.161   <none>        80/TCP    5h58m   app.kubernetes.io/name=app

NAME                            CLASS   HOSTS   ADDRESS     PORTS   AGE
ingress.networking.k8s.io/app   nginx   *       localhost   80      5h58m

NAME                                      REFERENCE        TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
horizontalpodautoscaler.autoscaling/app   Deployment/app   cpu: 4%/70%   2         5         2          5h58m
{"message":"Hello from DevOps Task!","status":"running","version":"1.0.0"}
### start constant traffic (10 req/s) during the update
### rolling update to 1.1.0
+ kubectl set image deployment/app app=devops-task:1.1.0
deployment.apps/app image updated
Waiting for deployment "app" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "app" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "app" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "app" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "app" rollout to finish: 1 old replicas are pending termination...
deployment "app" successfully rolled out
{"message":"Hello from DevOps Task!","status":"running","version":"1.1.0"}
deployment.apps/app 
REVISION  CHANGE-CAUSE
3         <none>
4         <none>

### rollback
+ kubectl rollout undo deployment/app
deployment.apps/app rolled back
Waiting for deployment "app" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "app" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "app" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "app" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "app" rollout to finish: 1 old replicas are pending termination...
deployment "app" successfully rolled out
{"message":"Hello from DevOps Task!","status":"running","version":"1.0.0"}
### HTTP status codes observed during update + rollback (expect only 200)
    727 200
```

## 8. Observability
Stack (all pinned): Prometheus 2.55.1, Grafana 11.4.0, Loki 3.3.2, Grafana Alloy 1.5.1, Node Exporter 1.8.2, cAdvisor 0.49.1.

- **Metrics:** Prometheus scrapes `app:8080/metrics`, Node Exporter and cAdvisor every 15 s. Retention: `15d` or `2GB`, whichever comes first.
- **Logs:** Alloy discovers containers via the Docker socket and ships them to Loki (retention `168h`, enforced by the compactor). For the app, the JSON line is parsed and **only `level` becomes a label**, next to `service` and `container`. `path`, `status`, `method` and `duration_ms` stay in the JSON body and are filtered at query time (`| json | status >= 500`). Reason: labels create one stream each, so high-cardinality values (paths, IDs, status codes, durations) would explode the index. `level` has 4-5 values.
- **Provisioned as code:** datasources (`monitoring/grafana/provisioning/datasources`) and dashboards (`monitoring/grafana/dashboards/*.json`). No manual UI configuration.
- **Dashboards:** *Application* (request rate, error rate, p50/p95/p99, firing alerts, Loki log-volume-by-level next to the metrics, and Loki panels for errors/warnings, 5xx requests and all logs), *Host*, *Containers* (including memory **as % of the configured limit**).
- **Hygiene:** Grafana credentials come from `.env` (compose refuses to start without `GRAFANA_ADMIN_PASSWORD`); versions pinned; only Grafana is published; memory limits on every service.

### Alert rules (`monitoring/prometheus/alerts.yml`)
| Alert | Condition | `for` | Why |
|---|---|---|---|
| `AppInstanceDown` | `up{job="app"} == 0` | 1m | Two missed scrapes (15 s interval) filters a single failed scrape but still detects an outage quickly. Critical. |
| `AppHighErrorRate` | 5xx / all requests over 5m > 5% | 5m | 5% is far above normal noise for a tiny service; the 5m window plus 5m `for` avoids paging on a short deploy blip. Critical. |
| `AppHighLatencyP95` | p95 > 500 ms | 10m | The app answers in about 1 ms, so 500 ms means real saturation; 10m ignores one-off slow requests. Warning. |
| `HostDiskUsageHigh` | any real filesystem > 80% | 10m | Disks fill slowly, so 80% leaves hours/days of runway; 10m avoids flapping around temp files. Warning. |
| `ContainerMemoryNearLimit` | working set > 90% of limit | 5m | OOM-kill risk. 90% leaves headroom to act; 5m avoids GC/startup spikes. Warning. |

Rules are unit-tested with `promtool test rules` against synthetic series (`monitoring/prometheus/tests/alerts_test.yml`, run with `make test-alerts`, also in CI): each alert is checked to stay quiet before its `for` duration, fire after it, and ignore healthy series. Firing alerts show on the Application dashboard (`ALERTS` series). Alertmanager routing is listed under improvements.

### Privileges granted to the collectors (and why)
- **Node Exporter:** `pid: host` (process/host stats) and `/` mounted read-only at `/host` with `--path.rootfs=/host` so it reports the host's filesystems. Because it stays on the isolated Docker network (not `network_mode: host`), its `node_network_*` metrics describe its own network namespace; use cAdvisor for per-container traffic. On Linux you can switch it to `network_mode: host` for true host NIC stats at the cost of publishing its port.
- **cAdvisor:** read-only mounts of `/`, `/var/run`, `/sys`, `/var/lib/docker`, `/dev/disk` and the `/dev/kmsg` device to read cgroup and Docker data. It is **not** run `privileged`; if your host (SELinux, some Docker Desktop setups) needs it, set `privileged: true`.
- **Alloy:** read-only mount of `/var/run/docker.sock` to discover containers and read logs. Read-only on the socket file does **not** limit the Docker API, so treat this as root-equivalent. A socket proxy would reduce it (see improvements).

### Troubleshooting
- cAdvisor panels empty or no `name` label: on Docker Desktop or Docker 25+ with the containerd image store, set `privileged: true` on `cadvisor` and check `curl` on its metrics from another container (`docker compose exec prometheus wget -qO- cadvisor:8080/metrics | head`).
- Loki has no app logs: confirm `docker compose logs alloy` shows the Docker source and that the app container has the label `com.docker.compose.service=app`.

### Walkthrough: "An error spike appears on the Application dashboard. How do you find the cause?"
1. **Scope it.** On *Application*, the *Error rate* panel and *Request rate by route* show when it started and which `path` carries the 5xx. Alerts firing (`AppHighErrorRate`) appear in the stat panel.
2. **Correlate in time.** The *Log volume by level* panel (Loki) shares the time axis; an ERROR bar over the same window confirms it is the app and not the scrape.
3. **Read the evidence.** Scroll to *Errors and warnings*: the JSON log has `route`, `status`, `duration_ms`, and `exc_info` with the stack trace. *Recent requests with status >= 500* uses `| json` to filter on non-label fields.
4. **Check the platform.** *Containers* dashboard: is memory near its limit (OOM/restarts) or CPU throttled? *Host* dashboard: disk full or CPU saturated?
5. **Check what changed.** `version` is in every log line and in `app_info`, so a spike starting at a new version points at the release; roll back (Section 11).
Screenshots: `docs/screenshots/Application_Screenshot.png`, `Host_Screenshot.png`, `cAdvisor_Screenshot.png`.

![Application dashboard](docs/screenshots/Application_Screenshot.png)
![Host dashboard](docs/screenshots/Host_Screenshot.png)
![Containers dashboard](docs/screenshots/cAdvisor_Screenshot.png)

## 9. Architecture
```mermaid
flowchart LR
  dev[Developer] -->|PR| gh[GitHub]
  gh --> pr["PR checks: lint, tests, coverage, hadolint, shellcheck, IaC validate, build + Trivy"]
  gh -->|push to main| ci["CI: build amd64+arm64, cache, tag sha + semver"]
  ci -->|OIDC| ecr[(Amazon ECR)]
  ci -->|OIDC + SSM Run Command| ec2stg["EC2 staging: pull, run, smoke test /health, rollback"]
  ec2stg --> ec2prd["EC2 production (approval gate)"]
  ec2prd -->|awslogs| cw[(CloudWatch Logs)]
  ecr -. kind load / pull .-> k8s["Kubernetes (kind): Deployment x2, Service, Ingress, HPA"]

  subgraph local["docker compose: observability"]
    app[app :8080] -->|/metrics| prom[Prometheus]
    node[Node Exporter] --> prom
    cadv[cAdvisor] --> prom
    docker[(Docker logs)] --> alloy[Grafana Alloy]
    alloy -->|JSON parsed, label level| loki[Loki]
    prom --> graf[Grafana :3000]
    loki --> graf
  end
```

<!-- evidence-index:start -->
## Evidence index and reviewer guide

What was actually run, and where the output is. Nothing below is claimed without a file or link.

| Claim | Evidence | Status |
|---|---|---|
| Three Grafana dashboards with data | [Application](docs/screenshots/Application_Screenshot.png), [Host](docs/screenshots/Host_Screenshot.png), [cAdvisor](docs/screenshots/cAdvisor_Screenshot.png) | Captured from the running local stack |
| Zero-downtime rolling update and rollback | [docs/evidence/k8s-rollout.txt](docs/evidence/k8s-rollout.txt) | Run on kind; versions (1.1.0 then 1.0.0) and HTTP status codes verified |
| HPA scales out under load | [docs/evidence/hpa-scale-out.txt](docs/evidence/hpa-scale-out.txt) | Run on kind with a load generator; scale-out events included |
| Terraform plans for staging and production | [docs/evidence/terraform-offline-test.txt](docs/evidence/terraform-offline-test.txt), [terraform/tests/plan.tftest.hcl](terraform/tests/plan.tftest.hcl) | Offline plan against a mocked AWS provider |
| Terraform apply on AWS | none | Not run: no AWS account was available |
| CI on every pull request | [GitHub Actions runs](https://github.com/shabbiralam1999/DevOps-Task-Care-Guide/actions) | Lint, tests, hadolint, shellcheck, Trivy, IaC validation, alert-rule and deploy.sh tests |
| Automated tests | [tests/test_app.py](tests/test_app.py), [monitoring/prometheus/tests/alerts_test.yml](monitoring/prometheus/tests/alerts_test.yml), [tests/test_deploy.sh](tests/test_deploy.sh) | pytest, promtool, stubbed deploy.sh |

Where to look for common questions:

| Question | Answer |
|---|---|
| Why Alpine rather than distroless? | Section 10 (Design decisions) |
| How is the rollout and rollback proven? | Section 7 and [docs/evidence/k8s-rollout.txt](docs/evidence/k8s-rollout.txt) |
| Where is the IAM policy? | [terraform/iam.tf](terraform/iam.tf) |
| Where is the EC2 bootstrap? | [terraform/templates/user_data.sh.tpl](terraform/templates/user_data.sh.tpl), [scripts/deploy.sh](scripts/deploy.sh) |
| Where does the build fail on CRITICAL vulnerabilities? | `build-scan` job in [.github/workflows/pr.yml](.github/workflows/pr.yml) (Trivy, `severity: CRITICAL`, `exit-code: 1`) |
| Why these Loki labels? | Section 8 and [monitoring/alloy/config.alloy](monitoring/alloy/config.alloy) |
| How is each alert threshold justified? | Section 8, Alert rules |
| How does the HPA behave? | [k8s/hpa.yaml](k8s/hpa.yaml) and [docs/evidence/hpa-scale-out.txt](docs/evidence/hpa-scale-out.txt) |
<!-- evidence-index:end -->

## 10. Design decisions
- **Alpine vs distroless.** Chose `python:3.12-alpine` multi-stage: small, has a shell and `python` for the HEALTHCHECK, easy to debug, and the dependencies are pure Python (no musl wheel problems). Distroless (`gcr.io/distroless/python3`) removes shell and package manager and shrinks attack surface further but pins you to Debian's Python and makes healthchecks/debugging harder. For a stricter posture I would move to distroless or Chainguard. Size: section 2 records the measured size of the Alpine image (`make size`). I did not build a distroless variant, so I have no measured comparison. In both cases the Python interpreter and installed packages make up most of the size, so I put the effort into hardening (non-root user, read-only root filesystem, dropped capabilities, pinned base digest) rather than the last few megabytes.
- **Gunicorn, 1 worker + threads.** Graceful `SIGTERM` out of the box, and a single process keeps Prometheus counters correct without multiprocess mode.
- **EC2 vs ECS vs EKS.** EC2 + Docker is the cheapest and simplest target for one small service, and the task asks for EC2. ECS Fargate would remove host management at modest cost; EKS is overkill for a single service. Kubernetes is demonstrated locally on kind.
- **SSM Run Command instead of SSH.** No inbound port 22, no keys to manage, IAM-authenticated, audited in CloudTrail.
- **Tagging.** Every build gets an immutable-in-practice `sha-<commit>` tag (what is deployed, exact traceability) and a human-friendly `<VERSION>.<run>` semver tag. No `latest`. ECR tags are mutable only so a workflow re-run can re-push the same tag.
- **Secrets.** None in the repo or in GitHub: AWS access via OIDC, instance access via the instance profile, Grafana password via `.env` (git-ignored), Kubernetes secrets created out-of-band.
- **Log labels.** `service`, `container`, `level` only (see Section 8).
- **Terraform layout.** One reusable root module for both environments (tfvars + backend key per env), and a separate bootstrap stack for what must exist before remote state.

## 11. Deployment & rollback strategy
1. PR must pass every gate (including CRITICAL vulnerabilities) before merge.
2. Merge to `main` builds and pushes one multi-arch image tagged with the commit SHA.
3. The same image is deployed to **staging** first, then **production** after approval. Nothing is rebuilt between environments.
4. On the instance `deploy.sh` pulls the image, replaces the container, and polls `/health` for up to 60 s. If the smoke test fails it restarts the **previously deployed image** (recorded in `/opt/app/current_image`) and exits non-zero, which fails the pipeline job.
5. **Manual rollback:** re-run the workflow for an older commit (`Re-run jobs`), or run `aws ssm send-command ... "/opt/app/deploy.sh <old-image-uri>"`. In Kubernetes: `kubectl rollout undo deployment/app`.
`deploy.sh` is tested in isolation with stubbed docker/aws/curl for the success, failure-with-rollback, no-previous-image and recovery paths (`tests/test_deploy.sh`, run with `make test-deploy`, also in CI).

## 12. Security considerations
- **Secrets:** no static keys anywhere; GitHub OIDC with a role scoped to this repo's `main` branch and the two environments; EC2 uses an instance profile; Kubernetes Secrets are not committed.
- **Images:** pinned base tag (upgrade to a digest in production), multi-stage, non-root UID 10001, read-only root filesystem, all capabilities dropped, `no-new-privileges`, Trivy fails the PR on CRITICAL, ECR scan-on-push.
- **IAM:** instance role = ECR pull on one repo, log writes to one log group, SSM core. CI role = push to one repo and `ssm:SendCommand` only to instances tagged `Project=devops-task`.
- **Network:** the security group exposes only the app port; egress limited to 443; no SSH; IMDSv2 enforced; encrypted EBS; state bucket is private, versioned, encrypted. Locally, only the app and Grafana are published; the observability network is internal.
- **Known gaps:** Alloy's Docker socket access is powerful; `allowed_cidrs` defaults to open for the demo; no TLS (put an ALB/CloudFront + ACM in front for production).

## 13. Monthly AWS cost estimate
Approximate, `us-east-1`, on-demand list prices, one environment. Verify with the AWS Pricing Calculator.

| Item | Production (t3.small) | Staging (t3.micro) |
|---|---|---|
| EC2 | about $15.2 | about $7.6 |
| EBS 16 GB gp3 | about $1.3 | about $1.3 |
| Public IPv4 | about $3.7 | about $3.7 |
| CloudWatch Logs (about 1 GB/month) | about $0.5 | about $0.3 |
| ECR + S3 state + data transfer | about $1 | about $1 |
| **Total** | **about $21/month** | **about $14/month** (free tier may cover most of it for 12 months) |

## 14. What I would improve with more time
Alertmanager with Slack/Discord routing; ALB + ACM TLS and auto-scaling group or ECS Fargate; kube-prometheus-stack and a Helm chart with staging/production values; OpenTelemetry tracing with Tempo; Cosign signing and SBOM generation in the pipeline; digest-pinned base images with Renovate; a Docker socket proxy for Alloy; Ansible hardening for the host; Terratest/Checkov in CI; blue/green deploys; per-environment AWS accounts.

## 15. Use of AI tools
I used an AI assistant (Claude) to speed up scaffolding and to review configs. I reviewed, ran and tested the result myself (unit tests, `shellcheck`, `promtool` rule tests, `kubeconform`, config validation) and I can explain every part of this submission. A later review pass (tests for `deploy.sh` and the alert rules, re-capturing the rollout evidence, the HPA scale-out run and README cleanup) was also done with AI assistance; the scripts were run locally and their output is committed in `docs/evidence/`.

---
### Testing and validation performed
`pytest` (13 tests, ~99% coverage), `flake8`, `shellcheck` (clean), gunicorn run with live SIGTERM check, `system_health.sh` exit-code/JSON/rotation tests, `deploy.sh` rollback simulation, `promtool check` + `promtool test rules`, `kubeconform`, `loki -verify-config`, `alloy fmt`, `tofu fmt`. CI repeats lint/test/IaC validation on every PR.
