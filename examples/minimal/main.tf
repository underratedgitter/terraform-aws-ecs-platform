# The smallest working deployment: a VPC, one container host and a service behind
# a load balancer on plain HTTP. No NAT gateway, no database. Copy this directory,
# change the `source` paths to point at this repository, and `terraform apply`.
#
# Needs `terraform init` with a backend of your choice; this example uses local
# state so it can be validated without credentials.

terraform {
  required_version = ">= 1.17.1"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.72"
    }
  }
}

provider "aws" {
  region = "ap-south-1"
}

locals {
  name = "minimal-demo"
}

module "network" {
  source = "../../modules/network"

  name = local.name
}

module "cluster" {
  source = "../../modules/ecs-cluster"

  name       = local.name
  vpc_id     = module.network.vpc_id
  subnet_ids = module.network.workload_subnet_ids

  # The hosts sit in public subnets (no NAT), so they need a public IP to reach ECR.
  associate_public_ip = module.network.workload_needs_public_ip
}

module "service" {
  source = "../../modules/service"

  name              = local.name
  vpc_id            = module.network.vpc_id
  public_subnet_ids = module.network.public_subnet_ids

  cluster_id                 = module.cluster.cluster_id
  capacity_provider_name     = module.cluster.capacity_provider_name
  instance_security_group_id = module.cluster.instance_security_group_id
}

output "url" {
  description = "Where the service answers. Empty until an image is pushed to the ECR repository."
  value       = module.service.url
}

output "ecr_repository_url" {
  description = "Push your image here, tagged with the service's image_tag (default `latest`)."
  value       = module.service.ecr_repository_url
}
