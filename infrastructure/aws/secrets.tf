# Third-party credentials. Terraform creates the secret with empty values so
# ECS can resolve every JSON key at task start; set the real values out of
# band (see README) so they never enter Terraform state. Empty values are
# treated as unset by the application settings.
resource "aws_secretsmanager_secret" "app" {
  name                    = "${var.project}/${var.environment}/app"
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "app" {
  secret_id = aws_secretsmanager_secret.app.id
  secret_string = jsonencode({
    smtp_password              = ""
    anthropic_api_key          = ""
    google_oauth_client_secret = ""
    telegram_bot_token         = ""
  })

  lifecycle {
    ignore_changes = [secret_string]
  }
}
