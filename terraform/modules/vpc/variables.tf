variable "cidr_block" {
  description = "CIDR block for VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "cluster_name" {
  description = "EKS cluster name"
  type        = string
}

variable "environment" {
  description = "Environment name"
  type        = string
}

variable "public_subnet_cidrs" {
  description = "Public subnet CIDRs by AZ"
  type = map(object({
    cidr = string
    az   = string
  }))
}

variable "private_subnet_cidrs" {
  description = "Private subnet CIDRs by AZ"
  type = map(object({
    cidr = string
    az   = string
  }))
}

variable "eks_node_security_group_id" {
  description = "Security group ID of the EKS node group (auto-created)"
  type        = string
  default     = ""
}