/**
 * GitHub Actions access to AWS via OIDC.
 *
 * Replaces the static access key of the github-actions IAM user that used to
 * sit in repository secrets. OIDC hands out temporary credentials scoped to a
 * single job — nothing to leak and nothing to rotate.
 *
 * The workflow reads the role ARN from the AWS_ROLE_ARN repository variable
 * (GitHub -> Settings -> Secrets and variables -> Actions -> Variables).
 *
 * IAM is free, so this file has no effect on the bill.
 */

/**
 * The repository moved from iag2009 to ailves2009 in December 2026 (recreated,
 * the old one deleted). New repositories get an immutable `sub` claim that pins
 * the numeric owner and repository IDs:
 *   repo:<owner>@<owner_id>/<name>@<repo_id>:ref:refs/heads/<branch>
 * A repository deleted and recreated under the same name gets a new ID, so it
 * cannot reuse this role. Check the format with
 *   gh api repos/<owner>/<name>/actions/oidc/customization/sub
 */
variable "github_repositories" {
  description = "GitHub repositories allowed to assume the deployment role, as owner@owner_id/name@repo_id"
  type        = list(string)
  default = [
    "ailves2009@179956794/aws-cloud-resume-ailves@1484884235",
  ]
}

variable "github_deploy_branches" {
  description = "Branches of var.github_repositories allowed to assume the deployment role"
  type        = list(string)
  default     = ["master"]
}

resource "aws_iam_openid_connect_provider" "github" {
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1"]
}

data "aws_iam_policy_document" "github_actions_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Without this condition ANY repository on GitHub could assume the role.
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values = flatten([
        for r in var.github_repositories : [
          for b in var.github_deploy_branches : "repo:${r}:ref:refs/heads/${b}"
        ]
      ])
    }
  }
}

resource "aws_iam_role" "github_actions" {
  name               = "github-actions-${var.project_long}"
  description        = "Deployment role assumed by GitHub Actions via OIDC"
  assume_role_policy = data.aws_iam_policy_document.github_actions_assume.json
}

data "aws_iam_policy_document" "github_actions_deploy" {
  # Exactly what the pipeline needs: sync the site into the bucket.
  statement {
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = [module.s3_bucket.s3_bucket_arn]
  }

  statement {
    effect = "Allow"
    actions = [
      "s3:PutObject",
      "s3:DeleteObject",
      "s3:GetObject",
    ]
    resources = ["${module.s3_bucket.s3_bucket_arn}/*"]
  }

  # ... and invalidate CloudFront, otherwise changes take up to a day to show.
  statement {
    effect = "Allow"
    actions = [
      "cloudfront:CreateInvalidation",
      "cloudfront:GetInvalidation",
    ]
    resources = [aws_cloudfront_distribution.this.arn]
  }
}

resource "aws_iam_role_policy" "github_actions_deploy" {
  name   = "deploy-website"
  role   = aws_iam_role.github_actions.id
  policy = data.aws_iam_policy_document.github_actions_deploy.json
}

output "github_actions_role_arn" {
  description = "Value for the AWS_ROLE_ARN repository variable in GitHub Actions"
  value       = aws_iam_role.github_actions.arn
}
