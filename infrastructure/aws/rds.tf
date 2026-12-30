resource "aws_db_subnet_group" "main" {
  name       = "${local.name}-db"
  subnet_ids = aws_subnet.data[*].id
}

resource "aws_db_parameter_group" "main" {
  name   = "${local.name}-postgres${split(".", var.db_engine_version)[0]}"
  family = "postgres${split(".", var.db_engine_version)[0]}"

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_db_instance" "main" {
  identifier     = "${local.name}-postgres"
  engine         = "postgres"
  engine_version = var.db_engine_version
  instance_class = var.db_instance_class

  db_name  = "cadmus"
  username = "cadmus_admin"
  # RDS generates and stores the master password in Secrets Manager; it never
  # enters Terraform state.
  manage_master_user_password = true

  allocated_storage     = var.db_allocated_storage
  max_allocated_storage = var.db_max_allocated_storage
  storage_type          = "gp3"
  storage_encrypted     = true

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.db.id]
  parameter_group_name   = aws_db_parameter_group.main.name
  publicly_accessible    = false
  multi_az               = var.db_multi_az

  backup_retention_period    = 7
  backup_window              = "02:00-03:00"
  maintenance_window         = "sun:03:30-sun:04:30"
  auto_minor_version_upgrade = true
  copy_tags_to_snapshot      = true

  deletion_protection       = var.db_deletion_protection
  skip_final_snapshot       = false
  final_snapshot_identifier = "${local.name}-postgres-final"

  performance_insights_enabled = false
}

# Least-privilege roles created by the db-bootstrap task (ecs_tasks.tf):
#   cadmus_migrator owns the schema and runs Alembic;
#   cadmus_app      has DML only and is used by API and worker.
resource "random_password" "db" {
  for_each = toset(["app", "migrator"])

  length  = 32
  special = false
}

resource "aws_secretsmanager_secret" "db" {
  for_each = random_password.db

  name                    = "${var.project}/${var.environment}/db-${each.key}"
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "db" {
  for_each = random_password.db

  secret_id = aws_secretsmanager_secret.db[each.key].id
  secret_string = jsonencode({
    username = "cadmus_${each.key}"
    password = each.value.result
  })
}
