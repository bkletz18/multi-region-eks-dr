variable "name" {
  description = "Cluster name"
  type        = string
}

variable "kubernetes_version" {
  description = "EKS Kubernetes version"
  type        = string
}

variable "subnet_ids" {
  description = "Subnets for the control plane network interfaces and the nodes"
  type        = list(string)
}

variable "admin_cidrs" {
  description = "IP ranges allowed to reach the public Kubernetes API"
  type        = list(string)
}

variable "node_instance_types" {
  description = "EC2 instance types for the node group"
  type        = list(string)
  default     = ["t3.medium"]
}
