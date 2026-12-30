# Two images: "backend" (apps/api/Dockerfile, runtime target) runs the API,
# the Celery worker and migrations with different commands; "web" is nginx.
resource "aws_ecr_repository" "main" {
  for_each = toset(["backend", "web"])

  name                 = "${var.project}/${each.key}"
  image_tag_mutability = "IMMUTABLE"
  force_delete         = false

  image_scanning_configuration {
    scan_on_push = true
  }
}

resource "aws_ecr_lifecycle_policy" "main" {
  for_each = aws_ecr_repository.main

  repository = each.value.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep the 15 most recent images for rollback"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 15
      }
      action = { type = "expire" }
    }]
  })
}

locals {
  backend_image = "${aws_ecr_repository.main["backend"].repository_url}:${var.backend_image_tag}"
  web_image     = "${aws_ecr_repository.main["web"].repository_url}:${var.web_image_tag}"
}
