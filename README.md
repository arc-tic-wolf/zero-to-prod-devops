# Zero-to-Prod DevOps Service

End-to-end production-ready web service demonstrating containerization, CI/CD with security gates, Infrastructure as Code (Terraform on AWS), hardened Kubernetes deployment, full observability (Prometheus, Grafana, Loki, Grafana Alloy, Node Exporter and cAdvisor) and Linux host health automation.

---

## Architecture Overview

```mermaid
flowchart LR
    Dev["Developer Commit / PR"] --> CI["GitHub Actions CI<br/>Ruff · Pytest · Hadolint<br/>ShellCheck · Terraform Validate · Trivy"]
    CI -->|Merge to main| CD["GitHub Actions CD<br/>Multi-Arch Build (amd64/arm64)<br/>SHA + SemVer Tag · SBOM"]
    CD --> Reg["Container Registry<br/>GHCR & Amazon ECR (OIDC)"]
    Reg -->|AWS SSM Deploy + /health Smoke Test + Auto-Rollback| EC2["AWS EC2 (Terraform)<br/>Docker + IMDSv2 + IAM Profile"]
    EC2 -->|awslogs driver| CW["CloudWatch Logs<br/>(14d/30d Retention)"]

    Reg -.->|Local Cluster| K8s["Kubernetes (kind / EKS)<br/>Ingress → Service → Deployment (2+ replicas)<br/>HPA · ConfigMap · Secret · Non-Root RO RootFS"]

    subgraph LocalObs["Local Observability Stack (Internal Docker Network)"]
        App["FastAPI App (:8080)<br/>/ · /health · /metrics"]
        NE["Node Exporter (:9100)"]
        CA["cAdvisor (:8080)"]
        Prom["Prometheus (:9090)<br/>15d Retention + 5 Alert Rules"]
        Alloy["Grafana Alloy<br/>Docker Discovery + JSON Parse"]
        Loki["Loki (:3100)<br/>7d Retention"]
        Graf["Grafana (:3000 Host Exposed)<br/>Provisioned Dashboards & Datasources"]

        App -->|/metrics| Prom
        NE --> Prom
        CA --> Prom
        App -->|stdout JSON| Alloy
        Alloy -->|Low-cardinality labels| Loki
        Prom --> Graf
        Loki --> Graf
    end
```

---

## Repository Structure

```text
.
├── .github/workflows/
│   ├── ci.yml                     # PR gates: ruff, pytest+cov, hadolint, shellcheck, terraform validate, trivy
│   └── cd.yml                     # Main branch: multi-arch build, SHA+semver tags, GHCR/ECR OIDC, SBOM, SSM deploy+rollback
├── app/                           # Python FastAPI service (/, /health, /metrics, /simulate-error, JSON logs, SIGTERM)
├── tests/                         # Pytest unit tests (87% coverage)
├── infra/terraform/               # AWS IaC (VPC/SG, IAM, ECR, EC2, CloudWatch, S3 remote state + locking, staging/prod)
├── k8s/                           # Kustomize Kubernetes manifests (Deployment, Service, Ingress, ConfigMap, Secret template, HPA)
├── monitoring/                    # Prometheus, Alert rules, Loki, Grafana Alloy and provisioned Grafana dashboards
├── scripts/                       # system_health.sh + cron and systemd timer units
├── docs/screenshots/              # Captured Grafana dashboard screenshots
├── Dockerfile                     # Multi-stage Alpine build (75 MB), pinned base, non-root, HEALTHCHECK, OCI labels
├── docker-compose.yml             # Local app service on port 8080
└── docker-compose.monitoring.yml  # 6-component observability stack
```

---

## Prerequisites

- **Docker Desktop** (or Docker Engine + Compose v2)
- **Python 3.10+** (for local tests)
- **Terraform >= 1.10** and **AWS CLI v2** (for Step 3 AWS deployment)
- **kubectl** and **kind** (for Step 4 local Kubernetes deployment)

---

## Quick Start: Local App & Full Observability Stack

### 1. Configure Local Environment Variables
```bash
cp .env.example .env
# Edit .env and set a strong GRAFANA_ADMIN_PASSWORD (never commit .env)
```

### 2. Run the App Alone (Port 8080)
```bash
docker compose up -d --build
curl http://localhost:8080/
curl http://localhost:8080/health
curl http://localhost:8080/metrics
```
- **Final Docker image size:** `75 MB` (`zero-to-prod-devops:1.0.0`, multi-stage `python:3.12.8-alpine3.21` with Alpine security patches)
- **Runtime user:** `uid=10001(appuser)` with `read_only: true` root filesystem

### 3. Run the App + Full 6-Component Observability Stack
```bash
docker compose -f docker-compose.yml -f docker-compose.monitoring.yml up -d
```
- **Grafana UI:** Open [http://localhost:3000](http://localhost:3000) and log in with `GRAFANA_ADMIN_USER` and `GRAFANA_ADMIN_PASSWORD` from `.env`.
- Navigate to **Dashboards → Zero-to-Prod Observability** to view all three provisioned-as-code dashboards (**Application Overview & Logs**, **Host Metrics** and **Container Metrics**).
- **Network hygiene:** Only Grafana (`:3000`) and the app (`:8080`) publish host ports. Prometheus, Loki, Grafana Alloy, Node Exporter and cAdvisor communicate strictly over the internal `devops-task-net` Docker network.

---

## Running Tests, Linters & Health Automation

### Unit Tests & Code Linting
```bash
python -m venv .venv
# Linux/macOS: source .venv/bin/activate | Windows: .\.venv\Scripts\Activate.ps1
pip install -r requirements-dev.txt
ruff check app tests
pytest
```

### Dockerfile & Shell Script Linting
```bash
docker run --rm -i hadolint/hadolint:v2.12.0-alpine < Dockerfile
docker run --rm -v "$PWD/scripts:/mnt:ro" koalaman/shellcheck:v0.10.0 /mnt/system_health.sh
```

### Linux Health Automation Script (`scripts/system_health.sh`)
```bash
# Help & options
bash scripts/system_health.sh --help

# Default human-readable log (appends to health_log.txt with automatic rotation)
bash scripts/system_health.sh --cpu 80 --mem 85 --disk 80

# JSON output mode
bash scripts/system_health.sh --json

# Optional Slack/Discord alert webhook on warning/critical
ALERT_WEBHOOK_URL="https://hooks.slack.com/services/..." bash scripts/system_health.sh
```
- **Exit codes:** `0` (healthy), `1` (warning threshold exceeded), `2` (critical threshold exceeded).
- **Scheduling (every 5 minutes):** Install either [scripts/system-health.cron](scripts/system-health.cron) into `/etc/cron.d/` or copy [scripts/systemd/system-health.service](scripts/systemd/system-health.service) and [scripts/systemd/system-health.timer](scripts/systemd/system-health.timer) to `/etc/systemd/system/` and run `systemctl enable --now system-health.timer`.

---

## Step 2: CI/CD Pipeline Secrets & Variables

No secrets are hardcoded anywhere in the repository. Configure the following in **GitHub Repository Settings → Secrets and variables → Actions**:

| Type | Name | Required? | Purpose |
| :--- | :--- | :--- | :--- |
| Secret | `AWS_DEPLOY_ROLE_ARN` | For AWS ECR + EC2 deploy | IAM Role ARN assumed via GitHub OIDC (no static AWS keys) |
| Variable | `AWS_REGION` | Optional (default `us-east-1`) | Target AWS region |
| Variable | `ECR_REPOSITORY` | For ECR push | Amazon ECR repository name (e.g., `zero-to-prod-devops-staging`) |
| Variable | `EC2_INSTANCE_ID` | For EC2 SSM deploy | EC2 instance ID output by Terraform |
| Variable | `CLOUDWATCH_LOG_GROUP` | Optional | CloudWatch log group for `awslogs` driver |
| Variable | `APP_ENVIRONMENT` | Optional (`staging` / `production`) | Passed to container `ENVIRONMENT` env var |

*Note: GHCR multi-arch builds (`linux/amd64`, `linux/arm64`) and SBOM generation run automatically using the built-in `GITHUB_TOKEN` even before AWS variables are populated.*

---

## Step 3: Infrastructure as Code (Terraform on AWS)

### 1. One-Time S3 Remote State Bucket Bootstrap
```bash
cd infra/terraform/bootstrap
terraform init
terraform apply -var="state_bucket_name=zero-to-prod-devops-tfstate-<your-account-id>"
```

### 2. Provision Staging or Production
```bash
cd infra/terraform
cp backend.hcl.example backend.hcl   # Set your S3 state bucket and key
terraform init -backend-config=backend.hcl

# Validate and plan
terraform fmt -check -recursive
terraform validate
terraform plan -var-file=environments/staging.tfvars

# Apply (and destroy after testing to avoid charges)
terraform apply -var-file=environments/staging.tfvars
terraform destroy -var-file=environments/staging.tfvars
```

### Verified Live AWS Provisioning, OIDC + SSM Deploy & Teardown Evidence
- **Terraform Plan & Apply (`ap-southeast-2`, S3 remote state + native S3 locking `use_lockfile = true`):**
  ```text
  Plan: 12 to add, 0 to change, 0 to destroy.
  Apply complete! Resources: 12 added, 0 changed, 0 destroyed.

  Outputs:
  app_health_url            = "http://54.252.236.132:8080/health"
  cloudwatch_log_group_name = "/aws/ec2/zero-to-prod-devops-staging"
  ec2_instance_id           = "i-0ff32ced510c3fbb2"
  ecr_repository_url        = "428975649883.dkr.ecr.ap-southeast-2.amazonaws.com/zero-to-prod-devops-staging"
  github_deploy_role_arn    = "arn:aws:iam::428975649883:role/zero-to-prod-devops-staging-github-deploy-role"
  ```
- **Live GitHub Actions OIDC → Amazon ECR → EC2 SSM Deploy ([CD Run #7](https://github.com/arc-tic-wolf/zero-to-prod-devops/actions/runs/49280088805), `1m 21s`):**
  - `Build & Push Multi-Arch Image` (`linux/amd64` + `linux/arm64` pushed to Amazon ECR & GHCR + `sbom-cyclonedx` artifact) → **Success (`58s`)**
  - `Deploy to EC2 via SSM with Smoke Test & Auto-Rollback` → **Success (`18s`)**
  - Verified live EC2 response after SSM deploy:
    ```json
    {"message":"Hello from DevOps Task!","status":"running","version":"1.0.0-379b700"}
    {"status":"healthy","environment":"staging","version":"1.0.0-379b700"}
    ```
  - Verified CloudWatch Logs stream received container JSON logs in `/aws/ec2/zero-to-prod-devops-staging`.
  - All 12 AWS resources were cleanly destroyed via `terraform destroy` after verification.

![GitHub Actions CD Run #7 - OIDC ECR & EC2 SSM Deploy](docs/screenshots/cd-aws-ssm-deploy.png)

---

## Step 4: Kubernetes Deployment (Local `kind`)

### Deploy Manifests
```bash
# 1. Create local kind cluster and load images
kind create cluster --name devops-task --image kindest/node:v1.31.2
docker build --build-arg APP_VERSION=1.0.0 -t zero-to-prod-devops:1.0.0 .
docker build --build-arg APP_VERSION=1.1.0 -t zero-to-prod-devops:1.1.0 .
kind load docker-image zero-to-prod-devops:1.0.0 --name devops-task
kind load docker-image zero-to-prod-devops:1.1.0 --name devops-task

# 2. Apply Kustomize manifests and create Secret imperatively (never committed in plaintext)
kubectl apply -k k8s/
kubectl -n devops-task create secret generic devops-task-secret \
  --from-literal=APP_SECRET_TOKEN='local-dev-only-token' \
  --dry-run=client -o yaml | kubectl apply -f -

# 3. Verify rollout and access via port-forward (Ingress alternative)
kubectl -n devops-task rollout status deployment/devops-task-api
kubectl -n devops-task port-forward svc/devops-task-api 8080:80
```

### Zero-Downtime Rolling Update & Rollback (Verified Output)
```bash
# Rolling update from 1.0.0 -> 1.1.0 (maxSurge: 1, maxUnavailable: 0)
kubectl -n devops-task set image deployment/devops-task-api api=zero-to-prod-devops:1.1.0
kubectl -n devops-task rollout status deployment/devops-task-api
# Output:
# deployment.apps/devops-task-api image updated
# Waiting for deployment "devops-task-api" rollout to finish: 1 out of 2 new replicas have been updated...
# Waiting for deployment "devops-task-api" rollout to finish: 1 old replicas are pending termination...
# deployment "devops-task-api" successfully rolled out

# Rollback via kubectl rollout undo
kubectl -n devops-task rollout undo deployment/devops-task-api
kubectl -n devops-task rollout status deployment/devops-task-api
# Output:
# deployment.apps/devops-task-api rolled back
# deployment "devops-task-api" successfully rolled out

# Verify post-rollback version & read-only root filesystem
kubectl -n devops-task exec deploy/devops-task-api -- python -c \
  "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/').read().decode())"
# {"message":"Hello from DevOps Task!","status":"running","version":"1.0.0"}

kubectl -n devops-task exec deploy/devops-task-api -- sh -c "touch /ro-test"
# touch: /ro-test: Read-only file system
```

### How This Setup Changes for Production on AWS EKS
- **Ingress Controller:** Replace local nginx Ingress with **AWS Load Balancer Controller** provisioning an Application Load Balancer (ALB) with AWS Certificate Manager (ACM) TLS termination and WAF.
- **Secrets Management:** Replace imperative `kubectl create secret` with **External Secrets Operator (ESO)** syncing secrets from AWS Secrets Manager (or KMS-encrypted SOPS/Sealed Secrets in GitOps).
- **Node Autoscaling:** Run **Karpenter** (or Cluster Autoscaler) for node-level scaling alongside pod-level HPA (backed by `metrics-server`), plus a `PodDisruptionBudget` (`minAvailable: 1`) across multiple Availability Zones.
- **Pod IAM:** Use **IRSA** (IAM Roles for Service Accounts) or **EKS Pod Identity** instead of sharing the EC2 node IAM role across workloads.

---

## Step 5: Observability Dashboards, Alerts & Troubleshooting

### Dashboard Screenshots

#### 1. Application Overview & Loki Logs
![Application Dashboard](docs/screenshots/grafana-application.png)

#### 2. Host Metrics (Node Exporter)
![Host Dashboard](docs/screenshots/grafana-host.png)

#### 3. Container Metrics (cAdvisor)
![Containers Dashboard](docs/screenshots/grafana-containers.png)

### Alerting Rules & Threshold Reasoning (`monitoring/prometheus/alerts.yml`)

| Alert | Expression / Threshold | `for` Duration | Reasoning |
| :--- | :--- | :--- | :--- |
| `AppInstanceDown` | `up{job="devops-task-app"} == 0` | `1m` | Allows up to 3–4 missed 15s scrapes (covering brief container restarts) before paging on a real outage. |
| `HighErrorRate` | Error ratio `> 5%` (with traffic `> 0.05 req/s`) | `2m` | Guards against noisy false positives during low traffic while catching sustained 5xx/4xx regressions quickly. |
| `HighRequestLatencyP95` | `p95 > 500ms` | `3m` | Detects tail-latency degradation before user timeouts cascade while ignoring isolated cold-start spikes. |
| `HostDiskUsageHigh` | Disk used `> 80%` | `5m` | Leaves 20% headroom to investigate and clean logs/volumes before root filesystem exhaustion breaks writes. |
| `ContainerMemoryNearLimit` | Working set `> 85%` of limit | `3m` | Warns before Linux OOMKiller terminates the container, filtering out short GC/startup memory bumps. |

### Host Mounts & Privileges Granted (and Why)
- **Node Exporter:** Read-only mounts of `/proc` (`/host/proc:ro`), `/sys` (`/host/sys:ro`) and `/` (`/rootfs:ro`) so it can read kernel CPU/memory/network counters and mounted filesystem capacity without write access.
- **cAdvisor:** `privileged: true`, `/dev/kmsg` and read-only mounts of `/`, `/var/run`, `/sys`, `/var/lib/docker` and `/dev/disk` so it can read Docker cgroup v1/v2 accounting and per-container memory limits.
- **Grafana Alloy:** Read-only mount of `/var/run/docker.sock:ro` strictly for Docker container discovery and tailing container stdout/stderr JSON streams.

### Walkthrough: *"An error spike appears on the Application dashboard. How do you find the cause using these tools?"*
1. **Confirm scope in Metrics:** On **Application Overview & Logs**, inspect **HTTP Error Rate (%)** and **HTTP Request Rate** to see which `path` and `status_code` spiked (e.g., `/simulate-error [500]`) and whether **Request Latency (p95/p99)** rose simultaneously (pointing to upstream timeouts vs instant validation errors).
2. **Sync the time window:** Click-and-drag across the spike on the metrics graph—Grafana automatically narrows the adjacent **Application Structured Logs (Loki)** panel to that exact window.
3. **Isolate root cause in Loki:** Filter the Loki panel using low-cardinality labels plus structured JSON parsing: `{service="devops-task-api", level="ERROR"} | json | path="/simulate-error"`. Inspect the `error` field (`"upstream_timeout: database connection pool exhausted"`) and `duration_ms`.
4. **Rule out infrastructure saturation:** Switch to **Container Metrics (cAdvisor)** to check whether `devops-task-app` is approaching its 256 MiB memory limit (risking OOM kills) or CPU throttling, then check **Host Metrics (Node Exporter)** for host disk exhaustion (>80%) or CPU/network saturation.

---

## Design Decisions & Trade-Offs

- **Alpine vs Distroless (`python:3.12.8-alpine3.21`):** Alpine yields a lean **75 MB** multi-stage image (including `apk upgrade --no-cache` security patches yielding 0 CRITICAL CVEs in Trivy) while retaining Python stdlib `urllib.request` for a zero-extra-package `HEALTHCHECK` and simpler live debugging if needed. Distroless (`gcr.io/distroless/python3`) removes `/bin/sh` entirely for a slightly smaller attack surface, at the cost of requiring a sidecar/probe binary for container health checks.
- **EC2 vs ECS vs EKS:** A single EC2 instance managed by Terraform + SSM fits the Free Tier cost constraint and demonstrates Linux/Docker/IAM fundamentals. For production scaling without cluster-ops overhead, **AWS ECS Fargate** is the simplest step up; **EKS** makes sense once an organization runs many microservices needing Kubernetes ecosystem tooling (service mesh, Karpenter, ArgoCD).
- **Immutable Tagging Strategy:** Every push to `main` tags images with both the git commit SHA (`sha-<7chars>`) and a semantic version (`1.0.0`). Relying on `:latest` breaks reproducibility and makes automated rollbacks ambiguous.
- **Low-Cardinality Loki Labels:** Grafana Alloy promotes only bounded fields (`level`, `service`, `environment`, `container`, `compose_service`) to Loki index labels. High-cardinality fields (`path`, `status_code`, `method`, `duration_ms`, `client_ip`) are stored as Loki 3.x **structured metadata** and JSON log body fields—preventing index stream explosion while remaining fast to filter in LogQL.
- **Native S3 State Locking:** Uses Terraform `>= 1.10`'s native S3 lockfile (`use_lockfile = true`) with SSE-S3 encryption and bucket versioning, eliminating the extra DynamoDB table while preserving safe concurrent locking.

---

## Deployment & Rollback Strategy

- **EC2 (GitHub Actions CD):** Push to `main` builds and pushes a multi-arch image tagged with the commit SHA, then executes a remote deployment via **AWS SSM** (`AWS-RunShellScript`). The script records the currently running image (`PREV_IMAGE`), starts the new container and runs up to 10 retries against `http://127.0.0.1:8080/health`. If the smoke test fails, it **automatically restarts `PREV_IMAGE`**, verifies health and fails the workflow.
- **Kubernetes:** `RollingUpdate` with `maxSurge: 1` and `maxUnavailable: 0` ensures a new pod passes its `/health` readiness probe before any old pod receives `SIGTERM` (which immediately flips `/health` to `503` and drains in-flight requests). Instant rollback is one command: `kubectl -n devops-task rollout undo deployment/devops-task-api`.

---

## Security Considerations

- **Zero Hardcoded Secrets:** `.env` is gitignored; `.env.example` and `k8s/secret.example.yaml` document required keys without values. GitHub Actions authenticates to AWS via short-lived **OIDC** tokens rather than static IAM access keys.
- **Image & Code Scanning:** Every PR runs Ruff, Hadolint, ShellCheck, Terraform validation and **Trivy** (failing the build on `CRITICAL` vulnerabilities). Amazon ECR also runs `scan_on_push = true` with immutable tags.
- **Least-Privilege IAM & Host Hardening:** EC2 uses an Instance Profile scoped strictly to this ECR repo ARN, this CloudWatch Log Group ARN and SSM core; **IMDSv2** is enforced and EBS root volumes are encrypted. Containers run as non-root UID `10001` with a read-only root filesystem and all Linux capabilities dropped.
- **Minimal Network Exposure:** EC2 Security Group exposes only application port `8080` (no SSH port `22`). Locally, only Grafana (`:3000`) and the app (`:8080`) are published to the host.

---

## Rough Monthly AWS Cost Estimate (Production, `us-east-1`)

| Service | Configuration | Estimated Monthly Cost |
| :--- | :--- | :--- |
| **EC2** | 1× `t3.micro` on-demand (Free Tier: `$0` for 12 months) | ~$7.60 |
| **EBS** | 16 GB `gp3` encrypted root volume | ~$1.28 |
| **Amazon ECR** | < 1 GB stored (lifecycle policy caps at 10 images) | ~$0.10 |
| **CloudWatch Logs** | ~1 GB/mo ingestion + 30-day retention | ~$0.55 |
| **S3 (Terraform State)** | < 1 MB versioned state + lockfile | ~$0.02 |
| **Data Transfer** | ~10 GB outbound internet traffic | ~$0.90 |
| **Total** | **Single-instance baseline** | **~$10.45 / month** *(~$0 on Free Tier)* |

*(Adding an ALB + multi-AZ ECS/EKS for high availability would add ~$20–$95/month depending on whether ECS Fargate or EKS control plane `$73/mo` is chosen.)*

---

## What I Would Improve With More Time

- **Alertmanager Routing:** Add Alertmanager with Slack/PagerDuty receivers and inhibition rules for noisy cascading alerts.
- **Distributed Tracing:** Instrument FastAPI with OpenTelemetry (`opentelemetry-instrumentation-fastapi`) exporting traces to Grafana Tempo for end-to-end trace-to-log correlation.
- **Supply-Chain Signing:** Sign pushed container images keyless with Sigstore **Cosign** and enforce signature verification on Kubernetes via Kyverno.
- **Multi-AZ High Availability & HTTPS:** Place EC2/ECS behind an ALB with ACM TLS certificates, private subnets for compute nodes and automated zero-downtime blue/green deployments.

---

## Note on AI Tool Usage

AI assistance was used during this task as an interactive pair-programming and research accelerator (helping draft boilerplate configuration, verify syntax and explain unfamiliar DevOps trade-offs while deepening hands-on fundamentals). Every component—application code, unit tests, Dockerfile, Compose observability stack, Grafana dashboards, Bash health script, Terraform validation and live `kind` Kubernetes rolling updates/rollbacks—was tested, debugged and verified end-to-end locally so that every design choice can be explained in detail.
