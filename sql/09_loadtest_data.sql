-- =====================================================================
-- Нагрузочные данные (доп. задание 10): ≥5000 записей в основных таблицах.
-- Выполнять НА ОТДЕЛЬНОЙ КОПИИ БД суперпользователем (отключает триггеры на время загрузки).
-- psql -U postgres -d smart_university_load -f 09_loadtest_data.sql
-- =====================================================================
SET session_replication_role = replica;   -- триггеры выключены: загрузка быстрая, итоговые таблицы пересчитаем
\timing on
-- +6000 студентов, равномерно по группам
INSERT INTO students(full_name, birth_date, phone, email, student_card_no, group_id, admission_year, status)
SELECT 'Нагрузкин Студент №' || g.n, DATE '2002-01-01' + (g.n % 1500), '+7700' || lpad(g.n::text, 7, '0'),
       'load' || g.n || '@load.test', 'LD' || lpad(g.n::text, 6, '0'), 1 + (g.n % 12), 2022 + (g.n % 3), 'active'
FROM generate_series(1, 6000) AS g(n);
-- записи на дисциплины по учебному плану
INSERT INTO enrollments(student_id, subject_id)
SELECT s.student_id, c.subject_id FROM students s JOIN study_groups g USING (group_id) JOIN curriculum c USING (specialty_id)
WHERE s.student_card_no LIKE 'LD%';
-- ~100 000 оценок
INSERT INTO grades(student_id, subject_id, grade_type, score, grade_date)
SELECT e.student_id, e.subject_id, (ARRAY['current','current','midterm','final'])[1 + (k % 4)],
       round((20 + random() * 80)::numeric, 1), DATE '2026-11-16' + (random() * 28)::int
FROM enrollments e CROSS JOIN generate_series(1, 4) AS k
WHERE e.student_id IN (SELECT student_id FROM students WHERE student_card_no LIKE 'LD%');
-- ~150 000 отметок посещаемости (проведённые занятия групп)
INSERT INTO attendance(lesson_id, student_id, status)
SELECT l.lesson_id, s.student_id, (ARRAY['present','present','present','present','late','absent','excused'])[1 + (random() * 6)::int]
FROM schedule l JOIN students s ON s.group_id = l.group_id
WHERE s.student_card_no LIKE 'LD%' AND l.lesson_date < DATE '2026-12-01';
-- ~50 000 записей аудита
INSERT INTO audit_logs(user_id, table_name, operation, record_id, new_data, created_at)
SELECT 1, (ARRAY['students','grades','schedule','exams'])[1 + (n % 4)], (ARRAY['INSERT','UPDATE','DELETE'])[1 + (n % 3)], n::text,
       jsonb_build_object('n', n), now() - (n || ' minutes')::interval
FROM generate_series(1, 50000) n;
SET session_replication_role = origin;
SELECT fn_recalc_all_ratings();
ANALYZE;
SELECT 'students' t, count(*) FROM students UNION ALL SELECT 'enrollments', count(*) FROM enrollments UNION ALL SELECT 'grades', count(*) FROM grades
UNION ALL SELECT 'attendance', count(*) FROM attendance UNION ALL SELECT 'audit_logs', count(*) FROM audit_logs UNION ALL SELECT 'student_rating', count(*) FROM student_rating;
