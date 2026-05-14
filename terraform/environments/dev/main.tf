terraform {
  required_version = ">= 1.5"

  backend "local" {
    path = "terraform.tfstate"
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
    http = {
      source  = "hashicorp/http"
      version = "~> 3.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

provider "kubernetes" {
  host                   = module.eks.cluster_endpoint
  cluster_ca_certificate = base64decode(module.eks.cluster_certificate_authority)
  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = ["eks", "get-token", "--cluster-name", module.eks.cluster_name, "--region", var.aws_region]
  }
}

module "state_backend" {
  source = "../modules/state-backend"

  bucket_name = "${var.environment}-terraform-state-${data.aws_caller_identity.current.account_id}"
  table_name  = "${var.environment}-terraform-locks"
  environment = var.environment
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 2)
}

data "aws_availability_zones" "available" {}
data "aws_caller_identity" "current" {}

# Auto-detect caller's public IP for EKS endpoint access
data "http" "my_ip" {
  url = "https://checkip.amazonaws.com"
}

module "vpc" {
  source = "../modules/vpc"

  environment          = var.environment
  cluster_name         = var.cluster_name
  cidr_block           = "10.10.0.0/16"
  public_subnet_cidrs  = {
    az1 = { cidr = "10.10.1.0/24", az = local.azs[0] }
    az2 = { cidr = "10.10.2.0/24", az = local.azs[1] }
  }
  private_subnet_cidrs = {
    az1 = { cidr = "10.10.101.0/24", az = local.azs[0] }
    az2 = { cidr = "10.10.102.0/24", az = local.azs[1] }
  }
}

module "ecr" {
  source      = "../modules/ecr"
  environment = var.environment
}

module "eks" {
  source = "../modules/eks"

  cluster_name                = var.cluster_name
  kubernetes_version          = "1.30"
  environment                 = var.environment
  private_subnet_ids          = module.vpc.private_subnet_ids
  eks_nodes_security_group_id = module.vpc.eks_nodes_security_group_id
  desired_capacity            = 1
  max_capacity                = 5
  min_capacity                = 1
  instance_types              = ["t3.medium"]
  capacity_type               = "SPOT"
  enable_karpenter            = false
  public_access_cidrs         = ["${trimspace(data.http.my_ip.response_body)}/32"]
}

module "rds" {
  source = "../modules/rds"

  environment             = var.environment
  database_name           = var.database_name
  master_username         = var.db_username
  master_password         = var.db_password
  private_subnet_ids      = module.vpc.private_subnet_ids
  rds_security_group_id   = module.vpc.rds_security_group_id
  backup_retention_period = 7
  instance_class          = "db.serverless"
  max_capacity            = 8
  min_capacity            = 0.5
}

# Allow EKS nodes to access RDS on port 5432
resource "aws_security_group_rule" "rds_from_nodes" {
  type                     = "ingress"
  from_port                = 5432
  to_port                  = 5432
  protocol                 = "tcp"
  security_group_id        = module.vpc.rds_security_group_id
  source_security_group_id = module.vpc.eks_nodes_security_group_id
  description              = "Allow EKS nodes SG to access RDS"
}

# Allow EKS cluster-managed SG to access RDS (EKS assigns its own SG to nodes)
resource "aws_security_group_rule" "rds_from_eks_cluster_sg" {
  type                     = "ingress"
  from_port                = 5432
  to_port                  = 5432
  protocol                 = "tcp"
  security_group_id        = module.vpc.rds_security_group_id
  source_security_group_id = module.eks.cluster_security_group_id
  description              = "Allow EKS cluster SG to access RDS"
}

# ALB security group — created by Terraform so deploy script can reference it
resource "aws_security_group" "alb" {
  name        = "${var.environment}-alb-sg"
  description = "ALB security group"
  vpc_id      = module.vpc.vpc_id

  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name        = "${var.environment}-alb-sg"
    Environment = var.environment
  }
}

# Allow ALB to reach pods on port 8000 (EKS-managed cluster SG is what nodes actually use)
resource "aws_security_group_rule" "nodes_from_alb" {
  type                     = "ingress"
  from_port                = 8000
  to_port                  = 8000
  protocol                 = "tcp"
  security_group_id        = module.eks.cluster_security_group_id
  source_security_group_id = aws_security_group.alb.id
  description              = "Allow ALB to reach pods"
}

# IRSA role for AWS Load Balancer Controller
resource "aws_iam_role" "alb_controller" {
  name = "${var.cluster_name}-alb-controller"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Federated = module.eks.oidc_provider_arn
      }
      Action = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${module.eks.oidc_provider}:sub" = "system:serviceaccount:kube-system:aws-load-balancer-controller"
          "${module.eks.oidc_provider}:aud" = "sts.amazonaws.com"
        }
      }
    }]
  })
}

data "http" "alb_policy" {
  url = "https://raw.githubusercontent.com/kubernetes-sigs/aws-load-balancer-controller/main/docs/install/iam_policy.json"
}

resource "aws_iam_policy" "alb_controller" {
  name   = "${var.cluster_name}-alb-controller"
  policy = data.http.alb_policy.response_body
}

resource "aws_iam_role_policy_attachment" "alb_controller" {
  role       = aws_iam_role.alb_controller.name
  policy_arn = aws_iam_policy.alb_controller.arn
}

# Grant IAM users cluster-admin access via aws-auth configmap
resource "kubernetes_config_map_v1_data" "aws_auth" {
  metadata {
    name      = "aws-auth"
    namespace = "kube-system"
  }

  data = {
    mapRoles = yamlencode([
      {
        rolearn  = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${var.cluster_name}-node-group-role"
        username = "system:node:{{EC2PrivateDNSName}}"
        groups   = ["system:bootstrappers", "system:nodes"]
      }
    ])
    mapUsers = yamlencode([
      for u in var.admin_iam_users : {
        userarn  = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:user/${u}"
        username = u
        groups   = ["system:masters"]
      }
    ])
  }

  force = true

  depends_on = [module.eks]
}

module "observability" {
  source = "../modules/observability"

  environment            = var.environment
  cluster_name           = var.cluster_name
  aws_region             = var.aws_region
  rds_cluster_identifier = "${var.environment}-postgres"
  sns_topic_arn          = ""
}

resource "aws_ssm_parameter" "database_password" {
  name  = "/${var.environment}/database-password"
  type  = "SecureString"
  value = var.db_password
}

resource "aws_ssm_parameter" "database_url" {
  name  = "/${var.environment}/database-url"
  type  = "String"
  value = module.rds.cluster_endpoint
}

resource "aws_ssm_parameter" "database_name" {
  name  = "/${var.environment}/database-name"
  type  = "String"
  value = module.rds.database_name
}

resource "aws_ssm_parameter" "database_user" {
  name  = "/${var.environment}/database-user"
  type  = "String"
  value = module.rds.master_username
}

resource "aws_ssm_parameter" "ecr_url" {
  name  = "/${var.environment}/ecr-url"
  type  = "String"
  value = module.ecr.repository_url
}

# IRSA role for app to access SSM parameters
resource "aws_iam_role" "app_irsa" {
  name = "${var.cluster_name}-app-irsa"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Federated = module.eks.oidc_provider_arn
      }
      Action = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${module.eks.oidc_provider}:sub" = "system:serviceaccount:app:app-serviceaccount"
          "${module.eks.oidc_provider}:aud" = "sts.amazonaws.com"
        }
      }
    }]
  })
}

resource "aws_iam_policy" "app_ssm_access" {
  name = "${var.cluster_name}-app-ssm-access"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "ssm:GetParameter",
          "ssm:GetParameters"
        ]
        Resource = [
          "arn:aws:ssm:${var.aws_region}:${data.aws_caller_identity.current.account_id}:parameter/${var.environment}/database-url",
          "arn:aws:ssm:${var.aws_region}:${data.aws_caller_identity.current.account_id}:parameter/${var.environment}/database-password",
          "arn:aws:ssm:${var.aws_region}:${data.aws_caller_identity.current.account_id}:parameter/${var.environment}/database-name",
          "arn:aws:ssm:${var.aws_region}:${data.aws_caller_identity.current.account_id}:parameter/${var.environment}/database-user"
        ]
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "app_irsa_ssm" {
  role       = aws_iam_role.app_irsa.name
  policy_arn = aws_iam_policy.app_ssm_access.arn
}