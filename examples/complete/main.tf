# Everything switched on: HTTPS on your own domain, a NAT gateway with the hosts
# in private subnets, PostgreSQL, Redis, task autoscaling and alarm email. This is
# roughly what envs/prod does; see the README cost table before applying it.
#
# Needs an existing Route 53 hosted zone for `domain_name`.

terraform {
  required_version = ">= 1.17.1"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.72"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
  }
}

provider "aws" {
  region = "ap-south-1"
}

variable "domain_name" {
  description = "Fully qualified name the service answers on, e.g. app.example.com."
  type        = string
}

variable "route53_zone_id" {
  description = "Hosted zone that contains domain_name. The certificate is validated and the alias record created there."
  type        = string
}

variable "alarm_email" {
  description = "Address that receives alarm notifications (AWS sends a confirmation link first)."
  type        = string
}

locals {
  name = "complete-demo"
}

module "network" {
  source = "../../modules/network"

  name               = local.name
  enable_nat_gateway = true
  enable_flow_logs   = true
}

module "cluster" {
  source = "../../modules/ecs-cluster"

  name       = local.name
  vpc_id     = module.network.vpc_id
  subnet_ids = module.network.workload_subnet_ids

  associate_public_ip = module.network.workload_needs_public_ip

  instance_type    = "t3.small"
  min_size         = 2
  max_size         = 4
  desired_capacity = 2
}

module "postgres" {
  source = "../../modules/rds-postgres"

  name                       = local.name
  vpc_id                     = module.network.vpc_id
  subnet_ids                 = module.network.private_subnet_ids
  allowed_security_group_ids = [module.cluster.instance_security_group_id]
}

module "redis" {
  source = "../../modules/elasticache-redis"

  name                       = local.name
  vpc_id                     = module.network.vpc_id
  subnet_ids                 = module.network.private_subnet_ids
  allowed_security_group_ids = [module.cluster.instance_security_group_id]
}

module "service" {
  source = "../../modules/service"

  name              = local.name
  vpc_id            = module.network.vpc_id
  public_subnet_ids = module.network.public_subnet_ids

  cluster_id                 = module.cluster.cluster_id
  capacity_provider_name     = module.cluster.capacity_provider_name
  instance_security_group_id = module.cluster.instance_security_group_id

  domain_name     = var.domain_name
  route53_zone_id = var.route53_zone_id

  deletion_protection = true
  desired_count       = 2

  # Connection details are plain environment variables; the passwords are injected
  # from Secrets Manager by ECS and never appear in the task definition.
  environment = {
    DB_HOST    = module.postgres.address
    DB_PORT    = tostring(module.postgres.port)
    DB_NAME    = module.postgres.db_name
    REDIS_HOST = module.redis.address
    REDIS_PORT = tostring(module.redis.port)
  }
  secrets = {
    DB_USER          = "${module.postgres.secret_arn}:username::"
    DB_PASSWORD      = "${module.postgres.secret_arn}:password::"
    REDIS_AUTH_TOKEN = "${module.redis.secret_arn}:auth_token::"
  }

  autoscaling = {
    min_capacity = 2
    max_capacity = 6
  }

  alarm_email = var.alarm_email
}

output "url" {
  value = module.service.url
}

output "ecr_repository_url" {
  value = module.service.ecr_repository_url
}
