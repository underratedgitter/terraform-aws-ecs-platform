locals {
  name = "${var.project}-${var.environment}"
}

# What differs from envs/dev, and why:
#   - NAT gateway on, hosts in private subnets with no public IP.
#   - Two hosts and two tasks, so one host failing is not an outage.
#   - HTTPS required, load balancer protected from deletion.
#   - VPC flow logs on.
module "network" {
  source = "../../modules/network"

  name               = local.name
  vpc_cidr           = var.vpc_cidr
  az_count           = 2
  enable_nat_gateway = true
  enable_flow_logs   = true
}

module "cluster" {
  source = "../../modules/ecs-cluster"

  name       = local.name
  vpc_id     = module.network.vpc_id
  subnet_ids = module.network.workload_subnet_ids

  # Private subnets: outbound goes through the NAT gateway, nothing has a public IP.
  associate_public_ip = module.network.workload_needs_public_ip

  instance_type      = var.instance_type
  min_size           = 2
  max_size           = 4
  desired_capacity   = 2
  container_insights = true
}

module "postgres" {
  count  = var.enable_postgres ? 1 : 0
  source = "../../modules/rds-postgres"

  name                       = local.name
  vpc_id                     = module.network.vpc_id
  subnet_ids                 = module.network.private_subnet_ids
  allowed_security_group_ids = [module.cluster.instance_security_group_id]

  multi_az              = true
  deletion_protection   = true
  backup_retention_days = 14
}

module "redis" {
  count  = var.enable_redis ? 1 : 0
  source = "../../modules/elasticache-redis"

  name                       = local.name
  vpc_id                     = module.network.vpc_id
  subnet_ids                 = module.network.private_subnet_ids
  allowed_security_group_ids = [module.cluster.instance_security_group_id]
  num_cache_clusters         = 2
}

locals {
  data_store_environment = merge(
    var.enable_postgres ? {
      DB_HOST = module.postgres[0].address
      DB_PORT = tostring(module.postgres[0].port)
      DB_NAME = module.postgres[0].db_name
    } : {},
    var.enable_redis ? {
      REDIS_HOST = module.redis[0].address
      REDIS_PORT = tostring(module.redis[0].port)
    } : {},
  )

  data_store_secrets = merge(
    var.enable_postgres ? {
      DB_USER     = "${module.postgres[0].secret_arn}:username::"
      DB_PASSWORD = "${module.postgres[0].secret_arn}:password::"
    } : {},
    var.enable_redis ? {
      REDIS_AUTH_TOKEN = "${module.redis[0].secret_arn}:auth_token::"
    } : {},
  )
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
  certificate_arn = var.certificate_arn

  deletion_protection = true
  log_retention_days  = 90

  enable_access_logs        = var.enable_access_logs
  access_log_retention_days = 90

  container_port    = var.container_port
  image_tag         = var.image_tag
  desired_count     = var.desired_count
  health_check_path = var.health_check_path

  task_cpu    = 256
  task_memory = 512

  environment = merge(local.data_store_environment, {
    NODE_ENV = "production"
    PORT     = tostring(var.container_port)
  })
  secrets = local.data_store_secrets

  alarm_email = var.alarm_email

  # Hold at least desired_count tasks and add up to the maximum under load. The
  # cluster's ASG (max 4 hosts) has room for roughly 3 tasks of this size per host.
  autoscaling = {
    min_capacity = var.desired_count
    max_capacity = var.max_task_count
  }
}
