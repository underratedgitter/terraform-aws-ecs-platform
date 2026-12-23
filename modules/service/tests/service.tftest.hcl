# Offline: the AWS provider is mocked, so this needs no credentials and creates nothing.
mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_region" {
    defaults = { name = "ap-south-1", region = "ap-south-1" }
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
  mock_resource "aws_acm_certificate" {
    defaults = { arn = "arn:aws:acm:ap-south-1:123456789012:certificate/00000000-2222-3333-4444-555555555555" }
  }
}

variables {
  name                   = "test"
  vpc_id                 = "vpc-0123456789abcdef0"
  public_subnet_ids      = ["subnet-aaaaaaaa", "subnet-bbbbbbbb"]
  cluster_id             = "arn:aws:ecs:ap-south-1:123456789012:cluster/test"
  capacity_provider_name = "test"
  task_subnet_ids        = ["subnet-cccccccc", "subnet-dddddddd"]
}

run "each_task_has_its_own_network_interface" {
  command = apply

  assert {
    condition     = aws_ecs_task_definition.this.network_mode == "awsvpc" && aws_lb_target_group.this.target_type == "ip"
    error_message = "awsvpc tasks are registered with the load balancer by IP"
  }
  assert {
    condition     = one(jsondecode(aws_ecs_task_definition.this.container_definitions)[0].portMappings).hostPort == var.container_port
    error_message = "awsvpc needs the host port to equal the container port"
  }
  assert {
    condition = (
      one(aws_ecs_service.this.network_configuration).subnets == toset(var.task_subnet_ids) &&
      one(aws_ecs_service.this.network_configuration).security_groups == toset([output.task_security_group_id])
    )
    error_message = "tasks must run in task_subnet_ids behind their own security group"
  }
}

run "only_the_load_balancer_reaches_the_tasks" {
  command = apply

  variables {
    container_port = 8080
  }

  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.tasks_from_alb.security_group_id == output.task_security_group_id &&
      aws_vpc_security_group_ingress_rule.tasks_from_alb.referenced_security_group_id == aws_security_group.alb.id &&
      aws_vpc_security_group_ingress_rule.tasks_from_alb.from_port == 8080 &&
      aws_vpc_security_group_ingress_rule.tasks_from_alb.to_port == 8080
    )
    error_message = "tasks accept the container port from the load balancer and nothing else"
  }
  assert {
    condition = (
      aws_vpc_security_group_egress_rule.alb_to_tasks.referenced_security_group_id == output.task_security_group_id &&
      aws_vpc_security_group_egress_rule.alb_to_tasks.from_port == 8080 &&
      aws_vpc_security_group_egress_rule.alb_to_tasks.to_port == 8080
    )
    error_message = "the load balancer may only call the tasks on the container port"
  }
}

run "http_only_by_default" {
  command = apply

  assert {
    condition     = length(aws_lb_listener.https) == 0
    error_message = "no HTTPS listener without a certificate or domain"
  }
  assert {
    condition     = one(aws_lb_listener.http.default_action).type == "forward"
    error_message = "port 80 must forward to the tasks while HTTPS is off"
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.alb_https) == 0
    error_message = "443 must stay closed while HTTPS is off"
  }
  assert {
    condition     = startswith(output.url, "http://")
    error_message = "url must be http:// without HTTPS"
  }
}

run "existing_certificate_turns_https_on" {
  command = apply

  variables {
    certificate_arn = "arn:aws:acm:ap-south-1:123456789012:certificate/11111111-2222-3333-4444-555555555555"
  }

  assert {
    condition     = one(aws_lb_listener.https).port == 443 && one(aws_lb_listener.https).protocol == "HTTPS"
    error_message = "expected one HTTPS listener on 443"
  }
  assert {
    condition     = one(aws_lb_listener.https).certificate_arn == var.certificate_arn
    error_message = "the HTTPS listener must serve the supplied certificate"
  }
  assert {
    condition     = one(aws_lb_listener.https).ssl_policy == "ELBSecurityPolicy-TLS13-1-2-2021-06"
    error_message = "expected the TLS 1.3 / 1.2 policy"
  }
  assert {
    condition     = one(one(aws_lb_listener.http.default_action).redirect).port == "443" && one(one(aws_lb_listener.http.default_action).redirect).status_code == "HTTP_301"
    error_message = "port 80 must permanently redirect to 443"
  }
  assert {
    condition     = one(aws_vpc_security_group_ingress_rule.alb_https).from_port == 443
    error_message = "the load balancer must accept 443"
  }
  assert {
    condition     = length(aws_acm_certificate.this) == 0 && length(aws_route53_record.alias) == 0
    error_message = "nothing to request or point at without a domain"
  }
}

run "domain_in_a_hosted_zone_gets_certificate_validation_and_alias" {
  command = apply

  variables {
    domain_name     = "app.example.com"
    route53_zone_id = "Z0123456789ABCDEFGHIJ"
  }

  override_resource {
    target = aws_acm_certificate.this[0]
    values = {
      arn = "arn:aws:acm:ap-south-1:123456789012:certificate/99999999-2222-3333-4444-555555555555"
      domain_validation_options = [{
        domain_name           = "app.example.com"
        resource_record_name  = "_x.app.example.com."
        resource_record_type  = "CNAME"
        resource_record_value = "_y.acm-validations.aws."
      }]
    }
  }

  assert {
    condition     = one(aws_acm_certificate.this).validation_method == "DNS" && one(aws_acm_certificate.this).domain_name == "app.example.com"
    error_message = "expected a DNS-validated certificate for the domain"
  }
  assert {
    condition     = one(aws_route53_record.validation).name == "_x.app.example.com." && one(aws_route53_record.validation).type == "CNAME"
    error_message = "expected the ACM validation record in the zone"
  }
  assert {
    condition     = one(aws_route53_record.alias).name == "app.example.com" && one(aws_route53_record.alias).type == "A"
    error_message = "expected an alias A record for the domain"
  }
  assert {
    condition     = length(aws_lb_listener.https) == 1
    error_message = "the requested certificate must be attached to an HTTPS listener"
  }
  assert {
    condition     = output.url == "https://app.example.com"
    error_message = "url must be the domain over HTTPS"
  }
}

run "domain_without_a_zone_needs_a_certificate" {
  command = plan

  variables {
    domain_name = "app.example.com"
  }

  expect_failures = [aws_acm_certificate.this]
}

run "domain_with_own_certificate_and_no_zone_creates_no_dns" {
  command = apply

  variables {
    domain_name     = "app.example.com"
    certificate_arn = "arn:aws:acm:ap-south-1:123456789012:certificate/11111111-2222-3333-4444-555555555555"
  }

  assert {
    condition     = length(aws_acm_certificate.this) == 0 && length(aws_route53_record.alias) == 0 && length(aws_route53_record.validation) == 0
    error_message = "no certificate request and no DNS records when the caller brings both"
  }
  assert {
    condition     = output.url == "https://app.example.com"
    error_message = "url must be the domain over HTTPS"
  }
}

run "image_tags_cannot_be_overwritten" {
  command = apply

  assert {
    condition     = aws_ecr_repository.this.image_tag_mutability == "IMMUTABLE"
    error_message = "a pushed tag must keep naming the same image"
  }
}

run "load_balancer_is_not_deletion_protected_by_default" {
  command = apply

  assert {
    condition     = aws_lb.this.enable_deletion_protection == false
    error_message = "dev-style stacks must be destroyable"
  }
}

run "deletion_protection_can_be_switched_on" {
  command = apply

  variables {
    deletion_protection = true
  }

  assert {
    condition     = aws_lb.this.enable_deletion_protection == true
    error_message = "production sets deletion_protection and the load balancer must honour it"
  }
}

run "no_access_logs_by_default" {
  command = apply

  assert {
    condition     = length(aws_s3_bucket.alb_logs) == 0 && length(aws_lb.this.access_logs) == 0 && output.access_logs_bucket == null
    error_message = "access logs must be opt-in"
  }
}

run "access_logs_go_to_a_private_expiring_bucket" {
  command = apply

  variables {
    enable_access_logs        = true
    access_log_retention_days = 45
  }

  assert {
    condition     = one(aws_lb.this.access_logs).enabled && one(aws_lb.this.access_logs).bucket == output.access_logs_bucket
    error_message = "the load balancer must log to the module's bucket"
  }
  assert {
    condition     = one(aws_s3_bucket.alb_logs).bucket == "test-alb-logs-123456789012"
    error_message = "the bucket name must carry the account ID"
  }
  assert {
    condition = alltrue([
      one(aws_s3_bucket_public_access_block.alb_logs).block_public_acls,
      one(aws_s3_bucket_public_access_block.alb_logs).block_public_policy,
      one(aws_s3_bucket_public_access_block.alb_logs).ignore_public_acls,
      one(aws_s3_bucket_public_access_block.alb_logs).restrict_public_buckets,
    ])
    error_message = "client addresses are in these logs: the bucket must not be public"
  }
  assert {
    condition     = one(one(one(aws_s3_bucket_lifecycle_configuration.alb_logs).rule).expiration).days == 45
    error_message = "logs must expire after access_log_retention_days"
  }
  assert {
    condition = (
      one(one(data.aws_iam_policy_document.alb_logs).statement[0].principals).identifiers == toset(["logdelivery.elasticloadbalancing.amazonaws.com"]) &&
      one(data.aws_iam_policy_document.alb_logs).statement[0].actions == toset(["s3:PutObject"]) &&
      endswith(one(one(data.aws_iam_policy_document.alb_logs).statement[0].resources), "/AWSLogs/123456789012/*") &&
      one(one(data.aws_iam_policy_document.alb_logs).statement[0].condition).values == tolist(["arn:aws:elasticloadbalancing:ap-south-1:123456789012:loadbalancer/*"])
    )
    error_message = "only this account's load balancers may write, and only under their own prefix"
  }
}

run "access_log_retention_must_be_a_whole_day" {
  command = plan

  variables {
    enable_access_logs        = true
    access_log_retention_days = 0
  }

  expect_failures = [var.access_log_retention_days]
}

run "no_secrets_by_default" {
  command = apply

  assert {
    condition     = length(jsondecode(aws_ecs_task_definition.this.container_definitions)[0].secrets) == 0
    error_message = "a service without secrets must inject none"
  }
  assert {
    condition     = length(data.aws_iam_policy_document.execution.statement) == 3
    error_message = "without secrets the execution role gets only ECR auth, image pull and log writes"
  }
}

run "secrets_are_injected_and_the_execution_role_can_read_only_those" {
  command = apply

  variables {
    secrets = {
      DB_PASSWORD = "arn:aws:secretsmanager:ap-south-1:123456789012:secret:app/db-AbCdEf:password::"
      DB_USER     = "arn:aws:secretsmanager:ap-south-1:123456789012:secret:app/db-AbCdEf:username::"
      API_KEY     = "arn:aws:ssm:ap-south-1:123456789012:parameter/app/api-key"
    }
  }

  assert {
    condition = (
      length(jsondecode(aws_ecs_task_definition.this.container_definitions)[0].secrets) == 3 &&
      contains(
        [for s in jsondecode(aws_ecs_task_definition.this.container_definitions)[0].secrets : s.valueFrom],
        "arn:aws:secretsmanager:ap-south-1:123456789012:secret:app/db-AbCdEf:password::"
      )
    )
    error_message = "each secret must reach the container definition as name + valueFrom"
  }
  assert {
    condition     = local.secrets_manager_arns == ["arn:aws:secretsmanager:ap-south-1:123456789012:secret:app/db-AbCdEf"]
    error_message = "two keys of one secret grant one resource, without the :json_key:: suffix"
  }
  assert {
    condition     = local.ssm_parameter_arns == ["arn:aws:ssm:ap-south-1:123456789012:parameter/app/api-key"]
    error_message = "SSM parameter ARNs are granted as they are"
  }
  assert {
    condition     = length(data.aws_iam_policy_document.execution.statement) == 5
    error_message = "secrets add one Secrets Manager and one SSM statement"
  }
}

run "container_is_locked_down_by_default" {
  command = apply

  assert {
    condition     = jsondecode(aws_ecs_task_definition.this.container_definitions)[0].readonlyRootFilesystem == true
    error_message = "the root filesystem must be read-only"
  }
  assert {
    condition = (
      jsondecode(aws_ecs_task_definition.this.container_definitions)[0].linuxParameters.capabilities.drop == ["ALL"] &&
      length(jsondecode(aws_ecs_task_definition.this.container_definitions)[0].linuxParameters.capabilities.add) == 0
    )
    error_message = "every Linux capability must be dropped and none added back"
  }
  assert {
    condition = (
      [for t in jsondecode(aws_ecs_task_definition.this.container_definitions)[0].linuxParameters.tmpfs : t.containerPath] == ["/tmp"] &&
      jsondecode(aws_ecs_task_definition.this.container_definitions)[0].linuxParameters.tmpfs[0].size == 64
    )
    error_message = "/tmp must stay writable, in memory, with a size limit"
  }
}

run "writable_paths_and_capabilities_can_be_set" {
  command = apply

  variables {
    tmpfs_mounts       = { "/tmp" = 16, "/var/cache/nginx" = 32 }
    linux_capabilities = ["NET_BIND_SERVICE"]
  }

  assert {
    condition = {
      for t in jsondecode(aws_ecs_task_definition.this.container_definitions)[0].linuxParameters.tmpfs : t.containerPath => t.size
    } == { "/tmp" = 16, "/var/cache/nginx" = 32 }
    error_message = "every tmpfs mount must reach the container definition"
  }
  assert {
    condition = (
      jsondecode(aws_ecs_task_definition.this.container_definitions)[0].linuxParameters.capabilities.add == ["NET_BIND_SERVICE"] &&
      jsondecode(aws_ecs_task_definition.this.container_definitions)[0].linuxParameters.capabilities.drop == ["ALL"]
    )
    error_message = "a capability is added back on top of dropping all"
  }
}

run "tmpfs_paths_must_be_absolute" {
  command = plan

  variables {
    tmpfs_mounts = { "tmp" = 64 }
  }

  expect_failures = [var.tmpfs_mounts]
}

run "tmpfs_sizes_must_be_whole_mebibytes" {
  command = plan

  variables {
    tmpfs_mounts = { "/tmp" = 0 }
  }

  expect_failures = [var.tmpfs_mounts]
}

run "all_capabilities_cannot_be_added_back" {
  command = plan

  variables {
    linux_capabilities = ["ALL"]
  }

  expect_failures = [var.linux_capabilities]
}

run "secret_must_be_an_arn" {
  command = plan

  variables {
    secrets = { DB_PASSWORD = "hunter2" }
  }

  expect_failures = [var.secrets]
}

run "fixed_task_count_by_default" {
  command = apply

  assert {
    condition     = length(aws_appautoscaling_target.service) == 0 && length(aws_appautoscaling_policy.cpu) == 0
    error_message = "autoscaling is opt-in"
  }
}

run "cpu_autoscaling" {
  command = apply

  variables {
    autoscaling = { min_capacity = 2, max_capacity = 6 }
  }

  assert {
    condition = (
      aws_appautoscaling_target.service[0].min_capacity == 2 &&
      aws_appautoscaling_target.service[0].max_capacity == 6 &&
      aws_appautoscaling_target.service[0].scalable_dimension == "ecs:service:DesiredCount"
    )
    error_message = "the target must carry the requested bounds on the service's desired count"
  }
  assert {
    condition     = aws_appautoscaling_policy.cpu[0].target_tracking_scaling_policy_configuration[0].target_value == 60
    error_message = "CPU target defaults to 60%"
  }
  assert {
    condition     = length(aws_appautoscaling_policy.requests) == 0
    error_message = "no request-based policy unless asked for"
  }
}

run "request_count_scaling_is_additive" {
  command = apply

  variables {
    autoscaling = { min_capacity = 1, max_capacity = 4, cpu_target = 50, requests_per_target = 300 }
  }

  assert {
    condition     = aws_appautoscaling_policy.cpu[0].target_tracking_scaling_policy_configuration[0].target_value == 50
    error_message = "cpu_target is honoured"
  }
  assert {
    condition     = aws_appautoscaling_policy.requests[0].target_tracking_scaling_policy_configuration[0].target_value == 300
    error_message = "requests_per_target is honoured"
  }
}

run "autoscaling_bounds_are_checked" {
  command = plan

  variables {
    autoscaling = { min_capacity = 4, max_capacity = 2 }
  }

  expect_failures = [var.autoscaling]
}

run "alarms_notify_the_topic" {
  command = apply

  assert {
    condition = alltrue([
      length(aws_cloudwatch_metric_alarm.unhealthy_hosts[0].alarm_actions) == 1,
      length(aws_cloudwatch_metric_alarm.error_rate[0].alarm_actions) == 1,
      length(aws_cloudwatch_metric_alarm.cpu_high[0].alarm_actions) == 1,
      length(aws_cloudwatch_metric_alarm.memory_high[0].alarm_actions) == 1,
    ])
    error_message = "every alarm must notify the SNS topic"
  }
  assert {
    condition     = length(aws_sns_topic_subscription.email) == 0 && output.alarm_topic_arn != null
    error_message = "no subscription without an address, but the topic exists for others to subscribe"
  }
}

run "email_subscription" {
  command = apply

  variables {
    alarm_email = "ops@example.com"
  }

  assert {
    condition     = aws_sns_topic_subscription.email[0].protocol == "email" && aws_sns_topic_subscription.email[0].endpoint == "ops@example.com"
    error_message = "the address must be subscribed over email"
  }
}

run "alarms_off_means_no_topic" {
  command = apply

  variables {
    enable_alarms = false
    alarm_email   = "ops@example.com"
  }

  assert {
    condition     = length(aws_sns_topic.alarms) == 0 && length(aws_sns_topic_subscription.email) == 0 && output.alarm_topic_arn == null
    error_message = "turning alarms off removes the topic and any subscription"
  }
}
