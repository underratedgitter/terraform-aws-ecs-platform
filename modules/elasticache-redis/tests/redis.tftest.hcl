# Offline: the AWS provider is mocked, so this needs no credentials and creates nothing.
mock_provider "aws" {
  mock_resource "aws_elasticache_replication_group" {
    defaults = {
      primary_endpoint_address = "master.app.abc123.aps1.cache.amazonaws.com"
      port                     = 6379
    }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = {
      arn = "arn:aws:secretsmanager:ap-south-1:123456789012:secret:app-dev/redis-auth-AbCdEf"
    }
  }
}

variables {
  name                       = "app-dev"
  vpc_id                     = "vpc-0123456789abcdef0"
  subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
  allowed_security_group_ids = ["sg-0123456789abcdef0"]
}

run "encrypted_authenticated_single_node" {
  command = apply

  assert {
    condition     = aws_elasticache_replication_group.this.at_rest_encryption_enabled == "true" && aws_elasticache_replication_group.this.transit_encryption_enabled == true
    error_message = "encryption at rest and in transit must be on"
  }
  assert {
    condition     = length(random_password.auth.result) == 48 && aws_elasticache_replication_group.this.auth_token == random_password.auth.result
    error_message = "the cache must require the generated AUTH token"
  }
  assert {
    condition     = aws_elasticache_replication_group.this.automatic_failover_enabled == false
    error_message = "a single node cannot fail over"
  }
}

run "replicas_turn_failover_on" {
  command = apply

  variables {
    num_cache_clusters = 2
  }

  assert {
    condition     = aws_elasticache_replication_group.this.automatic_failover_enabled == true && aws_elasticache_replication_group.this.multi_az_enabled == true
    error_message = "two or more nodes must fail over across AZs"
  }
}

run "secret_carries_token_host_and_port" {
  command = apply

  assert {
    condition = (
      jsondecode(aws_secretsmanager_secret_version.auth.secret_string).auth_token == random_password.auth.result &&
      jsondecode(aws_secretsmanager_secret_version.auth.secret_string).host == "master.app.abc123.aps1.cache.amazonaws.com" &&
      jsondecode(aws_secretsmanager_secret_version.auth.secret_string).port == 6379
    )
    error_message = "the secret must hold auth_token, host and port"
  }
}

run "only_listed_security_groups_can_connect" {
  command = apply

  assert {
    condition = alltrue([
      for r in aws_vpc_security_group_ingress_rule.from_clients :
      r.from_port == 6379 && r.cidr_ipv4 == null && r.referenced_security_group_id != null
    ])
    error_message = "rules must be port 6379 from a security group, never a CIDR"
  }
}

run "node_count_is_bounded" {
  command = plan

  variables {
    num_cache_clusters = 0
  }

  expect_failures = [var.num_cache_clusters]
}
