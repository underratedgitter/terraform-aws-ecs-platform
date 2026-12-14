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

  container_port    = var.container_port
  image_tag         = var.image_tag
  desired_count     = var.desired_count
  health_check_path = var.health_check_path

  task_cpu    = 256
  task_memory = 512

  environment = {
    NODE_ENV = "production"
    PORT     = tostring(var.container_port)
  }
}
