variable "kubernetes_version" {
  description = "EKS Kubernetes version"
  type        = string
}

variable "admin_cidr" {
  description = "Admin public IP with /32, the only source allowed to reach the public Kubernetes API"
  type        = string
  sensitive   = true
}

# Created by Kubernetes (Service type LoadBalancer), not Terraform, so passed in
variable "lb_dns_east" {
  description = "DNS name of the us-east-1 api-public NLB"
  type        = string
}

variable "lb_dns_west" {
  description = "DNS name of the us-west-2 api-public NLB"
  type        = string
}

variable "dr_zone" {
  description = "Public hosted zone for the failover record"
  type        = string
}
