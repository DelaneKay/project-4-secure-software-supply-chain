data "aws_iam_policy_document" "github_ecr_publisher_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type = "Federated"
      identifiers = [
        "arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:oidc-provider/${local.github_oidc_provider}"
      ]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_provider}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.github_oidc_provider}:sub"
      values   = ["repo:DelaneKay@59389630/project-4-secure-software-supply-chain@1453914726:environment:lab4-publish"]
    }
  }
}

resource "aws_iam_role" "github_ecr_publisher" {
  name               = "project-4-ecr-publisher-role"
  assume_role_policy = data.aws_iam_policy_document.github_ecr_publisher_trust.json
}

data "aws_iam_policy_document" "github_ecr_publisher_permissions" {
  statement {
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
    ]
    resources = [local.ecr_repository_arn]
  }
}

resource "aws_iam_role_policy" "github_ecr_publisher" {
  name   = "publish-lab4-juice-shop"
  role   = aws_iam_role.github_ecr_publisher.id
  policy = data.aws_iam_policy_document.github_ecr_publisher_permissions.json
}

output "github_ecr_publisher_role_arn" {
  value = aws_iam_role.github_ecr_publisher.arn
}
