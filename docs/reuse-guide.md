# How to Reuse This Project with Your Own Application

This guide walks you through adapting this infrastructure for any containerised application — replacing the sample FastAPI app with your own, adjusting infrastructure sizing, and deploying to a new AWS account.

---

## What You Keep vs What You Replace

| Layer | Keep as-is | Replace / Adapt |
|-------|-----------|-----------------|
| Terraform modules (`vpc`, `eks`, `rds`, `ecr`, `observability`, `state-backend`) | ✅ | Only change variables |
| `scripts/` (setup, deploy-app, clean, validate) | ✅ | Only if your app port ≠ 8000 |
| `Makefile` | ✅ | No changes needed |
| `.github/workflows/` | ✅ | Update secrets names if needed |
| `app/` directory | ❌ | Replace with your application |
| `app/Dockerfile` | ❌ | Replace with your Dockerfile |
| `k8s/base/` manifests | Partial | Update port, labels, probes |
| `terraform/environments/dev/terraform.tfvars` | ❌ | Always replace with your values |

---

## Step 1 — Fork or Copy the Repository

```bash
# Option A: clone and remove git history to start fresh
git clone https://github.com/your-org/aws-scalable-eks-project.git my-project
cd my-project
rm -rf .git
git init
git add .
git commit -m "initial: scaffold from aws-scalable-eks-project"

# Option B: use GitHub's "Use this template" button if the repo is a template
```

---

## Step 2 — Replace the Application

Delete the sample FastAPI app and put your own code in its place:

```bash
rm -rf app/
mkdir app/
# copy your application source into app/
```

Your application directory must contain a `Dockerfile` at `app/Dockerfile`. The deploy script always runs:
```bash
docker build -t "${ECR_URL}:latest" app/
```

### Dockerfile Requirements

Your Dockerfile must:
1. Expose port `8000` (or update the port — see Step 4)
2. Serve HTTP traffic that the ALB health check can reach

Minimal example for any language:
```dockerfile
# Node.js example
FROM node:20-slim
WORKDIR /app
COPY package*.json ./
RUN npm ci --only=production
COPY . .
EXPOSE 8000
CMD ["node", "server.js"]
```

```dockerfile
# Go example
FROM golang:1.22-alpine AS builder
WORKDIR /app
COPY . .
RUN go build -o server .

FROM alpine:3.19
COPY --from=builder /app/server /server
EXPOSE 8000
CMD ["/server"]
```

```dockerfile
# Java / Spring Boot example
FROM eclipse-temurin:21-jre-alpine
COPY target/app.jar /app.jar
EXPOSE 8000
CMD ["java", "-jar", "/app.jar", "--server.port=8000"]
```

### Health Check Endpoints

The ALB and Kubernetes probes expect these HTTP endpoints on port 8000:

| Endpoint | Returns | Used by |
|----------|---------|---------|
| `GET /health` | HTTP 200 | ALB health check, startup probe |
| `GET /live` | HTTP 200 | Kubernetes liveness probe |
| `GET /ready` | HTTP 200 (or 503 if not ready) | Kubernetes readiness probe |

If your app uses different paths, update them in Step 4.

If your app does **not** use a database, the `/ready` endpoint can return 200 unconditionally.

---

## Step 3 — Configure terraform.tfvars

Edit `terraform/environments/dev/terraform.tfvars`:

```hcl
aws_region    = "us-east-1"          # your target region
environment   = "dev"                # dev / stage / prod
cluster_name  = "myapp-dev-cluster"  # unique name for your cluster
database_name = "myappdb"            # your database name (or remove RDS — see Step 6)
db_username   = "myappuser"
db_password   = "YOUR_SECURE_PASSWORD"

# Optional: IAM users who need kubectl access to the cluster
admin_iam_users = ["alice", "bob"]
```

> `cluster_name` is used as a prefix for all IAM roles, security groups, and SSM parameters. Choose something that identifies your project.

---

## Step 4 — Update Kubernetes Manifests

### 4a. Application port

If your app listens on a port other than `8000`, update these three files:

**`k8s/base/deployment.yaml`** — container port and probe paths:
```yaml
containers:
- name: app
  ports:
  - containerPort: 3000        # ← your app port
  livenessProbe:
    httpGet:
      path: /live              # ← your liveness path
      port: 3000               # ← your app port
  readinessProbe:
    httpGet:
      path: /ready             # ← your readiness path
      port: 3000
  startupProbe:
    httpGet:
      path: /health            # ← your health path
      port: 3000
```

**`k8s/base/service.yaml`** — targetPort:
```yaml
ports:
- port: 80
  targetPort: 3000             # ← your app port
```

**`terraform/environments/dev/main.tf`** — ALB → node security group rule:
```hcl
resource "aws_security_group_rule" "nodes_from_alb" {
  from_port = 3000             # ← your app port
  to_port   = 3000             # ← your app port
  ...
}
```

**`scripts/deploy-app.sh`** — the `nodes_from_alb` rule is managed by Terraform, but if you also need to update the NetworkPolicy:

**`k8s/base/networkpolicy.yaml`** — ingress port:
```yaml
ingress:
- ports:
  - protocol: TCP
    port: 3000                 # ← your app port
```

### 4b. Application labels

The label `app: scalable-app` is used across Deployment, Service, HPA, PDB, and NetworkPolicy. Replace it consistently:

```bash
# Replace all occurrences in k8s/base/
grep -rl "scalable-app" k8s/ | xargs sed -i 's/scalable-app/my-app-name/g'
```

### 4c. Environment variables

`k8s/base/configmap.yaml` injects environment variables into every pod:
```yaml
data:
  ENVIRONMENT: "dev"
  LOG_LEVEL: "INFO"
  PYTHONUNBUFFERED: "1"        # ← remove if not Python
  MY_CONFIG_VALUE: "something" # ← add your app's config
```

Secrets (database credentials, API keys) go into the Kubernetes Secret created by `deploy-app.sh`. To add extra secrets, edit the secret creation block in `scripts/deploy-app.sh`:
```bash
kubectl create secret generic app-secrets -n app \
  --from-literal=DATABASE_URL="${DATABASE_URL}" \
  --from-literal=DATABASE_PASSWORD="${DB_PASSWORD}" \
  --from-literal=MY_API_KEY="${MY_API_KEY}" \   # ← add your secrets
  --dry-run=client -o yaml | kubectl apply -f -
```

### 4d. Resource requests and limits

Tune CPU/memory in `k8s/base/deployment.yaml` to match your application's actual usage:

```yaml
resources:
  requests:
    cpu: 250m       # minimum guaranteed CPU
    memory: 512Mi   # minimum guaranteed memory
  limits:
    cpu: 1000m      # maximum CPU (throttled above this)
    memory: 1Gi     # maximum memory (OOMKilled above this)
```

> Start with requests = 50% of what you expect at idle, limits = 2× requests. Tune after observing `kubectl top pods`.

---

## Step 5 — Adjust Infrastructure Sizing

All sizing is controlled in `terraform/environments/dev/main.tf`. Change only the values — the module structure stays the same.

### EKS node sizing

```hcl
module "eks" {
  instance_types   = ["t3.medium"]   # ← change instance type
  capacity_type    = "SPOT"          # ← SPOT or ON_DEMAND
  desired_capacity = 1
  min_capacity     = 1
  max_capacity     = 5               # ← max nodes for autoscaling
}
```

Common instance type choices:

| Workload | Instance | vCPU | RAM | SPOT price |
|----------|----------|------|-----|------------|
| Light API | t3.small | 2 | 2 GB | ~$0.007/hr |
| Standard API | t3.medium | 2 | 4 GB | ~$0.015/hr |
| Memory-heavy | r6i.large | 2 | 16 GB | ~$0.038/hr |
| CPU-heavy | c6i.large | 2 | 4 GB | ~$0.020/hr |

### RDS sizing (if using PostgreSQL)

```hcl
module "rds" {
  database_name = var.database_name
  min_capacity  = 0.5    # ← minimum ACU (0.5 = near-zero cost when idle)
  max_capacity  = 8      # ← maximum ACU (1 ACU ≈ 2 GB RAM)
}
```

### VPC CIDR (if deploying multiple environments or peering)

Each environment uses a different CIDR block to avoid overlap:

```hcl
# dev  — 10.10.0.0/16
# stage — 10.20.0.0/16  (in terraform/environments/stage/main.tf)
# prod  — 10.30.0.0/16  (in terraform/environments/prod/main.tf)
```

If you need a different range (e.g. to peer with an existing VPC), change it in `main.tf`:
```hcl
module "vpc" {
  cidr_block = "172.16.0.0/16"
  public_subnet_cidrs = {
    az1 = { cidr = "172.16.1.0/24", az = local.azs[0] }
    az2 = { cidr = "172.16.2.0/24", az = local.azs[1] }
  }
  private_subnet_cidrs = {
    az1 = { cidr = "172.16.101.0/24", az = local.azs[0] }
    az2 = { cidr = "172.16.102.0/24", az = local.azs[1] }
  }
}
```

---

## Step 6 — Remove RDS (If Your App Doesn't Use PostgreSQL)

If your application uses a different database (DynamoDB, MongoDB Atlas, MySQL) or no database at all, remove RDS entirely.

**`terraform/environments/dev/main.tf`** — delete these blocks:
```hcl
# DELETE: module "rds" { ... }
# DELETE: resource "aws_security_group_rule" "rds_from_nodes" { ... }
# DELETE: resource "aws_security_group_rule" "rds_from_eks_cluster_sg" { ... }
# DELETE: resource "aws_ssm_parameter" "database_*" { ... }
# DELETE: resource "aws_iam_policy" "app_ssm_access" { ... }  (or update its Resource list)
```

**`terraform/environments/dev/variables.tf`** — delete:
```hcl
# DELETE: variable "database_name" { ... }
# DELETE: variable "db_username" { ... }
# DELETE: variable "db_password" { ... }
```

**`terraform/environments/dev/outputs.tf`** — delete:
```hcl
# DELETE: output "rds_cluster_endpoint" { ... }
```

**`scripts/deploy-app.sh`** — remove the DB secret creation block:
```bash
# DELETE the block that reads SSM parameters and creates app-secrets
# Or simplify it to only include the secrets your app actually needs
```

**`k8s/base/networkpolicy.yaml`** — remove the RDS egress rule:
```yaml
egress:
# DELETE:
# - ports:
#   - protocol: TCP
#     port: 5432
```

---

## Step 7 — Add a New Environment

To add a `staging` or `prod` environment, copy the dev environment folder:

```bash
cp -r terraform/environments/dev terraform/environments/staging
```

Edit `terraform/environments/staging/terraform.tfvars`:
```hcl
aws_region    = "us-east-1"
environment   = "staging"
cluster_name  = "myapp-staging-cluster"
database_name = "myappdb"
db_username   = "myappuser"
db_password   = "DIFFERENT_SECURE_PASSWORD"
```

Edit `terraform/environments/staging/main.tf` — update sizing and CIDR:
```hcl
module "vpc" {
  cidr_block = "10.20.0.0/16"          # different from dev (10.10.x.x)
  ...
}

module "eks" {
  desired_capacity = 2
  max_capacity     = 10
  capacity_type    = "SPOT"
  ...
}

module "rds" {
  min_capacity = 1
  max_capacity = 16
  ...
}
```

Add a kustomize overlay for the new environment:
```bash
cp -r k8s/overlays/dev k8s/overlays/staging
```

Edit `k8s/overlays/staging/kustomization.yaml`:
```yaml
commonLabels:
  environment: staging

patches:
- patch: |-
    - op: replace
      path: /spec/replicas
      value: 2
  target:
    kind: Deployment
    name: app
```

Deploy:
```bash
make deploy ENV=staging
```

---

## Step 8 — Change the AWS Region

The default region is `us-east-1`. To deploy to a different region:

**`terraform/environments/dev/terraform.tfvars`**:
```hcl
aws_region = "eu-west-1"
```

**`scripts/deploy-app.sh`** and **`scripts/clean.sh`** — pass the region:
```bash
make deploy ENV=dev REGION=eu-west-1
make clean ENV=dev REGION=eu-west-1
```

> The `data.http.my_ip` block in `main.tf` auto-detects your public IP regardless of region — no change needed there.

---

## Step 9 — Use a Different Container Registry

By default, ECR is used. If you want to use an existing ECR repo or a different registry:

**Option A — Use an existing ECR repo**: remove `module "ecr"` from `main.tf` and hardcode the URL in `deploy-app.sh`:
```bash
ECR_URL="123456789.dkr.ecr.us-east-1.amazonaws.com/my-existing-repo"
```

**Option B — Use Docker Hub or GHCR**: update `deploy-app.sh` to authenticate and push to your registry, then update the image pull secret in the namespace:
```bash
kubectl create secret docker-registry regcred \
  --docker-server=ghcr.io \
  --docker-username=<username> \
  --docker-password=<token> \
  -n app
```

Add `imagePullSecrets` to `k8s/base/deployment.yaml`:
```yaml
spec:
  imagePullSecrets:
  - name: regcred
```

---

## Step 10 — Deploy

Once all changes are made:

```bash
# Verify your changes look right
terraform -chdir=terraform/environments/dev plan -var-file=terraform.tfvars

# Deploy
make deploy ENV=dev
```

---

## Quick Reference: Files to Change per Scenario

| Scenario | Files to change |
|----------|----------------|
| Different app language/framework | `app/Dockerfile`, `app/requirements.txt` (or equivalent) |
| Different app port | `k8s/base/deployment.yaml`, `k8s/base/service.yaml`, `k8s/base/networkpolicy.yaml`, `terraform/environments/dev/main.tf` (`nodes_from_alb` rule) |
| Different health check paths | `k8s/base/deployment.yaml` (probes), `k8s/base/ingress.yaml` (`healthcheck-path`) |
| Different cluster name | `terraform/environments/dev/terraform.tfvars` (`cluster_name`) |
| Different region | `terraform.tfvars` (`aws_region`), `make deploy REGION=<region>` |
| No database | Remove `module "rds"`, DB variables, DB secret block in `deploy-app.sh` |
| Different database port | `k8s/base/networkpolicy.yaml` (egress port), `aws_security_group_rule.rds_from_nodes` |
| Extra environment variables | `k8s/base/configmap.yaml` (non-sensitive), `scripts/deploy-app.sh` secret block (sensitive) |
| Extra IAM permissions for pods | `terraform/environments/dev/main.tf` (`aws_iam_policy.app_ssm_access`) |
| New environment (staging/prod) | Copy `terraform/environments/dev/`, copy `k8s/overlays/dev/`, update values |
| Different VPC CIDR | `terraform/environments/dev/main.tf` (`module "vpc"` block) |
| Existing ECR repo | Remove `module "ecr"`, hardcode `ECR_URL` in `deploy-app.sh` |
