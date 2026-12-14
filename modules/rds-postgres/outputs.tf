output "address" {
  description = "Hostname to connect to."
  value       = aws_db_instance.this.address
}

output "port" {
  description = "Port to connect to."
  value       = aws_db_instance.this.port
}

output "db_name" {
  description = "Name of the initial database."
  value       = aws_db_instance.this.db_name
}

output "secret_arn" {
  description = "Secrets Manager secret holding the master credentials as JSON with `username` and `password` keys. Reference one key as \"<arn>:password::\" in the service module's `secrets`."
  value       = aws_db_instance.this.master_user_secret[0].secret_arn
}

output "security_group_id" {
  description = "Security group on the database."
  value       = aws_security_group.this.id
}
