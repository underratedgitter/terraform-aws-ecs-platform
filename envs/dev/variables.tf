variable "project" {
  description = "Project name. Prefixes every resource name."
  type        = string
  default     = "ecs-platform"
}

variable "environment" {
  description = "Environment name. Part of every resource name, so dev and prod can share an account without colliding."
  type        = string
  default     = "dev"
}

variable "region" {
  description = "AWS region."
  type        = string
  default     = "ap-south-1"
}

variable "vpc_cidr" {
  description = "CIDR for the VPC."
  type        = string
  default     = "10.20.0.0/16"
}

variable "enable_nat_gateway" {
  description = "See modules/network. False keeps this inside roughly the free tier; true is what production wants."
  type        = bool
  default     = false
}

variable "domain_name" {
  description = "Hostname to serve the service on over HTTPS. With route53_zone_id this creates the ACM certificate, its DNS validation and the alias record."
  type        = string
  default     = null
}

variable "route53_zone_id" {
  description = "Route 53 hosted zone containing domain_name. Leave null to manage DNS yourself and pass certificate_arn."
  type        = string
  default     = null
}

variable "certificate_arn" {
  description = "Existing ACM certificate for the HTTPS listener. Setting it, or domain_name, turns HTTPS on and redirects port 80 to 443."
  type        = string
  default     = null
}

variable "instance_type" {
  description = "Container host instance type."
  type        = string
  default     = "t3.micro"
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
  description = "Number of tasks to run."
  type        = number
  default     = 1
}

variable "health_check_path" {
  description = "Load balancer health check path."
  type        = string
  default     = "/health"
}

variable "enable_postgres" {
  description = "Create an RDS PostgreSQL instance in the private subnets, reachable only from the service's tasks. Credentials reach the container as DB_USER and DB_PASSWORD from Secrets Manager."
  type        = bool
  default     = false
}

variable "enable_redis" {
  description = "Create an ElastiCache Redis replication group in the private subnets, reachable only from the service's tasks. The AUTH token reaches the container as REDIS_AUTH_TOKEN from Secrets Manager; connect over TLS (rediss://)."
  type        = bool
  default     = false
}

variable "alarm_email" {
  description = "Email address for alarm notifications. AWS emails a confirmation link first. null still creates the SNS topic (output alarm_topic_arn) for you to subscribe."
  type        = string
  default     = null
}
