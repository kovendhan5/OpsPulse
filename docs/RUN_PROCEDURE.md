# OpsPulse — Complete Step-by-Step Run Procedure

This guide walks you through every command to take OpsPulse from a fresh clone to a fully running platform on AWS, including the canary rollback demo. Each step tells you exactly what to type, what output to expect, and how to verify success.

---

## Prerequisites




### Tools to install on your local machine

| Tool | Minimum version | Install command / link |
|------|----------------|----------------------|
| **Git** | 2.40+ | `winget install Git.Git` |
| **Python** | 3.12+ | `winget install Python.Python.3.12` |
| **Docker Desktop** | 24+ | https://docs.docker.com/desktop/install/windows-install/ |
| **Terraform** | 1.6+ | `winget install Hashicorp.Terraform` |
| **AWS CLI** | 2.x | `winget install Amazon.AWSCLI` |
| **Make** (optional) | — | Install via `choco install make` or use the raw commands below |

### AWS account setup

1. **Create an AWS account** at https://aws.amazon.com (or use an existing one).
2. **Set up a billing alarm** — go to AWS Budgets and set a monthly budget (e.g. $10) so you don't get a surprise bill.
3. **Create an IAM user** with `AdministratorAccess` for learning (restrict this for production).
4. **Configure the AWS CLI**:
   ```bash
   aws configure
   # Enter your Access Key ID, Secret Access Key, region: ap-south-1, output: json
   ```
5. **Verify**:
   ```bash
   aws sts get-caller-identity
   # Should show your account ID and user ARN
   ```

### GitHub setup

1. **Create a GitHub repo** named `opspulse` (public or private).
2. **Find your public IP** (you'll need it for the security group):
   ```bash
   curl ifconfig.me
   # Note the output, e.g. 203.0.113.10
   ```

---

## Phase 1: Local Development (5 minutes)

### Step 1.1 — Clone and explore the project

```bash
git clone https://github.com/<your-username>/opspulse.git
cd opspulse
```

If you already have the code locally:

```bash
cd k:\Devops\OpsPulse
```

### Step 1.2 — Run the unit tests

```bash
# Option A: Using Make
make test

# Option B: Manual
cd app
pip install -r requirements-dev.txt
pytest -v
cd ..
```

**Expected output:**
```
======================== 15 passed in 2.11s ========================
```

### Step 1.3 — Run the app locally

```bash
# Option A: Using Make
make run

# Option B: Manual
cd app && uvicorn main:app --reload --port 8000
```

**Test it in another terminal:**

```bash
# Health check
curl http://localhost:8000/health
# → {"status":"ok","version":"1.0.0"}

# Create an order
curl -X POST http://localhost:8000/orders \
  -H "Content-Type: application/json" \
  -d '{"item":"book","quantity":2}'
# → {"id":1,"item":"book","quantity":2}

# List orders
curl http://localhost:8000/orders
# → [{"id":1,"item":"book","quantity":2}]

# Delete an order
curl -X DELETE http://localhost:8000/orders/1
# → (204 No Content)

# Prometheus metrics
curl http://localhost:8000/metrics
# → Shows http_requests_total, http_request_duration_seconds, etc.
```

Press `Ctrl+C` to stop the local server.

### Step 1.4 — Build the Docker image locally

```bash
make build
# or: docker build -t opspulse-app:local app

# Test the container
docker run -d -p 8000:8000 --name opspulse-test opspulse-app:local
curl http://localhost:8000/health
docker stop opspulse-test && docker rm opspulse-test
```

### Step 1.5 — Run the linter

```bash
make lint
# or: pip install ruff && ruff check app/ && ruff format --check app/
```

---

## Phase 2: Terraform Infrastructure (15 minutes)

### Step 2.1 — Create the remote state backend (one-time)

```bash
cd infra/bootstrap
terraform init
terraform apply -var="state_bucket_name=opspulse-tfstate-<yourname>-<random>"
```

> Replace `<yourname>-<random>` with something globally unique,
> e.g. `opspulse-tfstate-kovendhan-9a3f`

**Expected output:**
```
Apply complete! Resources: 4 added
Outputs:
  lock_table   = "opspulse-tf-lock"
  state_bucket = "opspulse-tfstate-kovendhan-9a3f"
```

**Save these values** — you need them in the next step.

### Step 2.2 — Configure the dev environment backend

```bash
cd ../envs/dev

# Copy the example files
cp backend.hcl.example backend.hcl
cp terraform.tfvars.example terraform.tfvars
```

**Edit `backend.hcl`** — replace the bucket name with your actual bucket:

```hcl
bucket         = "opspulse-tfstate-kovendhan-9a3f"   # ← your bucket
key            = "dev/terraform.tfstate"
region         = "ap-south-1"
dynamodb_table = "opspulse-tf-lock"
encrypt        = true
```

**Edit `terraform.tfvars`** — set your IP and GitHub repo:

```hcl
admin_cidr  = "203.0.113.10/32"       # ← your IP from curl ifconfig.me, with /32
github_repo = "kovendhan5/opspulse"   # ← your GitHub username/repo
```

### Step 2.3 — Provision the infrastructure

```bash
# From infra/envs/dev (or use make from project root)
terraform init -backend-config=backend.hcl
terraform plan     # Review what will be created
terraform apply    # Type "yes" to confirm
```

**Expected output (takes ~3-5 minutes):**
```
Apply complete! Resources: 11 added

Outputs:
  ecr_repository_url = "123456789012.dkr.ecr.ap-south-1.amazonaws.com/opspulse"
  github_ci_role_arn = "arn:aws:iam::123456789012:role/opspulse-github-ci"
  node_instance_id   = "i-0abc123def456789"
  node_public_ip     = "13.233.xxx.xxx"
  ssm_shell_command  = "aws ssm start-session --target i-0abc123def456789 --region ap-south-1"
```

**Save all these outputs!** You'll need them in later steps.

### Step 2.4 — Verify the node is running

```bash
# Connect to the node via SSM (no SSH key needed!)
aws ssm start-session --target <instance-id> --region ap-south-1

# Once inside the node:
sudo kubectl get nodes
# → Should show one node in "Ready" status

# Check user_data completed successfully
cat /var/log/user-data.log | tail -5
# → Should show "user_data.sh completed successfully"

# Verify ECR pull secret exists
sudo kubectl -n opspulse get secret ecr-pull
# → Should show the ecr-pull secret

# Exit SSM
exit
```

### Step 2.5 — Verify idempotency

```bash
cd infra/envs/dev
terraform apply
# → Should say "No changes. Your infrastructure matches the configuration."
```

---

## Phase 3: CI Pipeline Setup (10 minutes)

### Step 3.1 — Update the kustomization with your AWS account ID

**Edit `gitops/apps/opspulse/kustomization.yaml`** — replace `ACCOUNT_ID` on line 19:

```yaml
images:
  - name: opspulse-app
    newName: 123456789012.dkr.ecr.ap-south-1.amazonaws.com/opspulse  # ← your account ID
    newTag: latest
```

### Step 3.2 — Add the GitHub secret

1. Go to your GitHub repo → **Settings** → **Secrets and variables** → **Actions**
2. Click **New repository secret**
3. Name: `AWS_ROLE_ARN`
4. Value: paste the `github_ci_role_arn` from Terraform output
   (e.g. `arn:aws:iam::123456789012:role/opspulse-github-ci`)

### Step 3.3 — Push and trigger the CI pipeline

```bash
git add -A
git commit -m "feat: initial setup with Terraform and CI"
git push origin main
```

**Go to GitHub → Actions tab:**
- Watch the **ci** workflow run
- It should run **test** and **lint** in parallel, then **build-scan-push** on success
- The pipeline will: test → lint → build Docker image → Trivy scan → push to ECR → update the GitOps manifest tag

**Verify the image in ECR:**
```bash
aws ecr list-images --repository-name opspulse --region ap-south-1
# → Should show one image tagged with the short git SHA
```

---

## Phase 4: Platform Installation on the Node (10 minutes)

### Step 4.1 — Connect to the node and install the platform tools

```bash
# SSM into the node
aws ssm start-session --target <instance-id> --region ap-south-1

# Clone your repo on the node
sudo -i
cd /root
git clone https://github.com/<your-username>/opspulse.git
cd opspulse

# Run the platform installer
bash scripts/install-platform.sh
```

**This installs:**
- Argo CD (GitOps controller)
- Argo Rollouts (canary deployments)
- kube-prometheus-stack (Prometheus + Grafana + Alertmanager)

**Expected output (takes ~5 minutes):**
```
k3s is ready.
...
=== Platform installed ===

Next steps:
  kubectl apply -f gitops/argocd/application.yaml

Argo CD admin password:
<random-password-here>
```

**Save the Argo CD admin password!**

### Step 4.2 — Deploy the application via Argo CD

```bash
# Still on the node as root
kubectl apply -f gitops/argocd/application.yaml
```

**Verify the app is synced:**
```bash
kubectl -n argocd get applications
# → opspulse should show Synced and Healthy (may take 1-2 minutes)

# Check the pods
kubectl -n opspulse get pods
# → Should show 4 opspulse pods in Running state

# Check the services
kubectl -n opspulse get svc
# → Should show opspulse and opspulse-canary services
```

### Step 4.3 — Test the app from the public IP

```bash
# From your local machine (not the node):
curl http://<node-public-ip>/health
# → {"status":"ok","version":"1.0.0"}

curl -X POST http://<node-public-ip>/orders \
  -H "Content-Type: application/json" \
  -d '{"item":"laptop","quantity":1}'
# → {"id":1,"item":"laptop","quantity":1}
```

---

## Phase 5: Observability Setup (5 minutes)

### Step 5.1 — Access Grafana

**Option A: Port-forward from the node** (via SSM):
```bash
# On the node:
kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80 --address 0.0.0.0 &
```

Then open `http://<node-public-ip>:3000` in your browser.

> **Note:** You may need to add port 3000 to the security group for external access,
> or use an SSH tunnel / SSM port forwarding from your local machine.

**Option B: SSM port forwarding** (recommended, more secure):
```bash
# From your local machine:
aws ssm start-session --target <instance-id> --region ap-south-1 \
  --document-name AWS-StartPortForwardingSessionToRemoteHost \
  --parameters '{"host":["localhost"],"portNumber":["3000"],"localPortNumber":["3000"]}'
```

Then open `http://localhost:3000`.

**Login credentials:**
- Username: `admin`
- Password: `opspulse-demo`

### Step 5.2 — Import the OpsPulse SLO dashboard

1. In Grafana, click **+** → **Import dashboard**
2. Upload the file `monitoring/grafana-dashboard-opspulse.json`
3. Select the **Prometheus** data source
4. Click **Import**

The dashboard shows:
- **Request Rate** (req/s) with 2xx/5xx breakdown
- **Error Ratio** with 0.5% SLO threshold line
- **p95 Latency** with 300ms SLO threshold line
- **Availability gauge** (99.5% target)
- **Request Rate by Path**
- **Pod Replicas** count

### Step 5.3 — Generate traffic to see the dashboards move

```bash
# From your local machine:
./scripts/loadgen.sh http://<node-public-ip>

# Or on Windows:
bash scripts/loadgen.sh http://<node-public-ip>
```

**Expected output:**
```
Sending traffic to http://13.233.xxx.xxx (Ctrl+C to stop)
201 POST /orders
200 GET  /orders
200 GET  /health
...
```

Watch the Grafana dashboard update in real time. Keep this running.

### Step 5.4 — Verify Prometheus alerts

```bash
# On the node:
kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090:9090 --address 0.0.0.0 &
```

Open `http://<node-public-ip>:9090/alerts` (or via SSM port-forward to `localhost:9090`).

You should see these alerts defined:
- **OpsPulseErrorBudgetBurn** — fires when error ratio > 0.5%
- **OpsPulseHighLatencyP95** — fires when p95 > 300ms
- **OpsPulseNoTraffic** — fires when no traffic for 10 minutes

---

## Phase 6: Canary Deployment Demo (10 minutes)

### Step 6.1 — Good release (canary succeeds)

1. **Edit `gitops/apps/opspulse/rollout.yaml`** — change `APP_VERSION`:
   ```yaml
   - name: APP_VERSION
     value: "1.1.0"    # ← changed from "1.0.0"
   ```

2. **Push the change:**
   ```bash
   git add -A
   git commit -m "feat: release v1.1.0"
   git push origin main
   ```

3. **Watch the canary progression** (on the node):
   ```bash
   # Install the Argo Rollouts kubectl plugin (optional but recommended)
   curl -LO https://github.com/argoproj/argo-rollouts/releases/latest/download/kubectl-argo-rollouts-linux-amd64
   chmod +x kubectl-argo-rollouts-linux-amd64
   mv kubectl-argo-rollouts-linux-amd64 /usr/local/bin/kubectl-argo-rollouts

   # Watch the rollout live
   kubectl argo rollouts get rollout opspulse -n opspulse --watch
   ```

4. **Expected progression:**
   ```
   ⏳ setWeight: 25%   → 1 canary pod gets traffic
   ⏸  pause: 30s
   📊 analysis: checking error rate at 25%...  ✅ passed
   ⏳ setWeight: 50%   → 2 canary pods get traffic
   ⏸  pause: 30s
   📊 analysis: checking error rate at 50%...  ✅ passed
   ⏳ setWeight: 100%  → all pods on new version
   ✅ Rollout complete!
   ```

5. **Verify:**
   ```bash
   curl http://<node-public-ip>/health
   # → {"status":"ok","version":"1.1.0"}  ← new version!
   ```

### Step 6.2 — Bad release (canary fails → automatic rollback)

> **Important:** Keep `loadgen.sh` running in another terminal so the canary analysis has traffic to measure!

1. **Edit `gitops/apps/opspulse/rollout.yaml`** — simulate a bad release:
   ```yaml
   - name: APP_VERSION
     value: "1.2.0-bad"
   - name: FAIL_RATE
     value: "0.5"        # ← 50% of requests will return 500
   ```

2. **Push:**
   ```bash
   git add -A
   git commit -m "feat: release v1.2.0-bad (intentionally broken for demo)"
   git push origin main
   ```

3. **Watch the canary** (on the node):
   ```bash
   kubectl argo rollouts get rollout opspulse -n opspulse --watch
   ```

4. **Expected progression:**
   ```
   ⏳ setWeight: 25%
   ⏸  pause: 30s
   📊 analysis: checking error rate at 25%...
       measurement 1: error rate = 0.48 → ❌ FAILED (threshold: < 0.05)
   ❌ Analysis failed! Aborting rollout.
   🔄 Rolling back to previous stable version (v1.1.0)
   ```

5. **Verify rollback:**
   ```bash
   curl http://<node-public-ip>/health
   # → {"status":"ok","version":"1.1.0"}  ← rolled back to good version!
   ```

6. **Check Grafana:** You should see the error rate spike during the canary window, then drop back to zero after rollback.

### Step 6.3 — Restore the good config

```bash
# Edit rollout.yaml and set:
# APP_VERSION: "1.1.0"
# FAIL_RATE: "0"

git add -A
git commit -m "fix: restore FAIL_RATE to 0 after demo"
git push origin main
```

---

## Phase 7: Verify Self-Healing (2 minutes)

Argo CD's `selfHeal` is enabled. Test it:

```bash
# On the node: manually scale the rollout
kubectl -n opspulse scale rollout opspulse --replicas=1

# Wait 15-30 seconds, then check
kubectl -n opspulse get pods
# → Argo CD will restore it back to 4 replicas (self-heal)
```

---

## Phase 8: Cleanup — Destroy Everything (5 minutes)

> ⚠️ **This is critical for cost.** Don't leave the infrastructure running.

### Step 8.1 — Delete the Kubernetes resources

```bash
# On the node:
kubectl delete -f gitops/argocd/application.yaml
```

### Step 8.2 — Destroy the Terraform infrastructure

```bash
# From your local machine:
cd infra/envs/dev
terraform destroy
# Type "yes" to confirm — this deletes VPC, EC2, ECR, IAM, everything
```

### Step 8.3 — (Optional) Destroy the state backend

Only do this if you're completely done with the project:

```bash
cd infra/bootstrap
terraform destroy -var="state_bucket_name=opspulse-tfstate-<yourname>-<random>"
# Type "yes"
```

### Step 8.4 — Verify in AWS Console

1. Go to https://console.aws.amazon.com
2. Check **EC2** → no instances
3. Check **ECR** → no repositories
4. Check **VPC** → the opspulse VPC is gone
5. Check **S3** → state bucket is gone (if you destroyed it)

---

## Quick Reference — All Make Targets

| Command | Description |
|---------|-------------|
| `make test` | Run 15 unit tests |
| `make lint` | Check code style with ruff |
| `make fmt` | Auto-format code with ruff |
| `make run` | Run app locally on port 8000 |
| `make build` | Build Docker image locally |
| `make tf-bootstrap` | Create S3 + DynamoDB state backend |
| `make tf-init` | Initialize Terraform with backend |
| `make tf-plan` | Preview infrastructure changes |
| `make tf-apply` | Apply infrastructure changes |
| `make tf-destroy` | Destroy all infrastructure |
| `make loadgen URL=http://IP` | Send continuous test traffic |

---

## Troubleshooting

| Problem | Solution |
|---------|----------|
| Pods in `ImagePullBackOff` | Check `ecr-pull` secret: `kubectl -n opspulse get secret ecr-pull` |
| Argo CD `OutOfSync` for ServiceMonitor | Run `install-platform.sh` first (CRDs must exist) |
| Canary always passes | Start `loadgen.sh` — the canary needs traffic to measure |
| Node out of memory | Use `t3.medium` or larger |
| `user_data.sh` failed | Check `/var/log/user-data.log` on the node via SSM |
| CI `git push` fails | The pipeline uses `git pull --rebase` to handle this automatically |
| Terraform state locked | `terraform force-unlock <lock-id>` |
| Can't connect to node | Check your IP matches `admin_cidr` in `terraform.tfvars` |
| Grafana login fails | Username: `admin`, Password: `opspulse-demo` |

---

## Project Architecture Summary

```
                    ┌──────────────┐
                    │   Developer  │
                    └──────┬───────┘
                           │ git push
                    ┌──────▼───────┐
                    │    GitHub    │
                    └──────┬───────┘
                           │
                ┌──────────▼──────────┐
                │   GitHub Actions    │
                │  test → lint →      │
                │  build → Trivy →    │
                │  push to ECR →      │
                │  update kustomize   │
                └──────────┬──────────┘
                           │ OIDC (no stored keys)
         ┌─────────────────▼─────────────────────┐
         │              AWS (Terraform)           │
         │                                        │
         │  ┌─────────┐    ┌──────────────────┐   │
         │  │   ECR   │───►│  k3s on EC2      │   │
         │  └─────────┘    │                  │   │
         │                 │  ┌──────────┐    │   │
         │  Argo CD  ─────►│  │ Rollout  │    │   │
         │  (GitOps)       │  │ (canary) │    │   │
         │                 │  └────┬─────┘    │   │
         │                 │       │          │   │
         │                 │  ┌────▼─────┐    │   │
         │                 │  │ OpsPulse │    │   │
         │                 │  │   API    │    │   │
         │                 │  └────┬─────┘    │   │
         │                 │       │ /metrics │   │
         │                 │  ┌────▼──────┐   │   │
         │                 │  │Prometheus │   │   │
         │                 │  └───┬──┬────┘   │   │
         │                 │      │  │        │   │
         │                 │  ┌───▼┐ ┌▼────┐  │   │
         │                 │  │Graf│ │Alert│  │   │
         │                 │  │ana │ │mgr  │  │   │
         │                 │  └────┘ └─────┘  │   │
         │                 └──────────────────┘   │
         └────────────────────────────────────────┘
```
