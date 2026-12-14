# Offline: the AWS provider is mocked, so this needs no credentials and creates nothing.
mock_provider "aws" {
  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_ecs_cluster" {
    defaults = { arn = "arn:aws:ecs:ap-south-1:123456789012:cluster/test" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/test" }
  }
  mock_resource "aws_iam_instance_profile" {
    defaults = { arn = "arn:aws:iam::123456789012:instance-profile/test" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0" }
  }
  mock_resource "aws_autoscaling_group" {
    defaults = { arn = "arn:aws:autoscaling:ap-south-1:123456789012:autoScalingGroup:00000000-0000-0000-0000-000000000000:autoScalingGroupName/test" }
  }
}

variables {
  name       = "cluster-test"
  vpc_id     = "vpc-0123456789abcdef0"
  subnet_ids = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
}

run "hosts_are_locked_down" {
  command = apply

  assert {
    condition     = one(aws_launch_template.this.metadata_options).http_tokens == "required"
    error_message = "IMDSv2 must be required"
  }
  assert {
    condition     = one(one(aws_launch_template.this.block_device_mappings).ebs).encrypted == "true"
    error_message = "the root volume must be encrypted"
  }
  assert {
    condition     = length(aws_security_group.instance.ingress) == 0
    error_message = "no inline ingress: the service module adds the only rule, from the load balancer"
  }
  assert {
    condition     = aws_vpc_security_group_egress_rule.instance_all.ip_protocol == "-1" && aws_vpc_security_group_egress_rule.instance_all.cidr_ipv4 == "0.0.0.0/0"
    error_message = "hosts need outbound access to ECR, ECS and CloudWatch"
  }
}

run "session_manager_replaces_ssh" {
  command = apply

  assert {
    condition     = aws_iam_role_policy_attachment.ssm.policy_arn == "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
    error_message = "shell access is through Session Manager"
  }
  assert {
    condition     = aws_iam_role_policy_attachment.ecs_agent.policy_arn == "arn:aws:iam::aws:policy/service-role/AmazonEC2ContainerServiceforEC2Role"
    error_message = "the ECS agent needs its managed policy"
  }
  assert {
    condition     = one(aws_launch_template.this.network_interfaces).associate_public_ip_address == "true"
    error_message = "associate_public_ip defaults to true so hosts in public subnets can reach AWS APIs"
  }
}

run "private_hosts_get_no_public_ip" {
  command = apply

  variables {
    associate_public_ip = false
  }

  assert {
    condition     = one(aws_launch_template.this.network_interfaces).associate_public_ip_address == "false"
    error_message = "associate_public_ip = false must reach the launch template"
  }
}

run "hosts_join_the_named_cluster_and_use_the_ssm_ami" {
  command = apply

  assert {
    condition     = strcontains(base64decode(aws_launch_template.this.user_data), "ECS_CLUSTER=cluster-test")
    error_message = "user data must point the agent at this cluster"
  }
  assert {
    condition     = aws_launch_template.this.image_id == "ami-0123456789abcdef0"
    error_message = "the AMI comes from the SSM public parameter, not a hardcoded id"
  }
  assert {
    condition     = aws_launch_template.this.instance_type == "t3.micro" && one(one(aws_launch_template.this.block_device_mappings).ebs).volume_size == 30
    error_message = "defaults stay inside the free tier"
  }
}

run "scaling_bounds_reach_the_group" {
  command = apply

  variables {
    min_size         = 2
    max_size         = 5
    desired_capacity = 3
    instance_type    = "t3.small"
  }

  assert {
    condition     = aws_autoscaling_group.this.min_size == 2 && aws_autoscaling_group.this.max_size == 5
    error_message = "min_size and max_size must reach the autoscaling group"
  }
  # Runs share state, so the group already exists: desired_capacity is in
  # ignore_changes and keeps its first value, which is what lets managed scaling
  # own the number after creation.
  assert {
    condition     = aws_autoscaling_group.this.desired_capacity == 1
    error_message = "desired_capacity must not be changed on an existing group"
  }
  assert {
    condition     = aws_launch_template.this.instance_type == "t3.small"
    error_message = "instance_type must reach the launch template"
  }
}

run "capacity_provider_manages_the_group" {
  command = apply

  assert {
    condition     = one(one(aws_ecs_capacity_provider.this.auto_scaling_group_provider).managed_scaling).status == "ENABLED"
    error_message = "managed scaling must be on so tasks that do not fit add hosts"
  }
  assert {
    condition     = one(aws_ecs_cluster_capacity_providers.this.default_capacity_provider_strategy).capacity_provider == "cluster-test-asg"
    error_message = "the cluster should place tasks on its own capacity provider by default"
  }
  assert {
    condition     = contains([for t in aws_autoscaling_group.this.tag : t.key], "AmazonECSManaged")
    error_message = "the AmazonECSManaged tag is required for the capacity provider"
  }
}

run "container_insights_is_opt_in" {
  command = apply

  assert {
    condition     = one(aws_ecs_cluster.this.setting).value == "disabled"
    error_message = "Container Insights bills as custom metrics, so it is off by default"
  }
}

run "container_insights_can_be_enabled" {
  command = apply

  variables {
    container_insights = true
  }

  assert {
    condition     = one(aws_ecs_cluster.this.setting).value == "enabled"
    error_message = "container_insights = true must enable the setting"
  }
}

run "tags_reach_hosts" {
  command = apply

  variables {
    tags = { Project = "demo" }
  }

  assert {
    condition     = contains([for t in aws_autoscaling_group.this.tag : t.key], "Project") && aws_ecs_cluster.this.tags["Project"] == "demo"
    error_message = "tags propagate to the cluster and to launched instances"
  }
}
