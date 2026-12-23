data "aws_region" "current" {}
data "aws_caller_identity" "current" {}

locals {
  # HTTPS is on when there is a certificate to serve: one passed in, or one this
  # module requests from ACM for domain_name.
  request_certificate = var.domain_name != null && var.certificate_arn == null
  https_enabled       = var.certificate_arn != null || var.domain_name != null
  certificate_arn     = var.certificate_arn != null ? var.certificate_arn : try(aws_acm_certificate_validation.this[0].certificate_arn, null)
  # Only create DNS records when a hosted zone was supplied.
  create_dns = var.domain_name != null && var.route53_zone_id != null
}

resource "aws_ecr_repository" "this" {
  name                 = var.name
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  tags = var.tags
}

# Untagged layers accumulate on every rebuild and ECR only gives 500 MB free.
resource "aws_ecr_lifecycle_policy" "this" {
  repository = aws_ecr_repository.this.name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Expire untagged images after a day"
        selection = {
          tagStatus   = "untagged"
          countType   = "sinceImagePushed"
          countUnit   = "days"
          countNumber = 1
        }
        action = { type = "expire" }
      },
      {
        rulePriority = 2
        description  = "Keep only the last 10 tagged images"
        selection = {
          tagStatus   = "any"
          countType   = "imageCountMoreThan"
          countNumber = 10
        }
        action = { type = "expire" }
      },
    ]
  })
}

resource "aws_cloudwatch_log_group" "this" {
  name              = "/ecs/${var.name}"
  retention_in_days = var.log_retention_days

  tags = var.tags
}

# ---------------------------------------------------------------------------
# Load balancer
# ---------------------------------------------------------------------------

resource "aws_security_group" "alb" {
  name        = "${var.name}-alb"
  description = "Public entry point for ${var.name}"
  vpc_id      = var.vpc_id

  tags = merge(var.tags, { Name = "${var.name}-alb" })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  security_group_id = aws_security_group.alb.id
  description       = "HTTP from the internet"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_ingress_rule" "alb_https" {
  count = local.https_enabled ? 1 : 0

  security_group_id = aws_security_group.alb.id
  description       = "HTTPS from the internet"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "alb_to_tasks" {
  security_group_id            = aws_security_group.alb.id
  description                  = "Reach tasks on the container port"
  ip_protocol                  = "tcp"
  from_port                    = var.container_port
  to_port                      = var.container_port
  referenced_security_group_id = aws_security_group.tasks.id
}

# Attached to each task's own network interface, so access is granted to this
# service rather than to everything on the container hosts.
resource "aws_security_group" "tasks" {
  name        = "${var.name}-tasks"
  description = "Tasks of ${var.name}"
  vpc_id      = var.vpc_id

  tags = merge(var.tags, { Name = "${var.name}-tasks" })
}

# The only way in to a task: sourced from the load balancer's security group, so
# nothing else can reach it even when the tasks sit in a public subnet.
resource "aws_vpc_security_group_ingress_rule" "tasks_from_alb" {
  security_group_id            = aws_security_group.tasks.id
  description                  = "Load balancer to tasks on the container port"
  ip_protocol                  = "tcp"
  from_port                    = var.container_port
  to_port                      = var.container_port
  referenced_security_group_id = aws_security_group.alb.id
}

resource "aws_vpc_security_group_egress_rule" "tasks_all" {
  security_group_id = aws_security_group.tasks.id
  description       = "Databases, AWS APIs and anything else the application calls"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_lb" "this" {
  name               = var.name
  load_balancer_type = "application"
  internal           = false
  subnets            = var.public_subnet_ids
  security_groups    = [aws_security_group.alb.id]

  drop_invalid_header_fields = true
  enable_deletion_protection = var.deletion_protection
  idle_timeout               = 60

  tags = var.tags
}

resource "aws_lb_target_group" "this" {
  # Not var.name: target_type cannot change in place, and the replacement is
  # created while the instance-type group still holds that name.
  name        = "${var.name}-ip"
  port        = var.container_port
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "ip"

  # 30s is the default and it means a deploy waits half a minute per task doing
  # nothing. These are containers on the same host, not cross-region calls.
  deregistration_delay = 15

  health_check {
    enabled             = true
    path                = var.health_check_path
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  tags = var.tags

  lifecycle {
    create_before_destroy = true
  }
}

# Port 80 forwards to the tasks until HTTPS is on, then only redirects to it.
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = local.https_enabled ? "redirect" : "forward"
    target_group_arn = local.https_enabled ? null : aws_lb_target_group.this.arn

    dynamic "redirect" {
      for_each = local.https_enabled ? [1] : []

      content {
        port        = "443"
        protocol    = "HTTPS"
        status_code = "HTTP_301"
      }
    }
  }

  tags = var.tags
}

resource "aws_lb_listener" "https" {
  count = local.https_enabled ? 1 : 0

  load_balancer_arn = aws_lb.this.arn
  port              = 443
  protocol          = "HTTPS"
  certificate_arn   = local.certificate_arn
  # TLS 1.3 with a 1.2 fallback; drops TLS 1.0/1.1 and weak ciphers.
  ssl_policy = var.ssl_policy

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.this.arn
  }

  tags = var.tags
}

# ---------------------------------------------------------------------------
# Certificate and DNS (optional)
# ---------------------------------------------------------------------------

# Requested only when a domain is given without a ready-made certificate.
resource "aws_acm_certificate" "this" {
  count = local.request_certificate ? 1 : 0

  domain_name       = var.domain_name
  validation_method = "DNS"

  tags = var.tags

  lifecycle {
    create_before_destroy = true

    precondition {
      condition     = var.route53_zone_id != null
      error_message = "domain_name without certificate_arn needs route53_zone_id so the certificate can be validated by DNS. Otherwise create the certificate yourself and pass certificate_arn."
    }
  }
}

# One name, no extra SANs, so exactly one validation record. Using count rather
# than for_each keeps the instance address static; the record's name, type and
# value are only known after the certificate exists.
resource "aws_route53_record" "validation" {
  count = local.request_certificate && local.create_dns ? 1 : 0

  zone_id         = var.route53_zone_id
  name            = tolist(aws_acm_certificate.this[0].domain_validation_options)[0].resource_record_name
  type            = tolist(aws_acm_certificate.this[0].domain_validation_options)[0].resource_record_type
  records         = [tolist(aws_acm_certificate.this[0].domain_validation_options)[0].resource_record_value]
  ttl             = 60
  allow_overwrite = true
}

resource "aws_acm_certificate_validation" "this" {
  count = local.request_certificate && local.create_dns ? 1 : 0

  certificate_arn         = aws_acm_certificate.this[0].arn
  validation_record_fqdns = [aws_route53_record.validation[0].fqdn]
}

# Alias to the load balancer. Skipped without a hosted zone: point DNS at
# alb_dns_name yourself.
resource "aws_route53_record" "alias" {
  count = local.create_dns ? 1 : 0

  zone_id = var.route53_zone_id
  name    = var.domain_name
  type    = "A"

  alias {
    name                   = aws_lb.this.dns_name
    zone_id                = aws_lb.this.zone_id
    evaluate_target_health = true
  }
}

# ---------------------------------------------------------------------------
# Task IAM
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "task_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }

    # Stops this role being assumable on behalf of a task in someone else's account.
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

locals {
  secret_resource_arns = distinct([
    for v in values(var.secrets) : join(":", slice(split(":", v), 0, min(7, length(split(":", v)))))
  ])
  secrets_manager_arns = [for a in local.secret_resource_arns : a if startswith(a, "arn:aws:secretsmanager:")]
  ssm_parameter_arns   = [for a in local.secret_resource_arns : a if startswith(a, "arn:aws:ssm:")]
}

# AWS publishes AmazonECSTaskExecutionRolePolicy for this, but it grants ecr:*
# read on every repository in the account and logs write on every group. This is
# the same set of actions scoped to the one repository and the one log group.
data "aws_iam_policy_document" "execution" {
  statement {
    sid    = "EcrAuth"
    effect = "Allow"
    # GetAuthorizationToken is account-level and cannot be scoped to a repository.
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid    = "PullThisImage"
    effect = "Allow"

    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:GetDownloadUrlForLayer",
      "ecr:BatchGetImage",
    ]

    resources = [aws_ecr_repository.this.arn]
  }

  # Only present when the service has secrets. The `:json_key::` suffix ECS uses
  # to pick a key is not part of the resource ARN, so it is cut off (a Secrets
  # Manager ARN has 7 colon-separated parts before it).
  dynamic "statement" {
    for_each = length(local.secrets_manager_arns) > 0 ? [1] : []

    content {
      sid       = "ReadSecretsManagerSecrets"
      effect    = "Allow"
      actions   = ["secretsmanager:GetSecretValue"]
      resources = local.secrets_manager_arns
    }
  }

  dynamic "statement" {
    for_each = length(local.ssm_parameter_arns) > 0 ? [1] : []

    content {
      sid       = "ReadSsmParameters"
      effect    = "Allow"
      actions   = ["ssm:GetParameters"]
      resources = local.ssm_parameter_arns
    }
  }

  statement {
    sid    = "WriteThisLogGroup"
    effect = "Allow"

    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
    ]

    resources = ["${aws_cloudwatch_log_group.this.arn}:*"]
  }
}

resource "aws_iam_role" "execution" {
  name               = "${var.name}-execution"
  description        = "Used by the ECS agent to pull the image and create log streams"
  assume_role_policy = data.aws_iam_policy_document.task_assume.json

  tags = var.tags
}

resource "aws_iam_role_policy" "execution" {
  name   = "pull-and-log"
  role   = aws_iam_role.execution.id
  policy = data.aws_iam_policy_document.execution.json
}

# Separate from the execution role and deliberately empty: this is what the
# application itself can do, and right now it calls no AWS API. Attach policies
# here — never to the execution role — when that changes.
resource "aws_iam_role" "task" {
  name               = "${var.name}-task"
  description        = "Assumed by the application container itself"
  assume_role_policy = data.aws_iam_policy_document.task_assume.json

  tags = var.tags
}

# ---------------------------------------------------------------------------
# Task definition and service
# ---------------------------------------------------------------------------

resource "aws_ecs_task_definition" "this" {
  family             = var.name
  network_mode       = "awsvpc"
  execution_role_arn = aws_iam_role.execution.arn
  task_role_arn      = aws_iam_role.task.arn

  container_definitions = jsonencode([
    {
      name  = var.name
      image = "${aws_ecr_repository.this.repository_url}:${var.image_tag}"
      cpu   = var.task_cpu
      # Hard limit. The task is killed if it exceeds this, which is the point:
      # one leaking container should not take the host and its neighbours down.
      memory    = var.task_memory
      essential = true

      portMappings = [
        {
          containerPort = var.container_port
          hostPort      = var.container_port # awsvpc: must match, the task has its own IP
          protocol      = "tcp"
        }
      ]

      environment = [
        for k, v in var.environment : { name = k, value = v }
      ]

      secrets = [
        for k, v in var.secrets : { name = k, valueFrom = v }
      ]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.this.name
          "awslogs-region"        = data.aws_region.current.name
          "awslogs-stream-prefix" = "ecs"
        }
      }

      # Container-level check as well as the load balancer's. This one catches a
      # process that is up but wedged, before the ALB has drained its interval.
      healthCheck = {
        command     = ["CMD-SHELL", "wget -qO- http://localhost:${var.container_port}${var.health_check_path} || exit 1"]
        interval    = 30
        timeout     = 5
        retries     = 3
        startPeriod = 20
      }

      linuxParameters = {
        initProcessEnabled = true # reap zombies; without it PID 1 ignores SIGTERM

        capabilities = {
          drop = ["ALL"]
          add  = var.linux_capabilities
        }

        # In memory, so it counts against the task's memory limit and is gone
        # when the task stops.
        tmpfs = [
          for path, size in var.tmpfs_mounts : {
            containerPath = path
            size          = size
            mountOptions  = ["rw", "nosuid", "nodev", "noexec", "mode=1777"]
          }
        ]
      }

      # Writes go to the tmpfs mounts above; anything else fails.
      readonlyRootFilesystem = true
    }
  ])

  tags = var.tags
}

resource "aws_ecs_service" "this" {
  name            = var.name
  cluster         = var.cluster_id
  task_definition = aws_ecs_task_definition.this.arn
  desired_count   = var.desired_count

  capacity_provider_strategy {
    capacity_provider = var.capacity_provider_name
    weight            = 1
    base              = 0
  }

  # 100/200 lets a replacement task start before the old one is drained. Each task
  # needs a network interface of its own, so on hosts with none free the capacity
  # provider has to add a host first.
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200

  # Without this a bad image sits in a crash loop until someone notices.
  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  network_configuration {
    subnets         = var.task_subnet_ids
    security_groups = [aws_security_group.tasks.id]
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.this.arn
    container_name   = var.name
    container_port   = var.container_port
  }

  health_check_grace_period_seconds = 60
  wait_for_steady_state             = true

  tags = var.tags

  # The listener must exist before the service registers targets, and the target
  # group is only usable once attached to the load balancer.
  depends_on = [aws_lb_listener.http, aws_lb_listener.https]

  lifecycle {
    # The CI pipeline deploys by registering a new task definition revision.
    # Terraform owns the shape of the service, not which build is live.
    ignore_changes = [task_definition, desired_count]

    # A different target type needs a different network mode, which an update
    # would miss because task_definition is ignored. Keyed on the ARN, so changing
    # the target group in place (health checks, tags) leaves the service alone.
    replace_triggered_by = [aws_lb_target_group.this.arn]
  }
}

# ---------------------------------------------------------------------------
# Alarms
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "unhealthy_hosts" {
  count = var.enable_alarms ? 1 : 0

  alarm_name          = "${var.name}-unhealthy-targets"
  alarm_description   = "At least one target has been failing its health check for two minutes."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"

  dimensions = {
    TargetGroup  = aws_lb_target_group.this.arn_suffix
    LoadBalancer = aws_lb.this.arn_suffix
  }

  tags = var.tags
}

# Alarms on the ratio, not the count. A fixed count of 5xx means one thing at ten
# requests a minute and something else entirely at ten thousand.
resource "aws_cloudwatch_metric_alarm" "error_rate" {
  count = var.enable_alarms ? 1 : 0

  alarm_name          = "${var.name}-5xx-rate"
  alarm_description   = "More than 5% of requests returned 5xx from the application over five minutes."
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  threshold           = 5
  treat_missing_data  = "notBreaching"

  metric_query {
    id          = "error_rate"
    expression  = "100 * (errors / IF(requests > 0, requests, 1))"
    label       = "5xx rate (%)"
    return_data = true
  }

  metric_query {
    id = "errors"

    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_Target_5XX_Count"
      period      = 300
      stat        = "Sum"

      dimensions = {
        TargetGroup  = aws_lb_target_group.this.arn_suffix
        LoadBalancer = aws_lb.this.arn_suffix
      }
    }
  }

  metric_query {
    id = "requests"

    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "RequestCount"
      period      = 300
      stat        = "Sum"

      dimensions = {
        TargetGroup  = aws_lb_target_group.this.arn_suffix
        LoadBalancer = aws_lb.this.arn_suffix
      }
    }
  }

  tags = var.tags
}
