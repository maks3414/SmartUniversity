-- =====================================================================
-- Демонстрация прав ролей СУБД (зад. 1–4). Запуск: psql -U su_admin -d smart_university -f 08_...sql
-- su_admin является членом ролей и может выполнять SET ROLE.
-- Контекст веб-пользователя имитируем через set_config('app.teacher_id', ...).
-- =====================================================================
\set ON_ERROR_STOP off
-- чужой студент и дисциплина (для teacher_id=1) определяем заранее, от имени владельца
SELECT s.student_id AS foreign_student, ts.subject_id AS foreign_subject
FROM teacher_subjects ts JOIN students s USING(group_id)
WHERE ts.group_id NOT IN (SELECT group_id FROM teacher_subjects WHERE teacher_id=1) LIMIT 1 \gset
\echo '== Роли СУБД и их атрибуты =='
SELECT rolname, rolcanlogin AS login, rolsuper AS superuser, rolcreaterole AS createrole FROM pg_roles WHERE rolname LIKE 'su\_%' ORDER BY 1;

\echo '== Матрица прав на таблицы (S=SELECT I=INSERT U=UPDATE D=DELETE) =='
SELECT table_name,
  string_agg(CASE WHEN grantee='su_teacher' THEN left(privilege_type,1) END,'' ORDER BY privilege_type) AS teacher,
  string_agg(CASE WHEN grantee='su_student' THEN left(privilege_type,1) END,'' ORDER BY privilege_type) AS student,
  string_agg(CASE WHEN grantee='su_reader'  THEN left(privilege_type,1) END,'' ORDER BY privilege_type) AS reader
FROM information_schema.role_table_grants
WHERE table_schema='public' AND grantee IN ('su_teacher','su_student','su_reader')
  AND table_name IN ('students','grades','attendance','users','audit_logs','exams','answers','notifications','schedule')
GROUP BY table_name ORDER BY 1;

\echo
\echo '== Преподаватель (su_teacher), teacher_id = 1 =='
BEGIN;
SET LOCAL ROLE su_teacher;
SELECT set_config('app.teacher_id','1',true), set_config('app.user_id','2',true);
\echo '-- видит только свои группы:'
SELECT count(*) AS visible_students, (SELECT count(*) FROM grades) AS visible_grades FROM students;
\echo '-- удалить студента:'
DELETE FROM students WHERE student_id = 1;
ROLLBACK;
BEGIN; SET LOCAL ROLE su_teacher; SELECT set_config('app.teacher_id','1',true);
\echo '-- изменить данные студента:'
UPDATE students SET phone='+70000000000' WHERE student_id = 1;
ROLLBACK;
BEGIN; SET LOCAL ROLE su_teacher; SELECT set_config('app.teacher_id','1',true);
\echo '-- прочитать таблицу пользователей (хеши паролей):'
SELECT * FROM users LIMIT 1;
ROLLBACK;
BEGIN; SET LOCAL ROLE su_teacher; SELECT set_config('app.teacher_id','1',true);
\echo '-- поставить оценку в СВОЕЙ группе (разрешено):'
WITH mine AS (SELECT ts.subject_id, s.student_id FROM teacher_subjects ts JOIN students s USING(group_id) WHERE ts.teacher_id=1 LIMIT 1)
INSERT INTO grades(student_id, subject_id, score) SELECT student_id, subject_id, 77 FROM mine RETURNING grade_id, student_id, subject_id, score, teacher_id;
\echo '-- поставить оценку в ЧУЖОЙ группе (запрещено: триггер + политика RLS):'
INSERT INTO grades(student_id, subject_id, score) VALUES (:foreign_student, :foreign_subject, 99);
ROLLBACK;
BEGIN; SET LOCAL ROLE su_teacher; SELECT set_config('app.teacher_id','1',true);
\echo '-- изменить чужую оценку (0 строк — RLS скрывает):'
UPDATE grades SET score = 1 WHERE student_id NOT IN (SELECT student_id FROM students WHERE group_id IN (SELECT group_id FROM teacher_subjects WHERE teacher_id=1));
ROLLBACK;

\echo
\echo '== Студент (su_student), student_id = 1 =='
BEGIN; SET LOCAL ROLE su_student; SELECT set_config('app.student_id','1',true), set_config('app.user_id','17',true);
SELECT (SELECT count(*) FROM grades) AS my_grades_only, (SELECT count(DISTINCT student_id) FROM grades) AS students_visible_in_grades;
\echo '-- поставить себе оценку:'
INSERT INTO grades(student_id,subject_id,score) VALUES (1,1,100);
ROLLBACK;
BEGIN; SET LOCAL ROLE su_student; SELECT set_config('app.student_id','1',true);
\echo '-- прочитать правильные ответы экзамена:'
SELECT is_correct FROM answers LIMIT 1;
ROLLBACK;

\echo
\echo '== Только чтение (su_reader) =='
BEGIN; SET LOCAL ROLE su_reader;
SELECT count(*) AS readable_students FROM students;
UPDATE students SET status='expelled' WHERE student_id=1;
ROLLBACK;
BEGIN; SET LOCAL ROLE su_reader;
SELECT * FROM users LIMIT 1;
ROLLBACK;
