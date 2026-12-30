resource "aws_ecs_cluster" "main" {
  name = local.name

  setting {
    name  = "containerInsights"
    value = "disabled"
  }
}

resource "aws_ecs_cluster_capacity_providers" "main" {
  cluster_name       = aws_ecs_cluster.main.name
  capacity_providers = ["FARGATE"]

  default_capacity_provider_strategy {
    capacity_provider = "FARGATE"
    weight            = 1
  }
}

resource "aws_cloudwatch_log_group" "main" {
  for_each = toset(["web", "api", "worker", "migration"])

  name              = "/ecs/${local.name}/${each.key}"
  retention_in_days = var.log_retention_days
}

locals {
  # Session cookies are Secure in staging/production (apps/api main.py), so
  # login only works there over HTTPS. Without a domain the demo runs as
  # "development" over plain HTTP.
  app_environment = local.https_enabled ? "production" : "development"

  db_environment = [
    { name = "CADMUS_DATABASE_HOST", value = aws_db_instance.main.address },
    { name = "CADMUS_DATABASE_PORT", value = tostring(aws_db_instance.main.port) },
    { name = "CADMUS_DATABASE_NAME", value = aws_db_instance.main.db_name },
    # libpq reads this directly; rds.force_ssl rejects plaintext anyway.
    # verify-full needs the RDS CA bundle in the image (not yet added).
    { name = "PGSSLMODE", value = "require" },
  ]

  backend_environment = concat(local.db_environment, [
    { name = "CADMUS_ENVIRONMENT", value = local.app_environment },
    { name = "CADMUS_VERSION", value = var.backend_image_tag },
    { name = "CADMUS_DATABASE_USER", value = "cadmus_app" },
    { name = "CADMUS_PUBLIC_WEB_URL", value = local.public_web_url },
    { name = "CADMUS_MAX_UPLOAD_SIZE_BYTES", value = tostring(var.max_upload_size_mb * 1024 * 1024) },
    { name = "CADMUS_OBJECT_STORAGE_ENDPOINT", value = "s3.${var.region}.amazonaws.com" },
    { name = "CADMUS_OBJECT_STORAGE_SECURE", value = "true" },
    { name = "CADMUS_OBJECT_STORAGE_BUCKET", value = aws_s3_bucket.artifacts.bucket },
    { name = "CADMUS_SMTP_HOST", value = var.smtp.host },
    { name = "CADMUS_SMTP_PORT", value = tostring(var.smtp.port) },
    { name = "CADMUS_SMTP_USERNAME", value = var.smtp.username },
    { name = "CADMUS_SMTP_USE_TLS", value = tostring(var.smtp.use_tls) },
    { name = "CADMUS_EMAIL_FROM", value = var.smtp.email_from },
    { name = "CADMUS_AI_SCHEMA_MODEL", value = var.ai_schema_model },
    { name = "CADMUS_GOOGLE_OAUTH_CLIENT_ID", value = var.google_oauth_client_id },
    { name = "CADMUS_GOOGLE_OAUTH_REDIRECT_URL", value = var.google_oauth_client_id == "" ? "" : "${local.public_web_url}/api/auth/google/callback" },
  ])

  backend_secrets = [
    { name = "CADMUS_DATABASE_PASSWORD", valueFrom = "${aws_secretsmanager_secret.db["app"].arn}:password::" },
    { name = "CADMUS_REDIS_BROKER_URL", valueFrom = "${aws_secretsmanager_secret.redis.arn}:broker_url::" },
    { name = "CADMUS_REDIS_RESULT_BACKEND_URL", valueFrom = "${aws_secretsmanager_secret.redis.arn}:result_backend_url::" },
    { name = "CADMUS_SMTP_PASSWORD", valueFrom = "${aws_secretsmanager_secret.app.arn}:smtp_password::" },
    { name = "CADMUS_ANTHROPIC_API_KEY", valueFrom = "${aws_secretsmanager_secret.app.arn}:anthropic_api_key::" },
    { name = "CADMUS_GOOGLE_OAUTH_CLIENT_SECRET", valueFrom = "${aws_secretsmanager_secret.app.arn}:google_oauth_client_secret::" },
    { name = "CADMUS_TELEGRAM_BOT_TOKEN", valueFrom = "${aws_secretsmanager_secret.app.arn}:telegram_bot_token::" },
  ]

  runtime_platform = {
    operating_system_family = "LINUX"
    cpu_architecture        = var.cpu_architecture
  }
}

# --- Task definitions ------------------------------------------------------

resource "aws_ecs_task_definition" "web" {
  family                   = "${local.name}-web"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.web.cpu
  memory                   = var.web.memory
  execution_role_arn       = aws_iam_role.execution["web"].arn
  task_role_arn            = aws_iam_role.task["web"].arn

  runtime_platform {
    operating_system_family = local.runtime_platform.operating_system_family
    cpu_architecture        = local.runtime_platform.cpu_architecture
  }

  container_definitions = jsonencode([{
    name         = "web"
    image        = local.web_image
    essential    = true
    portMappings = [{ containerPort = local.web_port, protocol = "tcp" }]
    environment = [
      # The ALB routes /api/* to the API target group, so nginx's /api/
      # proxy is unreachable here. Its upstream must still be a valid
      # address for nginx to start; loopback avoids a DNS dependency.
      { name = "CADMUS_API_UPSTREAM", value = "127.0.0.1:${local.api_port}" },
      { name = "CADMUS_MAX_UPLOAD_SIZE_MB", value = tostring(var.max_upload_size_mb) },
    ]
    healthCheck = {
      command     = ["CMD", "wget", "--quiet", "--spider", "http://127.0.0.1:${local.web_port}/healthz"]
      interval    = 30
      timeout     = 5
      retries     = 3
      startPeriod = 10
    }
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-region        = var.region
        awslogs-group         = aws_cloudwatch_log_group.main["web"].name
        awslogs-stream-prefix = "ecs"
      }
    }
  }])
}

resource "aws_ecs_task_definition" "api" {
  family                   = "${local.name}-api"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.api.cpu
  memory                   = var.api.memory
  execution_role_arn       = aws_iam_role.execution["backend"].arn
  task_role_arn            = aws_iam_role.task["api"].arn

  runtime_platform {
    operating_system_family = local.runtime_platform.operating_system_family
    cpu_architecture        = local.runtime_platform.cpu_architecture
  }

  container_definitions = jsonencode([{
    name         = "api"
    image        = local.backend_image
    essential    = true
    portMappings = [{ containerPort = local.api_port, protocol = "tcp" }]
    environment  = concat(local.backend_environment, [{ name = "CADMUS_NAME", value = "cadmus-api" }])
    secrets      = local.backend_secrets
    healthCheck = {
      command = [
        "CMD", "python", "-c",
        "import urllib.request; urllib.request.urlopen('http://127.0.0.1:${local.api_port}/health', timeout=2)",
      ]
      interval    = 30
      timeout     = 5
      retries     = 3
      startPeriod = 30
    }
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-region        = var.region
        awslogs-group         = aws_cloudwatch_log_group.main["api"].name
        awslogs-stream-prefix = "ecs"
      }
    }
  }])
}

resource "aws_ecs_task_definition" "worker" {
  family                   = "${local.name}-worker"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.worker.cpu
  memory                   = var.worker.memory
  execution_role_arn       = aws_iam_role.execution["backend"].arn
  task_role_arn            = aws_iam_role.task["worker"].arn

  runtime_platform {
    operating_system_family = local.runtime_platform.operating_system_family
    cpu_architecture        = local.runtime_platform.cpu_architecture
  }

  ephemeral_storage {
    size_in_gib = var.worker.ephemeral_storage
  }

  container_definitions = jsonencode([{
    name      = "worker"
    image     = local.backend_image
    essential = true
    command = [
      "celery", "--app", "cadmus_worker.celery_app:celery_app", "worker",
      "--loglevel", "INFO", "--concurrency", tostring(var.worker.concurrency),
    ]
    environment = concat(local.backend_environment, [{ name = "CADMUS_NAME", value = "cadmus-worker" }])
    secrets     = local.backend_secrets
    # Fargate caps stopTimeout at 120 s; long OCR runs rely on task retries.
    stopTimeout = 120
    healthCheck = {
      command = [
        "CMD-SHELL",
        "celery --app cadmus_worker.celery_app:celery_app inspect ping --timeout 5 --destination \"celery@$(python -c 'import socket; print(socket.gethostname())')\"",
      ]
      interval    = 60
      timeout     = 15
      retries     = 3
      startPeriod = 60
    }
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-region        = var.region
        awslogs-group         = aws_cloudwatch_log_group.main["worker"].name
        awslogs-stream-prefix = "ecs"
      }
    }
  }])
}

# One-off: `alembic upgrade head` as cadmus_migrator. Run once per release
# before updating the services (see README), never from service startup.
resource "aws_ecs_task_definition" "migrate" {
  family                   = "${local.name}-migrate"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 256
  memory                   = 512
  execution_role_arn       = aws_iam_role.execution["migration"].arn
  task_role_arn            = aws_iam_role.task["migration"].arn

  runtime_platform {
    operating_system_family = local.runtime_platform.operating_system_family
    cpu_architecture        = local.runtime_platform.cpu_architecture
  }

  container_definitions = jsonencode([{
    name      = "migrate"
    image     = local.backend_image
    essential = true
    command   = ["alembic", "upgrade", "head"]
    environment = concat(local.db_environment, [
      { name = "CADMUS_DATABASE_USER", value = "cadmus_migrator" },
    ])
    secrets = [
      { name = "CADMUS_DATABASE_PASSWORD", valueFrom = "${aws_secretsmanager_secret.db["migrator"].arn}:password::" },
    ]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-region        = var.region
        awslogs-group         = aws_cloudwatch_log_group.main["migration"].name
        awslogs-stream-prefix = "migrate"
      }
    }
  }])
}

# One-off: creates cadmus_app / cadmus_migrator with the master credentials.
resource "aws_ecs_task_definition" "db_bootstrap" {
  family                   = "${local.name}-db-bootstrap"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 256
  memory                   = 512
  execution_role_arn       = aws_iam_role.execution["migration"].arn
  task_role_arn            = aws_iam_role.task["migration"].arn

  runtime_platform {
    operating_system_family = local.runtime_platform.operating_system_family
    cpu_architecture        = local.runtime_platform.cpu_architecture
  }

  container_definitions = jsonencode([{
    name       = "db-bootstrap"
    image      = "postgres:${var.db_engine_version}-bookworm"
    essential  = true
    entryPoint = ["sh", "-c"]
    command    = [file("${path.module}/scripts/db-bootstrap.sh")]
    environment = [
      { name = "PGHOST", value = aws_db_instance.main.address },
      { name = "PGPORT", value = tostring(aws_db_instance.main.port) },
      { name = "PGDATABASE", value = aws_db_instance.main.db_name },
      { name = "PGSSLMODE", value = "require" },
    ]
    secrets = [
      { name = "PGUSER", valueFrom = "${aws_db_instance.main.master_user_secret[0].secret_arn}:username::" },
      { name = "PGPASSWORD", valueFrom = "${aws_db_instance.main.master_user_secret[0].secret_arn}:password::" },
      { name = "APP_PASSWORD", valueFrom = "${aws_secretsmanager_secret.db["app"].arn}:password::" },
      { name = "MIGRATOR_PASSWORD", valueFrom = "${aws_secretsmanager_secret.db["migrator"].arn}:password::" },
    ]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-region        = var.region
        awslogs-group         = aws_cloudwatch_log_group.main["migration"].name
        awslogs-stream-prefix = "db-bootstrap"
      }
    }
  }])
}

# --- Services --------------------------------------------------------------

resource "aws_ecs_service" "web" {
  name            = "web"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.web.arn
  desired_count   = var.web.desired_count
  launch_type     = "FARGATE"

  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200
  health_check_grace_period_seconds  = 60
  propagate_tags                     = "SERVICE"

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  network_configuration {
    subnets          = aws_subnet.app[*].id
    security_groups  = [aws_security_group.web.id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.web.arn
    container_name   = "web"
    container_port   = local.web_port
  }

  lifecycle {
    ignore_changes = [desired_count]
  }

  depends_on = [aws_lb_listener.http]
}

resource "aws_ecs_service" "api" {
  name            = "api"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.api.arn
  desired_count   = var.api.desired_count
  launch_type     = "FARGATE"

  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200
  health_check_grace_period_seconds  = 90
  propagate_tags                     = "SERVICE"

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  network_configuration {
    subnets          = aws_subnet.app[*].id
    security_groups  = [aws_security_group.api.id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.api.arn
    container_name   = "api"
    container_port   = local.api_port
  }

  lifecycle {
    ignore_changes = [desired_count]
  }

  depends_on = [aws_lb_listener_rule.api]
}

resource "aws_ecs_service" "worker" {
  name            = "worker"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.worker.arn
  desired_count   = var.worker.desired_count
  launch_type     = "FARGATE"

  # A worker restart re-queues in-flight tasks; never run zero during deploy.
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200
  propagate_tags                     = "SERVICE"

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  network_configuration {
    subnets          = aws_subnet.app[*].id
    security_groups  = [aws_security_group.worker.id]
    assign_public_ip = false
  }
}
