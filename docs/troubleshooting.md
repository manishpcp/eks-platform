# Troubleshooting

## Common Issues

---

### 1. `make: command not found` on Windows

Make is not installed by default on Windows.

```bash
# Install via winget
winget install GnuWin32.Make

# Or run targets manually
bash scripts/setup.sh dev
terraform -chdir=terraform/environments/dev apply -auto-approve -var-file=terraform.tfvars
bash scripts/deploy-app.sh dev us-east-1
```

---

### 2. Terraform `Unreadable module directory` on Windows

Terraform v1.12+ on Windows cannot resolve `../modules` relative paths via symlinks.

**Fix**: `setup.sh` pre-seeds `.terraform/modules/modules.json` with explicit `Dir` paths before `terraform init`. Runs automatically via `make deploy`. If it recurs:
```bash
make setup ENV=dev
```

---

### 3. Terraform Registry Unreachable

```
Could not retrieve the list of available versions for provider hashicorp/aws
```

**Fix**: Providers are cached locally. Run init without upgrading:
```bash
terraform -chdir=terraform/environments/dev init -upgrade=false
```

The `deploy-infra` Makefile target skips init if already initialized.

---

### 4. `InvalidParameterException: CIDRs not allowed in publicAccessCidrs`

Private CIDRs (e.g. `10.0.0.0/8`) are not valid for `public_access_cidrs`.

**Fix**: Already resolved — `main.tf` auto-detects your public IP via `data.http.my_ip` (`checkip.amazonaws.com`) and uses it automatically. If your IP changes between applies, re-run `make deploy-infra ENV=dev`.

---

### 5. Docker `npipe` / `Cannot connect to Docker daemon`

```
ERROR: failed to connect to the docker API at npipe:////./pipe/dockerDesktopLinuxEngine
```

Docker Desktop is not running.

**Fix**: Start Docker Desktop from the Windows Start menu. Wait for the whale icon to stop animating, then retry.

---

### 6. `ImportError: libpq.so.5: cannot open shared object file`

`psycopg2-binary` requires the `libpq` system library at runtime.

**Fix**: Already resolved — `Dockerfile` installs `libpq5` via `apt-get`. If you see this, rebuild the image:
```bash
make deploy-app ENV=dev
```

---

### 7. Pods Stuck in `Pending` — Topology Spread Constraint

```
0/1 nodes are available: 1 node(s) didn't match pod topology spread constraints
```

With only 1 node in dev, `DoNotSchedule` topology spread blocks the second pod.

**Fix**: Already resolved — `deployment.yaml` uses `whenUnsatisfiable: ScheduleAnyway`. If you see this on a fresh cluster, wait for the node group to reach desired capacity:
```bash
kubectl get nodes -w
```

---

### 8. ALB Not Getting ADDRESS — `FailedBuildModel`

```
kubectl get ingress app-ingress -n app
# ADDRESS column is empty
```

Check ALB controller logs:
```bash
kubectl logs -n kube-system deployment/aws-load-balancer-controller | tail -50
```

**Common causes**:

| Error in logs | Fix |
|---------------|-----|
| `no EC2 IMDS role found` | IRSA role not attached — re-run `make deploy-infra ENV=dev` |
| `failed to resolve subnets` | Public subnets missing `kubernetes.io/role/elb=1` tag — check VPC module |
| `InvalidPermission.Duplicate` | Security group rule already exists — safe to ignore, re-run apply |
| `x509: certificate signed by unknown authority` | Stale webhook cert — `kubectl rollout restart deployment/aws-load-balancer-controller -n kube-system` |

---

### 9. `CrashLoopBackOff` — Database Not Ready

Aurora Serverless v2 at `min_capacity = 0.5` ACU can take 30–60 seconds to resume from near-zero.

**Fix**: Already handled — the app retries `create_all` 5 times with 10s backoff on startup, and the Dockerfile `HEALTHCHECK` has a 90s `start-period`. If pods keep crashing:

```bash
kubectl logs <pod-name> -n app --previous
# Look for: "DB not ready (attempt X/5)"

# Check RDS status
aws rds describe-db-clusters \
  --db-cluster-identifier dev-postgres \
  --region us-east-1 \
  --query "DBClusters[0].Status"
```

---

### 10. `DATABASE_URL environment variable is required`

The `app-secrets` Kubernetes secret is missing or has an empty `DATABASE_URL`.

**Fix**:
```bash
# Check secret
kubectl get secret app-secrets -n app -o jsonpath='{.data.DATABASE_URL}' | base64 -d

# Recreate secret (deploy-app.sh does this automatically)
make deploy-app ENV=dev
```

---

### 11. `sed: illegal option` on macOS

`sed -i` requires an empty string argument on macOS BSD sed.

**Fix**: Already resolved — `deploy-app.sh` detects GNU vs BSD sed at runtime and uses the correct syntax.

---

### 12. `ResourceAlreadyExistsException` for CloudWatch Log Groups

EKS auto-creates `/aws/eks/<cluster>/<log-type>` log groups when `enabled_cluster_log_types` is set. Terraform trying to create them too causes a conflict.

**Fix**: Already resolved — `observability/main.tf` uses `lifecycle { ignore_changes = [tags] }` so Terraform adopts existing groups without error.

---

### 13. HPA Shows `<unknown>` for CPU/Memory

```bash
kubectl get hpa -n app
# TARGETS: <unknown>/70%
```

Metrics Server is not running or not ready.

```bash
# Check metrics server
kubectl get pods -n kube-system | grep metrics-server
kubectl get apiservice v1beta1.metrics.k8s.io

# Apply metrics server if missing
kubectl apply -f k8s/base/metrics-server.yaml

# Wait and retry
kubectl top pods -n app
```

---

### 14. `terraform apply` Fails on Second Run — SSM Parameter Already Exists

```
ParameterAlreadyExists: Parameter /dev/database-url already exists
```

**Fix**: Add `overwrite = true` to the SSM parameter resource, or import it:
```bash
terraform -chdir=terraform/environments/dev import \
  aws_ssm_parameter.database_url /dev/database-url
```

---

### 16. `make clean` Leaves Behind EIPs, Load Balancers, Security Groups

The ALB, its target groups, and extra security groups are created by the **AWS Load Balancer Controller** at runtime — not by Terraform. `terraform destroy` has no state entries for them and cannot delete them. This also blocks VPC deletion, leaving NAT Gateway EIPs stranded.

**Fix**: `make clean` now runs `scripts/clean.sh` which handles the correct teardown order:
1. Deletes the `Ingress` resource → triggers ALB deletion by the controller
2. Waits up to 90s for the ALB to be fully removed
3. Deletes the `app` namespace
4. Uninstalls the Helm release
5. Deletes any leftover controller-managed security groups (tagged `elbv2.k8s.aws/cluster`)
6. Deletes any leftover available ENIs in the VPC
7. Runs `terraform destroy`
8. Releases any EIPs not freed by Terraform
9. Clears ECR images

If resources are still left after `make clean`, clean them manually:
```bash
# Find and delete leftover ALBs
aws elbv2 describe-load-balancers --region us-east-1 \
  --query "LoadBalancers[?VpcId=='<vpc-id>'].LoadBalancerArn" --output text | \
  xargs -I{} aws elbv2 delete-load-balancer --load-balancer-arn {} --region us-east-1

# Find and release leftover EIPs
aws ec2 describe-addresses --region us-east-1 \
  --filters "Name=tag:Environment,Values=dev" \
  --query "Addresses[?AssociationId==null].AllocationId" --output text | \
  xargs -I{} aws ec2 release-address --allocation-id {} --region us-east-1

# Find and delete leftover SGs
aws ec2 describe-security-groups --region us-east-1 \
  --filters "Name=vpc-id,Values=<vpc-id>" "Name=tag-key,Values=elbv2.k8s.aws/cluster" \
  --query "SecurityGroups[].GroupId" --output text | \
  xargs -I{} aws ec2 delete-security-group --group-id {} --region us-east-1
```

---

### 15. `helm upgrade` Fails — Release Already Exists in Different State
```
Error: UPGRADE FAILED: another operation (install/upgrade/rollback) is in progress
```

**Fix**:
```bash
helm rollback aws-load-balancer-controller -n kube-system
# or
helm uninstall aws-load-balancer-controller -n kube-system
make deploy-app ENV=dev
```

---

## General Diagnostics

```bash
# Full pod status
kubectl get pods -n app -o wide
kubectl describe pod <pod-name> -n app
kubectl logs <pod-name> -n app --previous

# Ingress and ALB events
kubectl describe ingress app-ingress -n app
kubectl get events -n app --sort-by=.metadata.creationTimestamp

# ALB controller
kubectl logs -n kube-system deployment/aws-load-balancer-controller

# Node status
kubectl get nodes -o wide
kubectl describe node <node-name>

# Terraform state
terraform -chdir=terraform/environments/dev show
terraform -chdir=terraform/environments/dev output

# Test app directly
ALB_DNS=$(kubectl get ingress app-ingress -n app \
  -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
curl -v http://${ALB_DNS}/health
curl -v http://${ALB_DNS}/docs
```
