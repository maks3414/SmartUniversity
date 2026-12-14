#!/usr/bin/env bash
# Восстановление БД из резервной копии в НОВУЮ базу (по умолчанию smart_university_restored)
# Использование: PGHOST=localhost SU_SUPER=postgres ./tools/restore.sh backup/файл.dump [имя_бд]
set -euo pipefail
DUMP=$1; DB=${2:-smart_university_restored}; SUPER=${SU_SUPER:-postgres}
psql -U "$SUPER" -q -c "DROP DATABASE IF EXISTS $DB" -c "CREATE DATABASE $DB OWNER su_admin TEMPLATE template0 ENCODING 'UTF8'"
pg_restore -U "$SUPER" -d "$DB" --no-owner --role=su_admin --exit-on-error "$DUMP"
echo "Восстановлено в базу $DB. Сверка количества строк:"
for t in students teachers grades attendance schedule exams users audit_logs; do
  a=$(psql -U "$SUPER" -d smart_university -Atc "select count(*) from $t" 2>/dev/null || echo "-")
  b=$(psql -U "$SUPER" -d "$DB" -Atc "select count(*) from $t")
  printf "  %-12s оригинал=%-8s восстановлено=%-8s %s\n" "$t" "$a" "$b" "$([ "$a" = "$b" ] && echo OK || echo РАЗЛИЧИЕ)"
done
