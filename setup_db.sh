#!/usr/bin/env bash
# Полная установка БД SMART UNIVERSITY. Требуется PostgreSQL 15+ и доступ суперпользователя.
# Использование: PGHOST=localhost SU_SUPER=postgres ./setup_db.sh
set -euo pipefail
cd "$(dirname "$0")/sql"
SUPER=${SU_SUPER:-postgres}
psql -U "$SUPER" -q -v ON_ERROR_STOP=1 -f 01_roles_and_db.sql
export PGPASSWORD=${SU_ADMIN_PASSWORD:-admin_demo_pwd}
for f in 02_schema.sql 03_functions_triggers.sql 04_views.sql 05_security.sql 06_seed_data.sql; do
  echo "== $f"; psql -U su_admin -d smart_university -q -v ON_ERROR_STOP=1 -f "$f" >/dev/null
done
echo "База smart_university создана и заполнена."
