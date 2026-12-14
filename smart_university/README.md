# SMART UNIVERSITY - информационная система управления университетом

Flask + PostgreSQL 16. Вся целостность и безопасность реализованы в СУБД (триггеры, RLS, роли, функции).

## Быстрый старт
```bash
pip install -r requirements.txt
export PGHOST=localhost            # хост PostgreSQL
SU_SUPER=postgres ./setup_db.sh    # роли, БД, схема, функции, триггеры, представления, права, тестовые данные
python app/app.py                  # http://127.0.0.1:5000
```
Переменные окружения: `PGHOST, PGPORT, SU_DB, SU_DB_USER, SU_DB_PASSWORD, SU_SECRET`.

## Тестовые учетные записи (демо)
| Роль | Логин | Пароль |
|---|---|---|
| Администратор | admin | Admin#2026 |
| Преподаватель | teacher01 ... teacher14 | Teacher#2026 |
| Студент | student001 ... student072 | Student#2026 |
| Ожидает активации / заблокирован | newuser / blocked_demo | Student#2026 |

Роли СУБД (демо-пароли, сменить в 01_roles_and_db.sql): su_admin, su_teacher, su_student, su_reader.

## Состав
- `app/` - веб-приложение; `sql/` - скрипты 01-09; `tools/` - backup/restore, генераторы, perf-тест;
- `tests/test_system.py` - 64 автотеста (`PGHOST=... python tests/test_system.py`);
- `backup/` - резервная копия БД; восстановление: `SU_SUPER=postgres ./tools/restore.sh backup/<файл>.dump`;
- `docs/` - ER-диаграмма, документация (Word), презентация (PowerPoint), результаты запусков в `docs/output/`.
