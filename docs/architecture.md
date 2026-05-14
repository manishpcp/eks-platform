# Architecture

## Overview

Production-grade AWS infrastructure following the AWS Well-Architected Framework — private-first networking, managed services, and fully automated single-command deployment. Deployed in `us-east-1`.

## Diagram

```mermaid
graph TB
    subgraph Internet
        Users[Users]
    end

    subgraph "VPC 10.10.0.0/16 — 2 AZs"
        subgraph "Public Subnets"
            ALB[AWS ALB<br/>Internet-facing<br/>port 80]
            NAT[NAT Gateways x2]
        end
        subgraph "Private Subnets"
            EKS[EKS Worker Nodes<br/>t3.medium SPOT<br/>1–5 nodes]
            RDS[(Aurora PostgreSQL<br/>Serverless v2<br/>0.5–8 ACU)]
        end
    end

    subgraph "kube-system"
        ALBC[AWS Load Balancer Controller<br/>IRSA: dev-eks-cluster-alb-controller]
    end

    subgraph "app namespace"
        POD[FastAPI Pods<br/>port 8000<br/>HPA: 1–20 replicas]
    end

    Users -->|HTTP 80| ALB
    ALB -->|port 8000 ip target-type| EKS
    EKS --> POD
    POD -->|port 5432| RDS
    ALBC -->|manages| ALB
```

## Components

### VPC

| Environment | CIDR | Public Subnets | Private Subnets |
|-------------|------|----------------|-----------------|
| dev | `10.10.0.0/16` | `10.10.1.0/24`, `10.10.2.0/24` | `10.10.101.0/24`, `10.10.102.0/24` |
| stage | `10.20.0.0/16` | `10.20.1.0/24`, `10.20.2.0/24` | `10.20.101.0/24`, `10.20.102.0/24` |
| prod | `10.30.0.0/16` | `10.30.1.0/24`, `10.30.2.0/24` | `10.30.101.0/24`, `10.30.102.0/24` |

- 2 Availability Zones per environment
- Public subnets: ALB and NAT Gateways only
- Private subnets: EKS nodes and RDS — no direct internet access
- One NAT Gateway per AZ for high availability

### AWS Load Balancer (ALB)

- Internet-facing ALB provisioned automatically by the AWS Load Balancer Controller when an `Ingress` resource is created
- Dedicated security group (`dev-alb-sg`) — allows TCP 80 from `0.0.0.0/0`
- Routes traffic directly to pod IPs via `target-type: ip` (no NodePort hop)
- EKS nodes security group allows TCP 8000 from the ALB security group only
- ALB SG and public subnet IDs are injected into the Ingress manifest at deploy time by `deploy-app.sh`

### AWS Load Balancer Controller

- Installed in `kube-system` namespace via Helm chart `eks/aws-load-balancer-controller`
- Uses IRSA — IAM role `dev-eks-cluster-alb-controller` created by Terraform
- IAM policy sourced from `alb-iam-policy.json` (official AWS policy)
- Trust policy scoped to `system:serviceaccount:kube-system:aws-load-balancer-controller`
- Installed automatically by `deploy-app.sh` via `helm upgrade --install`

### Amazon EKS

- Kubernetes `1.30`
- Managed node group in private subnets — `t3.medium`, SPOT capacity
- Node autoscaling: min 1 / desired 1 / max 5 (dev)
- Public endpoint enabled, restricted to caller's IP (auto-detected via `checkip.amazonaws.com`)
- Private endpoint enabled for in-cluster communication
- OIDC provider enabled for IRSA
- Control plane logs: api, audit, authenticator, controllerManager, scheduler

### Amazon RDS — Aurora PostgreSQL Serverless v2

- Engine: `aurora-postgresql 15.7`
- Instance class: `db.serverless` (Serverless v2)
- Capacity: 0.5–8 ACU (dev), scales to zero when idle
- Private subnets only, encrypted at rest (AES-256)
- `skip_final_snapshot = true` for dev/stage, `false` for prod
- Deletion protection enabled for prod only
- Automated backups: 7-day retention (dev)
- Enhanced monitoring: 60-second intervals

### Amazon ECR

- Private registry per environment: `dev-app`, `stage-app`, `prod-app`
- Image vulnerability scanning on every push
- Lifecycle policy: retain last 30 images

### Terraform State Backend

- **Local backend** (`terraform.tfstate`) used for all applies — simple and reliable
- `state_backend` module also creates an S3 bucket + DynamoDB table for optional future remote state migration
- S3: AES-256 encryption, versioning enabled, public access blocked
- DynamoDB: PAY_PER_REQUEST, Point-In-Time Recovery enabled

## Security Groups

| Name | Inbound | Purpose |
|------|---------|---------|
| `dev-alb-sg` | TCP 80 from `0.0.0.0/0` | Internet-facing ALB |
| `dev-eks-nodes-sg` | TCP 443 self, TCP 10250 self, TCP 8000 from `dev-alb-sg` | EKS worker nodes |
| `dev-rds-sg` | TCP 5432 from `dev-eks-nodes-sg` | RDS Aurora |

## Kubernetes Resources

| Resource | Details |
|----------|---------|
| Namespace | `app` |
| Deployment | `app` — 1 replica (dev), rolling update, startup/liveness/readiness probes |
| Service | `app-service` — NodePort, port 80 → 8000 |
| Ingress | `app-ingress` — ALB internet-facing, ip target-type |
| HPA | `app-hpa` — CPU 70% / memory 80%, min 1 (dev) / max 20 |
| PDB | `app-pdb` — minAvailable 1 |
| NetworkPolicy | `app-networkpolicy` — ingress on 8000, egress on 5432/443/53 |
| ConfigMap | `app-config` — ENVIRONMENT, LOG_LEVEL, PYTHONUNBUFFERED |
| Secret | `app-secrets` — DATABASE_URL, DATABASE_PASSWORD (created by deploy script) |

## Autoscaling

**HPA** (Horizontal Pod Autoscaler) scales pods based on:
- CPU utilization target: 70%
- Memory utilization target: 80%
- Scale-up: 50% increase per 60s, stabilization 60s
- Scale-down: 10% decrease per 60s, stabilization 300s

Node autoscaling is handled by the EKS managed node group's built-in scaling (min/max/desired). Karpenter is disabled (`enable_karpenter = false`) to keep the setup simple.

## Monitoring

- **CloudWatch Log Groups**: EKS control plane logs — `/aws/eks/<cluster>/<log-type>`
- **CloudWatch Alarms**: RDS CPU > 80%, RDS connections > 80
- **CloudWatch Dashboard**: `dev-dashboard` — RDS CPU and connection metrics
- **Prometheus annotations**: pods annotated for scraping on port 8000 at `/metrics`

## Application

- **Framework**: FastAPI (Python 3.11)
- **Server**: Uvicorn with 2 workers
- **Database**: SQLAlchemy 2.x with connection pooling (pool_size=5, max_overflow=10)
- **Startup**: Retries DB connection 5 times with 10s backoff (handles Aurora Serverless v2 cold start)
- **Container**: `python:3.11-slim` + `libpq5`, non-root user (uid=1001), WORKDIR `/srv`

## Windows-Specific Notes

Terraform on Windows (v1.12+) cannot resolve `../modules` relative paths via symlinks. `setup.sh` pre-seeds `.terraform/modules/modules.json` with explicit `Dir` paths before `terraform init`. This runs automatically as part of `make deploy`.
