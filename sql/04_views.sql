-- =====================================================================
-- SMART UNIVERSITY. Шаг 4: представления (security_invoker - учитывают
-- права и RLS вызывающей роли).
-- =====================================================================
SET client_min_messages = warning;

-- В1. Карточка студента с оргструктурой
CREATE VIEW v_student_overview WITH (security_invoker = true) AS
SELECT s.student_id, s.full_name, s.student_card_no, s.birth_date, s.phone, s.email, s.status, s.is_archived,
       s.admission_year, g.group_id, g.name AS group_name, sp.specialty_id, sp.name AS specialty, f.faculty_id, f.name AS faculty
FROM students s JOIN study_groups g USING (group_id)
JOIN specialties sp USING (specialty_id) JOIN faculties f USING (faculty_id);

-- В2. Успеваемость студента по дисциплинам
CREATE VIEW v_student_subject_perf WITH (security_invoker = true) AS
SELECT e.student_id, e.subject_id, sub.name AS subject, sub.credits,
       round(avg(g.score),2) AS avg_score, count(g.grade_id) AS grades_count
FROM enrollments e JOIN subjects sub USING (subject_id)
LEFT JOIN grades g ON g.student_id = e.student_id AND g.subject_id = e.subject_id
WHERE e.status = 'active'
GROUP BY e.student_id, e.subject_id, sub.name, sub.credits;

-- В3. Учебная нагрузка преподавателей
CREATE VIEW v_teacher_workload WITH (security_invoker = true) AS
SELECT t.teacher_id, t.full_name, f.name AS faculty,
       count(DISTINCT ts.assignment_id) AS assignments,
       count(DISTINCT ts.subject_id) AS subjects,
       count(DISTINCT ts.group_id) AS groups,
       coalesce(sum(sub.hours) FILTER (WHERE ts.assignment_id IS NOT NULL), 0) AS total_hours,
       (SELECT count(*) FROM students s WHERE s.group_id IN (SELECT group_id FROM teacher_subjects x WHERE x.teacher_id = t.teacher_id) AND NOT s.is_archived) AS students
FROM teachers t JOIN faculties f USING (faculty_id)
LEFT JOIN teacher_subjects ts USING (teacher_id)
LEFT JOIN subjects sub ON sub.subject_id = ts.subject_id
GROUP BY t.teacher_id, t.full_name, f.name;

-- В4. Расписание в читаемом виде
CREATE VIEW v_schedule_full WITH (security_invoker = true) AS
SELECT l.lesson_id, l.lesson_date, (ARRAY['Пн','Вт','Ср','Чт','Пт','Сб','Вс'])[extract(isodow FROM l.lesson_date)::int] AS weekday, l.start_time, l.end_time, l.lesson_type,
       g.group_id, g.name AS group_name, sub.subject_id, sub.name AS subject,
       t.teacher_id, t.full_name AS teacher, r.room_id, r.number AS room, r.building
FROM schedule l JOIN study_groups g USING (group_id) JOIN subjects sub USING (subject_id)
JOIN teachers t USING (teacher_id) JOIN classrooms r USING (room_id);

-- В5. Рейтинг студентов (место пересчитывается автоматически)
CREATE VIEW v_rating WITH (security_invoker = true) AS
SELECT rank() OVER (ORDER BY r.rating DESC) AS place, s.student_id, s.full_name, g.name AS group_name,
       f.name AS faculty, r.avg_score, r.attendance_pct, r.rating
FROM student_rating r JOIN students s USING (student_id) JOIN study_groups g USING (group_id)
JOIN specialties sp USING (specialty_id) JOIN faculties f USING (faculty_id)
WHERE NOT s.is_archived;

-- В6. Успеваемость по факультетам
CREATE VIEW v_faculty_performance WITH (security_invoker = true) AS
SELECT f.faculty_id, f.name AS faculty, count(DISTINCT s.student_id) AS students,
       round(avg(g.score),2) AS avg_score,
       round(100.0*count(*) FILTER (WHERE g.score >= 50)/nullif(count(g.grade_id),0),1) AS pass_rate
FROM faculties f LEFT JOIN specialties sp USING (faculty_id)
LEFT JOIN study_groups gr USING (specialty_id)
LEFT JOIN students s ON s.group_id = gr.group_id AND NOT s.is_archived
LEFT JOIN grades g ON g.student_id = s.student_id
GROUP BY f.faculty_id, f.name;

-- В7. Успеваемость по группам и дисциплинам
CREATE VIEW v_group_subject_performance WITH (security_invoker = true) AS
SELECT gr.group_id, gr.name AS group_name, sub.subject_id, sub.name AS subject,
       round(avg(g.score),2) AS avg_score, count(g.grade_id) AS grades_count
FROM grades g JOIN students s USING (student_id) JOIN study_groups gr USING (group_id)
JOIN subjects sub ON sub.subject_id = g.subject_id
GROUP BY gr.group_id, gr.name, sub.subject_id, sub.name;

-- В8. Студенты с низкой успеваемостью
CREATE VIEW v_low_performers WITH (security_invoker = true) AS
SELECT s.student_id, s.full_name, g.name AS group_name, r.avg_score, r.attendance_pct, r.rating
FROM student_rating r JOIN students s USING (student_id) JOIN study_groups g USING (group_id)
WHERE NOT s.is_archived AND r.avg_score < fn_setting('low_gpa_threshold', 50) AND r.avg_score > 0;

-- В9. Статистика посещаемости по группам
CREATE VIEW v_attendance_stats WITH (security_invoker = true) AS
SELECT g.group_id, g.name AS group_name, count(*) AS marks,
       count(*) FILTER (WHERE a.status='present') AS present,
       count(*) FILTER (WHERE a.status='late') AS late,
       count(*) FILTER (WHERE a.status='absent') AS absent,
       count(*) FILTER (WHERE a.status='excused') AS excused,
       round(100.0*count(*) FILTER (WHERE a.status IN ('present','late'))/nullif(count(*) FILTER (WHERE a.status<>'excused'),0),1) AS attendance_pct
FROM attendance a JOIN schedule l USING (lesson_id) JOIN study_groups g ON g.group_id = l.group_id
GROUP BY g.group_id, g.name;

-- В10. Результаты экзаменов
CREATE VIEW v_exam_results WITH (security_invoker = true) AS
SELECT er.attempt_id, e.exam_id, e.title, sub.name AS subject, s.student_id, s.full_name, g.name AS group_name,
       er.points, er.max_points, er.percent, er.passed, a.started_at, a.finished_at, a.status
FROM exam_results er JOIN exam_attempts a USING (attempt_id) JOIN exams e ON e.exam_id = er.exam_id
JOIN subjects sub ON sub.subject_id = e.subject_id JOIN students s ON s.student_id = er.student_id
JOIN study_groups g ON g.group_id = s.group_id;

-- В11. Академические задолженности
CREATE VIEW v_debts WITH (security_invoker = true) AS
SELECT d.debt_id, s.student_id, s.full_name, g.name AS group_name, sub.name AS subject,
       CASE d.reason WHEN 'low_grade' THEN 'Низкий средний балл' ELSE 'Низкая посещаемость' END AS reason,
       d.value, d.detected_at
FROM academic_debts d JOIN students s USING (student_id) JOIN study_groups g USING (group_id)
JOIN subjects sub USING (subject_id);
