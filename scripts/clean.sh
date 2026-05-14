#!/bin/bash
set -e

ENVIRONMENT=${1:-dev}
REGION=${2:-us-east-1}
TF_DIR="terraform/environments/${ENVIRONMENT}"

echo "==> Cleaning up ${ENVIRONMENT} environment..."
if [ "${SKIP_WAIT:-0}" != "1" ]; then
  echo "    This will destroy ALL resources. Press Ctrl+C within 10s to cancel."
  sleep 10
fi

# ── Helper: check if a command exists ────────────────────────────────────────
has() { command -v "$1" >/dev/null 2>&1; }

# ── Helper: get terraform output safely ──────────────────────────────────────
tf_output() {
  terraform -chdir="${TF_DIR}" output -raw "$1" 2>/dev/null || true
}

# ── Step 1: Update kubeconfig so kubectl works ────────────────────────────────
CLUSTER_NAME=$(tf_output eks_cluster_name)

if [ -n "${CLUSTER_NAME}" ] && has kubectl && has aws; then
  echo "==> Updating kubeconfig for ${CLUSTER_NAME}..."
  aws eks update-kubeconfig --name "${CLUSTER_NAME}" --region "${REGION}" 2>/dev/null || true

  # ── Step 2: Delete Ingress first — this triggers ALB deletion by the controller
  echo "==> Deleting Ingress (triggers ALB deletion by controller)..."
  kubectl delete ingress app-ingress -n app --ignore-not-found --timeout=60s || true

  # Wait for ALB to be fully deleted before proceeding
  echo "    Waiting up to 90s for ALB to be deleted by controller..."
  for i in $(seq 1 9); do
    VPC_ID=$(tf_output vpc_id)
    if [ -n "${VPC_ID}" ]; then
      ALB_COUNT=$(aws elbv2 describe-load-balancers --region "${REGION}" \
        --query "LoadBalancers[?VpcId=='${VPC_ID}'] | length(@)" \
        --output text 2>/dev/null || echo "0")
      if [ "${ALB_COUNT}" = "0" ]; then
        echo "    ALB deleted."
        break
      fi
      echo "    ALB still exists (attempt ${i}/9), waiting 10s..."
    fi
    sleep 10
  done

  # ── Step 3: Delete all app namespace resources
  echo "==> Deleting app namespace resources..."
  kubectl delete namespace app --ignore-not-found --timeout=120s || true

  # ── Step 4: Uninstall ALB controller Helm release
  echo "==> Uninstalling AWS Load Balancer Controller..."
  if has helm; then
    helm uninstall aws-load-balancer-controller -n kube-system 2>/dev/null || true
  fi

  # ── Step 5: Delete any leftover ALB-controller-created security groups
  # These are tagged by the controller and NOT in Terraform state
  echo "==> Cleaning up ALB-controller-managed security groups..."
  VPC_ID=$(tf_output vpc_id)
  if [ -n "${VPC_ID}" ]; then
    SG_IDS=$(aws ec2 describe-security-groups \
      --region "${REGION}" \
      --filters "Name=vpc-id,Values=${VPC_ID}" \
                "Name=tag-key,Values=elbv2.k8s.aws/cluster" \
      --query "SecurityGroups[].GroupId" \
      --output text 2>/dev/null || true)
    for sg in ${SG_IDS}; do
      echo "    Deleting SG ${sg}..."
      aws ec2 delete-security-group --group-id "${sg}" --region "${REGION}" 2>/dev/null || true
    done
  fi

  # ── Step 6: Delete any leftover ENIs created by the ALB controller or EKS
  echo "==> Cleaning up leftover ENIs in VPC..."
  if [ -n "${VPC_ID}" ]; then
    ENI_IDS=$(aws ec2 describe-network-interfaces \
      --region "${REGION}" \
      --filters "Name=vpc-id,Values=${VPC_ID}" \
                "Name=status,Values=available" \
      --query "NetworkInterfaces[].NetworkInterfaceId" \
      --output text 2>/dev/null || true)
    for eni in ${ENI_IDS}; do
      echo "    Deleting ENI ${eni}..."
      aws ec2 delete-network-interface --network-interface-id "${eni}" \
        --region "${REGION}" 2>/dev/null || true
    done
  fi
else
  echo "    Skipping Kubernetes cleanup (kubectl/aws not available or cluster not found)."
fi

# ── Step 7: Terraform destroy ─────────────────────────────────────────────────
echo "==> Running terraform destroy..."
if [ ! -f "${TF_DIR}/.terraform/terraform.tfstate" ]; then
  echo "    Terraform not initialized — running setup first..."
  bash scripts/setup.sh "${ENVIRONMENT}"
fi

terraform -chdir="${TF_DIR}" destroy -auto-approve -var-file=terraform.tfvars

# ── Step 8: Clean up any leftover EIPs not released by Terraform ─────────────
echo "==> Checking for leftover EIPs..."
LEFTOVER_EIPS=$(aws ec2 describe-addresses \
  --region "${REGION}" \
  --filters "Name=tag:Environment,Values=${ENVIRONMENT}" \
  --query "Addresses[?AssociationId==null].AllocationId" \
  --output text 2>/dev/null || true)
for eip in ${LEFTOVER_EIPS}; do
  echo "    Releasing EIP ${eip}..."
  aws ec2 release-address --allocation-id "${eip}" --region "${REGION}" 2>/dev/null || true
done

# ── Step 9: Clean up ECR images (so ECR repo can be deleted on next destroy) ──
echo "==> Clearing ECR repository images..."
ECR_REPO="${ENVIRONMENT}-app"
IMAGE_IDS=$(aws ecr list-images \
  --repository-name "${ECR_REPO}" \
  --region "${REGION}" \
  --query "imageIds[*]" \
  --output json 2>/dev/null || echo "[]")
if [ "${IMAGE_IDS}" != "[]" ] && [ -n "${IMAGE_IDS}" ]; then
  aws ecr batch-delete-image \
    --repository-name "${ECR_REPO}" \
    --region "${REGION}" \
    --image-ids "${IMAGE_IDS}" >/dev/null 2>/dev/null || true
fi

echo ""
echo "==> Cleanup complete for ${ENVIRONMENT}."
echo "    Verify in AWS Console: EC2 > Load Balancers, VPC > Elastic IPs"
