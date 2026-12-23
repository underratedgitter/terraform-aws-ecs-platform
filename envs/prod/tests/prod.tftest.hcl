# Offline: the AWS provider is mocked, so this needs no credentials and creates nothing.
mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_region" {
    defaults = { name = "ap-south-1", region = "ap-south-1" }
  }
  mock_data "aws_availability_zones" {
    defaults = { names = ["ap-south-1a", "ap-south-1b", "ap-south-1c"] }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }

  # The provider validates ARN-typed attributes even for mocked values.
  mock_resource "aws_lb" {
    defaults = {
      arn        = "arn:aws:elasticloadbalancing:ap-south-1:123456789012:loadbalancer/app/test/0123456789abcdef"
      arn_suffix = "app/test/0123456789abcdef"
      dns_name   = "test-123.ap-south-1.elb.amazonaws.com"
      zone_id    = "ZP97RAFLXTNZK"
    }
  }
  mock_resource "aws_lb_target_group" {
    defaults = {
      arn        = "arn:aws:elasticloadbalancing:ap-south-1:123456789012:targetgroup/test/0123456789abcdef"
      arn_suffix = "targetgroup/test/0123456789abcdef"
    }
  }
  mock_resource "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:ap-south-1:123456789012:test-alarms" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/test" }
  }
  mock_resource "aws_iam_instance_profile" {
    defaults = { arn = "arn:aws:iam::123456789012:instance-profile/test" }
  }
  mock_resource "aws_ecr_repository" {
    defaults = {
      arn            = "arn:aws:ecr:ap-south-1:123456789012:repository/test"
      repository_url = "123456789012.dkr.ecr.ap-south-1.amazonaws.com/test"
    }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:ap-south-1:123456789012:log-group:/ecs/test" }
  }
  mock_resource "aws_ecs_task_definition" {
    defaults = { arn = "arn:aws:ecs:ap-south-1:123456789012:task-definition/test:1" }
  }
  mock_resource "aws_launch_template" {
    defaults = {
      id             = "lt-0123456789abcdef0"
      latest_version = 1
    }
  }
  mock_resource "aws_autoscaling_group" {
    defaults = { arn = "arn:aws:autoscaling:ap-south-1:123456789012:autoScalingGroup:00000000-0000-0000-0000-000000000000:autoScalingGroupName/test" }
  }
  mock_resource "aws_db_instance" {
    defaults = {
      address = "app.abc123.ap-south-1.rds.amazonaws.com"
      port    = 5432
      master_user_secret = [{
        secret_arn    = "arn:aws:secretsmanager:ap-south-1:123456789012:secret:rds!db-00000000-0000-0000-0000-000000000000-AbCdEf"
        kms_key_id    = "alias/aws/secretsmanager"
        secret_status = "active"
      }]
    }
  }
  mock_resource "aws_elasticache_replication_group" {
    defaults = {
      primary_endpoint_address = "master.app.abc123.aps1.cache.amazonaws.com"
      port                     = 6379
    }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = {
      arn = "arn:aws:secretsmanager:ap-south-1:123456789012:secret:ecs-platform-prod/redis-auth-AbCdEf"
    }
  }
  mock_resource "aws_acm_certificate" {
    defaults = { arn = "arn:aws:acm:ap-south-1:123456789012:certificate/00000000-2222-3333-4444-555555555555" }
  }
}

variables {
  certificate_arn = "arn:aws:acm:ap-south-1:123456789012:certificate/11111111-2222-3333-4444-555555555555"
}

run "production_defaults" {
  command = apply

  assert {
    condition     = module.network.workload_needs_public_ip == false
    error_message = "prod hosts must run in private subnets without a public IP"
  }
  assert {
    condition     = startswith(module.service.url, "https://")
    error_message = "prod must serve HTTPS"
  }
  assert {
    condition     = module.cluster.cluster_name == "ecs-platform-prod"
    error_message = "resources must carry the prod name"
  }
}

run "alarms_notify_a_topic" {
  command = apply

  assert {
    condition     = module.service.alarm_topic_arn != null
    error_message = "prod must have somewhere for alarms to go"
  }
}

run "access_logs_are_on_by_default" {
  command = apply

  assert {
    condition     = output.access_logs_bucket != null
    error_message = "prod must keep load balancer access logs"
  }
}

run "access_logs_can_be_switched_off" {
  command = apply

  variables {
    enable_access_logs = false
  }

  assert {
    condition     = output.access_logs_bucket == null
    error_message = "enable_access_logs = false must create no bucket"
  }
}

run "https_is_not_optional" {
  command = plan

  variables {
    certificate_arn = null
    domain_name     = null
  }

  expect_failures = [var.domain_name]
}

run "at_least_two_tasks" {
  command = plan

  variables {
    desired_count = 1
  }

  expect_failures = [var.desired_count]
}

run "no_data_stores_unless_asked" {
  command = apply

  assert {
    condition     = length(module.postgres) == 0 && length(module.redis) == 0
    error_message = "databases cost money and must be opt-in"
  }
  assert {
    condition     = length(local.data_store_secrets) == 0 && length(local.data_store_environment) == 0
    error_message = "nothing is injected without a data store"
  }
}

run "data_stores_reach_the_service_as_environment_and_secrets" {
  command = apply

  variables {
    enable_postgres = true
    enable_redis    = true
  }

  assert {
    condition = (
      local.data_store_environment.DB_HOST == "app.abc123.ap-south-1.rds.amazonaws.com" &&
      local.data_store_environment.REDIS_HOST == "master.app.abc123.aps1.cache.amazonaws.com" &&
      local.data_store_environment.DB_PORT == "5432"
    )
    error_message = "endpoints are plain environment variables"
  }
  assert {
    condition = (
      toset(keys(local.data_store_secrets)) == toset(["DB_PASSWORD", "DB_USER", "REDIS_AUTH_TOKEN"]) &&
      endswith(local.data_store_secrets.DB_PASSWORD, ":password::") &&
      endswith(local.data_store_secrets.REDIS_AUTH_TOKEN, ":auth_token::")
    )
    error_message = "credentials must be injected by Secrets Manager reference, never as plain values"
  }
  assert {
    condition     = !contains(keys(local.data_store_environment), "DB_PASSWORD")
    error_message = "no password in plain environment"
  }
}
