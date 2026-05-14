# FinOps Guide

Cost visibility, optimization strategies, and spend governance for this EKS project.

---

## Estimated Monthly Cost by Environment

All estimates are for `us-east-1`. Actual costs vary with traffic, data transfer, and spot availability.

### Dev Environment

| Service | Configuration | Est. Cost/month |
|---------|--------------|-----------------|
| EKS Control Plane | 1 cluster | $73 |
| EC2 Worker Nodes | 1–5 × t3.medium SPOT (~70% discount) | $5–25 |
| NAT Gateways | 2 × NAT GW + data processing | $65–90 |
| RDS Aurora Serverless v2 | 0.5–8 ACU, scales to near-zero | $5–40 |
| ALB | 1 ALB + LCU charges | $18–25 |
| ECR | Storage + data transfer | $1–3 |
| CloudWatch | Logs, alarms, dashboard | $3–8 |
| S3 + DynamoDB | Terraform state | < $1 |
| **Total** | | **~$170–265/month** |

> The EKS control plane ($73/month) is the largest fixed cost — it runs 24/7 regardless of workload.

### Stage Environment

| Service | Configuration | Est. Cost/month |
|---------|--------------|-----------------|
| EKS Control Plane | 1 cluster | $73 |
| EC2 Worker Nodes | 1–10 × t3.medium SPOT | $10–50 |
| NAT Gateways | 2 × NAT GW | $65–90 |
| RDS Aurora Serverless v2 | 1–16 ACU | $20–100 |
| ALB | 1 ALB | $18–30 |
| CloudWatch | Logs, alarms | $5–12 |
| **Total** | | **~$190–355/month** |

### Prod Environment

| Service | Configuration | Est. Cost/month |
|---------|--------------|-----------------|
| EKS Control Plane | 1 cluster | $73 |
| EC2 Worker Nodes | 2–20 × t3.large ON-DEMAND | $120–600 |
| NAT Gateways | 2 × NAT GW | $65–90 |
| RDS Aurora Serverless v2 | 2–64 ACU | $80–500 |
| ALB | 1 ALB + LCU | $25–80 |
| CloudWatch | Logs, alarms, dashboard | $10–25 |
| **Total** | | **~$375–1,370/month** |

> Use the [AWS Pricing Calculator](https://calculator.aws) for precise estimates based on your actual traffic patterns.

---

## Cost Optimizations Already in Place

### 1. SPOT Instances for EKS Nodes (dev/stage)
```hcl
capacity_type  = "SPOT"
instance_types = ["t3.medium"]
```
SPOT instances save **60–70%** vs On-Demand for dev and stage workloads. Interruptions are handled by the rolling update strategy and HPA.

### 2. Aurora Serverless v2 — Scales to Near-Zero
```hcl
min_capacity = 0.5   # dev: ~$0.06/hour when idle
max_capacity = 8
```
Aurora Serverless v2 scales down to 0.5 ACU when idle, costing ~$1.50/day vs ~$5–8/day for a fixed `db.r6g.large` instance. For dev environments with intermittent use, this is a significant saving.

### 3. ECR Lifecycle Policy — Limits Storage Costs
```hcl
countNumber = 30   # retain last 30 images only
```
Prevents unbounded ECR storage growth. Each image is typically 200–400 MB; retaining 30 caps storage at ~6–12 GB (~$0.60–1.20/month).

### 4. Single NAT Gateway Option (dev)
Currently 2 NAT Gateways are deployed (one per AZ) for high availability. For dev, this can be reduced to 1:

```hcl
# In terraform/modules/vpc/main.tf — change for_each to single AZ
# Saves ~$32/month in NAT Gateway hourly charges
```
> Not implemented by default to keep dev/prod parity. Apply manually for cost-sensitive dev environments.

### 5. HPA Prevents Over-Provisioning
```yaml
minReplicas: 1   # dev
maxReplicas: 20
```
Pods scale down to 1 replica in dev when idle, reducing CPU/memory pressure on nodes and allowing the node group to scale down.

---

## Cost Optimization Recommendations

### Immediate Wins (Low Effort)

#### Stop Dev/Stage When Not in Use
The biggest saving for non-production environments is simply destroying them outside business hours.

```bash
# End of day — destroy dev (saves ~$170–265/month if done daily)
make clean ENV=dev

# Morning — redeploy (~20 min)
make deploy ENV=dev
```

Or scale EKS nodes to zero overnight (keeps cluster alive, stops EC2 charges):
```bash
# Scale down nodes (saves ~$5–25/month in EC2, but NAT GW still runs)
aws eks update-nodegroup-config \
  --cluster-name dev-eks-cluster \
  --nodegroup-name dev-eks-cluster-node-group \
  --scaling-config minSize=0,maxSize=5,desiredSize=0 \
  --region us-east-1

# Scale back up
aws eks update-nodegroup-config \
  --cluster-name dev-eks-cluster \
  --nodegroup-name dev-eks-cluster-node-group \
  --scaling-config minSize=1,maxSize=5,desiredSize=1 \
  --region us-east-1
```

#### Use a Single NAT Gateway in Dev
Change `vpc/main.tf` to deploy only one NAT Gateway in dev. Saves ~$32/month.

```hcl
# In environments/dev/main.tf, override public_subnet_cidrs to single AZ
# for NAT gateway creation, while keeping both AZs for subnets
```

### Medium-Term Improvements

#### Enable Savings Plans for Prod
For prod workloads running 24/7, Compute Savings Plans provide **up to 66% discount** on EC2 and Fargate:
- 1-year no-upfront Compute Savings Plan: ~40% savings
- 3-year no-upfront Compute Savings Plan: ~60% savings

Commit only after observing actual prod usage for 2–4 weeks.

#### Right-Size RDS for Stage
Stage currently allows up to 16 ACU. If load tests show peak usage under 4 ACU, reduce:
```hcl
# terraform/environments/stage/main.tf
max_capacity = 4   # was 16 — saves up to $60/month at peak
```

#### Switch Prod to Graviton Instances
`t3.large` → `t4g.large` (Graviton2) saves ~20% with same or better performance:
```hcl
instance_types = ["t4g.large"]   # ~20% cheaper than t3.large
```
Requires verifying the application runs correctly on ARM64 (Python/FastAPI does).

#### Use SPOT for Prod with On-Demand Fallback
Mixed instance policy with SPOT + On-Demand base:
```hcl
# In eks/main.tf node group
capacity_type  = "SPOT"
instance_types = ["t3.large", "t3.xlarge", "m5.large", "m5.xlarge"]
```
Diversifying instance types reduces SPOT interruption risk. Add a small On-Demand node group (min=1) as a stable base for critical system pods.

### Long-Term Architecture Changes

#### Replace NAT Gateways with VPC Endpoints
NAT Gateway data processing charges ($0.045/GB) add up with high ECR pull traffic. VPC Endpoints for ECR, S3, and SSM eliminate this cost:

| Endpoint | Saves |
|----------|-------|
| `com.amazonaws.us-east-1.ecr.api` | ECR API calls via NAT |
| `com.amazonaws.us-east-1.ecr.dkr` | Docker image pulls via NAT |
| `com.amazonaws.us-east-1.s3` (Gateway) | Free — S3 traffic |
| `com.amazonaws.us-east-1.ssm` | SSM parameter reads via NAT |

Interface endpoints cost ~$7.30/month each but pay for themselves at >160 GB/month of NAT data.

#### Consider AWS Fargate for Dev
Fargate eliminates the EKS node group entirely — no EC2 instances, no NAT Gateway idle cost for nodes. Pay only per pod CPU/memory second:
- No node management overhead
- No SPOT interruption risk
- Higher per-unit cost than SPOT EC2, but zero idle cost

Suitable for dev where pods run intermittently.

---

## Cost Monitoring

### Set Up AWS Budgets (Recommended)

```bash
# Create a monthly budget alert at $300 for dev
aws budgets create-budget \
  --account-id $(aws sts get-caller-identity --query Account --output text) \
  --budget '{
    "BudgetName": "dev-eks-monthly",
    "BudgetLimit": {"Amount": "300", "Unit": "USD"},
    "TimeUnit": "MONTHLY",
    "BudgetType": "COST",
    "CostFilters": {"TagKeyValue": ["user:Environment$dev"]}
  }' \
  --notifications-with-subscribers '[{
    "Notification": {
      "NotificationType": "ACTUAL",
      "ComparisonOperator": "GREATER_THAN",
      "Threshold": 80,
      "ThresholdType": "PERCENTAGE"
    },
    "Subscribers": [{"SubscriptionType": "EMAIL", "Address": "your@email.com"}]
  }]'
```

### Enable Cost Allocation Tags

Tag all resources consistently so costs are visible per environment in Cost Explorer:

```hcl
# Already applied in all Terraform resources:
tags = {
  Environment = var.environment   # dev / stage / prod
  Name        = "..."
}
```

Activate these tags in AWS Console → Billing → Cost Allocation Tags → activate `Environment`.

### CloudWatch Cost Alarm

```bash
# Alert when estimated charges exceed $200
aws cloudwatch put-metric-alarm \
  --alarm-name "dev-cost-alert" \
  --alarm-description "Monthly estimated charges exceed $200" \
  --metric-name EstimatedCharges \
  --namespace AWS/Billing \
  --statistic Maximum \
  --period 86400 \
  --threshold 200 \
  --comparison-operator GreaterThanThreshold \
  --dimensions Name=Currency,Value=USD \
  --evaluation-periods 1 \
  --alarm-actions arn:aws:sns:us-east-1:<account-id>:<sns-topic>
```

### View Current Spend

```bash
# Last 30 days by service
aws ce get-cost-and-usage \
  --time-period Start=$(date -d '30 days ago' +%Y-%m-%d),End=$(date +%Y-%m-%d) \
  --granularity MONTHLY \
  --metrics BlendedCost \
  --group-by Type=DIMENSION,Key=SERVICE \
  --query "ResultsByTime[0].Groups[*].{Service:Keys[0],Cost:Metrics.BlendedCost.Amount}" \
  --output table

# Last 30 days by environment tag
aws ce get-cost-and-usage \
  --time-period Start=$(date -d '30 days ago' +%Y-%m-%d),End=$(date +%Y-%m-%d) \
  --granularity MONTHLY \
  --metrics BlendedCost \
  --group-by Type=TAG,Key=Environment \
  --output table
```

---

## Cost vs. Reliability Trade-offs by Environment

| Decision | Dev | Stage | Prod |
|----------|-----|-------|------|
| EKS node capacity type | SPOT | SPOT | ON-DEMAND + SPOT mix |
| NAT Gateways | 1 (recommended) | 2 | 2 |
| RDS min ACU | 0.5 | 1 | 2 |
| RDS deletion protection | No | No | Yes |
| Multi-AZ nodes | No (1 AZ ok) | Yes | Yes |
| Backup retention | 7 days | 14 days | 35 days |
| Destroy when idle | Yes | Optional | Never |

---

## Quick Reference: Biggest Cost Levers

| Action | Monthly Saving | Effort |
|--------|---------------|--------|
| Destroy dev when not in use | $170–265 | Low |
| Single NAT GW in dev | ~$32 | Low |
| SPOT instances (already done) | $60–150 | Done |
| Aurora Serverless v2 (already done) | $40–100 vs fixed RDS | Done |
| Savings Plans for prod | 40–60% of EC2 cost | Medium |
| Graviton instances in prod | ~20% of EC2 cost | Medium |
| VPC Endpoints (replace NAT for ECR/S3) | $10–50 | Medium |
