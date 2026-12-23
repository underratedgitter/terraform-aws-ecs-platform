output "url" {
  description = "Public URL of the service: the domain over HTTPS when one is set, else the load balancer's own name."
  value       = local.https_enabled ? "https://${coalesce(var.domain_name, aws_lb.this.dns_name)}" : "http://${aws_lb.this.dns_name}"
}

output "alb_dns_name" {
  description = "DNS name of the load balancer, for a CNAME or Route 53 alias."
  value       = aws_lb.this.dns_name
}

output "alb_zone_id" {
  description = "Hosted zone ID of the load balancer, needed for a Route 53 alias record."
  value       = aws_lb.this.zone_id
}

output "access_logs_bucket" {
  description = "S3 bucket holding the load balancer's access logs, or null when they are off."
  value       = one(aws_s3_bucket.alb_logs[*].id)
}

output "ecr_repository_url" {
  description = "Push builds here. This is what the CI pipeline needs."
  value       = aws_ecr_repository.this.repository_url
}

output "ecr_repository_arn" {
  description = "ARN of the ECR repository, for scoping a CI push policy."
  value       = aws_ecr_repository.this.arn
}

output "service_name" {
  description = "ECS service name, for `aws ecs update-service` from CI."
  value       = aws_ecs_service.this.name
}

output "task_definition_family" {
  description = "Task definition family. CI registers new revisions against this."
  value       = aws_ecs_task_definition.this.family
}

output "task_security_group_id" {
  description = "Security group on the tasks. Allow it on whatever the application connects to."
  value       = aws_security_group.tasks.id
}

output "log_group_name" {
  description = "CloudWatch log group carrying container output."
  value       = aws_cloudwatch_log_group.this.name
}

output "alarm_topic_arn" {
  description = "SNS topic every alarm notifies, or null when alarms are off. Subscribe chat or paging endpoints to it."
  value       = var.enable_alarms ? aws_sns_topic.alarms[0].arn : null
}
