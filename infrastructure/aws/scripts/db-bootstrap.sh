#!/bin/sh
# Creates the least-privilege database roles. Runs once per environment (and
# again after a password rotation) as the RDS master user via the
# "db-bootstrap" ECS task; safe to repeat.
#
#   cadmus_migrator  owns schema objects; Alembic runs as this role.
#   cadmus_app       DML only; API and worker run as this role.
set -eu

psql -v ON_ERROR_STOP=1 \
  -v app_password="$APP_PASSWORD" \
  -v migrator_password="$MIGRATOR_PASSWORD" <<'SQL'
SELECT 'CREATE ROLE cadmus_migrator LOGIN'
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'cadmus_migrator') \gexec
SELECT 'CREATE ROLE cadmus_app LOGIN'
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'cadmus_app') \gexec

ALTER ROLE cadmus_migrator PASSWORD :'migrator_password';
ALTER ROLE cadmus_app PASSWORD :'app_password';

-- Required to set default privileges on objects cadmus_migrator creates.
GRANT cadmus_migrator TO CURRENT_USER;

REVOKE ALL ON DATABASE cadmus FROM PUBLIC;
GRANT CONNECT ON DATABASE cadmus TO cadmus_migrator, cadmus_app;
GRANT USAGE, CREATE ON SCHEMA public TO cadmus_migrator;
GRANT USAGE ON SCHEMA public TO cadmus_app;

ALTER DEFAULT PRIVILEGES FOR ROLE cadmus_migrator IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO cadmus_app;
ALTER DEFAULT PRIVILEGES FOR ROLE cadmus_migrator IN SCHEMA public
  GRANT USAGE, SELECT ON SEQUENCES TO cadmus_app;

-- Objects created before this script ran (e.g. a restored snapshot).
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO cadmus_app;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO cadmus_app;
SQL
