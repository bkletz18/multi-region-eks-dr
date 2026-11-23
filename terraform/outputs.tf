output "east_cluster_name" {
  value = module.eks_east.cluster_name
}

output "west_cluster_name" {
  value = module.eks_west.cluster_name
}

output "ecr_repository_url" {
  value = aws_ecr_repository.workorders.repository_url
}
