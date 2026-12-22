output "address" {
  description = "Primary endpoint to connect to. TLS is required (use rediss://)."
  value       = aws_elasticache_replication_group.this.primary_endpoint_address
}

output "port" {
  description = "Port to connect to."
  value       = aws_elasticache_replication_group.this.port
}

output "secret_arn" {
  description = "Secrets Manager secret holding `auth_token`, `host` and `port` as JSON. Reference one key as \"<arn>:auth_token::\" in the service module's `secrets`."
  value       = aws_secretsmanager_secret.auth.arn
}

output "security_group_id" {
  description = "Security group on the cache."
  value       = aws_security_group.this.id
}
