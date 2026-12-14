-- =====================================================================
-- Демонстрация: целостность данных (зад. 11) и транзакции COMMIT/ROLLBACK (зад. 12)
-- Выполнять на тестовой копии БД. Запуск: psql -U su_admin -d smart_university -f 07_...sql
-- =====================================================================
\set ON_ERROR_STOP off
\echo '--- 1. Нарушения ограничений целостности (каждый запрос должен завершиться ошибкой) ---'
\echo '[PK/UNIQUE] дубль номера студенческого билета:'
INSERT INTO students(full_name,birth_date,student_card_no,group_id,admission_year)
 SELECT 'Дубль Билета Тест', '2004-01-01', student_card_no, group_id, 2024 FROM students LIMIT 1;
\echo '[FOREIGN KEY] студент в несуществующей группе:'
INSERT INTO students(full_name,birth_date,student_card_no,group_id,admission_year) VALUES ('Без Группы Тест','2004-01-01','SU00001',9999,2024);
\echo '[CHECK] оценка 150:'
INSERT INTO grades(student_id,subject_id,score) VALUES (1,1,150);
\echo '[CHECK] дата рождения в будущем:'
INSERT INTO students(full_name,birth_date,student_card_no,group_id,admission_year) VALUES ('Будущий Студент','2031-01-01','SU00002',1,2024);
\echo '[NOT NULL] студент без ФИО:'
INSERT INTO students(full_name,birth_date,student_card_no,group_id,admission_year) VALUES (NULL,'2004-01-01','SU00003',1,2024);
\echo '[CHECK] статус вне списка:'
UPDATE students SET status='unknown' WHERE student_id=1;
\echo '[FK RESTRICT] удаление группы со студентами:'
DELETE FROM study_groups WHERE group_id=1;
\echo '[TRIGGER] оценка студенту, не записанному на дисциплину:'
INSERT INTO grades(student_id,subject_id,score)
 SELECT s.student_id, sub.subject_id, 70 FROM students s CROSS JOIN subjects sub
 WHERE NOT EXISTS (SELECT 1 FROM enrollments e WHERE e.student_id=s.student_id AND e.subject_id=sub.subject_id) LIMIT 1;
\echo '[CHECK] экзамен: окончание раньше начала:'
INSERT INTO exams(subject_id,group_id,title,start_time,available_until,duration_min) VALUES (1,1,'X',now(),now()-interval '1 day',10);

\echo
\echo '--- 2. Транзакция с COMMIT ---'
SELECT count(*) AS faculties_before FROM faculties;
BEGIN;
  INSERT INTO faculties(name, dean) VALUES ('Демо-факультет (COMMIT)', 'Тестов Т.Т.');
  INSERT INTO specialties(faculty_id, code, name) SELECT faculty_id, 'DEMO-01', 'Демо-специальность' FROM faculties WHERE name='Демо-факультет (COMMIT)';
COMMIT;
SELECT count(*) AS faculties_after_commit FROM faculties;

\echo '--- 3. Транзакция с ROLLBACK ---'
BEGIN;
  DELETE FROM specialties WHERE code='DEMO-01';
  DELETE FROM faculties  WHERE name='Демо-факультет (COMMIT)';
  SELECT count(*) AS faculties_inside_tx FROM faculties;
ROLLBACK;
SELECT count(*) AS faculties_after_rollback FROM faculties;

\echo '--- 4. Откат при ошибке в середине транзакции (атомарность перевода студента) ---'
SELECT student_id, group_id FROM students WHERE student_id=1;
BEGIN;
  UPDATE students SET group_id = 2 WHERE student_id = 1;          -- шаг 1 прошёл
  INSERT INTO grades(student_id,subject_id,score) VALUES (1,1,101);  -- шаг 2: ошибка CHECK
ROLLBACK;                                                          -- вся транзакция отменена
SELECT student_id, group_id AS group_id_unchanged FROM students WHERE student_id=1;

\echo '--- 5. Процедура с внутренней транзакционностью: sp_transfer_student ---'
BEGIN;
  CALL sp_transfer_student(1, 2);
  SELECT student_id, group_id AS new_group, (SELECT count(*) FROM enrollments WHERE student_id=1 AND status='active') AS active_enrollments FROM students WHERE student_id=1;
ROLLBACK;
SELECT student_id, group_id AS group_after_rollback FROM students WHERE student_id=1;
CALL sp_transfer_student(1, 9999);   -- несуществующая группа: ошибка, изменений нет
-- чистка демо-данных
DELETE FROM specialties WHERE code='DEMO-01'; DELETE FROM faculties WHERE name='Демо-факультет (COMMIT)';
