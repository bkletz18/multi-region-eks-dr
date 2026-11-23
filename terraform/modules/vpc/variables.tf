variable "name_prefix" {
  description = "Prefix for resource names"
  type        = string
}

variable "vpc_cidr" {
  description = "IP range for the VPC"
  type        = string
}

variable "azs" {
  description = "List of availability zones"
  type        = list(string)
}

variable "public_subnet_tags" {
  description = "Extra tags for public subnets, e.g. for Kubernetes load balancers"
  type        = map(string)
  default     = {}
}
