terraform {
  required_version = ">= 1.5"

  backend "s3" {
    bucket         = "prod-terraform-state"
    key            = "terraform.tfstate"
    region         = "us-west-2"
    dynamodb_table = "prod-terraform-locks"
    encrypt        = true
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

module "state_backend" {
  source = "../modules/state-backend"

  bucket_name = "prod-terraform-state"
  table_name  = "prod-terraform-locks"
  environment = var.environment
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 2)
}

data "aws_availability_zones" "available" {}

data "aws_caller_identity" "current" {}

module "vpc" {
  source = "../modules/vpc"

  environment         = var.environment
  cluster_name        = var.cluster_name
  cidr_block          = "10.30.0.0/16"
  public_subnet_cidrs = {
    az1 = { cidr = "10.30.1.0/24", az = local.azs[0] }
    az2 = { cidr = "10.30.2.0/24", az = local.azs[1] }
  }
  private_subnet_cidrs = {
    az1 = { cidr = "10.30.101.0/24", az = local.azs[0] }
    az2 = { cidr = "10.30.102.0/24", az = local.azs[1] }
  }
}

module "ecr" {
  source = "../modules/ecr"

  environment = var.environment
}

module "eks" {
  source = "../modules/eks"

  cluster_name                 = var.cluster_name
  kubernetes_version           = "1.30"
  environment                  = var.environment
  private_subnet_ids           = module.vpc.private_subnet_ids
  eks_nodes_security_group_id  = module.vpc.eks_nodes_security_group_id
  desired_capacity             = 3
  max_capacity                 = 20
  min_capacity                 = 2
  instance_types               = ["t3.medium", "t3a.medium"]
  capacity_type                = "SPOT"
  enable_karpenter             = true
  public_access_cidrs          = ["10.0.0.0/8"]
}

module "rds" {
  source = "../modules/rds"

  environment           = var.environment
  database_name         = var.database_name
  master_username       = var.db_username
  master_password       = var.db_password
  private_subnet_ids    = module.vpc.private_subnet_ids
  rds_security_group_id = module.vpc.rds_security_group_id
  backup_retention_period = 35
  instance_class        = "db.r6g.large"
  max_capacity          = 64
  min_capacity          = 2
}

module "observability" {
  source = "../modules/observability"

  environment            = var.environment
  cluster_name           = var.cluster_name
  aws_region             = var.aws_region
  rds_cluster_identifier = "${var.environment}-postgres"
  sns_topic_arn          = ""
}

resource "aws_ssm_parameter" "database_url" {
  name  = "/${var.environment}/database-url"
  type  = "String"
  value = module.rds.cluster_endpoint
}

resource "aws_ssm_parameter" "database_password" {
  name  = "/${var.environment}/database-password"
  type  = "SecureString"
  value = var.db_password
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