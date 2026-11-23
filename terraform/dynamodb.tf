resource "aws_dynamodb_table" "orders" {
  provider     = aws.east
  name         = "workorders"
  billing_mode = "PAY_PER_REQUEST" # pay per request, no capacity to manage
  hash_key     = "id"

  attribute {
    name = "id"
    type = "S"
  }

  # Global tables replicate through DynamoDB Streams
  stream_enabled   = true
  stream_view_type = "NEW_AND_OLD_IMAGES"

  point_in_time_recovery {
    enabled = true # restore to any second in the last 35 days
  }

  replica {
    region_name            = "us-west-2"
    point_in_time_recovery = true
  }
}

# WHO: only EKS Pod Identity can assume this role
data "aws_iam_policy_document" "pod_identity_assume" {
  provider = aws.east # the root has no default aws provider, only east/west aliases
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession"]
    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "workorders_api" {
  provider           = aws.east # IAM is global; one role serves both clusters
  name               = "k8s-dr-workorders-api"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_assume.json
}

# WHAT: read and write work orders, in both regions' copies of the table
data "aws_iam_policy_document" "workorders_api" {
  provider = aws.east
  statement {
    actions = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:Query", "dynamodb:Scan"]
    resources = concat(
      [aws_dynamodb_table.orders.arn],
      # Each region's pods use their local copy, so the role needs every replica's ARN too
      [for r in aws_dynamodb_table.orders.replica : r.arn],
    )
  }
}

resource "aws_iam_role_policy" "workorders_api" {
  provider = aws.east
  name     = "dynamodb-orders"
  role     = aws_iam_role.workorders_api.id
  policy   = data.aws_iam_policy_document.workorders_api.json
}

# Connect the workorders-api ServiceAccount to the role, in each cluster
resource "aws_eks_pod_identity_association" "east" {
  provider        = aws.east
  cluster_name    = module.eks_east.cluster_name
  namespace       = "workorders"
  service_account = "workorders-api"
  role_arn        = aws_iam_role.workorders_api.arn
}

# Same role for the west cluster; the association is created through that cluster's regional API
resource "aws_eks_pod_identity_association" "west" {
  provider        = aws.west
  cluster_name    = module.eks_west.cluster_name
  namespace       = "workorders"
  service_account = "workorders-api"
  role_arn        = aws_iam_role.workorders_api.arn
}
