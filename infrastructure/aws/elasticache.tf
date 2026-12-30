resource "aws_elasticache_subnet_group" "main" {
  name       = "${local.name}-redis"
  subnet_ids = aws_subnet.data[*].id
}

resource "aws_elasticache_parameter_group" "main" {
  name   = "${local.name}-redis${split(".", var.redis_engine_version)[0]}"
  family = "redis${split(".", var.redis_engine_version)[0]}"

  # Celery broker messages must never be evicted silently.
  parameter {
    name  = "maxmemory-policy"
    value = "noeviction"
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "random_password" "redis_auth" {
  # ElastiCache AUTH tokens: 16-128 printable chars; alphanumerics keep the
  # rediss:// URL free of characters that would need percent-encoding.
  length  = 48
  special = false
}

resource "aws_elasticache_replication_group" "main" {
  replication_group_id = "${local.name}-redis"
  description          = "Cadmus Celery broker and result backend"

  engine               = "redis"
  engine_version       = var.redis_engine_version
  node_type            = var.redis_node_type
  port                 = local.redis_port
  parameter_group_name = aws_elasticache_parameter_group.main.name

  num_cache_clusters         = 1 + var.redis_replicas
  automatic_failover_enabled = var.redis_replicas > 0
  multi_az_enabled           = var.redis_replicas > 0

  subnet_group_name  = aws_elasticache_subnet_group.main.name
  security_group_ids = [aws_security_group.redis.id]

  at_rest_encryption_enabled = true
  transit_encryption_enabled = true
  transit_encryption_mode    = "required"
  auth_token                 = random_password.redis_auth.result

  snapshot_retention_limit = 0
  apply_immediately        = true
}

# Full Celery URLs, injected as CADMUS_REDIS_BROKER_URL /
# CADMUS_REDIS_RESULT_BACKEND_URL. ElastiCache certificates chain to a public
# Amazon CA, so certificate verification works with the image's CA store.
resource "aws_secretsmanager_secret" "redis" {
  name                    = "${var.project}/${var.environment}/redis"
  recovery_window_in_days = 0
}

locals {
  redis_base_url = "rediss://:${random_password.redis_auth.result}@${aws_elasticache_replication_group.main.primary_endpoint_address}:${local.redis_port}"
}

resource "aws_secretsmanager_secret_version" "redis" {
  secret_id = aws_secretsmanager_secret.redis.id
  secret_string = jsonencode({
    broker_url         = "${local.redis_base_url}/0?ssl_cert_reqs=CERT_REQUIRED"
    result_backend_url = "${local.redis_base_url}/1?ssl_cert_reqs=CERT_REQUIRED"
  })
}
