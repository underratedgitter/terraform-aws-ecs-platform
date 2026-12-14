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
