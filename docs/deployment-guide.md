# Deployment Guide

## Prerequisites

| Tool | Version | Install (Windows) |
|------|---------|-------------------|
| AWS CLI | latest | `winget install Amazon.AWSCLI` |
| Terraform | 1.5+ | `winget install Hashicorp.Terraform` |
| kubectl | latest | `winget install Kubernetes.kubectl` |
| Docker Desktop | latest | https://www.docker.com/products/docker-desktop |
| Helm | 3+ | `winget install Helm.Helm` |
| Git Bash or WSL | — | Required on Windows for all shell scripts |

Configure AWS CLI for `us-east-1` before running anything:
```bash
aws configure
# AWS Access Key ID:     <your-key>
# AWS Secret Access Key: <your-secret>
# Default region name:   us-east-1
# Default output format: json

# Verify
aws sts get-caller-identity
```

---

## Quick Start — Single Command

```bash
# 1. Set your database password
vim terraform/environments/dev/terraform.tfvars
# Change: db_password = "YOUR_SECURE_PASSWORD_HERE"

# 2. Deploy everything
make deploy ENV=dev
```

Total time: **~20–30 minutes** (EKS cluster creation alone takes ~15 min).

---

## What `make deploy` Does

```
make deploy ENV=dev
    │
    ├── check-password        Validates db_password is set and not placeholder
    ├── setup                 scripts/setup.sh
    │     ├── Checks all prerequisites (terraform, aws, docker, helm, kubectl)
    │     ├── Creates terraform.tfvars from example if missing
    │     ├── Pre-seeds .terraform/modules/modules.json (Windows symlink fix)
    │     └── Runs terraform init (skipped if already initialized)
    │
    ├── deploy-infra          terraform apply -auto-approve
    │     ├── VPC (10.10.0.0/16, 2 AZs, public + private subnets, NAT Gateways)
    │     ├── EKS cluster + managed node group (t3.medium SPOT, 1–5 nodes)
    │     ├── RDS Aurora PostgreSQL Serverless v2 (0.5–8 ACU)
    │     ├── ECR repository (dev-app)
    │     ├── ALB security group (dev-alb-sg)
    │     ├── IRSA roles (ALB controller + app)
    │     ├── SSM parameters (database-url, database-name, database-user, ecr-url)
    │     └── CloudWatch log groups + alarms + dashboard
    │
    └── deploy-app            scripts/deploy-app.sh
          ├── Validates Terraform outputs exist
          ├── Updates kubeconfig (aws eks update-kubeconfig)
          ├── Builds Docker image and pushes to ECR
          ├── Installs AWS Load Balancer Controller via Helm (helm upgrade --install)
          ├── Creates app namespace
          ├── Creates app-secrets Kubernetes Secret (DATABASE_URL, DATABASE_PASSWORD)
          ├── Substitutes placeholders in manifests (ECR URL, ALB SG, subnets)
          ├── Applies Kubernetes manifests (kubectl apply -k overlays/dev)
          ├── Waits for deployment rollout
          └── Prints ALB DNS URL
```

---

## terraform.tfvars Reference

File location: `terraform/environments/dev/terraform.tfvars`

```hcl
aws_region    = "us-east-1"
environment   = "dev"
cluster_name  = "dev-eks-cluster"
database_name = "appdb"
db_username   = "dbadmin"
db_password   = "YOUR_SECURE_PASSWORD"   # must be set — deploy will fail if placeholder

# Optional: grant EKS cluster-admin to specific IAM users
admin_iam_users = []                     # e.g. ["alice", "bob"]
```

> `db_password` must be at least 8 characters. The deploy script validates it is not empty or the placeholder value before running.

---

## Accessing the App

After `make deploy` completes, the ALB URL is printed:
```
==> Deployment complete!
    App URL: http://<alb-dns>.us-east-1.elb.amazonaws.com/docs
```

Retrieve it any time:
```bash
kubectl get ingress app-ingress -n app
```

| Endpoint | Purpose |
|----------|---------|
| `http://<ALB-DNS>/docs` | Swagger UI |
| `http://<ALB-DNS>/redoc` | ReDoc API docs |
| `http://<ALB-DNS>/health` | Health check (no DB) |
| `http://<ALB-DNS>/ready` | Readiness check (requires DB) |
| `http://<ALB-DNS>/live` | Liveness check |

---

## Available Make Targets

```bash
make deploy ENV=dev          # Full deploy: setup + infra + app
make deploy-infra ENV=dev    # Terraform apply only (re-runs setup first)
make deploy-app ENV=dev      # App only: build image, push, apply k8s manifests
make validate ENV=dev        # Check nodes/pods/ingress, hit /health via ALB
make scale-test              # Run load test (scripts/scale-test.sh)
make clean ENV=dev           # Destroy all resources (10s countdown to cancel)
make clean-force ENV=dev     # Destroy all resources immediately (no countdown)
make setup ENV=dev           # Re-initialize Terraform only
```

---

## Subsequent App Deploys

When only application code changes (no infrastructure changes):
```bash
make deploy-app ENV=dev
```

This rebuilds the Docker image, pushes to ECR, reinstalls the ALB controller if needed, recreates the k8s secret, and re-applies all manifests.

---

## Validate Deployment

```bash
make validate ENV=dev
```

Checks: nodes ready → pods running → ingress has ALB address → `/health` returns HTTP 200 (retries 6 times with 10s gaps).

---

## Environment Promotion

Each environment is fully isolated — separate VPC, EKS cluster, RDS cluster, and ECR repo.

| Environment | EKS Nodes | RDS Capacity | Replicas | Approx. Cost/month |
|-------------|-----------|--------------|----------|--------------------|
| dev | 1–5 × t3.medium SPOT | 0.5–8 ACU | 1 | ~$80–120 |
| stage | 1–10 × t3.medium SPOT | 1–16 ACU | 2 | ~$150–250 |
| prod | 2–20 × t3.large ON-DEMAND | 2–64 ACU | 3 | ~$400–800 |

```bash
make deploy ENV=dev    # ~20 min — test thoroughly
make deploy ENV=stage  # ~20 min — integration/load testing
make deploy ENV=prod   # ~25 min — production traffic
```

> Each environment requires its own `terraform/environments/<env>/terraform.tfvars` with the correct values.

---

## Cleanup

```bash
# With 10s countdown (safe default)
make clean ENV=dev

# Immediately — useful in CI or when you're sure
make clean-force ENV=dev
```

`make clean` runs `scripts/clean.sh` which tears down resources in the correct order:

1. Deletes the `Ingress` → triggers ALB deletion by the AWS Load Balancer Controller
2. Waits up to 90s for the ALB to be fully removed from AWS
3. Deletes the `app` namespace (pods, secrets, configmaps)
4. Uninstalls the ALB controller Helm release
5. Deletes leftover controller-managed security groups (tagged `elbv2.k8s.aws/cluster`)
6. Deletes leftover available ENIs in the VPC
7. Runs `terraform destroy`
8. Releases any EIPs not freed by Terraform
9. Clears ECR images (required before ECR repo can be deleted)

> **Prod only** — RDS deletion protection must be disabled before destroy:
> ```bash
> aws rds modify-db-cluster \
>   --db-cluster-identifier prod-postgres \
>   --no-deletion-protection \
>   --apply-immediately \
>   --region us-east-1
> make clean ENV=prod
> ```

---

## Re-initializing Terraform

If `.terraform/` is deleted or you switch machines:
```bash
make setup ENV=dev
```

This re-seeds `modules.json` (Windows symlink fix) and re-runs `terraform init`.

---

## CI/CD (GitHub Actions)

Workflows in `.github/workflows/`:

| File | Trigger | What it does |
|------|---------|--------------|
| `terraform-plan.yml` | PR to main | `terraform plan` — shows infra diff |
| `terraform-apply.yml` | Push to main | `terraform apply` — deploys infra |
| `ci.yml` | Push / PR | Runs app tests, builds Docker image |
| `ecr-scan.yml` | Push to main | Trivy vulnerability scan on ECR image |

Required GitHub Secrets: `AWS_DEPLOY_ROLE`, `ECR_REGISTRY`, `DB_PASSWORD`.
