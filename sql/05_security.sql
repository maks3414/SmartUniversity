-- =====================================================================
-- SMART UNIVERSITY. Шаг 5: права ролей СУБД и политики RLS.
-- Принцип минимальных привилегий.
-- =====================================================================
SET client_min_messages = warning;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC;

-- ---- su_reader: только чтение, без таблицы users (хеши паролей) ----
GRANT SELECT ON ALL TABLES IN SCHEMA public TO su_reader;
REVOKE SELECT ON users FROM su_reader;
GRANT EXECUTE ON FUNCTION fn_student_avg(int,int), fn_attendance_pct(int,int), fn_top_students(int), fn_setting(text,numeric) TO su_reader;

-- ---- su_teacher ----
GRANT SELECT ON roles, faculties, specialties, study_groups, subjects, curriculum, classrooms, teachers,
                teacher_subjects, enrollments, schedule, students, grades, grade_history, attendance,
                exams, questions, answers, exam_attempts, attempt_answers, exam_results,
                notifications, student_rating, academic_debts, app_settings TO su_teacher;
GRANT INSERT, UPDATE ON grades, attendance, exams, questions, answers, notifications TO su_teacher;
GRANT DELETE ON questions, answers TO su_teacher;       -- редактирование своих тестов
-- ОТСУТСТВУЕТ: DELETE на students/grades, любые права на users, audit_logs (запись - только триггеры)
GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO su_teacher;
GRANT EXECUTE ON FUNCTION fn_student_avg(int,int), fn_attendance_pct(int,int), fn_top_students(int), fn_close_expired_attempts(),
                          fn_setting(text,numeric), fn_cur_user(), fn_cur_teacher(), fn_cur_student() TO su_teacher;

-- ---- su_student ----
GRANT SELECT ON roles, faculties, specialties, study_groups, subjects, classrooms, teachers, schedule,
                students, enrollments, grades, attendance, exams, exam_results, exam_attempts,
                notifications, student_rating, academic_debts, curriculum TO su_student;
GRANT SELECT ON questions TO su_student;
GRANT SELECT (answer_id, question_id, text) ON answers TO su_student;   -- is_correct скрыт
GRANT UPDATE (is_read) ON notifications TO su_student;
GRANT SELECT ON attempt_answers TO su_student;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO su_student;
GRANT EXECUTE ON FUNCTION fn_start_attempt(int,int), fn_save_answer(int,int,int[]), fn_finish_attempt(int),
                          fn_close_expired_attempts(), fn_student_avg(int,int), fn_attendance_pct(int,int),
                          fn_top_students(int), fn_setting(text,numeric), fn_cur_user(), fn_cur_teacher(), fn_cur_student() TO su_student;

-- ---- Row Level Security ----
ALTER TABLE grades         ENABLE ROW LEVEL SECURITY;
ALTER TABLE attendance     ENABLE ROW LEVEL SECURITY;
ALTER TABLE students       ENABLE ROW LEVEL SECURITY;
ALTER TABLE exam_results   ENABLE ROW LEVEL SECURITY;
ALTER TABLE exam_attempts  ENABLE ROW LEVEL SECURITY;
ALTER TABLE notifications  ENABLE ROW LEVEL SECURITY;
ALTER TABLE grade_history  ENABLE ROW LEVEL SECURITY;

-- Хелпер: группа студента без рекурсии RLS
CREATE FUNCTION fn_group_of(p_student int) RETURNS int LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$ SELECT group_id FROM students WHERE student_id = p_student $$;
GRANT EXECUTE ON FUNCTION fn_group_of(int) TO su_teacher, su_student, su_reader;

-- Преподаватель: оценки только по назначенным (дисциплина × группа)
CREATE POLICY grades_teacher ON grades FOR ALL TO su_teacher
  USING (EXISTS (SELECT 1 FROM teacher_subjects ts WHERE ts.teacher_id = fn_cur_teacher()
                 AND ts.subject_id = grades.subject_id AND ts.group_id = fn_group_of(grades.student_id)))
  WITH CHECK (EXISTS (SELECT 1 FROM teacher_subjects ts WHERE ts.teacher_id = fn_cur_teacher()
                 AND ts.subject_id = grades.subject_id AND ts.group_id = fn_group_of(grades.student_id)));
CREATE POLICY grades_student ON grades FOR SELECT TO su_student USING (student_id = fn_cur_student());
CREATE POLICY grades_reader  ON grades FOR SELECT TO su_reader USING (true);

CREATE POLICY att_teacher ON attendance FOR ALL TO su_teacher
  USING (EXISTS (SELECT 1 FROM schedule l WHERE l.lesson_id = attendance.lesson_id AND l.teacher_id = fn_cur_teacher()))
  WITH CHECK (EXISTS (SELECT 1 FROM schedule l WHERE l.lesson_id = attendance.lesson_id AND l.teacher_id = fn_cur_teacher()));
CREATE POLICY att_student ON attendance FOR SELECT TO su_student USING (student_id = fn_cur_student());
CREATE POLICY att_reader  ON attendance FOR SELECT TO su_reader USING (true);

CREATE POLICY stud_teacher ON students FOR SELECT TO su_teacher
  USING (group_id IN (SELECT group_id FROM teacher_subjects WHERE teacher_id = fn_cur_teacher()));
CREATE POLICY stud_student ON students FOR SELECT TO su_student USING (student_id = fn_cur_student());
CREATE POLICY stud_reader  ON students FOR SELECT TO su_reader USING (true);

CREATE POLICY res_teacher ON exam_results FOR SELECT TO su_teacher
  USING (fn_group_of(student_id) IN (SELECT group_id FROM teacher_subjects WHERE teacher_id = fn_cur_teacher()));
CREATE POLICY res_student ON exam_results FOR SELECT TO su_student USING (student_id = fn_cur_student());
CREATE POLICY res_reader  ON exam_results FOR SELECT TO su_reader USING (true);

CREATE POLICY att2_teacher ON exam_attempts FOR SELECT TO su_teacher
  USING (fn_group_of(student_id) IN (SELECT group_id FROM teacher_subjects WHERE teacher_id = fn_cur_teacher()));
CREATE POLICY att2_student ON exam_attempts FOR SELECT TO su_student USING (student_id = fn_cur_student());
CREATE POLICY att2_reader  ON exam_attempts FOR SELECT TO su_reader USING (true);

CREATE POLICY gh_teacher ON grade_history FOR SELECT TO su_teacher
  USING (EXISTS (SELECT 1 FROM teacher_subjects ts WHERE ts.teacher_id = fn_cur_teacher()
                 AND ts.subject_id = grade_history.subject_id AND ts.group_id = fn_group_of(grade_history.student_id)));
CREATE POLICY gh_reader ON grade_history FOR SELECT TO su_reader USING (true);

CREATE POLICY notif_student ON notifications FOR SELECT TO su_student USING (user_id = fn_cur_user());
CREATE POLICY notif_student_upd ON notifications FOR UPDATE TO su_student USING (user_id = fn_cur_user()) WITH CHECK (user_id = fn_cur_user());
CREATE POLICY notif_teacher ON notifications FOR ALL TO su_teacher USING (user_id = fn_cur_user() OR sender_id = fn_cur_user()) WITH CHECK (sender_id = fn_cur_user());
CREATE POLICY notif_reader ON notifications FOR SELECT TO su_reader USING (true);

-- Владелец (su_admin) обходит RLS, поэтому видит и меняет все.
-- Настройки по умолчанию
INSERT INTO roles VALUES (1,'admin','Администратор'),(2,'teacher','Преподаватель'),(3,'student','Студент');
INSERT INTO app_settings VALUES
 ('low_gpa_threshold','50','Порог среднего балла для уведомления студента'),
 ('debt_min_score','50','Минимальный средний балл по дисциплине (иначе задолженность)'),
 ('debt_min_attendance','60','Минимальная посещаемость, % (иначе задолженность)');

-- ---- Права на представления (views - security_invoker: действуют права и RLS вызывающего) ----
GRANT SELECT ON ALL TABLES IN SCHEMA public TO su_reader;   -- включая новые views
REVOKE SELECT ON users FROM su_reader;
GRANT SELECT ON v_student_overview, v_student_subject_perf, v_schedule_full, v_teacher_workload, v_rating,
                v_faculty_performance, v_group_subject_performance, v_low_performers, v_attendance_stats,
                v_exam_results, v_debts TO su_teacher;
GRANT SELECT ON v_student_overview, v_student_subject_perf, v_schedule_full, v_exam_results TO su_student;

-- Место студента в общем рейтинге (SECURITY DEFINER: видит весь рейтинг, возвращает только число)
CREATE FUNCTION fn_student_place(p_student int) RETURNS bigint LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$ SELECT place FROM (SELECT s.student_id, rank() OVER (ORDER BY r.rating DESC) place
                         FROM student_rating r JOIN students s USING (student_id) WHERE NOT s.is_archived) x WHERE student_id = p_student $$;
GRANT EXECUTE ON FUNCTION fn_student_place(int) TO su_teacher, su_student, su_reader;

-- RLS: студент видит только свои записи и задолженности
ALTER TABLE enrollments    ENABLE ROW LEVEL SECURITY;
ALTER TABLE academic_debts ENABLE ROW LEVEL SECURITY;
CREATE POLICY enr_student  ON enrollments FOR SELECT TO su_student USING (student_id = fn_cur_student());
CREATE POLICY enr_teacher  ON enrollments FOR SELECT TO su_teacher USING (true);
CREATE POLICY enr_reader   ON enrollments FOR SELECT TO su_reader  USING (true);
CREATE POLICY debt_student ON academic_debts FOR SELECT TO su_student USING (student_id = fn_cur_student());
CREATE POLICY debt_teacher ON academic_debts FOR SELECT TO su_teacher USING (true);
CREATE POLICY debt_reader  ON academic_debts FOR SELECT TO su_reader  USING (true);

-- Имя отправителя уведомления без выдачи студенту доступа к таблице users
CREATE FUNCTION fn_sender_name(p_user int) RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$ SELECT CASE WHEN r.name = 'admin' THEN 'Администрация' ELSE 'Преподаватель ' || coalesce((SELECT full_name FROM teachers WHERE user_id = u.user_id), u.login) END
      FROM users u JOIN roles r USING (role_id) WHERE u.user_id = p_user $$;
GRANT EXECUTE ON FUNCTION fn_sender_name(int) TO su_teacher, su_student;
