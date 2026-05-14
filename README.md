# eks-platform — Production EKS on AWS, One Command to Deploy

> A battle-tested, fully automated AWS EKS platform with VPC, ALB, Aurora Serverless v2, ECR, IRSA, HPA, and clean teardown — deployed with a single `make deploy` and destroyed cleanly with `make clean`.

---

## GitHub Repository Suggestions

**Recommended repository name (slug):**
```
eks-platform
```

**Alternative slugs** (pick based on your focus):
```
aws-eks-platform          # broad, searchable
eks-one-command-deploy    # highlights the key feature
terraform-eks-starter     # positions it as a starter/template
production-eks-blueprint  # positions it as a reference architecture
eks-aurora-fastapi        # specific stack
```

**Recommended GitHub description** (≤ 350 chars, shown under repo name):
```
Production-grade AWS EKS platform — VPC, ALB, Aurora Serverless v2, ECR, IRSA, HPA, and CloudWatch. Single command to deploy, single command to destroy cleanly. Reusable for any containerised application.
```

**Recommended topics/tags** (add in GitHub → Settings → Topics):
```
aws  eks  kubernetes  terraform  helm  aurora  fastapi  python
infrastructure-as-code  devops  platform-engineering  iac
eks-cluster  aws-eks  aurora-serverless  alb  irsa  hpa  kustomize
```

---

## What This Is

A production-ready AWS EKS platform you can deploy in ~25 minutes and adapt for any containerised application. Everything is automated — infrastructure provisioning, Docker build, Helm installs, Kubernetes secrets, and clean teardown including resources Terraform cannot destroy on its own (ALB, ENIs, EIPs).

**Stack:**

| Layer | Technology |
|-------|-----------|
| Infrastructure | Terraform 1.5+, AWS Provider ~5.0 |
| Container Orchestration | Amazon EKS 1.30, Managed Node Groups |
| Load Balancing | AWS ALB via Load Balancer Controller (IRSA) |
| Database | Aurora PostgreSQL 15.7 Serverless v2 |
| Container Registry | Amazon ECR (scan on push, lifecycle policy) |
| App Deployment | Kustomize overlays, Helm |
| Autoscaling | HPA (CPU 70% / Memory 80%), Node Group min/max |
| Observability | CloudWatch Logs, Alarms, Dashboard |
| Security | IRSA, NetworkPolicy, non-root containers, SSM |
| Sample App | FastAPI (Python 3.11), SQLAlchemy 2.x, Uvicorn |
| CI/CD | GitHub Actions (plan, apply, test, ECR scan) |

---

## Architecture

```mermaid
graph TB
    subgraph Internet
        Users[Users / Clients]
    end

    subgraph "AWS us-east-1"
        subgraph "VPC 10.10.0.0/16 — 2 AZs"
            subgraph "Public Subnets"
                ALB[AWS ALB<br/>Internet-facing · port 80]
                NAT[NAT Gateways × 2]
            end
            subgraph "Private Subnets"
                EKS[EKS Worker Nodes<br/>t3.medium · SPOT · 1–5]
                RDS[(Aurora PostgreSQL<br/>Serverless v2 · 0.5–8 ACU)]
            end
        end

        ECR[Amazon ECR<br/>dev-app]
        SSM[SSM Parameter Store<br/>DB credentials]
        CW[CloudWatch<br/>Logs · Alarms · Dashboard]
    end

    subgraph "kube-system"
        ALBC[ALB Controller<br/>IRSA]
        MS[Metrics Server]
    end

    subgraph "app namespace"
        POD[FastAPI Pods<br/>port 8000 · HPA 1–20]
    end

    Users -->|HTTP 80| ALB
    ALB -->|port 8000 · ip target| POD
    POD -->|port 5432| RDS
    POD -->|reads| SSM
    ALBC -->|manages| ALB
    EKS -->|pulls image| ECR
    EKS -->|logs| CW
```

---

## Prerequisites

| Tool | Version | Install (Windows) |
|------|---------|-------------------|
| AWS CLI | latest | `winget install Amazon.AWSCLI` |
| Terraform | 1.5+ | `winget install Hashicorp.Terraform` |
| kubectl | latest | `winget install Kubernetes.kubectl` |
| Docker Desktop | latest | https://www.docker.com/products/docker-desktop |
| Helm | 3+ | `winget install Helm.Helm` |
| Git Bash / WSL | — | Required on Windows for shell scripts |

Configure AWS CLI:
```bash
aws configure
# Default region: us-east-1
aws sts get-caller-identity   # verify credentials work
```

---

## Quick Start

```bash
# 1. Set your database password — the only manual step
vim terraform/environments/dev/terraform.tfvars
# Change: db_password = "YOUR_SECURE_PASSWORD_HERE"

# 2. Deploy everything (~20–30 min)
make deploy ENV=dev
```

When it finishes:
```
==> Deployment complete!
    App URL: http://<alb-dns>.us-east-1.elb.amazonaws.com/docs
```

---

## What `make deploy` Does

```
make deploy ENV=dev
    │
    ├── Validates db_password is set and not a placeholder
    ├── Checks all prerequisites (terraform, aws, docker, helm, kubectl)
    ├── Pre-seeds .terraform/modules/modules.json  (Windows symlink fix)
    ├── terraform init  (skipped if already done)
    │
    ├── terraform apply  ──────────────────────────────────── ~15 min
    │     VPC · EKS cluster · managed node group
    │     Aurora PostgreSQL Serverless v2
    │     ECR repository · ALB security group
    │     IRSA roles (ALB controller + app)
    │     SSM parameters · CloudWatch
    │
    └── deploy-app.sh  ─────────────────────────────────────  ~5 min
          aws eks update-kubeconfig
          docker build + push to ECR
          helm upgrade --install aws-load-balancer-controller
          kubectl create secret (DATABASE_URL, DATABASE_PASSWORD)
          kubectl apply -k overlays/dev
          kubectl rollout status
          prints ALB URL
```

---

## Make Targets

```bash
make deploy ENV=dev          # Full deploy: setup + infra + app
make deploy-infra ENV=dev    # Terraform apply only
make deploy-app ENV=dev      # App only: build image, push, apply k8s
make validate ENV=dev        # Check nodes/pods/ingress, hit /health
make clean ENV=dev           # Destroy all resources (10s countdown)
make clean-force ENV=dev     # Destroy immediately — no countdown
make setup ENV=dev           # Re-initialize Terraform only
make scale-test              # Run load test
```

---

## Environments

| Environment | EKS Nodes | RDS Capacity | Replicas | Est. Cost/month |
|-------------|-----------|--------------|----------|-----------------|
| `dev` | 1–5 × t3.medium SPOT | 0.5–8 ACU | 1 | ~$170–265 |
| `stage` | 1–10 × t3.medium SPOT | 1–16 ACU | 2 | ~$190–355 |
| `prod` | 2–20 × t3.large ON-DEMAND | 2–64 ACU | 3 | ~$375–1,370 |

```bash
make deploy ENV=dev    # deploy dev
make deploy ENV=stage  # deploy stage
make deploy ENV=prod   # deploy prod
```

Each environment is fully isolated — separate VPC, EKS cluster, RDS cluster, and ECR repo.

---

## Cleanup

```bash
make clean ENV=dev
```

Tears down resources in the correct order — including ALB, target groups, controller-managed security groups, ENIs, and EIPs that `terraform destroy` alone cannot remove:

1. Deletes `Ingress` → triggers ALB deletion by the controller
2. Waits for ALB to be fully removed from AWS
3. Deletes `app` namespace
4. Uninstalls Helm release
5. Deletes leftover controller-managed security groups
6. Deletes leftover available ENIs
7. `terraform destroy`
8. Releases any remaining EIPs
9. Clears ECR images

---

## Project Structure

```
.
├── Makefile                        # All targets: deploy, clean, validate
├── terraform/
│   ├── environments/
│   │   ├── dev/                    # Dev environment config
│   │   │   ├── main.tf             # All resources wired together
│   │   │   ├── variables.tf        # Input variables
│   │   │   ├── outputs.tf          # Outputs used by deploy script
│   │   │   └── terraform.tfvars    # Your values (gitignored)
│   │   ├── stage/                  # Stage environment config
│   │   └── prod/                   # Prod environment config
│   └── modules/
│       ├── vpc/                    # VPC, subnets, NAT, route tables, SGs
│       ├── eks/                    # EKS cluster, node group, OIDC, IAM
│       ├── rds/                    # Aurora Serverless v2, subnet group, monitoring
│       ├── ecr/                    # ECR repo, lifecycle policy, repo policy
│       ├── observability/          # CloudWatch log groups, alarms, dashboard
│       └── state-backend/          # S3 bucket + DynamoDB for optional remote state
├── app/                            # Sample FastAPI application (replace with yours)
│   ├── Dockerfile
│   ├── main.py
│   ├── requirements.txt
│   └── ...
├── k8s/
│   ├── base/                       # Deployment, Service, Ingress, HPA, PDB, NetworkPolicy
│   └── overlays/
│       ├── dev/                    # Dev patches (replicas=1)
│       ├── stage/                  # Stage patches (replicas=2)
│       └── prod/                   # Prod patches (replicas=3, HPA max=30)
├── scripts/
│   ├── setup.sh                    # Prerequisites check, terraform init
│   ├── deploy-app.sh               # Build, push, Helm, secrets, apply
│   ├── clean.sh                    # Ordered teardown including ALB/ENI/EIP
│   └── validate.sh                 # Health check via ALB
├── .github/workflows/
│   ├── terraform-plan.yml          # PR: terraform plan
│   ├── terraform-apply.yml         # Push to main: terraform apply
│   ├── ci.yml                      # Tests + Docker build
│   └── ecr-scan.yml                # Trivy vulnerability scan
└── docs/
    ├── architecture.md
    ├── deployment-guide.md
    ├── operations-runbook.md
    ├── security.md
    ├── finops.md
    ├── troubleshooting.md
    └── reuse-guide.md
```

---

## terraform.tfvars Reference

```hcl
aws_region    = "us-east-1"
environment   = "dev"
cluster_name  = "dev-eks-cluster"
database_name = "appdb"
db_username   = "dbadmin"
db_password   = "YOUR_SECURE_PASSWORD"   # required — deploy fails if placeholder

# Optional: grant kubectl cluster-admin to IAM users
admin_iam_users = []                     # e.g. ["alice", "bob"]
```

---

## Key Design Decisions

| Decision | Choice | Reason |
|----------|--------|--------|
| Terraform backend | Local | No chicken-and-egg bootstrapping; S3 bucket created by module for optional migration |
| EKS node capacity | SPOT (dev/stage), ON-DEMAND (prod) | 60–70% cost saving on non-prod |
| RDS | Aurora Serverless v2 | Scales to near-zero ACU when idle — no idle cost on dev |
| ALB provisioning | AWS Load Balancer Controller via Helm | Native k8s Ingress integration, IRSA for IAM |
| ALB target type | `ip` | Direct pod routing, no NodePort hop |
| EKS public endpoint | Restricted to caller's IP | Auto-detected via `checkip.amazonaws.com` |
| Karpenter | Disabled | Simpler setup; managed node group autoscaling is sufficient |
| Topology spread | `ScheduleAnyway` | Prevents pods stuck Pending on single-node dev clusters |
| DB connection pool | pool_size=5, max_overflow=10 | Sized for Aurora Serverless v2 at 0.5 ACU |
| Startup retry | 5 × 10s backoff | Handles Aurora cold start from near-zero ACU |

---

## Adapting for Your Own Application

Replace `app/` with your own code. The infrastructure, scripts, and Kubernetes manifests are application-agnostic. See **[docs/reuse-guide.md](docs/reuse-guide.md)** for step-by-step instructions covering:

- Replacing the sample app with Node.js, Go, Java, or any other language
- Changing the application port
- Removing RDS if you use a different database
- Adding new environments
- Changing the AWS region
- Using a different container registry

---

## Documentation

| Doc | Contents |
|-----|---------|
| [Architecture](docs/architecture.md) | Components, diagrams, security groups, Kubernetes resources |
| [Deployment Guide](docs/deployment-guide.md) | All make targets, tfvars reference, environment promotion, cleanup |
| [Operations Runbook](docs/operations-runbook.md) | Daily ops, scaling, rollback, disaster recovery |
| [Security](docs/security.md) | IAM roles, network policy, secrets flow, security checklist |
| [FinOps](docs/finops.md) | Cost breakdown per environment, optimization strategies, budgets |
| [Troubleshooting](docs/troubleshooting.md) | 16 common issues with root causes and fixes |
| [Reuse Guide](docs/reuse-guide.md) | Adapt this project for your own application |

---

## Cost Summary

| Environment | Est. Cost/month | Biggest lever |
|-------------|-----------------|---------------|
| dev | ~$170–265 | Destroy when not in use → $0 |
| stage | ~$190–355 | SPOT nodes already applied |
| prod | ~$375–1,370 | Savings Plans → 40–60% off EC2 |

The EKS control plane ($73/month) is the largest fixed cost per environment. See [docs/finops.md](docs/finops.md) for the full breakdown and optimization strategies.

---

## License

MIT
