-- =====================================================================
-- SMART UNIVERSITY. Шаг 1: учетные записи СУБД и база данных.
-- Выполняется суперпользователем (postgres).
-- Пароли ниже - ДЕМОНСТРАЦИОННЫЕ. В реальной эксплуатации замените их.
-- =====================================================================
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='su_admin') THEN
    CREATE ROLE su_admin   LOGIN PASSWORD 'admin_demo_pwd' CREATEROLE;   -- владелец БД, полный доступ
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='su_teacher') THEN
    CREATE ROLE su_teacher LOGIN PASSWORD 'teacher_demo_pwd';            -- преподаватель
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='su_student') THEN
    CREATE ROLE su_student LOGIN PASSWORD 'student_demo_pwd';            -- студент
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='su_reader') THEN
    CREATE ROLE su_reader  LOGIN PASSWORD 'reader_demo_pwd';             -- только чтение
  END IF;
END $$;

-- Веб-приложение подключается как su_admin и на время запроса переключается
-- (SET LOCAL ROLE) на роль, соответствующую вошедшему пользователю.
GRANT su_teacher, su_student, su_reader TO su_admin;

DROP DATABASE IF EXISTS smart_university;
CREATE DATABASE smart_university OWNER su_admin ENCODING 'UTF8' TEMPLATE template0;
REVOKE ALL ON DATABASE smart_university FROM PUBLIC;
GRANT CONNECT ON DATABASE smart_university TO su_teacher, su_student, su_reader;
