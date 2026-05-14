#!/bin/bash
set -e

ENVIRONMENT=${1:-dev}
TF_DIR="terraform/environments/${ENVIRONMENT}"

echo "==> Setting up ${ENVIRONMENT} environment..."

command -v terraform >/dev/null 2>&1 || { echo "ERROR: terraform not found"; exit 1; }
command -v aws       >/dev/null 2>&1 || { echo "ERROR: aws CLI not found";   exit 1; }
command -v docker    >/dev/null 2>&1 || { echo "ERROR: docker not found";    exit 1; }
command -v helm      >/dev/null 2>&1 || { echo "ERROR: helm not found";      exit 1; }
command -v kubectl   >/dev/null 2>&1 || { echo "ERROR: kubectl not found";   exit 1; }

# Copy example tfvars if not present
if [ ! -f "${TF_DIR}/terraform.tfvars" ]; then
  cp "${TF_DIR}/terraform.tfvars.example" "${TF_DIR}/terraform.tfvars"
  echo "  Created ${TF_DIR}/terraform.tfvars — update db_password before deploying."
fi

# Pre-seed modules.json to fix Windows symlink resolution bug
MODULES_DIR="${TF_DIR}/.terraform/modules"
mkdir -p "${MODULES_DIR}"
cat > "${MODULES_DIR}/modules.json" <<'EOF'
{"Modules":[{"Key":"","Source":"","Dir":"."},{"Key":"ecr","Source":"../modules/ecr","Dir":"../../modules/ecr"},{"Key":"eks","Source":"../modules/eks","Dir":"../../modules/eks"},{"Key":"observability","Source":"../modules/observability","Dir":"../../modules/observability"},{"Key":"rds","Source":"../modules/rds","Dir":"../../modules/rds"},{"Key":"state_backend","Source":"../modules/state-backend","Dir":"../../modules/state-backend"},{"Key":"vpc","Source":"../modules/vpc","Dir":"../../modules/vpc"}]}
EOF

# Check if S3 state bucket already exists
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
BUCKET="${ENVIRONMENT}-terraform-state-${ACCOUNT_ID}"
if aws s3api head-bucket --bucket "${BUCKET}" 2>/dev/null; then
  echo "  S3 bucket ${BUCKET} already exists."
fi

# Init only if not already initialized
if [ ! -f "${TF_DIR}/.terraform/terraform.tfstate" ]; then
  echo "==> Running terraform init..."
  terraform -chdir="${TF_DIR}" init -upgrade=false
else
  echo "  Terraform already initialized, skipping init."
fi

echo "==> Setup complete. Run: make deploy ENV=${ENVIRONMENT}"
