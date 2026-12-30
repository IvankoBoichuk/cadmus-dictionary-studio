variable "project" {
  description = "Resource name prefix."
  type        = string
  default     = "cadmus"
}

variable "environment" {
  description = "Environment name, used in resource names and the Environment tag."
  type        = string
  default     = "demo"
}

variable "owner" {
  description = "Owner tag value."
  type        = string
}

variable "region" {
  description = "AWS region."
  type        = string
  default     = "eu-central-1"
}

variable "availability_zones" {
  description = "Two availability zones in the region."
  type        = list(string)
  default     = ["eu-central-1a", "eu-central-1b"]

  validation {
    condition     = length(var.availability_zones) >= 2
    error_message = "At least two availability zones are required for the ALB and subnet groups."
  }
}

variable "vpc_cidr" {
  description = "VPC CIDR. Subnets are carved as /24 blocks (see network.tf)."
  type        = string
  default     = "10.20.0.0/16"
}

variable "nat_gateway_per_az" {
  description = "true = one NAT gateway per AZ (HA); false = a single NAT in the first AZ (cheaper demo)."
  type        = bool
  default     = false
}

# --- Ingress ---------------------------------------------------------------

variable "domain_name" {
  description = "Public hostname, e.g. cadmus.example.com. Empty = HTTP-only on the ALB DNS name (demo without TLS)."
  type        = string
  default     = ""
}

variable "route53_zone_id" {
  description = "Route 53 hosted zone for domain_name. Empty = DNS is managed elsewhere; add the validation and alias records shown in outputs manually."
  type        = string
  default     = ""
}

# --- Images ----------------------------------------------------------------

variable "backend_image_tag" {
  description = "Immutable tag (git commit SHA) of the backend image in ECR. Used by API, worker and migrations."
  type        = string
}

variable "web_image_tag" {
  description = "Immutable tag (git commit SHA) of the web image in ECR."
  type        = string
}

variable "cpu_architecture" {
  description = "Fargate CPU architecture; must match the pushed images."
  type        = string
  default     = "X86_64"

  validation {
    condition     = contains(["X86_64", "ARM64"], var.cpu_architecture)
    error_message = "cpu_architecture must be X86_64 or ARM64."
  }
}

# --- Service sizing --------------------------------------------------------

variable "web" {
  description = "Web (nginx) task size and scaling bounds."
  type = object({
    cpu           = number
    memory        = number
    desired_count = number
    min_count     = number
    max_count     = number
  })
  default = { cpu = 256, memory = 512, desired_count = 1, min_count = 1, max_count = 2 }
}

variable "api" {
  description = "API task size and scaling bounds."
  type = object({
    cpu           = number
    memory        = number
    desired_count = number
    min_count     = number
    max_count     = number
  })
  default = { cpu = 512, memory = 1024, desired_count = 1, min_count = 1, max_count = 4 }
}

variable "worker" {
  description = "Celery worker task size. Scaling is fixed until retry/drain behaviour is verified."
  type = object({
    cpu               = number
    memory            = number
    desired_count     = number
    concurrency       = number
    ephemeral_storage = number
  })
  default = { cpu = 1024, memory = 2048, desired_count = 1, concurrency = 1, ephemeral_storage = 21 }
}

variable "cpu_target_percent" {
  description = "Target tracking CPU utilisation for API/web autoscaling."
  type        = number
  default     = 60
}

# --- Data services ---------------------------------------------------------

variable "db_engine_version" {
  description = "RDS PostgreSQL version; keep the major aligned with compose.yaml."
  type        = string
  default     = "17.6"
}

variable "db_instance_class" {
  type    = string
  default = "db.t3.micro"
}

variable "db_allocated_storage" {
  type    = number
  default = 20
}

variable "db_max_allocated_storage" {
  type    = number
  default = 50
}

variable "db_multi_az" {
  type    = bool
  default = false
}

variable "db_deletion_protection" {
  description = "Set to false only right before an intentional terraform destroy."
  type        = bool
  default     = true
}

variable "redis_node_type" {
  type    = string
  default = "cache.t3.micro"
}

variable "redis_engine_version" {
  type    = string
  default = "7.1"
}

variable "redis_replicas" {
  description = "Number of read replicas. >= 1 enables Multi-AZ automatic failover."
  type        = number
  default     = 0
}

# --- Application -----------------------------------------------------------

variable "max_upload_size_mb" {
  type    = number
  default = 100
}

variable "smtp" {
  description = "Outbound SMTP relay. The password lives in the app secret, not here."
  type = object({
    host       = string
    port       = number
    username   = string
    use_tls    = bool
    email_from = string
  })
}

variable "ai_schema_model" {
  type    = string
  default = "claude-opus-5"
}

variable "google_oauth_client_id" {
  description = "Optional. Empty = Google login routes are not mounted."
  type        = string
  default     = ""
}

# --- Operations ------------------------------------------------------------

variable "alert_email" {
  description = "Email subscribed to the alerts SNS topic (confirm the subscription email)."
  type        = string
}

variable "monthly_budget_usd" {
  description = "Budget notification threshold, not a spending cap."
  type        = number
  default     = 100
}

variable "log_retention_days" {
  type    = number
  default = 7
}
