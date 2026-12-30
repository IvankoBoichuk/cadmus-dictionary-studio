resource "aws_sns_topic" "alerts" {
  name = "${local.name}-alerts"
}

resource "aws_sns_topic_subscription" "alerts_email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

data "aws_iam_policy_document" "alerts_topic" {
  statement {
    sid       = "AllowEventBridge"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]

    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }

  statement {
    sid       = "AllowCloudWatchAlarms"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]

    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_sns_topic_policy" "alerts" {
  arn    = aws_sns_topic.alerts.arn
  policy = data.aws_iam_policy_document.alerts_topic.json
}

# --- Alarms (starting thresholds, tune after measurement) ------------------

locals {
  alarms = {
    api-healthy-targets = {
      namespace = "AWS/ApplicationELB", metric = "HealthyHostCount", statistic = "Minimum"
      operator  = "LessThanThreshold", threshold = 1, period = 60, evaluation = 2, datapoints = 2
      missing   = "breaching"
      dimensions = {
        LoadBalancer = aws_lb.main.arn_suffix
        TargetGroup  = aws_lb_target_group.api.arn_suffix
      }
    }
    web-healthy-targets = {
      namespace = "AWS/ApplicationELB", metric = "HealthyHostCount", statistic = "Minimum"
      operator  = "LessThanThreshold", threshold = 1, period = 60, evaluation = 2, datapoints = 2
      missing   = "breaching"
      dimensions = {
        LoadBalancer = aws_lb.main.arn_suffix
        TargetGroup  = aws_lb_target_group.web.arn_suffix
      }
    }
    api-5xx = {
      namespace = "AWS/ApplicationELB", metric = "HTTPCode_Target_5XX_Count", statistic = "Sum"
      operator  = "GreaterThanThreshold", threshold = 5, period = 60, evaluation = 3, datapoints = 2
      missing   = "notBreaching"
      dimensions = {
        LoadBalancer = aws_lb.main.arn_suffix
        TargetGroup  = aws_lb_target_group.api.arn_suffix
      }
    }
    api-memory = {
      namespace  = "AWS/ECS", metric = "MemoryUtilization", statistic = "Average"
      operator   = "GreaterThanThreshold", threshold = 85, period = 60, evaluation = 3, datapoints = 3
      missing    = "notBreaching"
      dimensions = { ClusterName = aws_ecs_cluster.main.name, ServiceName = aws_ecs_service.api.name }
    }
    worker-memory = {
      namespace  = "AWS/ECS", metric = "MemoryUtilization", statistic = "Average"
      operator   = "GreaterThanThreshold", threshold = 85, period = 60, evaluation = 3, datapoints = 3
      missing    = "notBreaching"
      dimensions = { ClusterName = aws_ecs_cluster.main.name, ServiceName = aws_ecs_service.worker.name }
    }
    db-free-storage = {
      namespace  = "AWS/RDS", metric = "FreeStorageSpace", statistic = "Minimum"
      operator   = "LessThanThreshold", threshold = 5 * 1024 * 1024 * 1024, period = 300, evaluation = 2, datapoints = 2
      missing    = "notBreaching"
      dimensions = { DBInstanceIdentifier = aws_db_instance.main.identifier }
    }
    db-cpu = {
      namespace  = "AWS/RDS", metric = "CPUUtilization", statistic = "Average"
      operator   = "GreaterThanThreshold", threshold = 80, period = 300, evaluation = 3, datapoints = 3
      missing    = "notBreaching"
      dimensions = { DBInstanceIdentifier = aws_db_instance.main.identifier }
    }
    redis-memory = {
      namespace  = "AWS/ElastiCache", metric = "DatabaseMemoryUsagePercentage", statistic = "Average"
      operator   = "GreaterThanThreshold", threshold = 80, period = 60, evaluation = 3, datapoints = 3
      missing    = "notBreaching"
      dimensions = { CacheClusterId = "${aws_elasticache_replication_group.main.id}-001" }
    }
    redis-evictions = {
      namespace  = "AWS/ElastiCache", metric = "Evictions", statistic = "Sum"
      operator   = "GreaterThanThreshold", threshold = 0, period = 60, evaluation = 1, datapoints = 1
      missing    = "notBreaching"
      dimensions = { CacheClusterId = "${aws_elasticache_replication_group.main.id}-001" }
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "main" {
  for_each = local.alarms

  alarm_name          = "${local.name}-${each.key}"
  namespace           = each.value.namespace
  metric_name         = each.value.metric
  statistic           = each.value.statistic
  comparison_operator = each.value.operator
  threshold           = each.value.threshold
  period              = each.value.period
  evaluation_periods  = each.value.evaluation
  datapoints_to_alarm = each.value.datapoints
  treat_missing_data  = each.value.missing
  dimensions          = each.value.dimensions

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]
}

# --- ECS events that metrics do not show -----------------------------------

resource "aws_cloudwatch_event_rule" "ecs_failures" {
  name        = "${local.name}-ecs-failures"
  description = "Failed deployments and tasks stopped by a non-zero container exit"

  event_pattern = jsonencode({
    source = ["aws.ecs"]
    "$or" = [
      {
        "detail-type" = ["ECS Deployment State Change"]
        detail        = { eventName = ["SERVICE_DEPLOYMENT_FAILED"] }
      },
      {
        "detail-type" = ["ECS Task State Change"]
        detail = {
          clusterArn = [aws_ecs_cluster.main.arn]
          lastStatus = ["STOPPED"]
          containers = { exitCode = [{ "anything-but" = 0 }] }
        }
      },
    ]
  })
}

resource "aws_cloudwatch_event_target" "ecs_failures" {
  rule = aws_cloudwatch_event_rule.ecs_failures.name
  arn  = aws_sns_topic.alerts.arn
}

# --- Dashboard -------------------------------------------------------------

locals {
  alb_dim = ["LoadBalancer", aws_lb.main.arn_suffix]
}

resource "aws_cloudwatch_dashboard" "main" {
  dashboard_name = local.name

  dashboard_body = jsonencode({
    widgets = [
      {
        type = "metric", x = 0, y = 0, width = 12, height = 6
        properties = {
          title = "ALB requests and 5xx", region = var.region, stat = "Sum", period = 60
          metrics = [
            concat(["AWS/ApplicationELB", "RequestCount"], local.alb_dim),
            concat(["AWS/ApplicationELB", "HTTPCode_Target_5XX_Count"], local.alb_dim),
          ]
        }
      },
      {
        type = "metric", x = 12, y = 0, width = 12, height = 6
        properties = {
          title   = "ALB target response time (p95)", region = var.region, stat = "p95", period = 60
          metrics = [concat(["AWS/ApplicationELB", "TargetResponseTime"], local.alb_dim)]
        }
      },
      {
        type = "metric", x = 0, y = 6, width = 12, height = 6
        properties = {
          title = "Healthy targets", region = var.region, stat = "Minimum", period = 60
          metrics = [
            ["AWS/ApplicationELB", "HealthyHostCount", "TargetGroup", aws_lb_target_group.api.arn_suffix, "LoadBalancer", aws_lb.main.arn_suffix, { label = "api" }],
            ["AWS/ApplicationELB", "HealthyHostCount", "TargetGroup", aws_lb_target_group.web.arn_suffix, "LoadBalancer", aws_lb.main.arn_suffix, { label = "web" }],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 6, width = 12, height = 6
        properties = {
          title = "ECS CPU / memory", region = var.region, stat = "Average", period = 60
          metrics = flatten([
            for svc in ["api", "web", "worker"] : [
              ["AWS/ECS", "CPUUtilization", "ClusterName", aws_ecs_cluster.main.name, "ServiceName", svc, { label = "${svc} CPU" }],
              ["AWS/ECS", "MemoryUtilization", "ClusterName", aws_ecs_cluster.main.name, "ServiceName", svc, { label = "${svc} memory" }],
            ]
          ])
        }
      },
      {
        type = "metric", x = 0, y = 12, width = 12, height = 6
        properties = {
          title = "RDS", region = var.region, period = 300
          metrics = [
            ["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", aws_db_instance.main.identifier],
            ["AWS/RDS", "DatabaseConnections", "DBInstanceIdentifier", aws_db_instance.main.identifier, { yAxis = "right" }],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 12, width = 12, height = 6
        properties = {
          title = "Redis", region = var.region, period = 60
          metrics = [
            ["AWS/ElastiCache", "DatabaseMemoryUsagePercentage", "CacheClusterId", "${aws_elasticache_replication_group.main.id}-001"],
            ["AWS/ElastiCache", "Evictions", "CacheClusterId", "${aws_elasticache_replication_group.main.id}-001", { stat = "Sum", yAxis = "right" }],
          ]
        }
      },
    ]
  })
}
