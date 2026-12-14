#!/usr/bin/env bash
# Резервное копирование SMART UNIVERSITY: custom-формат (для pg_restore) + текстовый SQL.
# Использование: PGHOST=localhost ./tools/backup.sh [каталог]   (cron: 0 3 * * * /путь/tools/backup.sh)
set -euo pipefail
DIR=${1:-"$(dirname "$0")/../backup"}; mkdir -p "$DIR"
TS=$(date +%Y%m%d_%H%M%S); export PGPASSWORD=${SU_ADMIN_PASSWORD:-admin_demo_pwd}
pg_dump -U su_admin -d smart_university -Fc -f "$DIR/smart_university_$TS.dump"
pg_dump -U su_admin -d smart_university --no-owner -f "$DIR/smart_university_$TS.sql"
ls -1t "$DIR"/smart_university_*.dump | tail -n +15 | xargs -r rm -f   # хранить 14 последних копий
echo "Создано: $DIR/smart_university_$TS.dump"
pg_restore --list "$DIR/smart_university_$TS.dump" >/dev/null && echo "Проверка архива (pg_restore --list): OK"
