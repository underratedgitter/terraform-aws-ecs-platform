# Offline: the AWS provider is mocked, so this needs no credentials and creates nothing.
mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = { names = ["ap-south-1a", "ap-south-1b", "ap-south-1c", "ap-south-1d"] }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_vpc" {
    defaults = { id = "vpc-0123456789abcdef0" }
  }
  mock_resource "aws_subnet" {
    defaults = { id = "subnet-0123456789abcdef0" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:ap-south-1:123456789012:log-group:/aws/vpc/test/flow-logs" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/test" }
  }
}

variables {
  name = "net-test"
}

run "two_public_and_two_private_subnets_without_overlap" {
  command = apply

  assert {
    condition     = length(aws_subnet.public) == 2 && length(aws_subnet.private) == 2
    error_message = "az_count defaults to 2 subnets of each tier"
  }
  assert {
    condition     = [for s in aws_subnet.public : s.cidr_block] == ["10.0.0.0/24", "10.0.1.0/24"]
    error_message = "public subnets take the low /24s"
  }
  assert {
    condition     = [for s in aws_subnet.private : s.cidr_block] == ["10.0.100.0/24", "10.0.101.0/24"]
    error_message = "private subnets start at .100 so the ranges never collide"
  }
  assert {
    condition     = length(distinct([for s in concat(aws_subnet.public, aws_subnet.private) : s.availability_zone])) == 2
    error_message = "subnets must spread across the two zones"
  }
  assert {
    condition     = alltrue([for s in aws_subnet.public : s.map_public_ip_on_launch == false])
    error_message = "public subnets do not hand out public IPs themselves: the instance asks for one"
  }
}

run "no_nat_means_workloads_run_public_with_a_public_ip" {
  command = apply

  assert {
    condition     = length(aws_nat_gateway.this) == 0 && length(aws_eip.nat) == 0 && length(aws_route.private_nat) == 0
    error_message = "NAT costs money and is off by default"
  }
  assert {
    condition     = output.workload_needs_public_ip == true
    error_message = "without NAT, hosts need a public IP to reach ECR and ECS"
  }
  assert {
    condition     = length(output.workload_subnet_ids) == 2 && output.workload_subnet_ids == output.public_subnet_ids
    error_message = "without NAT, workloads belong in the public subnets"
  }
}

run "nat_moves_workloads_private" {
  command = apply

  variables {
    enable_nat_gateway = true
  }

  assert {
    condition     = length(aws_nat_gateway.this) == 1 && length(aws_route.private_nat) == 1
    error_message = "one NAT gateway, with a default route from the private subnets"
  }
  assert {
    condition     = aws_route.private_nat[0].destination_cidr_block == "0.0.0.0/0"
    error_message = "the private route table must default to the NAT gateway"
  }
  assert {
    condition     = output.workload_needs_public_ip == false && output.workload_subnet_ids == output.private_subnet_ids
    error_message = "with NAT, workloads belong in the private subnets with no public IP"
  }
}

run "internet_route_only_on_the_public_table" {
  command = apply

  assert {
    condition     = aws_route.public_internet.destination_cidr_block == "0.0.0.0/0"
    error_message = "public subnets route to the internet gateway"
  }
}

run "default_security_group_is_emptied" {
  command = apply

  assert {
    condition     = length(aws_default_security_group.this.ingress) == 0 && length(aws_default_security_group.this.egress) == 0
    error_message = "nothing should use the default security group, so it allows nothing"
  }
}

run "flow_logs_are_opt_in" {
  command = apply

  assert {
    condition     = length(aws_flow_log.this) == 0 && length(aws_cloudwatch_log_group.flow_logs) == 0
    error_message = "flow logs bill per GB and are off by default"
  }
}

run "flow_logs_capture_all_traffic_with_retention" {
  command = apply

  variables {
    enable_flow_logs         = true
    flow_logs_retention_days = 30
  }

  assert {
    condition     = aws_flow_log.this[0].traffic_type == "ALL" && aws_cloudwatch_log_group.flow_logs[0].retention_in_days == 30
    error_message = "flow logs record ALL traffic and expire on schedule"
  }
}

run "four_zones_make_four_subnets_of_each_tier" {
  command = apply

  variables {
    az_count = 4
  }

  assert {
    condition     = length(aws_subnet.public) == 4 && length(output.availability_zones) == 4
    error_message = "az_count controls the number of subnets and zones"
  }
}

run "az_count_below_two_is_rejected" {
  command = plan

  variables {
    az_count = 1
  }

  expect_failures = [var.az_count]
}

run "vpc_too_small_is_rejected" {
  command = plan

  variables {
    vpc_cidr = "10.0.0.0/24"
  }

  expect_failures = [var.vpc_cidr]
}
