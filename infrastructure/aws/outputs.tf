output "public_url" {
  value = local.public_web_url
}

output "alb_dns_name" {
  description = "Point domain_name here (CNAME or alias) when DNS is outside Route 53."
  value       = aws_lb.main.dns_name
}

output "certificate_validation_records" {
  description = "Add these at the DNS provider when route53_zone_id is empty."
  value = local.https_enabled ? [
    for o in aws_acm_certificate.main[0].domain_validation_options : {
      name  = o.resource_record_name
      type  = o.resource_record_type
      value = o.resource_record_value
    }
  ] : []
}

output "ecr_repositories" {
  value = { for k, r in aws_ecr_repository.main : k => r.repository_url }
}

output "artifacts_bucket" {
  value = aws_s3_bucket.artifacts.bucket
}

output "cluster_name" {
  value = aws_ecs_cluster.main.name
}

output "app_secret_arn" {
  description = "Set third-party credentials here (see README)."
  value       = aws_secretsmanager_secret.app.arn
}

# Network settings for `aws ecs run-task` (db-bootstrap, migrate, one-off
# worker commands).
output "run_task_network_configuration" {
  value = jsonencode({
    awsvpcConfiguration = {
      subnets        = aws_subnet.app[*].id
      securityGroups = [aws_security_group.migration.id]
      assignPublicIp = "DISABLED"
    }
  })
}

output "worker_run_task_network_configuration" {
  value = jsonencode({
    awsvpcConfiguration = {
      subnets        = aws_subnet.app[*].id
      securityGroups = [aws_security_group.worker.id]
      assignPublicIp = "DISABLED"
    }
  })
}
