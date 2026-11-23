variable "kubernetes_version" {
  description = "EKS Kubernetes version"
  type        = string
}

variable "admin_cidr" {
  description = "Your public IP with /32, allowed to reach the Kubernetes API"
  type        = string
  sensitive   = true
}
