variable "project" {
  description = "Project name. Prefixes every resource name."
  type        = string
  default     = "ecs-platform"
}

variable "environment" {
  description = "Environment name. Part of every resource name, so prod and dev can share an account without colliding."
  type        = string
  default     = "prod"
}

variable "region" {
  description = "AWS region."
  type        = string
  default     = "ap-south-1"
}

variable "vpc_cidr" {
  description = "CIDR for the VPC. Different from envs/dev (10.20.0.0/16) so the two can be peered later."
  type        = string
  default     = "10.30.0.0/16"
}

variable "instance_type" {
  description = "Container host instance type. Larger than dev's t3.micro: two hosts must each fit the whole workload when one is lost."
  type        = string
  default     = "t3.small"
}

variable "container_port" {
  description = "Port the application listens on."
  type        = number
  default     = 3000
}

variable "image_tag" {
  description = "Image tag to deploy on the next apply. CI deploys by registering a new task revision, so this is the bootstrap value only."
  type        = string
  default     = "latest"
}

variable "desired_count" {
  description = "Number of tasks. Two so a lost host or a rolling deploy never takes the service to zero."
  type        = number
  default     = 2

  validation {
    condition     = var.desired_count >= 2
    error_message = "Production runs at least two tasks."
  }
}

variable "health_check_path" {
  description = "Load balancer health check path."
  type        = string
  default     = "/health"
}

variable "domain_name" {
  description = "Hostname to serve the service on over HTTPS. Production is HTTPS-only: set this, certificate_arn, or both."
  type        = string
  default     = null

  validation {
    condition     = var.domain_name != null || var.certificate_arn != null
    error_message = "Production must serve HTTPS: set domain_name (with route53_zone_id) or certificate_arn."
  }
}

variable "route53_zone_id" {
  description = "Route 53 hosted zone containing domain_name. Leave null to manage DNS yourself and pass certificate_arn."
  type        = string
  default     = null
}

variable "certificate_arn" {
  description = "Existing ACM certificate for the HTTPS listener."
  type        = string
  default     = null
}

variable "enable_access_logs" {
  description = "Store the load balancer's access logs in S3 for 90 days."
  type        = bool
  default     = true
}

variable "enable_postgres" {
  description = "Create an RDS PostgreSQL instance in the private subnets, reachable only from the service's tasks. Credentials reach the container as DB_USER and DB_PASSWORD from Secrets Manager. Multi-AZ, deletion-protected, 14 days of backups."
  type        = bool
  default     = false
}

variable "enable_redis" {
  description = "Create an ElastiCache Redis replication group in the private subnets, reachable only from the service's tasks. The AUTH token reaches the container as REDIS_AUTH_TOKEN from Secrets Manager; connect over TLS (rediss://). Two nodes with automatic failover."
  type        = bool
  default     = false
}

variable "alarm_email" {
  description = "Email address for alarm notifications. AWS emails a confirmation link first. null still creates the SNS topic (output alarm_topic_arn) for you to subscribe."
  type        = string
  default     = null
}

variable "max_task_count" {
  description = "Most tasks autoscaling will run. The cluster's ASG max_size must have host room for them (2 tasks per t3.small: each needs a network interface of its own)."
  type        = number
  default     = 6

  validation {
    condition     = var.max_task_count >= var.desired_count
    error_message = "max_task_count must be at least desired_count."
  }
}
