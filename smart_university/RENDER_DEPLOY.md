# Деплой на Render
1. Залить проект на GitHub (в корне репозитория должен лежать render.yaml).
2. Render → New → Blueprint → выбрать репозиторий → Apply. Создадутся база smartuniversity-db и сайт smartuniversity.
3. Открыть базу в Render → Connections → External → взять Hostname, Username, Password, Database.
4. С компьютера (cmd, новое окно, psql в PATH) загрузить схему:
   set PGHOST=<Hostname> & set PGUSER=<Username> & set PGPASSWORD=<Password> & set PGDATABASE=<Database> & set PGSSLMODE=require & set PGCLIENTENCODING=UTF8
   psql -v ON_ERROR_STOP=1 -f sql\00_cloud_roles.sql
   for %f in (02_schema 03_functions_triggers 04_views 05_security 06_seed_data) do psql -v ON_ERROR_STOP=1 -f sql\%f.sql
5. Открыть адрес сайта; вход admin / Admin#2026 (сменить пароли перед публичным использованием).
