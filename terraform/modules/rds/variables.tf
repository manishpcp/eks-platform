variable "environment" {
  description = "Environment name"
  type        = string
}

variable "database_name" {
  description = "Database name"
  type        = string
  default     = "appdb"
}

variable "master_username" {
  description = "Master username"
  type        = string
  default     = "dbadmin"
}

variable "master_password" {
  description = "Master password"
  type        = string
  sensitive   = true
}

variable "engine_version" {
  description = "Aurora PostgreSQL version"
  type        = string
  default     = "15.17"
}

variable "instance_class" {
  description = "Instance class for Aurora Serverless v2 instances"
  type        = string
  default     = "db.serverless"
}

variable "private_subnet_ids" {
  description = "Private subnet IDs"
  type        = list(string)
}

variable "rds_security_group_id" {
  description = "Security group ID for RDS"
  type        = string
}

variable "availability_zones" {
  description = "Availability zones (unused — Aurora manages AZ placement automatically)"
  type        = list(string)
  default     = []
}

variable "backup_retention_period" {
  description = "Backup retention period in days"
  type        = number
  default     = 7
}

variable "max_capacity" {
  description = "Maximum ACU for Aurora Serverless v2"
  type        = number
  default     = 16
}

variable "min_capacity" {
  description = "Minimum ACU for Aurora Serverless v2"
  type        = number
  default     = 0.5
}