# Execution roles (used by the ECS agent: pull images, write logs, resolve
# secrets) are separate per workload so web never sees backend secrets.
# Task roles (used by application code) carry only S3 access.

data "aws_iam_policy_document" "ecs_tasks_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

locals {
  # Secret ARNs each execution role may read.
  execution_secrets = {
    web     = []
    backend = [aws_secretsmanager_secret.db["app"].arn, aws_secretsmanager_secret.redis.arn, aws_secretsmanager_secret.app.arn]
    migration = [
      aws_db_instance.main.master_user_secret[0].secret_arn,
      aws_secretsmanager_secret.db["app"].arn,
      aws_secretsmanager_secret.db["migrator"].arn,
    ]
  }
}

resource "aws_iam_role" "execution" {
  for_each = local.execution_secrets

  name               = "${local.name}-${each.key}-execution"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

resource "aws_iam_role_policy_attachment" "execution" {
  for_each = aws_iam_role.execution

  role       = each.value.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role_policy" "execution_secrets" {
  for_each = { for k, v in local.execution_secrets : k => v if length(v) > 0 }

  name = "read-secrets"
  role = aws_iam_role.execution[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = each.value
    }]
  })
}

# --- Task roles ------------------------------------------------------------

resource "aws_iam_role" "task" {
  for_each = toset(["web", "api", "worker", "migration"])

  name               = "${local.name}-${each.key}-task"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

# API uploads originals and deletes rendered pages on re-render; the worker
# reads originals and writes pages. Deletion is limited to rendered pages.
data "aws_iam_policy_document" "objects" {
  statement {
    sid       = "ListSources"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.artifacts.arn]

    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["sources/*"]
    }
  }

  statement {
    sid       = "LocateBucket"
    actions   = ["s3:GetBucketLocation"]
    resources = [aws_s3_bucket.artifacts.arn]
  }

  statement {
    sid       = "ReadWriteSources"
    actions   = ["s3:GetObject", "s3:PutObject"]
    resources = ["${aws_s3_bucket.artifacts.arn}/sources/*"]
  }

  statement {
    sid       = "DeleteRenderedPages"
    actions   = ["s3:DeleteObject"]
    resources = ["${aws_s3_bucket.artifacts.arn}/sources/*/pages/*"]
  }
}

resource "aws_iam_role_policy" "objects" {
  for_each = toset(["api", "worker"])

  name   = "artifacts-bucket"
  role   = aws_iam_role.task[each.key].id
  policy = data.aws_iam_policy_document.objects.json
}
