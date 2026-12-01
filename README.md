# OpsPulse

A production-style delivery platform on AWS: **Terraform** builds the infrastructure, **GitHub Actions** tests, scans and ships the image, **Argo CD** deploys it from Git, and **Argo Rollouts** runs a canary that **rolls back automatically** when the error rate rises. **Prometheus and Grafana** provide SLO-based monitoring.

## Why this project
It demonstrates the full path from a commit to a monitored, self-protecting release: infrastructure as code, CI/CD, GitOps, observability, progressive delivery and basic security hygiene.

## Architecture
```mermaid
flowchart LR
  Dev[Developer] -->|git push| GH[GitHub]
  GH --> CI["GitHub Actions: test, lint, build, Trivy scan"]
  CI -->|OIDC, push image| ECR[(Amazon ECR)]
  CI -->|commit new image tag| GH
  GH -->|watched by| Argo[Argo CD]
  subgraph AWS ["AWS - provisioned by Terraform"]
    ECR --> K3s[k3s on EC2]
    Argo --> K3s
    K3s --> Roll[Argo Rollouts canary]
    Roll --> App[OpsPulse API]
    App -->|/metrics| Prom[Prometheus]
    Prom --> Graf[Grafana dashboards]
    Prom --> AM[Alertmanager]
    Prom -->|error-rate analysis| Roll
  end
```

## Repository layout
| Path | Purpose |
|---|---|
| `app/` | FastAPI service with Prometheus metrics, tests and Dockerfile |
| `infra/bootstrap/` | One-time remote state (S3 + DynamoDB) |
| `infra/modules/` | Reusable modules: `vpc`, `ecr`, `k3s_node` |
| `infra/envs/dev/` | Dev environment and GitHub OIDC role |
| `gitops/` | Argo CD application and Kubernetes manifests |
| `monitoring/` | Prometheus/Grafana Helm values |
| `.github/workflows/` | CI pipeline (test + lint + build) and Terraform checks |
| `scripts/` | Platform installer and load generator |
| `docs/` | PRD, build guide, run procedure, interview story |

## API endpoints
| Method | Path | Description |
|---|---|---|
| `GET` | `/health` | Health check (returns version) |
| `GET` | `/metrics` | Prometheus metrics |
| `GET` | `/orders` | List all orders |
| `POST` | `/orders` | Create order (`{"item": "...", "quantity": N}`) |
| `GET` | `/orders/{id}` | Get order by ID |
| `DELETE` | `/orders/{id}` | Delete order by ID |

## Quick start
1. `make test` runs the 15 unit tests locally.
2. `make lint` checks code style with ruff.
3. **Full deployment:** Follow [`docs/RUN_PROCEDURE.md`](docs/RUN_PROCEDURE.md) for a detailed step-by-step guide covering every command.
4. **Learning path:** Follow [`docs/BUILD_GUIDE.md`](docs/BUILD_GUIDE.md) week by week.
5. Demo: set `FAIL_RATE` to `"0.5"` in `gitops/apps/opspulse/rollout.yaml`, push, run `scripts/loadgen.sh`, and watch the canary abort.
6. Clean up: `make tf-destroy` (important for cost).

## Reliability targets (SLOs)
99.5% availability and p95 latency under 300 ms, measured by Prometheus and alerted on.

## Security posture
- GitHub OIDC → AWS (no long-lived keys)
- Trivy blocks images with fixable HIGH/CRITICAL CVEs
- Non-root container with read-only root filesystem
- IMDSv2 required (no v1 token theft)
- Least-privilege IAM for both CI and the EC2 node
- Encrypted EBS and S3 state bucket

## Known trade-offs
Single-node k3s (not highly available) and public subnets without NAT keep the cost low. A production version would use multi-AZ EKS and private subnets.
