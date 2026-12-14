-- =====================================================================
-- Облачный вариант шага 1 (Render и т.п.): база уже создана хостингом, владелец - текущий пользователь.
-- Создаем только служебные роли (без входа) и разрешаем владельцу переключаться в них (SET ROLE).
-- Выполнять от имени владельца базы (пользователя, выданного хостингом).
-- =====================================================================
DO $$
DECLARE r text;
BEGIN
  FOREACH r IN ARRAY ARRAY['su_teacher','su_student','su_reader'] LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
      EXECUTE format('CREATE ROLE %I NOLOGIN', r);
    END IF;
    BEGIN
      EXECUTE format('GRANT %I TO CURRENT_USER WITH SET TRUE', r);   -- PostgreSQL 16+
    EXCEPTION WHEN syntax_error THEN
      EXECUTE format('GRANT %I TO CURRENT_USER', r);                  -- PostgreSQL 15
    END;
  END LOOP;
END $$;
