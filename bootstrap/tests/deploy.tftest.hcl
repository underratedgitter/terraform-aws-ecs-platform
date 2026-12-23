# Offline: the AWS provider is mocked, so this needs no credentials and creates nothing.
mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_iam_openid_connect_provider" {
    defaults = { arn = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com" }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::ecs-platform-tfstate-123456789012" }
  }
  mock_resource "aws_dynamodb_table" {
    defaults = { arn = "arn:aws:dynamodb:ap-south-1:123456789012:table/ecs-platform-locks" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/test" }
  }
}

run "backend_block_locks_with_s3_and_dynamodb" {
  command = apply

  assert {
    condition     = strcontains(output.backend_block, "use_lockfile   = true")
    error_message = "the generated backend must take the S3 lock"
  }
  assert {
    condition     = strcontains(output.backend_block, "dynamodb_table = \"${output.lock_table}\"")
    error_message = "the generated backend must keep the DynamoDB lock during the migration"
  }
}

run "no_deploy_roles_without_a_repository" {
  command = apply

  assert {
    condition     = length(aws_iam_role.deploy) == 0
    error_message = "CI roles are opt-in: nothing without github_repository"
  }
}

run "one_deploy_role_per_environment" {
  command = apply

  variables {
    github_repository = "underratedgitter/terraform-aws-ecs-platform"
  }

  assert {
    condition     = toset(keys(aws_iam_role.deploy)) == toset(["dev", "prod"])
    error_message = "dev and prod each get a deploy role"
  }
  assert {
    condition     = aws_iam_role.deploy["prod"].name == "ecs-platform-deploy-prod"
    error_message = "role names carry the environment"
  }
}

# The policy documents are mocked, so the trust and permission statements are
# checked on the configuration that renders them.
run "trust_is_the_exact_github_environment" {
  command = apply

  variables {
    github_repository   = "underratedgitter/terraform-aws-ecs-platform"
    deploy_environments = ["prod"]
  }

  assert {
    condition = join(",", [
      for c in data.aws_iam_policy_document.deploy_assume["prod"].statement[0].condition :
      join(",", c.values) if c.variable == "token.actions.githubusercontent.com:sub"
    ]) == "repo:underratedgitter/terraform-aws-ecs-platform:environment:prod"
    error_message = "the prod role must trust only the prod environment, exactly (no wildcard, not branches)"
  }
  assert {
    condition = join(",", [
      for c in data.aws_iam_policy_document.deploy_assume["prod"].statement[0].condition :
      c.test if c.variable == "token.actions.githubusercontent.com:sub"
    ]) == "StringEquals"
    error_message = "the subject must be matched with StringEquals"
  }
}

run "deploy_policy_is_scoped_to_one_environment" {
  command = apply

  variables {
    github_repository   = "underratedgitter/terraform-aws-ecs-platform"
    deploy_environments = ["dev"]
  }

  assert {
    condition = anytrue([
      for s in data.aws_iam_policy_document.deploy["dev"].statement :
      s.sid == "PushThisRepository" && s.resources == toset(["arn:aws:ecr:ap-south-1:123456789012:repository/ecs-platform-dev"])
    ])
    error_message = "image push is limited to this environment's repository"
  }
  assert {
    condition = anytrue([
      for s in data.aws_iam_policy_document.deploy["dev"].statement :
      s.sid == "UpdateThisService" && s.resources == toset(["arn:aws:ecs:ap-south-1:123456789012:service/ecs-platform-dev/ecs-platform-dev"])
    ])
    error_message = "service updates are limited to this environment's service"
  }
  assert {
    condition = anytrue([
      for s in data.aws_iam_policy_document.deploy["dev"].statement :
      s.sid == "PassTaskRoles" && length(s.resources) == 2 && alltrue([for r in s.resources : startswith(r, "arn:aws:iam::123456789012:role/ecs-platform-dev-")])
    ])
    error_message = "PassRole is limited to this environment's execution and task roles"
  }
}
