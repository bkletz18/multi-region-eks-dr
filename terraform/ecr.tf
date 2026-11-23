data "aws_caller_identity" "current" {
  provider = aws.east
}

resource "aws_ecr_repository" "workorders" {
  provider             = aws.east
  name                 = "workorders"
  image_tag_mutability = "IMMUTABLE" # a tag always means the same image
  force_delete         = true        # dev: allow destroy with images inside

  image_scanning_configuration {
    scan_on_push = true # scan every pushed image for known vulnerabilities
  }
}

# Copy every image pushed in us-east-1 to us-west-2.
# ECR creates the us-west-2 repo itself, so Terraform doesn't manage it; after
# destroy: aws ecr delete-repository --repository-name workorders --region us-west-2 --force
resource "aws_ecr_replication_configuration" "to_west" {
  provider = aws.east
  replication_configuration {
    rule {
      destination {
        region      = "us-west-2"
        registry_id = data.aws_caller_identity.current.account_id
      }
    }
  }
}
