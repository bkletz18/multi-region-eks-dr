terraform {
  required_version = ">= 1.10"

  # No backend here: a module's state lives in the root's backend (see ../../versions.tf)
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}
