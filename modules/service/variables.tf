variable "name" {
  description = "Name prefix applied to every resource in this module."
  type        = string
}

variable "vpc_id" {
  description = "VPC the load balancer and target group live in."
  type        = string
}

variable "public_subnet_ids" {
  description = "Public subnets for the load balancer. At least two, in different AZs."
  type        = list(string)
}

variable "cluster_id" {
  description = "ECS cluster to run the service on."
  type        = string
}

variable "capacity_provider_name" {
  description = "Capacity provider to place tasks with."
  type        = string
}

variable "task_subnet_ids" {
  description = "Subnets for the tasks' network interfaces: the ones the container hosts run in. Task interfaces never get a public IP, so tasks reach the internet only from private subnets behind a NAT gateway."
  type        = list(string)
}

variable "certificate_arn" {
  description = "ARN of an existing ACM certificate (in this region) for the HTTPS listener. Setting it turns HTTPS on and makes port 80 redirect to 443."
  type        = string
  default     = null
}

variable "domain_name" {
  description = "Hostname the service is served on. Without certificate_arn, this module requests an ACM certificate for it and validates it by DNS, which needs route53_zone_id. With route53_zone_id it also creates the alias record."
  type        = string
  default     = null
}

variable "route53_zone_id" {
  description = "Route 53 hosted zone that holds domain_name. Optional: leave null to manage DNS elsewhere."
  type        = string
  default     = null
}

variable "ssl_policy" {
  description = "TLS policy for the HTTPS listener."
  type        = string
  default     = "ELBSecurityPolicy-TLS13-1-2-2021-06"
}

variable "deletion_protection" {
  description = "Protect the load balancer from deletion. `terraform destroy` fails until it is switched off, which is what production wants."
  type        = bool
  default     = false
}

variable "enable_access_logs" {
  description = "Store the load balancer's access logs in an S3 bucket this module creates."
  type        = bool
  default     = false
}

variable "access_log_retention_days" {
  description = "Days to keep load balancer access logs before S3 expires them."
  type        = number
  default     = 30

  validation {
    condition     = var.access_log_retention_days >= 1 && floor(var.access_log_retention_days) == var.access_log_retention_days
    error_message = "access_log_retention_days must be a whole number of at least 1."
  }
}

variable "container_port" {
  description = "Port the application listens on inside the container."
  type        = number
  default     = 3000
}

variable "image_tag" {
  description = "Tag to deploy from the ECR repository this module creates. Tags are immutable: each can be pushed once."
  type        = string
  default     = "latest"
}

variable "desired_count" {
  description = "How many copies of the task to run."
  type        = number
  default     = 1
}

variable "task_cpu" {
  description = "CPU units reserved per task (1024 = one vCPU). A t3.micro has 2048 to hand out."
  type        = number
  default     = 256
}

variable "task_memory" {
  description = "Hard memory limit in MiB. A t3.micro leaves roughly 700 MiB after the ECS agent."
  type        = number
  default     = 256
}

variable "tmpfs_mounts" {
  description = "Writable in-memory paths, as { absolute_path = size_in_mib }. The rest of the container's filesystem is read-only. What is written there counts against task_memory."
  type        = map(number)
  default     = { "/tmp" = 64 }

  validation {
    condition     = alltrue([for path in keys(var.tmpfs_mounts) : can(regex("^/.", path))])
    error_message = "Every tmpfs mount must be an absolute path below /."
  }

  validation {
    condition     = alltrue([for size in values(var.tmpfs_mounts) : size >= 1 && floor(size) == size])
    error_message = "Every tmpfs size must be a whole number of MiB, at least 1."
  }
}

variable "linux_capabilities" {
  description = "Linux capabilities to give back after dropping all of them, for example [\"SETUID\", \"SETGID\"] for an image that starts as root and switches user."
  type        = list(string)
  default     = []

  validation {
    condition     = !contains(var.linux_capabilities, "ALL")
    error_message = "List the capabilities the container needs instead of ALL."
  }
}

variable "health_check_path" {
  description = "Path the load balancer polls to decide whether a task is in service."
  type        = string
  default     = "/health"
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention. Never leave this unset — the default is forever, and it bills forever."
  type        = number
  default     = 14
}

variable "environment" {
  description = "Plain environment variables for the container. Anything secret belongs in Secrets Manager or SSM Parameter Store, referenced through `secrets` instead."
  type        = map(string)
  default     = {}
}

variable "secrets" {
  description = <<-EOT
    Secrets injected into the container as environment variables, as
    { ENV_NAME = value_from }. `value_from` is a Secrets Manager ARN, optionally
    followed by `:json_key::` to pick one key of a JSON secret, or an SSM
    Parameter Store ARN. ECS reads them at task start using the execution role,
    which gets read access to exactly these and nothing else.
  EOT
  type        = map(string)
  default     = {}

  validation {
    condition = alltrue([
      for v in values(var.secrets) :
      startswith(v, "arn:aws:secretsmanager:") || startswith(v, "arn:aws:ssm:")
    ])
    error_message = "Every secret must be a Secrets Manager or SSM Parameter Store ARN."
  }
}

variable "autoscaling" {
  description = <<-EOT
    Scale the number of tasks with load. null (the default) keeps `desired_count`
    fixed. `cpu_target` is the average CPU % to hold; `requests_per_target`, if
    set, also scales on requests per task per minute and the larger demand wins.
    Tasks need host capacity: the cluster's capacity provider adds hosts up to its
    ASG `max_size`, and past that tasks stay pending.
  EOT
  type = object({
    min_capacity        = number
    max_capacity        = number
    cpu_target          = optional(number, 60)
    requests_per_target = optional(number)
  })
  default = null

  validation {
    condition     = var.autoscaling == null || (var.autoscaling.min_capacity >= 1 && var.autoscaling.max_capacity >= var.autoscaling.min_capacity)
    error_message = "autoscaling needs 1 <= min_capacity <= max_capacity."
  }

  validation {
    condition     = var.autoscaling == null || (var.autoscaling.cpu_target > 0 && var.autoscaling.cpu_target <= 100)
    error_message = "autoscaling.cpu_target is a percentage: above 0 and at most 100."
  }
}

variable "alarm_email" {
  description = "Email address subscribed to the alarm topic. AWS sends a confirmation link that must be clicked before anything is delivered. null creates the topic with no subscriber, for you to subscribe whatever you use (chat, pager)."
  type        = string
  default     = null
}

variable "enable_alarms" {
  description = "Create CloudWatch alarms (5xx rate, unhealthy targets, task CPU and memory) and the SNS topic they notify. The free tier covers ten alarms."
  type        = bool
  default     = true
}

variable "tags" {
  description = "Tags applied to every resource in this module."
  type        = map(string)
  default     = {}
}
