#!/bin/bash
set -e

ENVIRONMENT=${1:-dev}
REGION=${2:-us-east-1}
TF_DIR="terraform/environments/${ENVIRONMENT}"

echo "==> Deploying app to ${ENVIRONMENT} (${REGION})..."

# --- Ensure Terraform is initialized ---
if [ ! -f "${TF_DIR}/.terraform/terraform.tfstate" ]; then
  echo "ERROR: Terraform is not initialized for ${ENVIRONMENT}."
  echo "       Run: make deploy ENV=${ENVIRONMENT}"
  exit 1
fi

# --- Check infra exists by verifying key outputs ---
if ! terraform -chdir="${TF_DIR}" output -raw eks_cluster_name >/dev/null 2>&1; then
  echo "ERROR: Infrastructure not deployed for ${ENVIRONMENT}."
  echo "       Run: make deploy ENV=${ENVIRONMENT}"
  exit 1
fi

# --- Check S3 state bucket exists ---
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text --region "${REGION}")
BUCKET="${ENVIRONMENT}-terraform-state-${ACCOUNT_ID}"
if ! aws s3api head-bucket --bucket "${BUCKET}" --region "${REGION}" 2>/dev/null; then
  echo "ERROR: S3 state bucket '${BUCKET}' not found."
  echo "       Run: make deploy ENV=${ENVIRONMENT}"
  exit 1
fi
echo "  S3 bucket: ${BUCKET} (exists)"

# --- Read Terraform outputs ---
tf_output() { terraform -chdir="${TF_DIR}" output -raw "$1"; }

CLUSTER_NAME=$(tf_output eks_cluster_name)
ECR_URL=$(tf_output ecr_repository_url)
VPC_ID=$(tf_output vpc_id)
ALB_SG=$(tf_output alb_security_group_id)
ALB_ROLE_ARN=$(tf_output alb_controller_role_arn)
APP_IRSA_ROLE_ARN=$(tf_output app_irsa_role_arn)
# Build comma-separated public subnet list from JSON output
PUBLIC_SUBNETS=$(terraform -chdir="${TF_DIR}" output -json public_subnet_ids \
  | tr -d '[]" \n' | tr ',' ',')

echo "  Cluster:  ${CLUSTER_NAME}"
echo "  ECR:      ${ECR_URL}"
echo "  ALB SG:   ${ALB_SG}"

# --- Update kubeconfig ---
echo "==> Updating kubeconfig..."
aws eks update-kubeconfig --name "${CLUSTER_NAME}" --region "${REGION}"

# --- Build and push Docker image ---
echo "==> Building and pushing Docker image..."
aws ecr get-login-password --region "${REGION}" | \
  docker login --username AWS --password-stdin "${ECR_URL}"

docker build -t "${ECR_URL}:latest" app/
docker push "${ECR_URL}:latest"

# --- Install / upgrade AWS Load Balancer Controller ---
echo "==> Installing AWS Load Balancer Controller..."
helm repo add eks https://aws.github.io/eks-charts --force-update >/dev/null
helm repo update eks >/dev/null

helm upgrade --install aws-load-balancer-controller eks/aws-load-balancer-controller \
  -n kube-system \
  --set clusterName="${CLUSTER_NAME}" \
  --set serviceAccount.create=true \
  --set serviceAccount.name=aws-load-balancer-controller \
  --set "serviceAccount.annotations.eks\\.amazonaws\\.com/role-arn=${ALB_ROLE_ARN}" \
  --set region="${REGION}" \
  --set vpcId="${VPC_ID}" \
  --wait --timeout=5m

# --- Create app namespace and DB secret ---
echo "==> Creating Kubernetes namespace and secrets..."
kubectl create namespace app --dry-run=client -o yaml | kubectl apply -f -

DB_ENDPOINT=$(aws ssm get-parameter --name "/${ENVIRONMENT}/database-url" \
  --region "${REGION}" --with-decryption --query "Parameter.Value" --output text)
DB_NAME=$(aws ssm get-parameter --name "/${ENVIRONMENT}/database-name" \
  --region "${REGION}" --query "Parameter.Value" --output text)
DB_USER=$(aws ssm get-parameter --name "/${ENVIRONMENT}/database-user" \
  --region "${REGION}" --query "Parameter.Value" --output text)
# Parse db_password from tfvars — handles both quoted and unquoted values
DB_PASSWORD=$(grep '^db_password' "${TF_DIR}/terraform.tfvars" \
  | sed 's/.*=[ ]*//' | tr -d '"' | tr -d "'" | tr -d ' ')

if [ -z "${DB_PASSWORD}" ] || [ "${DB_PASSWORD}" = "CHANGE_ME_TO_SECURE_PASSWORD" ]; then
  echo "ERROR: db_password is not set in ${TF_DIR}/terraform.tfvars"
  echo "       Please set a real password and re-run."
  exit 1
fi

DATABASE_URL="postgresql://${DB_USER}:${DB_PASSWORD}@${DB_ENDPOINT}:5432/${DB_NAME}?sslmode=require"

python3 -c "import base64,sys; u,p=sys.argv[1].encode(),sys.argv[2].encode(); print('apiVersion: v1\nkind: Secret\nmetadata:\n  name: app-secrets\n  namespace: app\ntype: Opaque\ndata:\n  DATABASE_URL: '+base64.b64encode(u).decode()+'\n  DATABASE_PASSWORD: '+base64.b64encode(p).decode())" \
  "${DATABASE_URL}" "${DB_PASSWORD}" | kubectl apply -f -

# --- Patch and apply k8s manifests ---
echo "==> Applying Kubernetes manifests..."

# Apply base manifests with placeholders replaced inline (skip kustomization files)
for f in k8s/base/*.yaml; do
  [[ "$f" == *"kustomization.yaml" ]] && continue
  sed \
    -e "s|PLACEHOLDER_ECR_URL|${ECR_URL}|g" \
    -e "s|PLACEHOLDER_ALB_SG|${ALB_SG}|g" \
    -e "s|PLACEHOLDER_PUBLIC_SUBNETS|${PUBLIC_SUBNETS}|g" \
    -e "s|PLACEHOLDER_IRSA_ROLE_ARN|${APP_IRSA_ROLE_ARN}|g" \
    "$f" | kubectl apply -f -
done

# --- Wait for rollout ---
echo "==> Waiting for deployment rollout..."
kubectl rollout status deployment/app -n app --timeout=5m

# --- Print ALB DNS ---
echo ""
echo "==> Deployment complete!"
echo "    Waiting for ALB DNS (may take ~60s)..."
ALB_DNS=""
for attempt in $(seq 1 12); do
  ALB_DNS=$(kubectl get ingress app-ingress -n app \
    -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)
  if [ -n "${ALB_DNS}" ]; then
    echo "    App URL: http://${ALB_DNS}/docs"
    break
  fi
  echo "    Attempt ${attempt}/12 — waiting 10s..."
  sleep 10
done
[ -z "${ALB_DNS}" ] && echo "    ALB not ready yet. Run: kubectl get ingress -n app" || true
exit 0
