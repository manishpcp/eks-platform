# Security

## IAM Roles

### EKS Cluster Role — `dev-eks-cluster-cluster-role`
- `AmazonEKSClusterPolicy`
- `AmazonEKSServicePolicy`

### EKS Node Group Role — `dev-eks-cluster-node-group-role`
- `AmazonEKSWorkerNodePolicy`
- `AmazonEKS_CNI_Policy`
- `AmazonEC2ContainerRegistryReadOnly`

### AWS Load Balancer Controller Role — `dev-eks-cluster-alb-controller`
- Created by Terraform in `environments/dev/main.tf`
- Policy: sourced from `alb-iam-policy.json` (official AWS-maintained policy)
- IRSA trust: `system:serviceaccount:kube-system:aws-load-balancer-controller`
- Permissions: EC2 describe/create/delete, ELB full management, IAM limited

## Network Security

### Security Groups

| Group | Inbound Rules | Outbound | Purpose |
|-------|--------------|----------|---------|
| `dev-alb-sg` | TCP 80 from `0.0.0.0/0` | All | Internet-facing ALB |
| `dev-eks-nodes-sg` | TCP 443 self, TCP 10250 self, TCP 8000 from `dev-alb-sg` | All | EKS worker nodes |
| `dev-rds-sg` | TCP 5432 from `dev-eks-nodes-sg` | All | RDS Aurora |

### Kubernetes NetworkPolicy

The `app` namespace has a NetworkPolicy that restricts:
- **Ingress**: TCP 8000 only (from ALB via node IPs)
- **Egress**: TCP 5432 (RDS), TCP 443 (AWS APIs/ECR), UDP+TCP 53 (DNS)

All other traffic is denied by default.

### EKS Endpoint Access
- Private access: enabled (in-cluster communication stays within VPC)
- Public access: enabled, restricted to caller's public IP (auto-detected at `terraform apply` time via `checkip.amazonaws.com`)
- Control plane logs shipped to CloudWatch: api, audit, authenticator, controllerManager, scheduler

## Data Protection

| Resource | Protection |
|----------|-----------|
| RDS | Encryption at rest (AWS-managed KMS), TLS in transit |
| S3 state bucket | AES-256 SSE, versioning enabled, public access fully blocked |
| DynamoDB lock table | Point-In-Time Recovery enabled |
| ECR | Image vulnerability scanning on every push |
| SSM Parameters | `database-url`, `database-name`, `database-user` — `String` type; `DATABASE_URL` and `DATABASE_PASSWORD` stored as Kubernetes Secret (base64, not plaintext) |

## Container Security

- Base image: `python:3.11-slim` (official, minimal attack surface)
- System dependency: only `libpq5` and `curl` added — no build tools in runtime image
- Non-root user: `uid=1001 gid=1001` (`app` user/group)
- `WORKDIR /srv` — app files owned by `app` user
- Health check via `curl` — fails fast if app is unresponsive
- No secrets baked into the image — all injected via Kubernetes Secret at runtime

## Secrets Management

```
terraform.tfvars  →  db_password (local, gitignored)
        ↓
deploy-app.sh reads it  →  kubectl create secret generic app-secrets
        ↓
Pod env vars: DATABASE_URL, DATABASE_PASSWORD (from secretRef)
```

The database password never touches SSM or any remote store — it goes directly from `terraform.tfvars` into a Kubernetes Secret.

## CI/CD Security

### GitHub Actions Secrets Required
- `AWS_DEPLOY_ROLE` — IAM role ARN for OIDC-based deployments (no long-lived keys)
- `ECR_REGISTRY` — ECR registry URL
- `DB_PASSWORD` — Database password

### Image Scanning
- ECR scans every pushed image for CVEs (`scan_on_push = true`)
- Trivy scanning in CI pipeline (`ecr-scan.yml`)

## Security Checklist

- [x] IAM roles use least-privilege managed policies
- [x] No hardcoded credentials in code or Terraform
- [x] RDS in private subnets — no public endpoint
- [x] Security groups follow deny-by-default with explicit allow rules
- [x] EKS public endpoint restricted to caller's IP only
- [x] Dedicated ALB security group (not shared with nodes)
- [x] ALB → pod traffic restricted to port 8000 only
- [x] Kubernetes NetworkPolicy enforced in `app` namespace
- [x] ECR image scanning enabled
- [x] RDS encryption at rest enabled
- [x] S3 state bucket encryption + public access blocked
- [x] DynamoDB PITR enabled
- [x] Non-root container user (uid=1001)
- [x] No build tools in runtime container image
- [x] Timezone-aware UTC datetimes throughout app code
- [ ] HTTPS/TLS on ALB (requires ACM certificate — add `alb.ingress.kubernetes.io/certificate-arn` annotation)
- [ ] GuardDuty (recommended for prod)
- [ ] CloudTrail (recommended for prod)
- [ ] AWS Config rules (recommended for prod)
