# AWS deployment (ECS Fargate + Terraform)

Terraform for a single Cadmus environment in `eu-central-1`: VPC, ALB, ECS
Fargate (web, API, Celery worker), RDS PostgreSQL, ElastiCache Redis, private
S3, ECR, Secrets Manager, CloudWatch alarms/dashboard, SNS, autoscaling and
an AWS Budget. Plain `hashicorp/aws` resources, no third-party modules.

```text
Internet ─► ALB (public subnets)
             ├─ /api/*  ─rewrite /api→/─► api    (app subnets) ─┐
             └─ default ───────────────► web    (nginx, SPA)    │
                                         worker (Celery) ───────┤
                                                                ├─► RDS PostgreSQL  (data subnets)
                                                                ├─► ElastiCache     (data subnets, TLS + AUTH)
                                                                └─► S3 via gateway endpoint
App subnets reach ECR/Secrets/Logs/external APIs/SMTP through the NAT gateway.
```

## How this maps to the code

| Compose | AWS |
| --- | --- |
| `apps/api/Dockerfile` target `runtime` | ECR `cadmus/backend`; API, worker and migrations use it with different commands |
| `apps/web/Dockerfile` | ECR `cadmus/web`; nginx on 8080 |
| nginx `/api/` proxy (strips `/api`) | ALB rule `/api/*` with URL rewrite to the API target group |
| `migrate` service | `cadmus-demo-migrate` one-off task (`alembic upgrade head`) |
| `object-storage-init` | not needed: Terraform owns the bucket |
| `postgres` superuser | RDS master (managed secret) + `cadmus_migrator` (DDL) + `cadmus_app` (DML) |
| `redis://redis:6379` | `rediss://` with AUTH via `CADMUS_REDIS_BROKER_URL` / `..._RESULT_BACKEND_URL` |
| Mailpit | external SMTP relay (`smtp` variable, password in the app secret) |

## Known blockers and limitations

- **S3 credentials (blocks a working deploy).** The object-storage adapter
  (`packages/backend/src/cadmus/infrastructure/object_storage.py`) only
  accepts a static access/secret key. This stack deliberately grants S3
  access through ECS task roles and injects no keys, so uploads fail until
  the adapter can use the container credential provider (separate Story).
- **DB TLS is `PGSSLMODE=require`** (encrypted, server certificate not
  verified). `verify-full` needs the RDS CA bundle in the backend image.
- **No HTTPS without a domain.** With `domain_name = ""` the ALB serves HTTP
  and the API runs with `CADMUS_ENVIRONMENT=development`, because session
  cookies are `Secure` in staging/production. Use only demo data then.
- **Worker scaling is fixed.** Fargate stops tasks after at most 120 s, so a
  scale-in could interrupt OCR; enable worker autoscaling only after retry
  and checkpoint behaviour is verified.
- Terraform state contains the generated Redis token and DB role passwords.
  Keep it local or in a private, encrypted, versioned bucket (`backend.tf.example`).

## Prerequisites

- AWS CLI v2 signed in through IAM Identity Center or an MFA-protected admin
  role (not root); `jq`; Docker with `buildx`.
- Terraform >= 1.10, or the pinned image used for validation:
  `alias terraform='docker run --rm -it -v "$PWD":/w -w /w -v ~/.aws:/root/.aws -e AWS_PROFILE hashicorp/terraform:1.13.3'`.
- Check service quotas/availability for `db.t3.micro`, `cache.t3.micro` and
  PostgreSQL `17.6` in the region, and price the stack in the AWS Pricing
  Calculator first: ALB, NAT, RDS and ElastiCache cost money even when idle.

## First deployment

```bash
cd infrastructure/aws
cp terraform.tfvars.example terraform.tfvars   # fill in owner, alert_email, smtp, tags
terraform init
```

1. **Registries.** Image tags are required variables, so pass a placeholder
   for this step only:

   ```bash
   terraform apply -target=aws_ecr_repository.main \
     -var backend_image_tag=bootstrap -var web_image_tag=bootstrap
   ```

2. **Build and push** from the repository root (`linux/amd64` matches the
   default `cpu_architecture`; tags are immutable, so use the commit SHA):

   ```bash
   ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
   REGISTRY=$ACCOUNT.dkr.ecr.eu-central-1.amazonaws.com
   SHA=$(git rev-parse --short=12 HEAD)
   aws ecr get-login-password --region eu-central-1 | docker login --username AWS --password-stdin "$REGISTRY"
   docker buildx build --platform linux/amd64 -f apps/api/Dockerfile --target runtime \
     -t "$REGISTRY/cadmus/backend:$SHA" --push .
   docker buildx build --platform linux/amd64 -f apps/web/Dockerfile \
     --build-arg VITE_API_BASE_URL=/api -t "$REGISTRY/cadmus/web:$SHA" --push .
   ```

   Set `backend_image_tag` and `web_image_tag` in `terraform.tfvars` to `$SHA`.

3. **Data tier and one-off tasks**, without starting the services yet:

   ```bash
   terraform apply -target=aws_ecs_task_definition.db_bootstrap -target=aws_ecs_task_definition.migrate
   scripts/run-task.sh db-bootstrap
   scripts/run-task.sh migrate
   ```

4. **Third-party credentials** (kept out of Terraform state). Write the JSON
   to a temporary file outside the repo, store it, then delete the file:

   ```bash
   aws secretsmanager put-secret-value --secret-id "$(terraform output -raw app_secret_arn)" \
     --secret-string file:///tmp/cadmus-app-secret.json && rm /tmp/cadmus-app-secret.json
   # keys: smtp_password, anthropic_api_key, google_oauth_client_secret, telegram_bot_token
   ```

5. **Everything else:** `terraform apply`. Confirm the SNS subscription email.
   With a domain outside Route 53, add the CNAMEs from
   `terraform output certificate_validation_records` while apply waits on the
   certificate, then point `domain_name` at `alb_dns_name`.

6. **Smoke test:** `curl -fsS "$(terraform output -raw public_url)/api/health"`,
   then log in, upload a small PDF and follow it through processing.

## Releases

```bash
# build and push the new SHA (step 2), update the tags in terraform.tfvars, then:
terraform apply -target=aws_ecs_task_definition.migrate
scripts/run-task.sh migrate          # once per release, before the services
terraform apply                      # rolling deploy with circuit-breaker rollback
```

Keep migrations backward compatible: rolling back an image does not roll
back the schema. After changing a value in Secrets Manager, run
`aws ecs update-service --cluster cadmus-demo --service <api|worker> --force-new-deployment`;
running tasks keep the old value.

One-off worker commands use the worker task definition:

```bash
scripts/run-task.sh worker python -m cadmus_worker.sync_geography
scripts/run-task.sh worker python -m cadmus_worker.backfill_pages
```

## Sizing and cost profile

Defaults are the cheap demo profile: one task per service, API autoscaling
1–4 and web 1–2 on 60 % CPU, single NAT, Single-AZ RDS, Redis without a
replica. Two AZs for the ALB do not make that profile highly available; the
commented HA block in `terraform.tfvars.example` does. Budget alerts at
50/80/100 % actual and 100 % forecast are notifications, not a spending cap.

DB connections: each API/worker process opens its own SQLAlchemy pool; during
a rolling deploy the API can briefly run at twice its desired count. Check
`SHOW max_connections` on `db.t3.micro` before raising `api.max_count`.

## Tear-down

Save evidence first. Then set `db_deletion_protection = false`, `terraform
apply`, and `terraform destroy`. RDS leaves a final snapshot
(`cadmus-demo-postgres-final`); the versioned bucket and non-empty ECR
repositories must be emptied by hand before destroy can remove them.
Snapshots and S3 keep costing money until deleted.

## Checks

```bash
terraform fmt -check -recursive && terraform validate
```
