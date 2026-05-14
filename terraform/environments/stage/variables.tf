variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "us-west-2"
}

variable "environment" {
  description = "Environment name"
  type        = string
  default     = "stage"
}

variable "cluster_name" {
  description = "EKS cluster name"
  type        = string
  default     = "stage-eks-cluster"
}

variable "database_name" {
  description = "Database name"
  type        = string
  default     = "appdb"
}

variable "db_username" {
  description = "Database username"
  type        = string
  default     = "dbadmin"
}

variable "db_password" {
  description = "Database password"
  type        = string
  sensitive   = true
}

variable "admin_iam_users" {
  description = "IAM usernames to grant EKS cluster-admin access"
  type        = list(string)
  default     = []
}