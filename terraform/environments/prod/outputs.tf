output "vpc_id" {
  value = module.vpc.vpc_id
}

output "eks_cluster_name" {
  value = module.eks.cluster_name
}

output "eks_cluster_endpoint" {
  value = module.eks.cluster_endpoint
}

output "eks_cluster_certificate_authority" {
  value = module.eks.cluster_certificate_authority
}

output "ecr_repository_url" {
  value = module.ecr.repository_url
}

output "rds_cluster_endpoint" {
  value = module.rds.cluster_endpoint
}

output "app_irsa_role_arn" {
  value = aws_iam_role.app_irsa.arn
}