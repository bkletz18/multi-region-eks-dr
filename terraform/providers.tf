provider "aws" {
  alias  = "east"
  region = "us-east-1"
  default_tags {
    tags = { Project = "k8s-dr", ManagedBy = "terraform" }
  }
}

provider "aws" {
  alias  = "west"
  region = "us-west-2"
  default_tags {
    tags = { Project = "k8s-dr", ManagedBy = "terraform" }
  }
}