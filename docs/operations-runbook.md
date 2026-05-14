# Operations Runbook

## Resource Reference (dev)

All values are dynamic — retrieve them with:
```bash
# Terraform outputs
terraform -chdir=terraform/environments/dev output

# Key values
terraform -chdir=terraform/environments/dev output -raw eks_cluster_name
terraform -chdir=terraform/environments/dev output -raw ecr_repository_url
terraform -chdir=terraform/environments/dev output -raw rds_cluster_endpoint
terraform -chdir=terraform/environments/dev output -raw alb_security_group_id

# ALB DNS
kubectl get ingress app-ingress -n app -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'
```

| Resource | How to find |
|----------|-------------|
| EKS Cluster | `dev-eks-cluster` (us-east-1) |
| ECR URL | `terraform output -raw ecr_repository_url` |
| RDS Endpoint | `terraform output -raw rds_cluster_endpoint` |
| ALB DNS | `kubectl get ingress app-ingress -n app` |
| ALB SG | `terraform output -raw alb_security_group_id` |
| App URL | `http://<ALB-DNS>/docs` |

## Daily Health Check

```bash
kubectl get nodes
kubectl get pods -n app
kubectl get hpa -n app
kubectl get ingress -n app
```

## View Logs

```bash
# Application logs (follow)
kubectl logs -n app deployment/app -f

# EKS control plane logs
aws logs filter-log-events \
  --log-group-name /aws/eks/dev-eks-cluster/api \
  --region us-east-1 \
  --start-time $(date -d '1 hour ago' +%s000)

# ALB controller logs
kubectl logs -n kube-system deployment/aws-load-balancer-controller -f
```

## Scale Application

```bash
# Manual scale (overrides HPA temporarily)
kubectl scale deployment app -n app --replicas=5

# Watch HPA auto-scaling
kubectl get hpa -n app -w

# Check pod resource usage
kubectl top pods -n app
kubectl top nodes
```

## Deploy New Application Version

```bash
# Rebuild image, push to ECR, and rollout — single command
make deploy-app ENV=dev
```

Or manually:
```bash
ECR_URL=$(terraform -chdir=terraform/environments/dev output -raw ecr_repository_url)

aws ecr get-login-password --region us-east-1 | \
  docker login --username AWS --password-stdin "${ECR_URL}"

docker build -t "${ECR_URL}:latest" app/
docker push "${ECR_URL}:latest"

kubectl rollout restart deployment/app -n app
kubectl rollout status deployment/app -n app
```

## Rollback

```bash
# Rollback to previous deployment revision
kubectl rollout undo deployment/app -n app

# Rollback to a specific image tag
ECR_URL=$(terraform -chdir=terraform/environments/dev output -raw ecr_repository_url)
kubectl set image deployment/app app=${ECR_URL}:<tag> -n app

# Check rollout history
kubectl rollout history deployment/app -n app
```

## Update Database Secret

If the database password changes:
```bash
DB_ENDPOINT=$(aws ssm get-parameter --name /dev/database-url \
  --region us-east-1 --query "Parameter.Value" --output text)
DB_NAME=$(aws ssm get-parameter --name /dev/database-name \
  --region us-east-1 --query "Parameter.Value" --output text)
DB_USER=$(aws ssm get-parameter --name /dev/database-user \
  --region us-east-1 --query "Parameter.Value" --output text)
DB_PASSWORD="NEW_PASSWORD"

kubectl create secret generic app-secrets -n app \
  --from-literal=DATABASE_URL="postgresql://${DB_USER}:${DB_PASSWORD}@${DB_ENDPOINT}:5432/${DB_NAME}" \
  --from-literal=DATABASE_PASSWORD="${DB_PASSWORD}" \
  --dry-run=client -o yaml | kubectl apply -f -

kubectl rollout restart deployment/app -n app
```

## Troubleshooting

### Pods CrashLoopBackOff
```bash
kubectl logs <pod-name> -n app --previous
kubectl describe pod <pod-name> -n app
```

### ImagePullBackOff
```bash
ECR_URL=$(terraform -chdir=terraform/environments/dev output -raw ecr_repository_url)
aws ecr get-login-password --region us-east-1 | \
  docker login --username AWS --password-stdin "${ECR_URL}"

# Verify image exists
aws ecr list-images --repository-name dev-app --region us-east-1
```

### ALB Not Provisioning
```bash
kubectl describe ingress app-ingress -n app
kubectl logs -n kube-system deployment/aws-load-balancer-controller

# Stale webhook certificate — restart controller
kubectl rollout restart deployment/aws-load-balancer-controller -n kube-system
```

### Database Connection Failures
```bash
# Check secret is present and non-empty
kubectl get secret app-secrets -n app -o jsonpath='{.data.DATABASE_URL}' | base64 -d

# Check RDS cluster status
aws rds describe-db-clusters \
  --db-cluster-identifier dev-postgres \
  --region us-east-1 \
  --query "DBClusters[0].{Status:Status,Endpoint:Endpoint}"

# Aurora Serverless v2 may be resuming from 0 ACU — wait 30-60s and retry
```

### HPA Not Scaling
```bash
# Verify metrics-server is running
kubectl get apiservice v1beta1.metrics.k8s.io
kubectl get pods -n kube-system | grep metrics-server

# Check HPA events
kubectl describe hpa app-hpa -n app

# Check pod metrics
kubectl top pods -n app
```

### Pods Stuck Pending
```bash
kubectl describe pod <pod-name> -n app
# Look for: Insufficient cpu/memory, Unschedulable, topology spread

# Check node capacity
kubectl describe nodes | grep -A5 "Allocated resources"
```

## Disaster Recovery

### RDS Point-in-Time Restore
```bash
# List restore window
aws rds describe-db-clusters \
  --db-cluster-identifier dev-postgres \
  --region us-east-1 \
  --query "DBClusters[0].{EarliestRestoreTime:EarliestRestorableTime,LatestRestoreTime:LatestRestorableTime}"

# Restore to point in time
aws rds restore-db-cluster-to-point-in-time \
  --db-cluster-identifier dev-postgres-restored \
  --source-db-cluster-identifier dev-postgres \
  --restore-to-time 2024-01-15T12:00:00Z \
  --engine aurora-postgresql \
  --region us-east-1
```

### Full Environment Rebuild
```bash
make clean ENV=dev
make deploy ENV=dev
```