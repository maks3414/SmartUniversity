-- =====================================================================
-- SMART UNIVERSITY. Шаг 3: функции, процедуры, триггеры.
-- Контекст пользователя приложения передаётся через переменные сессии
-- app.user_id / app.teacher_id / app.student_id (set_config в транзакции).
-- =====================================================================
SET client_min_messages = warning;

-- ---------- Вспомогательные функции контекста ----------
CREATE FUNCTION fn_cur_user() RETURNS integer LANGUAGE sql STABLE
AS $$ SELECT nullif(current_setting('app.user_id', true), '')::int $$;
CREATE FUNCTION fn_cur_teacher() RETURNS integer LANGUAGE sql STABLE
AS $$ SELECT nullif(current_setting('app.teacher_id', true), '')::int $$;
CREATE FUNCTION fn_cur_student() RETURNS integer LANGUAGE sql STABLE
AS $$ SELECT nullif(current_setting('app.student_id', true), '')::int $$;

CREATE FUNCTION fn_setting(p_key text, p_default numeric) RETURNS numeric
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$ SELECT coalesce((SELECT value::numeric FROM app_settings WHERE key = p_key), p_default) $$;

-- ---------- ФУНКЦИИ РАСЧЁТА ----------
-- Ф1. Средний балл студента (по дисциплине или общий)
CREATE FUNCTION fn_student_avg(p_student int, p_subject int DEFAULT NULL) RETURNS numeric
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$ SELECT coalesce(round(avg(score), 2), 0) FROM grades
      WHERE student_id = p_student AND (p_subject IS NULL OR subject_id = p_subject) $$;

-- Ф2. Процент посещаемости (опоздание считается как присутствие, уважительная — исключается)
CREATE FUNCTION fn_attendance_pct(p_student int, p_subject int DEFAULT NULL) RETURNS numeric
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$ SELECT coalesce(round(100.0 * count(*) FILTER (WHERE a.status IN ('present','late'))
                     / nullif(count(*) FILTER (WHERE a.status <> 'excused'), 0), 2), 0)
      FROM attendance a JOIN schedule l USING (lesson_id)
      WHERE a.student_id = p_student AND (p_subject IS NULL OR l.subject_id = p_subject) $$;

-- Ф3. Пересчёт рейтинга студента: 80% средний балл + 20% посещаемость
CREATE FUNCTION fn_recalc_rating(p_student int) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE v_avg numeric := fn_student_avg(p_student); v_att numeric := fn_attendance_pct(p_student);
BEGIN
  INSERT INTO student_rating(student_id, avg_score, attendance_pct, rating, updated_at)
  VALUES (p_student, v_avg, v_att, round(0.8*v_avg + 0.2*v_att, 2), now())
  ON CONFLICT (student_id) DO UPDATE
    SET avg_score = EXCLUDED.avg_score, attendance_pct = EXCLUDED.attendance_pct,
        rating = EXCLUDED.rating, updated_at = now();
END $$;

CREATE FUNCTION fn_recalc_all_ratings() RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE r record; n int := 0;
BEGIN
  FOR r IN SELECT student_id FROM students LOOP PERFORM fn_recalc_rating(r.student_id); n := n + 1; END LOOP;
  RETURN n;
END $$;

-- Ф4. Топ-N студентов университета
CREATE FUNCTION fn_top_students(p_n int DEFAULT 10)
RETURNS TABLE(place bigint, student_id int, full_name varchar, group_name varchar, avg_score numeric, attendance_pct numeric, rating numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$ SELECT rank() OVER (ORDER BY r.rating DESC), s.student_id, s.full_name, g.name, r.avg_score, r.attendance_pct, r.rating
      FROM student_rating r JOIN students s USING (student_id) JOIN study_groups g USING (group_id)
      WHERE NOT s.is_archived ORDER BY r.rating DESC, s.full_name LIMIT p_n $$;

-- Ф5. Формирование списка академических задолженностей по правилам:
--     средний балл по дисциплине < порога ИЛИ посещаемость < порога (при ≥3 отметках)
CREATE FUNCTION fn_refresh_debts() RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE v_min_score numeric := fn_setting('debt_min_score', 50);
        v_min_att   numeric := fn_setting('debt_min_attendance', 60);
        n int;
BEGIN
  DELETE FROM academic_debts;
  INSERT INTO academic_debts(student_id, subject_id, reason, value)
  SELECT e.student_id, e.subject_id, 'low_grade', fn_student_avg(e.student_id, e.subject_id)
  FROM enrollments e JOIN students s USING (student_id)
  WHERE e.status = 'active' AND NOT s.is_archived
    AND EXISTS (SELECT 1 FROM grades g WHERE g.student_id = e.student_id AND g.subject_id = e.subject_id)
    AND fn_student_avg(e.student_id, e.subject_id) < v_min_score;
  INSERT INTO academic_debts(student_id, subject_id, reason, value)
  SELECT e.student_id, e.subject_id, 'low_attendance', fn_attendance_pct(e.student_id, e.subject_id)
  FROM enrollments e JOIN students s USING (student_id)
  WHERE e.status = 'active' AND NOT s.is_archived
    AND (SELECT count(*) FROM attendance a JOIN schedule l USING (lesson_id)
         WHERE a.student_id = e.student_id AND l.subject_id = e.subject_id AND a.status <> 'excused') >= 3
    AND fn_attendance_pct(e.student_id, e.subject_id) < v_min_att;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN (SELECT count(*) FROM academic_debts);
END $$;

-- ---------- ЭКЗАМЕНЫ ----------
-- Ф6. Завершение попытки: проверка тестов и расчёт результата.
-- Множественный выбор: вопрос засчитывается, если множество выбранных == множеству правильных.
CREATE FUNCTION fn_finish_attempt(p_attempt int) RETURNS numeric
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE a exam_attempts%ROWTYPE; e exams%ROWTYPE; v_pts numeric; v_max numeric; v_pct numeric;
BEGIN
  SELECT * INTO a FROM exam_attempts WHERE attempt_id = p_attempt FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Попытка % не найдена', p_attempt; END IF;
  IF a.status <> 'in_progress' THEN
    RETURN (SELECT percent FROM exam_results WHERE attempt_id = p_attempt);
  END IF;
  SELECT * INTO e FROM exams WHERE exam_id = a.exam_id;

  SELECT coalesce(sum(q.points) FILTER (WHERE
           coalesce((SELECT array_agg(x.answer_id ORDER BY x.answer_id) FROM attempt_answers x
                     WHERE x.attempt_id = p_attempt AND x.question_id = q.question_id), '{}')
         = coalesce((SELECT array_agg(c.answer_id ORDER BY c.answer_id) FROM answers c
                     WHERE c.question_id = q.question_id AND c.is_correct), '{}')), 0),
         coalesce(sum(q.points), 0)
    INTO v_pts, v_max FROM questions q WHERE q.exam_id = a.exam_id;
  v_pct := CASE WHEN v_max = 0 THEN 0 ELSE round(100 * v_pts / v_max, 2) END;

  UPDATE exam_attempts
     SET status = CASE WHEN now() > deadline THEN 'expired' ELSE 'finished' END,
         finished_at = least(now(), deadline)
   WHERE attempt_id = p_attempt;
  INSERT INTO exam_results(attempt_id, exam_id, student_id, points, max_points, percent, passed)
  VALUES (p_attempt, a.exam_id, a.student_id, v_pts, v_max, v_pct, v_pct >= e.pass_percent);
  RETURN v_pct;
END $$;

-- Ф7. Закрыть все просроченные попытки (вызывается приложением/планировщиком)
CREATE FUNCTION fn_close_expired_attempts() RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE r record; n int := 0;
BEGIN
  FOR r IN SELECT attempt_id FROM exam_attempts WHERE status = 'in_progress' AND deadline < now() LOOP
    PERFORM fn_finish_attempt(r.attempt_id); n := n + 1;
  END LOOP;
  RETURN n;
END $$;

-- Ф8. Начало попытки: проверка группы, окна доступности и лимита попыток
CREATE FUNCTION fn_start_attempt(p_exam int, p_student int) RETURNS int
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE e exams%ROWTYPE; v_cnt int; v_open int; v_id int;
BEGIN
  IF fn_cur_student() IS NOT NULL AND fn_cur_student() <> p_student THEN
    RAISE EXCEPTION 'Нельзя начинать экзамен за другого студента';
  END IF;
  PERFORM fn_close_expired_attempts();
  SELECT * INTO e FROM exams WHERE exam_id = p_exam;
  IF NOT FOUND THEN RAISE EXCEPTION 'Экзамен не найден'; END IF;
  IF NOT EXISTS (SELECT 1 FROM students WHERE student_id = p_student AND group_id = e.group_id AND NOT is_archived) THEN
    RAISE EXCEPTION 'Экзамен не назначен вашей группе';
  END IF;
  IF now() < e.start_time THEN RAISE EXCEPTION 'Экзамен ещё не начался (старт: %)', e.start_time; END IF;
  IF now() > e.available_until THEN RAISE EXCEPTION 'Время доступа к экзамену истекло'; END IF;
  SELECT attempt_id INTO v_open FROM exam_attempts
   WHERE exam_id = p_exam AND student_id = p_student AND status = 'in_progress';
  IF v_open IS NOT NULL THEN RETURN v_open; END IF;
  SELECT count(*) INTO v_cnt FROM exam_attempts WHERE exam_id = p_exam AND student_id = p_student;
  IF v_cnt >= e.max_attempts THEN RAISE EXCEPTION 'Лимит попыток (%) исчерпан', e.max_attempts; END IF;
  INSERT INTO exam_attempts(exam_id, student_id, started_at, deadline)
  VALUES (p_exam, p_student, now(), least(now() + make_interval(mins => e.duration_min),
                                          e.available_until + make_interval(mins => e.duration_min)))
  RETURNING attempt_id INTO v_id;
  RETURN v_id;
END $$;

-- Ф9. Сохранение ответа на вопрос (замена выбора). false — время вышло, попытка закрыта.
CREATE FUNCTION fn_save_answer(p_attempt int, p_question int, p_answers int[]) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE a exam_attempts%ROWTYPE;
BEGIN
  SELECT * INTO a FROM exam_attempts WHERE attempt_id = p_attempt FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Попытка не найдена'; END IF;
  IF fn_cur_student() IS NOT NULL AND fn_cur_student() <> a.student_id THEN
    RAISE EXCEPTION 'Чужая попытка';
  END IF;
  IF a.status <> 'in_progress' THEN RETURN false; END IF;
  IF now() > a.deadline THEN PERFORM fn_finish_attempt(p_attempt); RETURN false; END IF;
  DELETE FROM attempt_answers WHERE attempt_id = p_attempt AND question_id = p_question;
  INSERT INTO attempt_answers(attempt_id, question_id, answer_id)
  SELECT p_attempt, p_question, x.answer_id FROM answers x
   WHERE x.question_id = p_question AND x.answer_id = ANY(p_answers);
  RETURN true;
END $$;

-- ---------- ПРОЦЕДУРЫ ----------
-- П1. Записать всю группу на дисциплины учебного плана
CREATE PROCEDURE sp_enroll_group(p_group int)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  INSERT INTO enrollments(student_id, subject_id)
  SELECT s.student_id, c.subject_id
  FROM students s JOIN study_groups g USING (group_id) JOIN curriculum c USING (specialty_id)
  WHERE s.group_id = p_group AND NOT s.is_archived
  ON CONFLICT (student_id, subject_id) DO NOTHING;
END $$;

-- П2. Перевод студента в другую группу — единая транзакция (COMMIT/ROLLBACK-демо)
CREATE PROCEDURE sp_transfer_student(p_student int, p_new_group int)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE v_old int;
BEGIN
  SELECT group_id INTO v_old FROM students WHERE student_id = p_student FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Студент % не найден', p_student; END IF;
  IF NOT EXISTS (SELECT 1 FROM study_groups WHERE group_id = p_new_group) THEN
    RAISE EXCEPTION 'Группа % не существует', p_new_group;
  END IF;
  UPDATE students SET group_id = p_new_group WHERE student_id = p_student;
  UPDATE enrollments SET status = 'dropped'
   WHERE student_id = p_student AND status = 'active'
     AND subject_id NOT IN (SELECT c.subject_id FROM curriculum c JOIN study_groups g USING (specialty_id) WHERE g.group_id = p_new_group);
  INSERT INTO enrollments(student_id, subject_id)
  SELECT p_student, c.subject_id FROM curriculum c JOIN study_groups g USING (specialty_id)
   WHERE g.group_id = p_new_group
  ON CONFLICT (student_id, subject_id) DO UPDATE SET status = 'active';
END $$;

-- П3. Архивирование / восстановление студента (мягкое)
CREATE PROCEDURE sp_archive_student(p_student int)
LANGUAGE sql SECURITY DEFINER SET search_path = public
AS $$ UPDATE students SET is_archived = true, archived_at = now() WHERE student_id = p_student $$;

CREATE PROCEDURE sp_unarchive_student(p_student int)
LANGUAGE sql SECURITY DEFINER SET search_path = public
AS $$ UPDATE students SET is_archived = false, archived_at = NULL WHERE student_id = p_student $$;

-- П4. Восстановление физически удалённого студента из deleted_archive
CREATE PROCEDURE sp_restore_deleted_student(p_archive int)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE d deleted_archive%ROWTYPE;
BEGIN
  SELECT * INTO d FROM deleted_archive WHERE archive_id = p_archive AND table_name = 'students' AND restored_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Запись архива % не найдена или уже восстановлена', p_archive; END IF;
  INSERT INTO students OVERRIDING SYSTEM VALUE SELECT * FROM jsonb_populate_record(NULL::students, d.data);
  UPDATE deleted_archive SET restored_at = now() WHERE archive_id = p_archive;
END $$;

-- ---------- ТРИГГЕРЫ ----------
-- Т1. Проверка записи на дисциплину и прав преподавателя при выставлении оценки
CREATE FUNCTION trg_grades_check() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE v_group int;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM enrollments
                 WHERE student_id = NEW.student_id AND subject_id = NEW.subject_id AND status = 'active') THEN
    RAISE EXCEPTION 'Студент % не записан на дисциплину %: оценка запрещена', NEW.student_id, NEW.subject_id
      USING ERRCODE = 'check_violation';
  END IF;
  IF fn_cur_teacher() IS NOT NULL THEN
    SELECT group_id INTO v_group FROM students WHERE student_id = NEW.student_id;
    IF NOT EXISTS (SELECT 1 FROM teacher_subjects
                   WHERE teacher_id = fn_cur_teacher() AND subject_id = NEW.subject_id AND group_id = v_group) THEN
      RAISE EXCEPTION 'Преподаватель % не ведёт дисциплину % в группе студента', fn_cur_teacher(), NEW.subject_id
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    NEW.teacher_id := fn_cur_teacher();
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER grades_check BEFORE INSERT OR UPDATE ON grades
  FOR EACH ROW EXECUTE FUNCTION trg_grades_check();

-- Т2. История изменения оценок: кто, когда, что изменил
CREATE FUNCTION trg_grades_history() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    INSERT INTO grade_history(grade_id, student_id, subject_id, action, new_score, changed_by)
    VALUES (NEW.grade_id, NEW.student_id, NEW.subject_id, 'INSERT', NEW.score, fn_cur_user());
  ELSIF TG_OP = 'UPDATE' THEN
    IF NEW.score IS DISTINCT FROM OLD.score THEN
      INSERT INTO grade_history(grade_id, student_id, subject_id, action, old_score, new_score, changed_by)
      VALUES (NEW.grade_id, NEW.student_id, NEW.subject_id, 'UPDATE', OLD.score, NEW.score, fn_cur_user());
    END IF;
  ELSE
    INSERT INTO grade_history(grade_id, student_id, subject_id, action, old_score, changed_by)
    VALUES (OLD.grade_id, OLD.student_id, OLD.subject_id, 'DELETE', OLD.score, fn_cur_user());
  END IF;
  RETURN NULL;
END $$;
CREATE TRIGGER grades_history AFTER INSERT OR UPDATE OR DELETE ON grades
  FOR EACH ROW EXECUTE FUNCTION trg_grades_history();

-- Т3. Универсальный аудит INSERT/UPDATE/DELETE (первичный ключ — аргумент триггера)
CREATE FUNCTION trg_audit() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE v_old jsonb; v_new jsonb; v_pk text := TG_ARGV[0]; v_id text;
BEGIN
  IF TG_OP <> 'INSERT' THEN v_old := to_jsonb(OLD) - 'password_hash' - 'reset_token'; END IF;
  IF TG_OP <> 'DELETE' THEN v_new := to_jsonb(NEW) - 'password_hash' - 'reset_token'; END IF;
  v_id := coalesce(v_new ->> v_pk, v_old ->> v_pk);
  INSERT INTO audit_logs(user_id, table_name, operation, record_id, old_data, new_data)
  VALUES (fn_cur_user(), TG_TABLE_NAME, TG_OP, v_id, v_old, v_new);
  RETURN NULL;
END $$;
CREATE TRIGGER audit_students  AFTER INSERT OR UPDATE OR DELETE ON students  FOR EACH ROW EXECUTE FUNCTION trg_audit('student_id');
CREATE TRIGGER audit_teachers  AFTER INSERT OR UPDATE OR DELETE ON teachers  FOR EACH ROW EXECUTE FUNCTION trg_audit('teacher_id');
CREATE TRIGGER audit_users     AFTER INSERT OR UPDATE OR DELETE ON users     FOR EACH ROW EXECUTE FUNCTION trg_audit('user_id');
CREATE TRIGGER audit_schedule  AFTER INSERT OR UPDATE OR DELETE ON schedule  FOR EACH ROW EXECUTE FUNCTION trg_audit('lesson_id');
CREATE TRIGGER audit_exams     AFTER INSERT OR UPDATE OR DELETE ON exams     FOR EACH ROW EXECUTE FUNCTION trg_audit('exam_id');
CREATE TRIGGER audit_teacher_subjects AFTER INSERT OR UPDATE OR DELETE ON teacher_subjects FOR EACH ROW EXECUTE FUNCTION trg_audit('assignment_id');

-- Т4. Обнаружение конфликтов расписания: преподаватель, аудитория, группа
CREATE FUNCTION trg_schedule_conflict() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE c record;
BEGIN
  FOR c IN
    SELECT l.*, (l.teacher_id = NEW.teacher_id) AS t_conf, (l.room_id = NEW.room_id) AS r_conf,
           (l.group_id = NEW.group_id) AS g_conf
    FROM schedule l
    WHERE l.lesson_date = NEW.lesson_date
      AND l.lesson_id IS DISTINCT FROM NEW.lesson_id
      AND l.start_time < NEW.end_time AND NEW.start_time < l.end_time
      AND (l.teacher_id = NEW.teacher_id OR l.room_id = NEW.room_id OR l.group_id = NEW.group_id)
  LOOP
    IF c.t_conf THEN RAISE EXCEPTION 'Конфликт: преподаватель уже занят в это время (занятие №%)', c.lesson_id USING ERRCODE = 'exclusion_violation'; END IF;
    IF c.r_conf THEN RAISE EXCEPTION 'Конфликт: аудитория уже занята в это время (занятие №%)', c.lesson_id USING ERRCODE = 'exclusion_violation'; END IF;
    IF c.g_conf THEN RAISE EXCEPTION 'Конфликт: у группы уже есть занятие в это время (занятие №%)', c.lesson_id USING ERRCODE = 'exclusion_violation'; END IF;
  END LOOP;
  RETURN NEW;
END $$;
CREATE TRIGGER schedule_conflict BEFORE INSERT OR UPDATE ON schedule
  FOR EACH ROW EXECUTE FUNCTION trg_schedule_conflict();

-- Т5. Автоматический пересчёт рейтинга и уведомление при низком среднем балле
CREATE FUNCTION trg_grades_after() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE v_uid int; v_avg numeric; v_thr numeric := fn_setting('low_gpa_threshold', 50);
BEGIN
  IF TG_OP = 'DELETE' THEN
    PERFORM fn_recalc_rating(OLD.student_id); RETURN NULL;
  END IF;
  PERFORM fn_recalc_rating(NEW.student_id);
  v_avg := fn_student_avg(NEW.student_id);
  IF v_avg < v_thr THEN
    SELECT user_id INTO v_uid FROM students WHERE student_id = NEW.student_id;
    IF v_uid IS NOT NULL AND NOT EXISTS (
         SELECT 1 FROM notifications WHERE user_id = v_uid AND kind = 'low_gpa' AND created_at > now() - interval '1 day') THEN
      INSERT INTO notifications(user_id, kind, title, body)
      VALUES (v_uid, 'low_gpa', 'Низкий средний балл',
              format('Ваш средний балл %s ниже порога %s. Обратитесь к преподавателям.', v_avg, v_thr));
    END IF;
  END IF;
  RETURN NULL;
END $$;
CREATE TRIGGER grades_after AFTER INSERT OR UPDATE OR DELETE ON grades
  FOR EACH ROW EXECUTE FUNCTION trg_grades_after();

-- Т6. Пересчёт рейтинга при изменении посещаемости
CREATE FUNCTION trg_attendance_after() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  PERFORM fn_recalc_rating(coalesce(NEW.student_id, OLD.student_id));
  RETURN NULL;
END $$;
CREATE TRIGGER attendance_after AFTER INSERT OR UPDATE OR DELETE ON attendance
  FOR EACH ROW EXECUTE FUNCTION trg_attendance_after();

-- Т7. Посещаемость: студент должен принадлежать группе занятия
CREATE FUNCTION trg_attendance_check() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM schedule l JOIN students s ON s.group_id = l.group_id
                 WHERE l.lesson_id = NEW.lesson_id AND s.student_id = NEW.student_id) THEN
    RAISE EXCEPTION 'Студент % не относится к группе занятия %', NEW.student_id, NEW.lesson_id
      USING ERRCODE = 'check_violation';
  END IF;
  IF fn_cur_teacher() IS NOT NULL AND NOT EXISTS
     (SELECT 1 FROM schedule WHERE lesson_id = NEW.lesson_id AND teacher_id = fn_cur_teacher()) THEN
    RAISE EXCEPTION 'Отмечать посещаемость можно только на своих занятиях' USING ERRCODE = 'insufficient_privilege';
  END IF;
  NEW.marked_by := coalesce(fn_cur_user(), NEW.marked_by);
  RETURN NEW;
END $$;
CREATE TRIGGER attendance_check BEFORE INSERT OR UPDATE ON attendance
  FOR EACH ROW EXECUTE FUNCTION trg_attendance_check();

-- Т8. Запрет изменения ответов по завершённой/просроченной попытке
CREATE FUNCTION trg_attempt_answers_lock() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE a exam_attempts%ROWTYPE; v_id int := coalesce(NEW.attempt_id, OLD.attempt_id);
BEGIN
  SELECT * INTO a FROM exam_attempts WHERE attempt_id = v_id;
  IF a.status <> 'in_progress' OR now() > a.deadline THEN
    RAISE EXCEPTION 'Время экзамена вышло или попытка закрыта: изменение ответов запрещено'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN coalesce(NEW, OLD);
END $$;
CREATE TRIGGER attempt_answers_lock BEFORE INSERT OR UPDATE OR DELETE ON attempt_answers
  FOR EACH ROW EXECUTE FUNCTION trg_attempt_answers_lock();

-- Т9. Архив удаляемых студентов (для восстановления)
CREATE FUNCTION trg_students_archive() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  INSERT INTO deleted_archive(table_name, record_id, data, deleted_by)
  VALUES ('students', OLD.student_id::text, to_jsonb(OLD), fn_cur_user());
  RETURN OLD;
END $$;
CREATE TRIGGER students_archive BEFORE DELETE ON students
  FOR EACH ROW EXECUTE FUNCTION trg_students_archive();

-- Т10. Автоматическая запись нового студента на дисциплины учебного плана
CREATE FUNCTION trg_students_autoenroll() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  INSERT INTO enrollments(student_id, subject_id)
  SELECT NEW.student_id, c.subject_id FROM curriculum c JOIN study_groups g USING (specialty_id)
   WHERE g.group_id = NEW.group_id
  ON CONFLICT DO NOTHING;
  PERFORM fn_recalc_rating(NEW.student_id);
  RETURN NULL;
END $$;
CREATE TRIGGER students_autoenroll AFTER INSERT ON students
  FOR EACH ROW EXECUTE FUNCTION trg_students_autoenroll();
