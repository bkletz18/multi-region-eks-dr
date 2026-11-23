# ---------------- us-east-1 (primary) ----------------
data "aws_availability_zones" "east" {
  provider = aws.east
  state    = "available"
}

module "vpc_east" {
  source    = "./modules/vpc"
  providers = { aws = aws.east } # this module uses the us-east-1 provider

  name_prefix = "k8s-dr-east"
  vpc_cidr    = "10.10.0.0/16"
  azs         = slice(data.aws_availability_zones.east.names, 0, 2)
  public_subnet_tags = {
    "kubernetes.io/role/elb" = "1" # AWS load balancers may use these subnets
  }
}

module "eks_east" {
  source    = "./modules/eks"
  providers = { aws = aws.east }

  name               = "k8s-dr-east"
  kubernetes_version = var.kubernetes_version
  subnet_ids         = module.vpc_east.public_subnet_ids
  admin_cidrs        = [var.admin_cidr]
}

# ---------------- us-west-2 (DR) ----------------
data "aws_availability_zones" "west" {
  provider = aws.west
  state    = "available"
}

module "vpc_west" {
  source    = "./modules/vpc"
  providers = { aws = aws.west } # this module uses the us-west-2 provider

  name_prefix = "k8s-dr-west"
  vpc_cidr    = "10.20.0.0/16"
  azs         = slice(data.aws_availability_zones.west.names, 0, 2)
  public_subnet_tags = {
    "kubernetes.io/role/elb" = "1"
  }
}

module "eks_west" {
  source    = "./modules/eks"
  providers = { aws = aws.west }

  name               = "k8s-dr-west"
  kubernetes_version = var.kubernetes_version
  subnet_ids         = module.vpc_west.public_subnet_ids
  admin_cidrs        = [var.admin_cidr]
}
