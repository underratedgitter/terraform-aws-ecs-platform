# ---------------------------------------------------------------------------
# Deploy roles
#
# One role per environment, assumable only by a workflow job that declares that
# GitHub environment. The environment is what carries the manual approval for
# prod, so the approval gate and the AWS permission cannot be separated: a job
# that skips the environment gets a token that no role trusts.
#
# Each role can push to its own ECR repository and update its own ECS service.
# It cannot create or change infrastructure; that stays with Terraform.
# ---------------------------------------------------------------------------

locals {
  deploy_roles = local.create_ci ? toset(var.deploy_environments) : toset([])
}

data "aws_iam_policy_document" "deploy_assume" {
  for_each = local.deploy_roles

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Exact match, no wildcard: the subject of a job that uses a GitHub
    # environment is repo:<owner>/<repo>:environment:<name>.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${var.github_repository}:environment:${each.key}"]
    }
  }
}

data "aws_iam_policy_document" "deploy" {
  for_each = local.deploy_roles

  statement {
    sid       = "EcrAuth"
    effect    = "Allow"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"] # account-level, cannot be scoped
  }

  statement {
    sid    = "PushThisRepository"
    effect = "Allow"

    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
      "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
    ]

    resources = ["arn:aws:ecr:${var.region}:${data.aws_caller_identity.current.account_id}:repository/${var.project}-${each.key}"]
  }

  # Task definition actions do not support resource-level permissions.
  statement {
    sid       = "TaskDefinitions"
    effect    = "Allow"
    actions   = ["ecs:RegisterTaskDefinition", "ecs:DescribeTaskDefinition"]
    resources = ["*"]
  }

  statement {
    sid       = "UpdateThisService"
    effect    = "Allow"
    actions   = ["ecs:UpdateService", "ecs:DescribeServices"]
    resources = ["arn:aws:ecs:${var.region}:${data.aws_caller_identity.current.account_id}:service/${var.project}-${each.key}/${var.project}-${each.key}"]
  }

  # A new task definition revision names the roles the task runs as. PassRole is
  # limited to this environment's two roles, and only to ECS tasks.
  statement {
    sid     = "PassTaskRoles"
    effect  = "Allow"
    actions = ["iam:PassRole"]

    resources = [
      "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${var.project}-${each.key}-execution",
      "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${var.project}-${each.key}-task",
    ]

    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "deploy" {
  for_each = local.deploy_roles

  name                 = "${var.project}-deploy-${each.key}"
  description          = "Assumed by GitHub Actions to push an image and update the ${each.key} service. Cannot change infrastructure."
  assume_role_policy   = data.aws_iam_policy_document.deploy_assume[each.key].json
  max_session_duration = 3600
}

resource "aws_iam_role_policy" "deploy" {
  for_each = local.deploy_roles

  name   = "push-and-deploy"
  role   = aws_iam_role.deploy[each.key].id
  policy = data.aws_iam_policy_document.deploy[each.key].json
}
