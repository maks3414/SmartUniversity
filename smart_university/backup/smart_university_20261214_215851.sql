--
-- PostgreSQL database dump
--

\restrict GKLY3cmmKqYSbEBembKMJNfGTQeU35Sxvct47IBh6RoyXzGaiLR16fxMd1mq5Xw

-- Dumped from database version 16.15 (Ubuntu 16.15-0ubuntu0.24.04.1)
-- Dumped by pg_dump version 16.15 (Ubuntu 16.15-0ubuntu0.24.04.1)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: public; Type: SCHEMA; Schema: -; Owner: -
--

-- *not* creating schema, since initdb creates it


--
-- Name: SCHEMA public; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON SCHEMA public IS '';


--
-- Name: fn_attendance_pct(integer, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fn_attendance_pct(p_student integer, p_subject integer DEFAULT NULL::integer) RETURNS numeric
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$ SELECT coalesce(round(100.0 * count(*) FILTER (WHERE a.status IN ('present','late'))
                     / nullif(count(*) FILTER (WHERE a.status <> 'excused'), 0), 2), 0)
      FROM attendance a JOIN schedule l USING (lesson_id)
      WHERE a.student_id = p_student AND (p_subject IS NULL OR l.subject_id = p_subject) $$;


--
-- Name: fn_close_expired_attempts(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fn_close_expired_attempts() RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE r record; n int := 0;
BEGIN
  FOR r IN SELECT attempt_id FROM exam_attempts WHERE status = 'in_progress' AND deadline < now() LOOP
    PERFORM fn_finish_attempt(r.attempt_id); n := n + 1;
  END LOOP;
  RETURN n;
END $$;


--
-- Name: fn_cur_student(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fn_cur_student() RETURNS integer
    LANGUAGE sql STABLE
    AS $$ SELECT nullif(current_setting('app.student_id', true), '')::int $$;


--
-- Name: fn_cur_teacher(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fn_cur_teacher() RETURNS integer
    LANGUAGE sql STABLE
    AS $$ SELECT nullif(current_setting('app.teacher_id', true), '')::int $$;


--
-- Name: fn_cur_user(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fn_cur_user() RETURNS integer
    LANGUAGE sql STABLE
    AS $$ SELECT nullif(current_setting('app.user_id', true), '')::int $$;


--
-- Name: fn_finish_attempt(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fn_finish_attempt(p_attempt integer) RETURNS numeric
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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


--
-- Name: fn_group_of(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fn_group_of(p_student integer) RETURNS integer
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$ SELECT group_id FROM students WHERE student_id = p_student $$;


--
-- Name: fn_recalc_all_ratings(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fn_recalc_all_ratings() RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE r record; n int := 0;
BEGIN
  FOR r IN SELECT student_id FROM students LOOP PERFORM fn_recalc_rating(r.student_id); n := n + 1; END LOOP;
  RETURN n;
END $$;


--
-- Name: fn_recalc_rating(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fn_recalc_rating(p_student integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE v_avg numeric := fn_student_avg(p_student); v_att numeric := fn_attendance_pct(p_student);
BEGIN
  INSERT INTO student_rating(student_id, avg_score, attendance_pct, rating, updated_at)
  VALUES (p_student, v_avg, v_att, round(0.8*v_avg + 0.2*v_att, 2), now())
  ON CONFLICT (student_id) DO UPDATE
    SET avg_score = EXCLUDED.avg_score, attendance_pct = EXCLUDED.attendance_pct,
        rating = EXCLUDED.rating, updated_at = now();
END $$;


--
-- Name: fn_refresh_debts(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fn_refresh_debts() RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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


--
-- Name: fn_save_answer(integer, integer, integer[]); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fn_save_answer(p_attempt integer, p_question integer, p_answers integer[]) RETURNS boolean
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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


--
-- Name: fn_sender_name(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fn_sender_name(p_user integer) RETURNS text
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$ SELECT CASE WHEN r.name = 'admin' THEN 'Администрация' ELSE 'Преподаватель ' || coalesce((SELECT full_name FROM teachers WHERE user_id = u.user_id), u.login) END
      FROM users u JOIN roles r USING (role_id) WHERE u.user_id = p_user $$;


--
-- Name: fn_setting(text, numeric); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fn_setting(p_key text, p_default numeric) RETURNS numeric
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$ SELECT coalesce((SELECT value::numeric FROM app_settings WHERE key = p_key), p_default) $$;


--
-- Name: fn_start_attempt(integer, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fn_start_attempt(p_exam integer, p_student integer) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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
  IF now() < e.start_time THEN RAISE EXCEPTION 'Экзамен еще не начался (старт: %)', e.start_time; END IF;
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


--
-- Name: fn_student_avg(integer, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fn_student_avg(p_student integer, p_subject integer DEFAULT NULL::integer) RETURNS numeric
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$ SELECT coalesce(round(avg(score), 2), 0) FROM grades
      WHERE student_id = p_student AND (p_subject IS NULL OR subject_id = p_subject) $$;


--
-- Name: fn_student_place(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fn_student_place(p_student integer) RETURNS bigint
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$ SELECT place FROM (SELECT s.student_id, rank() OVER (ORDER BY r.rating DESC) place
                         FROM student_rating r JOIN students s USING (student_id) WHERE NOT s.is_archived) x WHERE student_id = p_student $$;


--
-- Name: fn_top_students(integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.fn_top_students(p_n integer DEFAULT 10) RETURNS TABLE(place bigint, student_id integer, full_name character varying, group_name character varying, avg_score numeric, attendance_pct numeric, rating numeric)
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$ SELECT rank() OVER (ORDER BY r.rating DESC), s.student_id, s.full_name, g.name, r.avg_score, r.attendance_pct, r.rating
      FROM student_rating r JOIN students s USING (student_id) JOIN study_groups g USING (group_id)
      WHERE NOT s.is_archived ORDER BY r.rating DESC, s.full_name LIMIT p_n $$;


--
-- Name: sp_archive_student(integer); Type: PROCEDURE; Schema: public; Owner: -
--

CREATE PROCEDURE public.sp_archive_student(IN p_student integer)
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$ UPDATE students SET is_archived = true, archived_at = now() WHERE student_id = p_student $$;


--
-- Name: sp_enroll_group(integer); Type: PROCEDURE; Schema: public; Owner: -
--

CREATE PROCEDURE public.sp_enroll_group(IN p_group integer)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  INSERT INTO enrollments(student_id, subject_id)
  SELECT s.student_id, c.subject_id
  FROM students s JOIN study_groups g USING (group_id) JOIN curriculum c USING (specialty_id)
  WHERE s.group_id = p_group AND NOT s.is_archived
  ON CONFLICT (student_id, subject_id) DO NOTHING;
END $$;


--
-- Name: sp_restore_deleted_student(integer); Type: PROCEDURE; Schema: public; Owner: -
--

CREATE PROCEDURE public.sp_restore_deleted_student(IN p_archive integer)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE d deleted_archive%ROWTYPE;
BEGIN
  SELECT * INTO d FROM deleted_archive WHERE archive_id = p_archive AND table_name = 'students' AND restored_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'Запись архива % не найдена или уже восстановлена', p_archive; END IF;
  INSERT INTO students OVERRIDING SYSTEM VALUE SELECT * FROM jsonb_populate_record(NULL::students, d.data);
  UPDATE deleted_archive SET restored_at = now() WHERE archive_id = p_archive;
END $$;


--
-- Name: sp_transfer_student(integer, integer); Type: PROCEDURE; Schema: public; Owner: -
--

CREATE PROCEDURE public.sp_transfer_student(IN p_student integer, IN p_new_group integer)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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


--
-- Name: sp_unarchive_student(integer); Type: PROCEDURE; Schema: public; Owner: -
--

CREATE PROCEDURE public.sp_unarchive_student(IN p_student integer)
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$ UPDATE students SET is_archived = false, archived_at = NULL WHERE student_id = p_student $$;


--
-- Name: trg_attempt_answers_lock(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.trg_attempt_answers_lock() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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


--
-- Name: trg_attendance_after(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.trg_attendance_after() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  PERFORM fn_recalc_rating(coalesce(NEW.student_id, OLD.student_id));
  RETURN NULL;
END $$;


--
-- Name: trg_attendance_check(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.trg_attendance_check() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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


--
-- Name: trg_audit(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.trg_audit() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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


--
-- Name: trg_grades_after(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.trg_grades_after() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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


--
-- Name: trg_grades_check(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.trg_grades_check() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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
      RAISE EXCEPTION 'Преподаватель % не ведет дисциплину % в группе студента', fn_cur_teacher(), NEW.subject_id
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    NEW.teacher_id := fn_cur_teacher();
  END IF;
  RETURN NEW;
END $$;


--
-- Name: trg_grades_history(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.trg_grades_history() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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


--
-- Name: trg_schedule_conflict(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.trg_schedule_conflict() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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


--
-- Name: trg_students_archive(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.trg_students_archive() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  INSERT INTO deleted_archive(table_name, record_id, data, deleted_by)
  VALUES ('students', OLD.student_id::text, to_jsonb(OLD), fn_cur_user());
  RETURN OLD;
END $$;


--
-- Name: trg_students_autoenroll(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.trg_students_autoenroll() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  INSERT INTO enrollments(student_id, subject_id)
  SELECT NEW.student_id, c.subject_id FROM curriculum c JOIN study_groups g USING (specialty_id)
   WHERE g.group_id = NEW.group_id
  ON CONFLICT DO NOTHING;
  PERFORM fn_recalc_rating(NEW.student_id);
  RETURN NULL;
END $$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: academic_debts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.academic_debts (
    debt_id integer NOT NULL,
    student_id integer NOT NULL,
    subject_id integer NOT NULL,
    reason character varying(20) NOT NULL,
    value numeric(5,2) NOT NULL,
    detected_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT academic_debts_reason_check CHECK (((reason)::text = ANY ((ARRAY['low_grade'::character varying, 'low_attendance'::character varying])::text[])))
);


--
-- Name: academic_debts_debt_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.academic_debts ALTER COLUMN debt_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.academic_debts_debt_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: answers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.answers (
    answer_id integer NOT NULL,
    question_id integer NOT NULL,
    text text NOT NULL,
    is_correct boolean DEFAULT false NOT NULL
);


--
-- Name: answers_answer_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.answers ALTER COLUMN answer_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.answers_answer_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: app_settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.app_settings (
    key character varying(40) NOT NULL,
    value text NOT NULL,
    description text
);


--
-- Name: attempt_answers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.attempt_answers (
    attempt_id integer NOT NULL,
    question_id integer NOT NULL,
    answer_id integer NOT NULL
);


--
-- Name: attendance; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.attendance (
    attendance_id bigint NOT NULL,
    lesson_id integer NOT NULL,
    student_id integer NOT NULL,
    status character varying(10) NOT NULL,
    comment text,
    marked_by integer,
    CONSTRAINT attendance_status_check CHECK (((status)::text = ANY ((ARRAY['present'::character varying, 'absent'::character varying, 'late'::character varying, 'excused'::character varying])::text[])))
);


--
-- Name: attendance_attendance_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.attendance ALTER COLUMN attendance_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.attendance_attendance_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: audit_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.audit_logs (
    audit_id bigint NOT NULL,
    user_id integer,
    db_user name DEFAULT CURRENT_USER NOT NULL,
    table_name character varying(40) NOT NULL,
    operation character varying(6) NOT NULL,
    record_id text,
    old_data jsonb,
    new_data jsonb,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT audit_logs_operation_check CHECK (((operation)::text = ANY ((ARRAY['INSERT'::character varying, 'UPDATE'::character varying, 'DELETE'::character varying])::text[])))
);


--
-- Name: audit_logs_audit_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.audit_logs ALTER COLUMN audit_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.audit_logs_audit_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: classrooms; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.classrooms (
    room_id integer NOT NULL,
    number character varying(10) NOT NULL,
    building character varying(30) DEFAULT 'Главный корпус'::character varying NOT NULL,
    capacity smallint NOT NULL,
    CONSTRAINT classrooms_capacity_check CHECK (((capacity >= 1) AND (capacity <= 500)))
);


--
-- Name: classrooms_room_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.classrooms ALTER COLUMN room_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.classrooms_room_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: curriculum; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.curriculum (
    specialty_id integer NOT NULL,
    subject_id integer NOT NULL,
    semester smallint NOT NULL,
    CONSTRAINT curriculum_semester_check CHECK (((semester >= 1) AND (semester <= 14)))
);


--
-- Name: deleted_archive; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.deleted_archive (
    archive_id integer NOT NULL,
    table_name character varying(40) NOT NULL,
    record_id text NOT NULL,
    data jsonb NOT NULL,
    deleted_by integer,
    deleted_at timestamp with time zone DEFAULT now() NOT NULL,
    restored_at timestamp with time zone
);


--
-- Name: deleted_archive_archive_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.deleted_archive ALTER COLUMN archive_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.deleted_archive_archive_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: enrollments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.enrollments (
    enrollment_id integer NOT NULL,
    student_id integer NOT NULL,
    subject_id integer NOT NULL,
    status character varying(15) DEFAULT 'active'::character varying NOT NULL,
    enrolled_at date DEFAULT CURRENT_DATE NOT NULL,
    CONSTRAINT enrollments_status_check CHECK (((status)::text = ANY ((ARRAY['active'::character varying, 'completed'::character varying, 'dropped'::character varying])::text[])))
);


--
-- Name: enrollments_enrollment_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.enrollments ALTER COLUMN enrollment_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.enrollments_enrollment_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: exam_attempts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.exam_attempts (
    attempt_id integer NOT NULL,
    exam_id integer NOT NULL,
    student_id integer NOT NULL,
    started_at timestamp with time zone DEFAULT now() NOT NULL,
    deadline timestamp with time zone NOT NULL,
    finished_at timestamp with time zone,
    status character varying(12) DEFAULT 'in_progress'::character varying NOT NULL,
    CONSTRAINT exam_attempts_check CHECK ((deadline > started_at)),
    CONSTRAINT exam_attempts_status_check CHECK (((status)::text = ANY ((ARRAY['in_progress'::character varying, 'finished'::character varying, 'expired'::character varying])::text[])))
);


--
-- Name: exam_attempts_attempt_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.exam_attempts ALTER COLUMN attempt_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.exam_attempts_attempt_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: exam_results; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.exam_results (
    attempt_id integer NOT NULL,
    exam_id integer NOT NULL,
    student_id integer NOT NULL,
    points numeric(7,2) NOT NULL,
    max_points numeric(7,2) NOT NULL,
    percent numeric(5,2) NOT NULL,
    passed boolean NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT exam_results_max_points_check CHECK ((max_points >= (0)::numeric)),
    CONSTRAINT exam_results_percent_check CHECK (((percent >= (0)::numeric) AND (percent <= (100)::numeric))),
    CONSTRAINT exam_results_points_check CHECK ((points >= (0)::numeric))
);


--
-- Name: exams; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.exams (
    exam_id integer NOT NULL,
    subject_id integer NOT NULL,
    group_id integer NOT NULL,
    created_by integer,
    title character varying(150) NOT NULL,
    start_time timestamp with time zone NOT NULL,
    available_until timestamp with time zone NOT NULL,
    duration_min smallint NOT NULL,
    max_attempts smallint DEFAULT 1 NOT NULL,
    pass_percent smallint DEFAULT 50 NOT NULL,
    CONSTRAINT exams_check CHECK ((available_until > start_time)),
    CONSTRAINT exams_duration_min_check CHECK (((duration_min >= 1) AND (duration_min <= 300))),
    CONSTRAINT exams_max_attempts_check CHECK (((max_attempts >= 1) AND (max_attempts <= 10))),
    CONSTRAINT exams_pass_percent_check CHECK (((pass_percent >= 0) AND (pass_percent <= 100)))
);


--
-- Name: exams_exam_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.exams ALTER COLUMN exam_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.exams_exam_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: faculties; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.faculties (
    faculty_id integer NOT NULL,
    name character varying(150) NOT NULL,
    dean character varying(120)
);


--
-- Name: faculties_faculty_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.faculties ALTER COLUMN faculty_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.faculties_faculty_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: grade_history; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.grade_history (
    history_id bigint NOT NULL,
    grade_id bigint NOT NULL,
    student_id integer NOT NULL,
    subject_id integer NOT NULL,
    action character varying(6) NOT NULL,
    old_score numeric(5,2),
    new_score numeric(5,2),
    changed_by integer,
    db_user name DEFAULT CURRENT_USER NOT NULL,
    changed_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT grade_history_action_check CHECK (((action)::text = ANY ((ARRAY['INSERT'::character varying, 'UPDATE'::character varying, 'DELETE'::character varying])::text[])))
);


--
-- Name: grade_history_history_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.grade_history ALTER COLUMN history_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.grade_history_history_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: grades; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.grades (
    grade_id bigint NOT NULL,
    student_id integer NOT NULL,
    subject_id integer NOT NULL,
    teacher_id integer,
    grade_type character varying(10) DEFAULT 'current'::character varying NOT NULL,
    score numeric(5,2) NOT NULL,
    grade_date date DEFAULT CURRENT_DATE NOT NULL,
    comment text,
    CONSTRAINT grades_grade_type_check CHECK (((grade_type)::text = ANY ((ARRAY['current'::character varying, 'midterm'::character varying, 'final'::character varying])::text[]))),
    CONSTRAINT grades_score_check CHECK (((score >= (0)::numeric) AND (score <= (100)::numeric)))
);


--
-- Name: grades_grade_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.grades ALTER COLUMN grade_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.grades_grade_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: login_history; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.login_history (
    login_id bigint NOT NULL,
    user_id integer,
    login_name character varying(50) NOT NULL,
    success boolean NOT NULL,
    ip_address character varying(45),
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: login_history_login_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.login_history ALTER COLUMN login_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.login_history_login_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: notifications; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.notifications (
    notification_id bigint NOT NULL,
    user_id integer NOT NULL,
    sender_id integer,
    kind character varying(20) DEFAULT 'info'::character varying NOT NULL,
    title character varying(150) NOT NULL,
    body text NOT NULL,
    is_read boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT notifications_kind_check CHECK (((kind)::text = ANY ((ARRAY['info'::character varying, 'low_gpa'::character varying, 'debt'::character varying, 'exam'::character varying])::text[])))
);


--
-- Name: notifications_notification_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.notifications ALTER COLUMN notification_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.notifications_notification_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: questions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.questions (
    question_id integer NOT NULL,
    exam_id integer NOT NULL,
    text text NOT NULL,
    points numeric(5,2) DEFAULT 1 NOT NULL,
    CONSTRAINT questions_points_check CHECK ((points > (0)::numeric))
);


--
-- Name: questions_question_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.questions ALTER COLUMN question_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.questions_question_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: roles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.roles (
    role_id smallint NOT NULL,
    name character varying(20) NOT NULL,
    description text,
    CONSTRAINT roles_name_check CHECK (((name)::text = ANY ((ARRAY['admin'::character varying, 'teacher'::character varying, 'student'::character varying])::text[])))
);


--
-- Name: schedule; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.schedule (
    lesson_id integer NOT NULL,
    group_id integer NOT NULL,
    subject_id integer NOT NULL,
    teacher_id integer NOT NULL,
    room_id integer NOT NULL,
    lesson_date date NOT NULL,
    start_time time without time zone NOT NULL,
    end_time time without time zone NOT NULL,
    lesson_type character varying(15) DEFAULT 'lecture'::character varying NOT NULL,
    CONSTRAINT schedule_check CHECK ((end_time > start_time)),
    CONSTRAINT schedule_lesson_type_check CHECK (((lesson_type)::text = ANY ((ARRAY['lecture'::character varying, 'practice'::character varying, 'lab'::character varying])::text[])))
);


--
-- Name: schedule_lesson_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.schedule ALTER COLUMN lesson_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.schedule_lesson_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: specialties; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.specialties (
    specialty_id integer NOT NULL,
    faculty_id integer NOT NULL,
    code character varying(20) NOT NULL,
    name character varying(150) NOT NULL,
    years smallint DEFAULT 4 NOT NULL,
    CONSTRAINT specialties_years_check CHECK (((years >= 1) AND (years <= 7)))
);


--
-- Name: specialties_specialty_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.specialties ALTER COLUMN specialty_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.specialties_specialty_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: student_rating; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.student_rating (
    student_id integer NOT NULL,
    avg_score numeric(5,2) DEFAULT 0 NOT NULL,
    attendance_pct numeric(5,2) DEFAULT 0 NOT NULL,
    rating numeric(5,2) DEFAULT 0 NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: students; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.students (
    student_id integer NOT NULL,
    user_id integer,
    full_name character varying(150) NOT NULL,
    birth_date date NOT NULL,
    phone character varying(25),
    email character varying(120),
    student_card_no character varying(20) NOT NULL,
    group_id integer NOT NULL,
    admission_year smallint NOT NULL,
    status character varying(20) DEFAULT 'active'::character varying NOT NULL,
    is_archived boolean DEFAULT false NOT NULL,
    archived_at timestamp with time zone,
    CONSTRAINT students_admission_year_check CHECK (((admission_year >= 2000) AND (admission_year <= 2100))),
    CONSTRAINT students_birth_date_check CHECK (((birth_date >= '1950-01-01'::date) AND (birth_date <= '2012-12-31'::date))),
    CONSTRAINT students_email_check CHECK (((email)::text ~~ '%_@_%.__%'::text)),
    CONSTRAINT students_full_name_check CHECK ((length(TRIM(BOTH FROM full_name)) >= 5)),
    CONSTRAINT students_phone_check CHECK (((phone)::text ~ '^[0-9+() -]{7,25}$'::text)),
    CONSTRAINT students_status_check CHECK (((status)::text = ANY ((ARRAY['active'::character varying, 'academic_leave'::character varying, 'expelled'::character varying, 'graduated'::character varying])::text[])))
);


--
-- Name: students_student_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.students ALTER COLUMN student_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.students_student_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: study_groups; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.study_groups (
    group_id integer NOT NULL,
    specialty_id integer NOT NULL,
    name character varying(30) NOT NULL,
    admission_year smallint NOT NULL,
    CONSTRAINT study_groups_admission_year_check CHECK (((admission_year >= 2000) AND (admission_year <= 2100)))
);


--
-- Name: study_groups_group_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.study_groups ALTER COLUMN group_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.study_groups_group_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: subjects; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.subjects (
    subject_id integer NOT NULL,
    code character varying(20) NOT NULL,
    name character varying(150) NOT NULL,
    credits smallint NOT NULL,
    hours smallint NOT NULL,
    CONSTRAINT subjects_credits_check CHECK (((credits >= 1) AND (credits <= 15))),
    CONSTRAINT subjects_hours_check CHECK (((hours >= 8) AND (hours <= 400)))
);


--
-- Name: subjects_subject_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.subjects ALTER COLUMN subject_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.subjects_subject_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: teacher_subjects; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.teacher_subjects (
    assignment_id integer NOT NULL,
    teacher_id integer NOT NULL,
    subject_id integer NOT NULL,
    group_id integer NOT NULL
);


--
-- Name: teacher_subjects_assignment_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.teacher_subjects ALTER COLUMN assignment_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.teacher_subjects_assignment_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: teachers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.teachers (
    teacher_id integer NOT NULL,
    user_id integer,
    full_name character varying(150) NOT NULL,
    faculty_id integer NOT NULL,
    "position" character varying(60) DEFAULT 'Преподаватель'::character varying NOT NULL,
    phone character varying(25),
    email character varying(120),
    CONSTRAINT teachers_email_check CHECK (((email)::text ~~ '%_@_%.__%'::text)),
    CONSTRAINT teachers_full_name_check CHECK ((length(TRIM(BOTH FROM full_name)) >= 5)),
    CONSTRAINT teachers_phone_check CHECK (((phone)::text ~ '^[0-9+() -]{7,25}$'::text))
);


--
-- Name: teachers_teacher_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.teachers ALTER COLUMN teacher_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.teachers_teacher_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: users; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.users (
    user_id integer NOT NULL,
    login character varying(50) NOT NULL,
    password_hash text NOT NULL,
    email character varying(120) NOT NULL,
    role_id smallint NOT NULL,
    is_approved boolean DEFAULT false NOT NULL,
    is_blocked boolean DEFAULT false NOT NULL,
    failed_logins smallint DEFAULT 0 NOT NULL,
    reset_token character varying(64),
    reset_expires timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    last_login_at timestamp with time zone,
    CONSTRAINT users_email_check CHECK (((email)::text ~~ '%_@_%.__%'::text)),
    CONSTRAINT users_login_check CHECK (((login)::text ~ '^[A-Za-z0-9_.@-]{3,50}$'::text))
);


--
-- Name: users_user_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.users ALTER COLUMN user_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.users_user_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: v_attendance_stats; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_attendance_stats WITH (security_invoker='true') AS
 SELECT g.group_id,
    g.name AS group_name,
    count(*) AS marks,
    count(*) FILTER (WHERE ((a.status)::text = 'present'::text)) AS present,
    count(*) FILTER (WHERE ((a.status)::text = 'late'::text)) AS late,
    count(*) FILTER (WHERE ((a.status)::text = 'absent'::text)) AS absent,
    count(*) FILTER (WHERE ((a.status)::text = 'excused'::text)) AS excused,
    round(((100.0 * (count(*) FILTER (WHERE ((a.status)::text = ANY ((ARRAY['present'::character varying, 'late'::character varying])::text[]))))::numeric) / (NULLIF(count(*) FILTER (WHERE ((a.status)::text <> 'excused'::text)), 0))::numeric), 1) AS attendance_pct
   FROM ((public.attendance a
     JOIN public.schedule l USING (lesson_id))
     JOIN public.study_groups g ON ((g.group_id = l.group_id)))
  GROUP BY g.group_id, g.name;


--
-- Name: v_debts; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_debts WITH (security_invoker='true') AS
 SELECT d.debt_id,
    s.student_id,
    s.full_name,
    g.name AS group_name,
    sub.name AS subject,
        CASE d.reason
            WHEN 'low_grade'::text THEN 'Низкий средний балл'::text
            ELSE 'Низкая посещаемость'::text
        END AS reason,
    d.value,
    d.detected_at
   FROM (((public.academic_debts d
     JOIN public.students s USING (student_id))
     JOIN public.study_groups g USING (group_id))
     JOIN public.subjects sub USING (subject_id));


--
-- Name: v_exam_results; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_exam_results WITH (security_invoker='true') AS
 SELECT er.attempt_id,
    e.exam_id,
    e.title,
    sub.name AS subject,
    s.student_id,
    s.full_name,
    g.name AS group_name,
    er.points,
    er.max_points,
    er.percent,
    er.passed,
    a.started_at,
    a.finished_at,
    a.status
   FROM (((((public.exam_results er
     JOIN public.exam_attempts a USING (attempt_id))
     JOIN public.exams e ON ((e.exam_id = er.exam_id)))
     JOIN public.subjects sub ON ((sub.subject_id = e.subject_id)))
     JOIN public.students s ON ((s.student_id = er.student_id)))
     JOIN public.study_groups g ON ((g.group_id = s.group_id)));


--
-- Name: v_faculty_performance; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_faculty_performance WITH (security_invoker='true') AS
 SELECT f.faculty_id,
    f.name AS faculty,
    count(DISTINCT s.student_id) AS students,
    round(avg(g.score), 2) AS avg_score,
    round(((100.0 * (count(*) FILTER (WHERE (g.score >= (50)::numeric)))::numeric) / (NULLIF(count(g.grade_id), 0))::numeric), 1) AS pass_rate
   FROM ((((public.faculties f
     LEFT JOIN public.specialties sp USING (faculty_id))
     LEFT JOIN public.study_groups gr USING (specialty_id))
     LEFT JOIN public.students s ON (((s.group_id = gr.group_id) AND (NOT s.is_archived))))
     LEFT JOIN public.grades g ON ((g.student_id = s.student_id)))
  GROUP BY f.faculty_id, f.name;


--
-- Name: v_group_subject_performance; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_group_subject_performance WITH (security_invoker='true') AS
 SELECT gr.group_id,
    gr.name AS group_name,
    sub.subject_id,
    sub.name AS subject,
    round(avg(g.score), 2) AS avg_score,
    count(g.grade_id) AS grades_count
   FROM (((public.grades g
     JOIN public.students s USING (student_id))
     JOIN public.study_groups gr USING (group_id))
     JOIN public.subjects sub ON ((sub.subject_id = g.subject_id)))
  GROUP BY gr.group_id, gr.name, sub.subject_id, sub.name;


--
-- Name: v_low_performers; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_low_performers WITH (security_invoker='true') AS
 SELECT s.student_id,
    s.full_name,
    g.name AS group_name,
    r.avg_score,
    r.attendance_pct,
    r.rating
   FROM ((public.student_rating r
     JOIN public.students s USING (student_id))
     JOIN public.study_groups g USING (group_id))
  WHERE ((NOT s.is_archived) AND (r.avg_score < public.fn_setting('low_gpa_threshold'::text, (50)::numeric)) AND (r.avg_score > (0)::numeric));


--
-- Name: v_rating; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_rating WITH (security_invoker='true') AS
 SELECT rank() OVER (ORDER BY r.rating DESC) AS place,
    s.student_id,
    s.full_name,
    g.name AS group_name,
    f.name AS faculty,
    r.avg_score,
    r.attendance_pct,
    r.rating
   FROM ((((public.student_rating r
     JOIN public.students s USING (student_id))
     JOIN public.study_groups g USING (group_id))
     JOIN public.specialties sp USING (specialty_id))
     JOIN public.faculties f USING (faculty_id))
  WHERE (NOT s.is_archived);


--
-- Name: v_schedule_full; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_schedule_full WITH (security_invoker='true') AS
 SELECT l.lesson_id,
    l.lesson_date,
    (ARRAY['Пн'::text, 'Вт'::text, 'Ср'::text, 'Чт'::text, 'Пт'::text, 'Сб'::text, 'Вс'::text])[(EXTRACT(isodow FROM l.lesson_date))::integer] AS weekday,
    l.start_time,
    l.end_time,
    l.lesson_type,
    g.group_id,
    g.name AS group_name,
    sub.subject_id,
    sub.name AS subject,
    t.teacher_id,
    t.full_name AS teacher,
    r.room_id,
    r.number AS room,
    r.building
   FROM ((((public.schedule l
     JOIN public.study_groups g USING (group_id))
     JOIN public.subjects sub USING (subject_id))
     JOIN public.teachers t USING (teacher_id))
     JOIN public.classrooms r USING (room_id));


--
-- Name: v_student_overview; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_student_overview WITH (security_invoker='true') AS
 SELECT s.student_id,
    s.full_name,
    s.student_card_no,
    s.birth_date,
    s.phone,
    s.email,
    s.status,
    s.is_archived,
    s.admission_year,
    g.group_id,
    g.name AS group_name,
    sp.specialty_id,
    sp.name AS specialty,
    f.faculty_id,
    f.name AS faculty
   FROM (((public.students s
     JOIN public.study_groups g USING (group_id))
     JOIN public.specialties sp USING (specialty_id))
     JOIN public.faculties f USING (faculty_id));


--
-- Name: v_student_subject_perf; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_student_subject_perf WITH (security_invoker='true') AS
 SELECT e.student_id,
    e.subject_id,
    sub.name AS subject,
    sub.credits,
    round(avg(g.score), 2) AS avg_score,
    count(g.grade_id) AS grades_count
   FROM ((public.enrollments e
     JOIN public.subjects sub USING (subject_id))
     LEFT JOIN public.grades g ON (((g.student_id = e.student_id) AND (g.subject_id = e.subject_id))))
  WHERE ((e.status)::text = 'active'::text)
  GROUP BY e.student_id, e.subject_id, sub.name, sub.credits;


--
-- Name: v_teacher_workload; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.v_teacher_workload WITH (security_invoker='true') AS
 SELECT t.teacher_id,
    t.full_name,
    f.name AS faculty,
    count(DISTINCT ts.assignment_id) AS assignments,
    count(DISTINCT ts.subject_id) AS subjects,
    count(DISTINCT ts.group_id) AS groups,
    COALESCE(sum(sub.hours) FILTER (WHERE (ts.assignment_id IS NOT NULL)), (0)::bigint) AS total_hours,
    ( SELECT count(*) AS count
           FROM public.students s
          WHERE ((s.group_id IN ( SELECT x.group_id
                   FROM public.teacher_subjects x
                  WHERE (x.teacher_id = t.teacher_id))) AND (NOT s.is_archived))) AS students
   FROM (((public.teachers t
     JOIN public.faculties f USING (faculty_id))
     LEFT JOIN public.teacher_subjects ts USING (teacher_id))
     LEFT JOIN public.subjects sub ON ((sub.subject_id = ts.subject_id)))
  GROUP BY t.teacher_id, t.full_name, f.name;


--
-- Data for Name: academic_debts; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.academic_debts (debt_id, student_id, subject_id, reason, value, detected_at) FROM stdin;
1	18	13	low_grade	35.98	2026-12-14 21:56:31.454216+05
2	53	9	low_grade	41.40	2026-12-14 21:56:31.454216+05
3	16	4	low_grade	46.03	2026-12-14 21:56:31.454216+05
4	4	2	low_grade	42.06	2026-12-14 21:56:31.454216+05
5	2	2	low_grade	38.23	2026-12-14 21:56:31.454216+05
6	57	14	low_grade	43.68	2026-12-14 21:56:31.454216+05
7	29	14	low_grade	31.98	2026-12-14 21:56:31.454216+05
8	49	9	low_grade	49.58	2026-12-14 21:56:31.454216+05
9	53	11	low_grade	32.54	2026-12-14 21:56:31.454216+05
10	53	1	low_grade	45.08	2026-12-14 21:56:31.454216+05
11	46	11	low_grade	33.17	2026-12-14 21:56:31.454216+05
12	4	14	low_grade	38.50	2026-12-14 21:56:31.454216+05
13	30	5	low_grade	47.10	2026-12-14 21:56:31.454216+05
14	2	14	low_grade	46.87	2026-12-14 21:56:31.454216+05
15	4	3	low_grade	39.50	2026-12-14 21:56:31.454216+05
16	46	7	low_grade	32.10	2026-12-14 21:56:31.454216+05
17	60	7	low_grade	49.58	2026-12-14 21:56:31.454216+05
18	46	10	low_grade	31.08	2026-12-14 21:56:31.454216+05
19	70	12	low_grade	46.20	2026-12-14 21:56:31.454216+05
20	29	1	low_grade	33.53	2026-12-14 21:56:31.454216+05
21	2	10	low_grade	39.13	2026-12-14 21:56:31.454216+05
22	60	14	low_grade	49.18	2026-12-14 21:56:31.454216+05
23	53	2	low_grade	39.04	2026-12-14 21:56:31.454216+05
24	1	14	low_grade	47.70	2026-12-14 21:56:31.454216+05
25	31	1	low_grade	49.40	2026-12-14 21:56:31.454216+05
26	53	6	low_grade	38.34	2026-12-14 21:56:31.454216+05
27	29	5	low_grade	30.92	2026-12-14 21:56:31.454216+05
28	2	3	low_grade	44.96	2026-12-14 21:56:31.454216+05
29	4	1	low_grade	47.88	2026-12-14 21:56:31.454216+05
30	60	2	low_grade	42.83	2026-12-14 21:56:31.454216+05
31	29	2	low_grade	29.76	2026-12-14 21:56:31.454216+05
32	18	4	low_grade	47.93	2026-12-14 21:56:31.454216+05
33	48	7	low_grade	41.47	2026-12-14 21:56:31.454216+05
34	29	13	low_grade	34.05	2026-12-14 21:56:31.454216+05
35	18	2	low_grade	47.03	2026-12-14 21:56:31.454216+05
36	18	1	low_grade	47.47	2026-12-14 21:56:31.454216+05
37	18	10	low_grade	38.93	2026-12-14 21:56:31.454216+05
38	46	1	low_grade	25.05	2026-12-14 21:56:31.454216+05
39	70	13	low_grade	43.93	2026-12-14 21:56:31.454216+05
40	70	2	low_grade	48.83	2026-12-14 21:56:31.454216+05
41	60	1	low_grade	42.43	2026-12-14 21:56:31.454216+05
42	60	11	low_grade	36.88	2026-12-14 21:56:31.454216+05
43	2	1	low_grade	46.63	2026-12-14 21:56:31.454216+05
44	70	1	low_grade	47.78	2026-12-14 21:56:31.454216+05
45	46	2	low_grade	33.10	2026-12-14 21:56:31.454216+05
46	1	1	low_attendance	57.14	2026-12-14 21:56:31.454216+05
47	1	2	low_attendance	50.00	2026-12-14 21:56:31.454216+05
48	2	1	low_attendance	42.86	2026-12-14 21:56:31.454216+05
49	3	2	low_attendance	57.14	2026-12-14 21:56:31.454216+05
50	3	3	low_attendance	20.00	2026-12-14 21:56:31.454216+05
51	4	14	low_attendance	42.86	2026-12-14 21:56:31.454216+05
52	18	2	low_attendance	57.14	2026-12-14 21:56:31.454216+05
53	18	13	low_attendance	57.14	2026-12-14 21:56:31.454216+05
54	29	1	low_attendance	57.14	2026-12-14 21:56:31.454216+05
55	29	5	low_attendance	50.00	2026-12-14 21:56:31.454216+05
56	30	1	low_attendance	50.00	2026-12-14 21:56:31.454216+05
57	47	10	low_attendance	42.86	2026-12-14 21:56:31.454216+05
58	48	7	low_attendance	50.00	2026-12-14 21:56:31.454216+05
59	49	6	low_attendance	57.14	2026-12-14 21:56:31.454216+05
60	53	1	low_attendance	28.57	2026-12-14 21:56:31.454216+05
61	57	7	low_attendance	50.00	2026-12-14 21:56:31.454216+05
62	60	7	low_attendance	57.14	2026-12-14 21:56:31.454216+05
63	70	2	low_attendance	57.14	2026-12-14 21:56:31.454216+05
64	70	4	low_attendance	57.14	2026-12-14 21:56:31.454216+05
65	72	2	low_attendance	42.86	2026-12-14 21:56:31.454216+05
66	72	4	low_attendance	50.00	2026-12-14 21:56:31.454216+05
67	72	12	low_attendance	42.86	2026-12-14 21:56:31.454216+05
\.


--
-- Data for Name: answers; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.answers (answer_id, question_id, text, is_correct) FROM stdin;
1	1	Третья нормальная форма (3НФ)	t
2	1	Первая нормальная форма (1НФ)	f
3	1	Вторая нормальная форма (2НФ)	f
4	1	Нормальная форма Бойса-Кодда	f
5	2	COMMIT	t
6	2	ROLLBACK	t
7	2	SELECT	f
8	2	TRUNCATE	f
9	3	UNIQUE	t
10	3	PRIMARY KEY	f
11	3	CHECK	f
12	3	FOREIGN KEY	f
13	4	EXPLAIN	t
14	4	DESCRIBE	f
15	4	SHOW PLAN	f
16	4	TRACE	f
17	5	Выборку и поиск строк	t
18	5	Любые операции INSERT	f
19	5	Резервное копирование	f
20	5	Создание ролей	f
21	6	Третья нормальная форма (3НФ)	t
22	6	Первая нормальная форма (1НФ)	f
23	6	Вторая нормальная форма (2НФ)	f
24	6	Нормальная форма Бойса-Кодда	f
25	7	COMMIT	t
26	7	ROLLBACK	t
27	7	SELECT	f
28	7	TRUNCATE	f
29	8	UNIQUE	t
30	8	PRIMARY KEY	f
31	8	CHECK	f
32	8	FOREIGN KEY	f
33	9	EXPLAIN	t
34	9	DESCRIBE	f
35	9	SHOW PLAN	f
36	9	TRACE	f
37	10	Выборку и поиск строк	t
38	10	Любые операции INSERT	f
39	10	Резервное копирование	f
40	10	Создание ролей	f
41	11	cos(x)	t
42	11	-cos(x)	f
43	11	-sin(x)	f
44	11	tg(x)	f
45	12	1	t
46	12	2	f
47	12	0	f
48	12	1/2	f
49	13	2	t
50	13	17	t
51	13	9	f
52	13	21	f
53	14	2	t
54	14	0	f
55	14	1	f
56	14	4	f
57	15	1	t
58	15	0	f
59	15	3	f
60	15	-1	f
\.


--
-- Data for Name: app_settings; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.app_settings (key, value, description) FROM stdin;
low_gpa_threshold	50	Порог среднего балла для уведомления студента
debt_min_score	50	Минимальный средний балл по дисциплине (иначе задолженность)
debt_min_attendance	60	Минимальная посещаемость, % (иначе задолженность)
\.


--
-- Data for Name: attempt_answers; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.attempt_answers (attempt_id, question_id, answer_id) FROM stdin;
\.


--
-- Data for Name: attendance; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.attendance (attendance_id, lesson_id, student_id, status, comment, marked_by) FROM stdin;
1	1	1	absent	\N	\N
2	1	2	present	\N	\N
3	1	3	present	\N	\N
4	1	4	present	\N	\N
5	1	5	absent	\N	\N
6	1	6	present	\N	\N
7	2	1	present	\N	\N
8	2	2	present	\N	\N
9	2	3	present	\N	\N
10	2	4	present	\N	\N
11	2	5	present	\N	\N
12	2	6	absent	\N	\N
13	3	1	present	\N	\N
14	3	2	present	\N	\N
15	3	3	present	\N	\N
16	3	4	excused	\N	\N
17	3	5	present	\N	\N
18	3	6	present	\N	\N
19	4	1	present	\N	\N
20	4	2	present	\N	\N
21	4	3	present	\N	\N
22	4	4	present	\N	\N
23	4	5	absent	\N	\N
24	4	6	present	\N	\N
25	5	1	present	\N	\N
26	5	2	present	\N	\N
27	5	3	present	\N	\N
28	5	4	present	\N	\N
29	5	5	present	\N	\N
30	5	6	present	\N	\N
31	6	1	present	\N	\N
32	6	2	present	\N	\N
33	6	3	absent	\N	\N
34	6	4	late	\N	\N
35	6	5	present	\N	\N
36	6	6	present	\N	\N
37	7	1	present	\N	\N
38	7	2	absent	\N	\N
39	7	3	present	\N	\N
40	7	4	present	\N	\N
41	7	5	excused	\N	\N
42	7	6	present	\N	\N
43	8	1	present	\N	\N
44	8	2	present	\N	\N
45	8	3	late	\N	\N
46	8	4	absent	\N	\N
47	8	5	present	\N	\N
48	8	6	present	\N	\N
49	9	1	present	\N	\N
50	9	2	absent	\N	\N
51	9	3	absent	\N	\N
52	9	4	present	\N	\N
53	9	5	present	\N	\N
54	9	6	present	\N	\N
55	10	1	excused	\N	\N
56	10	2	absent	\N	\N
57	10	3	excused	\N	\N
58	10	4	present	\N	\N
59	10	5	present	\N	\N
60	10	6	present	\N	\N
61	11	7	present	\N	\N
62	11	8	present	\N	\N
63	11	9	present	\N	\N
64	11	10	present	\N	\N
65	11	11	present	\N	\N
66	11	12	present	\N	\N
67	12	7	late	\N	\N
68	12	8	present	\N	\N
69	12	9	present	\N	\N
70	12	10	present	\N	\N
71	12	11	present	\N	\N
72	12	12	present	\N	\N
73	13	7	present	\N	\N
74	13	8	present	\N	\N
75	13	9	present	\N	\N
76	13	10	present	\N	\N
77	13	11	present	\N	\N
78	13	12	present	\N	\N
79	14	7	present	\N	\N
80	14	8	present	\N	\N
81	14	9	present	\N	\N
82	14	10	present	\N	\N
83	14	11	present	\N	\N
84	14	12	present	\N	\N
85	15	7	present	\N	\N
86	15	8	present	\N	\N
87	15	9	present	\N	\N
88	15	10	present	\N	\N
89	15	11	present	\N	\N
90	15	12	present	\N	\N
91	16	7	present	\N	\N
92	16	8	present	\N	\N
93	16	9	present	\N	\N
94	16	10	present	\N	\N
95	16	11	present	\N	\N
96	16	12	present	\N	\N
97	17	7	present	\N	\N
98	17	8	present	\N	\N
99	17	9	present	\N	\N
100	17	10	present	\N	\N
101	17	11	present	\N	\N
102	17	12	present	\N	\N
103	18	7	present	\N	\N
104	18	8	present	\N	\N
105	18	9	present	\N	\N
106	18	10	present	\N	\N
107	18	11	present	\N	\N
108	18	12	present	\N	\N
109	19	7	present	\N	\N
110	19	8	present	\N	\N
111	19	9	present	\N	\N
112	19	10	present	\N	\N
113	19	11	present	\N	\N
114	19	12	present	\N	\N
115	20	7	present	\N	\N
116	20	8	present	\N	\N
117	20	9	present	\N	\N
118	20	10	present	\N	\N
119	20	11	present	\N	\N
120	20	12	present	\N	\N
121	21	13	present	\N	\N
122	21	14	present	\N	\N
123	21	15	present	\N	\N
124	21	16	absent	\N	\N
125	21	17	present	\N	\N
126	21	18	present	\N	\N
127	22	13	present	\N	\N
128	22	14	present	\N	\N
129	22	15	present	\N	\N
130	22	16	present	\N	\N
131	22	17	present	\N	\N
132	22	18	excused	\N	\N
133	23	13	present	\N	\N
134	23	14	present	\N	\N
135	23	15	present	\N	\N
136	23	16	present	\N	\N
137	23	17	present	\N	\N
138	23	18	present	\N	\N
139	24	13	present	\N	\N
140	24	14	present	\N	\N
141	24	15	present	\N	\N
142	24	16	present	\N	\N
143	24	17	present	\N	\N
144	24	18	late	\N	\N
145	25	13	present	\N	\N
146	25	14	absent	\N	\N
147	25	15	present	\N	\N
148	25	16	absent	\N	\N
149	25	17	present	\N	\N
150	25	18	present	\N	\N
151	26	13	present	\N	\N
152	26	14	present	\N	\N
153	26	15	present	\N	\N
154	26	16	present	\N	\N
155	26	17	present	\N	\N
156	26	18	present	\N	\N
157	27	13	present	\N	\N
158	27	14	present	\N	\N
159	27	15	absent	\N	\N
160	27	16	present	\N	\N
161	27	17	present	\N	\N
162	27	18	absent	\N	\N
163	28	13	present	\N	\N
164	28	14	present	\N	\N
165	28	15	present	\N	\N
166	28	16	excused	\N	\N
167	28	17	present	\N	\N
168	28	18	present	\N	\N
169	29	13	present	\N	\N
170	29	14	absent	\N	\N
171	29	15	present	\N	\N
172	29	16	present	\N	\N
173	29	17	present	\N	\N
174	29	18	present	\N	\N
175	30	13	present	\N	\N
176	30	14	present	\N	\N
177	30	15	present	\N	\N
178	30	16	present	\N	\N
179	30	17	present	\N	\N
180	30	18	present	\N	\N
181	31	19	present	\N	\N
182	31	20	present	\N	\N
183	31	21	present	\N	\N
184	31	22	present	\N	\N
185	31	23	absent	\N	\N
186	31	24	present	\N	\N
187	32	19	excused	\N	\N
188	32	20	present	\N	\N
189	32	21	present	\N	\N
190	32	22	present	\N	\N
191	32	23	present	\N	\N
192	32	24	late	\N	\N
193	33	19	present	\N	\N
194	33	20	present	\N	\N
195	33	21	present	\N	\N
196	33	22	present	\N	\N
197	33	23	absent	\N	\N
198	33	24	present	\N	\N
199	34	19	present	\N	\N
200	34	20	present	\N	\N
201	34	21	present	\N	\N
202	34	22	present	\N	\N
203	34	23	present	\N	\N
204	34	24	present	\N	\N
205	35	19	present	\N	\N
206	35	20	present	\N	\N
207	35	21	present	\N	\N
208	35	22	present	\N	\N
209	35	23	present	\N	\N
210	35	24	present	\N	\N
211	36	19	present	\N	\N
212	36	20	present	\N	\N
213	36	21	present	\N	\N
214	36	22	present	\N	\N
215	36	23	present	\N	\N
216	36	24	present	\N	\N
217	37	19	present	\N	\N
218	37	20	present	\N	\N
219	37	21	present	\N	\N
220	37	22	present	\N	\N
221	37	23	present	\N	\N
222	37	24	present	\N	\N
223	38	19	present	\N	\N
224	38	20	present	\N	\N
225	38	21	present	\N	\N
226	38	22	present	\N	\N
227	38	23	present	\N	\N
228	38	24	present	\N	\N
229	39	19	present	\N	\N
230	39	20	absent	\N	\N
231	39	21	present	\N	\N
232	39	22	present	\N	\N
233	39	23	present	\N	\N
234	39	24	absent	\N	\N
235	40	19	present	\N	\N
236	40	20	present	\N	\N
237	40	21	present	\N	\N
238	40	22	present	\N	\N
239	40	23	present	\N	\N
240	40	24	present	\N	\N
241	41	25	present	\N	\N
242	41	26	present	\N	\N
243	41	27	excused	\N	\N
244	41	28	present	\N	\N
245	41	29	present	\N	\N
246	41	30	absent	\N	\N
247	42	25	present	\N	\N
248	42	26	late	\N	\N
249	42	27	present	\N	\N
250	42	28	present	\N	\N
251	42	29	late	\N	\N
252	42	30	present	\N	\N
253	43	25	present	\N	\N
254	43	26	present	\N	\N
255	43	27	present	\N	\N
256	43	28	present	\N	\N
257	43	29	absent	\N	\N
258	43	30	late	\N	\N
259	44	25	present	\N	\N
260	44	26	absent	\N	\N
261	44	27	present	\N	\N
262	44	28	present	\N	\N
263	44	29	present	\N	\N
264	44	30	late	\N	\N
265	45	25	present	\N	\N
266	45	26	present	\N	\N
267	45	27	present	\N	\N
268	45	28	present	\N	\N
269	45	29	absent	\N	\N
270	45	30	excused	\N	\N
271	46	25	present	\N	\N
272	46	26	present	\N	\N
273	46	27	present	\N	\N
274	46	28	present	\N	\N
275	46	29	present	\N	\N
276	46	30	present	\N	\N
277	47	25	late	\N	\N
278	47	26	present	\N	\N
279	47	27	present	\N	\N
280	47	28	present	\N	\N
281	47	29	absent	\N	\N
282	47	30	present	\N	\N
283	48	25	present	\N	\N
284	48	26	present	\N	\N
285	48	27	present	\N	\N
286	48	28	present	\N	\N
287	48	29	present	\N	\N
288	48	30	absent	\N	\N
289	49	25	present	\N	\N
290	49	26	present	\N	\N
291	49	27	present	\N	\N
292	49	28	absent	\N	\N
293	49	29	present	\N	\N
294	49	30	absent	\N	\N
295	50	25	present	\N	\N
296	50	26	present	\N	\N
297	50	27	present	\N	\N
298	50	28	present	\N	\N
299	50	29	present	\N	\N
300	50	30	present	\N	\N
301	51	31	present	\N	\N
302	51	32	present	\N	\N
303	51	33	present	\N	\N
304	51	34	present	\N	\N
305	51	35	present	\N	\N
306	51	36	present	\N	\N
307	52	31	present	\N	\N
308	52	32	present	\N	\N
309	52	33	present	\N	\N
310	52	34	present	\N	\N
311	52	35	present	\N	\N
312	52	36	present	\N	\N
313	53	31	present	\N	\N
314	53	32	present	\N	\N
315	53	33	present	\N	\N
316	53	34	present	\N	\N
317	53	35	absent	\N	\N
318	53	36	present	\N	\N
319	54	31	present	\N	\N
320	54	32	present	\N	\N
321	54	33	present	\N	\N
322	54	34	absent	\N	\N
323	54	35	present	\N	\N
324	54	36	present	\N	\N
325	55	31	present	\N	\N
326	55	32	present	\N	\N
327	55	33	absent	\N	\N
328	55	34	present	\N	\N
329	55	35	present	\N	\N
330	55	36	present	\N	\N
331	56	31	present	\N	\N
332	56	32	present	\N	\N
333	56	33	present	\N	\N
334	56	34	present	\N	\N
335	56	35	present	\N	\N
336	56	36	present	\N	\N
337	57	31	present	\N	\N
338	57	32	present	\N	\N
339	57	33	present	\N	\N
340	57	34	absent	\N	\N
341	57	35	present	\N	\N
342	57	36	present	\N	\N
343	58	31	present	\N	\N
344	58	32	present	\N	\N
345	58	33	present	\N	\N
346	58	34	present	\N	\N
347	58	35	present	\N	\N
348	58	36	present	\N	\N
349	59	31	present	\N	\N
350	59	32	present	\N	\N
351	59	33	present	\N	\N
352	59	34	present	\N	\N
353	59	35	present	\N	\N
354	59	36	late	\N	\N
355	60	31	present	\N	\N
356	60	32	present	\N	\N
357	60	33	present	\N	\N
358	60	34	present	\N	\N
359	60	35	present	\N	\N
360	60	36	present	\N	\N
361	61	37	present	\N	\N
362	61	38	present	\N	\N
363	61	39	present	\N	\N
364	61	40	present	\N	\N
365	61	41	present	\N	\N
366	61	42	present	\N	\N
367	62	37	present	\N	\N
368	62	38	present	\N	\N
369	62	39	present	\N	\N
370	62	40	present	\N	\N
371	62	41	present	\N	\N
372	62	42	present	\N	\N
373	63	37	present	\N	\N
374	63	38	present	\N	\N
375	63	39	present	\N	\N
376	63	40	present	\N	\N
377	63	41	present	\N	\N
378	63	42	present	\N	\N
379	64	37	present	\N	\N
380	64	38	present	\N	\N
381	64	39	present	\N	\N
382	64	40	present	\N	\N
383	64	41	present	\N	\N
384	64	42	present	\N	\N
385	65	37	present	\N	\N
386	65	38	present	\N	\N
387	65	39	present	\N	\N
388	65	40	present	\N	\N
389	65	41	present	\N	\N
390	65	42	present	\N	\N
391	66	37	excused	\N	\N
392	66	38	present	\N	\N
393	66	39	present	\N	\N
394	66	40	present	\N	\N
395	66	41	present	\N	\N
396	66	42	present	\N	\N
397	67	37	present	\N	\N
398	67	38	present	\N	\N
399	67	39	present	\N	\N
400	67	40	present	\N	\N
401	67	41	present	\N	\N
402	67	42	present	\N	\N
403	68	37	absent	\N	\N
404	68	38	present	\N	\N
405	68	39	present	\N	\N
406	68	40	excused	\N	\N
407	68	41	present	\N	\N
408	68	42	present	\N	\N
409	69	37	present	\N	\N
410	69	38	present	\N	\N
411	69	39	present	\N	\N
412	69	40	present	\N	\N
413	69	41	present	\N	\N
414	69	42	present	\N	\N
415	70	37	present	\N	\N
416	70	38	present	\N	\N
417	70	39	present	\N	\N
418	70	40	present	\N	\N
419	70	41	present	\N	\N
420	70	42	present	\N	\N
421	71	43	present	\N	\N
422	71	44	present	\N	\N
423	71	45	present	\N	\N
424	71	46	late	\N	\N
425	71	47	absent	\N	\N
426	71	48	present	\N	\N
427	72	43	late	\N	\N
428	72	44	present	\N	\N
429	72	45	present	\N	\N
430	72	46	present	\N	\N
431	72	47	excused	\N	\N
432	72	48	present	\N	\N
433	73	43	present	\N	\N
434	73	44	present	\N	\N
435	73	45	present	\N	\N
436	73	46	present	\N	\N
437	73	47	absent	\N	\N
438	73	48	present	\N	\N
439	74	43	present	\N	\N
440	74	44	present	\N	\N
441	74	45	present	\N	\N
442	74	46	present	\N	\N
443	74	47	present	\N	\N
444	74	48	present	\N	\N
445	75	43	excused	\N	\N
446	75	44	present	\N	\N
447	75	45	present	\N	\N
448	75	46	absent	\N	\N
449	75	47	absent	\N	\N
450	75	48	present	\N	\N
451	76	43	present	\N	\N
452	76	44	present	\N	\N
453	76	45	present	\N	\N
454	76	46	excused	\N	\N
455	76	47	absent	\N	\N
456	76	48	present	\N	\N
457	77	43	present	\N	\N
458	77	44	present	\N	\N
459	77	45	present	\N	\N
460	77	46	present	\N	\N
461	77	47	absent	\N	\N
462	77	48	present	\N	\N
463	78	43	present	\N	\N
464	78	44	absent	\N	\N
465	78	45	present	\N	\N
466	78	46	late	\N	\N
467	78	47	absent	\N	\N
468	78	48	absent	\N	\N
469	79	43	present	\N	\N
470	79	44	present	\N	\N
471	79	45	present	\N	\N
472	79	46	present	\N	\N
473	79	47	present	\N	\N
474	79	48	absent	\N	\N
475	80	43	present	\N	\N
476	80	44	present	\N	\N
477	80	45	present	\N	\N
478	80	46	excused	\N	\N
479	80	47	present	\N	\N
480	80	48	present	\N	\N
481	81	49	present	\N	\N
482	81	50	present	\N	\N
483	81	51	present	\N	\N
484	81	52	present	\N	\N
485	81	53	absent	\N	\N
486	81	54	present	\N	\N
487	82	49	excused	\N	\N
488	82	50	present	\N	\N
489	82	51	present	\N	\N
490	82	52	present	\N	\N
491	82	53	absent	\N	\N
492	82	54	present	\N	\N
493	83	49	late	\N	\N
494	83	50	present	\N	\N
495	83	51	absent	\N	\N
496	83	52	present	\N	\N
497	83	53	present	\N	\N
498	83	54	present	\N	\N
499	84	49	present	\N	\N
500	84	50	present	\N	\N
501	84	51	present	\N	\N
502	84	52	present	\N	\N
503	84	53	present	\N	\N
504	84	54	present	\N	\N
505	85	49	excused	\N	\N
506	85	50	present	\N	\N
507	85	51	present	\N	\N
508	85	52	present	\N	\N
509	85	53	present	\N	\N
510	85	54	present	\N	\N
511	86	49	present	\N	\N
512	86	50	present	\N	\N
513	86	51	present	\N	\N
514	86	52	present	\N	\N
515	86	53	present	\N	\N
516	86	54	present	\N	\N
517	87	49	late	\N	\N
518	87	50	present	\N	\N
519	87	51	present	\N	\N
520	87	52	present	\N	\N
521	87	53	present	\N	\N
522	87	54	present	\N	\N
523	88	49	present	\N	\N
524	88	50	present	\N	\N
525	88	51	present	\N	\N
526	88	52	present	\N	\N
527	88	53	present	\N	\N
528	88	54	present	\N	\N
529	89	49	present	\N	\N
530	89	50	present	\N	\N
531	89	51	present	\N	\N
532	89	52	present	\N	\N
533	89	53	late	\N	\N
534	89	54	present	\N	\N
535	90	49	late	\N	\N
536	90	50	present	\N	\N
537	90	51	present	\N	\N
538	90	52	present	\N	\N
539	90	53	late	\N	\N
540	90	54	present	\N	\N
541	91	55	present	\N	\N
542	91	56	present	\N	\N
543	91	57	present	\N	\N
544	91	58	present	\N	\N
545	91	59	present	\N	\N
546	91	60	present	\N	\N
547	92	55	present	\N	\N
548	92	56	present	\N	\N
549	92	57	late	\N	\N
550	92	58	present	\N	\N
551	92	59	present	\N	\N
552	92	60	present	\N	\N
553	93	55	present	\N	\N
554	93	56	present	\N	\N
555	93	57	absent	\N	\N
556	93	58	present	\N	\N
557	93	59	present	\N	\N
558	93	60	present	\N	\N
559	94	55	present	\N	\N
560	94	56	present	\N	\N
561	94	57	excused	\N	\N
562	94	58	present	\N	\N
563	94	59	present	\N	\N
564	94	60	absent	\N	\N
565	95	55	present	\N	\N
566	95	56	present	\N	\N
567	95	57	present	\N	\N
568	95	58	present	\N	\N
569	95	59	present	\N	\N
570	95	60	present	\N	\N
571	96	55	present	\N	\N
572	96	56	present	\N	\N
573	96	57	present	\N	\N
574	96	58	present	\N	\N
575	96	59	present	\N	\N
576	96	60	late	\N	\N
577	97	55	present	\N	\N
578	97	56	present	\N	\N
579	97	57	present	\N	\N
580	97	58	present	\N	\N
581	97	59	present	\N	\N
582	97	60	present	\N	\N
583	98	55	present	\N	\N
584	98	56	present	\N	\N
585	98	57	absent	\N	\N
586	98	58	present	\N	\N
587	98	59	present	\N	\N
588	98	60	late	\N	\N
589	99	55	present	\N	\N
590	99	56	present	\N	\N
591	99	57	present	\N	\N
592	99	58	present	\N	\N
593	99	59	excused	\N	\N
594	99	60	present	\N	\N
595	100	55	present	\N	\N
596	100	56	excused	\N	\N
597	100	57	absent	\N	\N
598	100	58	present	\N	\N
599	100	59	present	\N	\N
600	100	60	late	\N	\N
601	101	61	present	\N	\N
602	101	62	late	\N	\N
603	101	63	present	\N	\N
604	101	64	present	\N	\N
605	101	65	present	\N	\N
606	101	66	present	\N	\N
607	102	61	present	\N	\N
608	102	62	present	\N	\N
609	102	63	present	\N	\N
610	102	64	present	\N	\N
611	102	65	present	\N	\N
612	102	66	present	\N	\N
613	103	61	present	\N	\N
614	103	62	present	\N	\N
615	103	63	present	\N	\N
616	103	64	present	\N	\N
617	103	65	present	\N	\N
618	103	66	present	\N	\N
619	104	61	absent	\N	\N
620	104	62	present	\N	\N
621	104	63	present	\N	\N
622	104	64	late	\N	\N
623	104	65	present	\N	\N
624	104	66	present	\N	\N
625	105	61	present	\N	\N
626	105	62	present	\N	\N
627	105	63	present	\N	\N
628	105	64	present	\N	\N
629	105	65	present	\N	\N
630	105	66	present	\N	\N
631	106	61	present	\N	\N
632	106	62	present	\N	\N
633	106	63	present	\N	\N
634	106	64	present	\N	\N
635	106	65	present	\N	\N
636	106	66	present	\N	\N
637	107	61	present	\N	\N
638	107	62	present	\N	\N
639	107	63	present	\N	\N
640	107	64	present	\N	\N
641	107	65	present	\N	\N
642	107	66	present	\N	\N
643	108	61	present	\N	\N
644	108	62	present	\N	\N
645	108	63	present	\N	\N
646	108	64	present	\N	\N
647	108	65	excused	\N	\N
648	108	66	present	\N	\N
649	109	61	present	\N	\N
650	109	62	present	\N	\N
651	109	63	present	\N	\N
652	109	64	present	\N	\N
653	109	65	present	\N	\N
654	109	66	present	\N	\N
655	110	61	excused	\N	\N
656	110	62	present	\N	\N
657	110	63	present	\N	\N
658	110	64	present	\N	\N
659	110	65	present	\N	\N
660	110	66	present	\N	\N
661	111	67	present	\N	\N
662	111	68	present	\N	\N
663	111	69	late	\N	\N
664	111	70	present	\N	\N
665	111	71	present	\N	\N
666	111	72	present	\N	\N
667	112	67	present	\N	\N
668	112	68	present	\N	\N
669	112	69	present	\N	\N
670	112	70	present	\N	\N
671	112	71	present	\N	\N
672	112	72	present	\N	\N
673	113	67	present	\N	\N
674	113	68	present	\N	\N
675	113	69	present	\N	\N
676	113	70	excused	\N	\N
677	113	71	present	\N	\N
678	113	72	present	\N	\N
679	114	67	present	\N	\N
680	114	68	present	\N	\N
681	114	69	present	\N	\N
682	114	70	present	\N	\N
683	114	71	present	\N	\N
684	114	72	excused	\N	\N
685	115	67	present	\N	\N
686	115	68	present	\N	\N
687	115	69	present	\N	\N
688	115	70	present	\N	\N
689	115	71	present	\N	\N
690	115	72	late	\N	\N
691	116	67	present	\N	\N
692	116	68	present	\N	\N
693	116	69	absent	\N	\N
694	116	70	present	\N	\N
695	116	71	present	\N	\N
696	116	72	absent	\N	\N
697	117	67	present	\N	\N
698	117	68	present	\N	\N
699	117	69	present	\N	\N
700	117	70	present	\N	\N
701	117	71	present	\N	\N
702	117	72	present	\N	\N
703	118	67	present	\N	\N
704	118	68	present	\N	\N
705	118	69	present	\N	\N
706	118	70	late	\N	\N
707	118	71	present	\N	\N
708	118	72	present	\N	\N
709	119	67	present	\N	\N
710	119	68	present	\N	\N
711	119	69	present	\N	\N
712	119	70	present	\N	\N
713	119	71	present	\N	\N
714	119	72	late	\N	\N
715	120	67	present	\N	\N
716	120	68	present	\N	\N
717	120	69	present	\N	\N
718	120	70	present	\N	\N
719	120	71	present	\N	\N
720	120	72	present	\N	\N
721	121	1	present	\N	\N
722	121	2	excused	\N	\N
723	121	3	present	\N	\N
724	121	4	present	\N	\N
725	121	5	present	\N	\N
726	121	6	present	\N	\N
727	122	1	excused	\N	\N
728	122	2	absent	\N	\N
729	122	3	late	\N	\N
730	122	4	absent	\N	\N
731	122	5	present	\N	\N
732	122	6	present	\N	\N
733	123	1	absent	\N	\N
734	123	2	absent	\N	\N
735	123	3	present	\N	\N
736	123	4	excused	\N	\N
737	123	5	present	\N	\N
738	123	6	present	\N	\N
739	124	1	absent	\N	\N
740	124	2	present	\N	\N
741	124	3	late	\N	\N
742	124	4	absent	\N	\N
743	124	5	present	\N	\N
744	124	6	late	\N	\N
745	125	1	excused	\N	\N
746	125	2	absent	\N	\N
747	125	3	present	\N	\N
748	125	4	present	\N	\N
749	125	5	present	\N	\N
750	125	6	present	\N	\N
751	126	1	present	\N	\N
752	126	2	present	\N	\N
753	126	3	late	\N	\N
754	126	4	present	\N	\N
755	126	5	present	\N	\N
756	126	6	present	\N	\N
757	127	1	absent	\N	\N
758	127	2	present	\N	\N
759	127	3	excused	\N	\N
760	127	4	absent	\N	\N
761	127	5	present	\N	\N
762	127	6	present	\N	\N
763	128	1	late	\N	\N
764	128	2	present	\N	\N
765	128	3	absent	\N	\N
766	128	4	absent	\N	\N
767	128	5	excused	\N	\N
768	128	6	present	\N	\N
769	129	1	absent	\N	\N
770	129	2	present	\N	\N
771	129	3	present	\N	\N
772	129	4	present	\N	\N
773	129	5	present	\N	\N
774	129	6	present	\N	\N
775	130	1	excused	\N	\N
776	130	2	present	\N	\N
777	130	3	absent	\N	\N
778	130	4	absent	\N	\N
779	130	5	present	\N	\N
780	130	6	present	\N	\N
781	131	7	present	\N	\N
782	131	8	present	\N	\N
783	131	9	excused	\N	\N
784	131	10	present	\N	\N
785	131	11	present	\N	\N
786	131	12	present	\N	\N
787	132	7	present	\N	\N
788	132	8	excused	\N	\N
789	132	9	present	\N	\N
790	132	10	present	\N	\N
791	132	11	absent	\N	\N
792	132	12	present	\N	\N
793	133	7	present	\N	\N
794	133	8	present	\N	\N
795	133	9	present	\N	\N
796	133	10	present	\N	\N
797	133	11	present	\N	\N
798	133	12	present	\N	\N
799	134	7	present	\N	\N
800	134	8	present	\N	\N
801	134	9	absent	\N	\N
802	134	10	present	\N	\N
803	134	11	present	\N	\N
804	134	12	present	\N	\N
805	135	7	present	\N	\N
806	135	8	present	\N	\N
807	135	9	absent	\N	\N
808	135	10	present	\N	\N
809	135	11	present	\N	\N
810	135	12	present	\N	\N
811	136	7	absent	\N	\N
812	136	8	present	\N	\N
813	136	9	present	\N	\N
814	136	10	present	\N	\N
815	136	11	present	\N	\N
816	136	12	present	\N	\N
817	137	7	present	\N	\N
818	137	8	present	\N	\N
819	137	9	present	\N	\N
820	137	10	present	\N	\N
821	137	11	present	\N	\N
822	137	12	present	\N	\N
823	138	7	absent	\N	\N
824	138	8	late	\N	\N
825	138	9	present	\N	\N
826	138	10	present	\N	\N
827	138	11	present	\N	\N
828	138	12	present	\N	\N
829	139	7	present	\N	\N
830	139	8	present	\N	\N
831	139	9	present	\N	\N
832	139	10	present	\N	\N
833	139	11	present	\N	\N
834	139	12	present	\N	\N
835	140	7	present	\N	\N
836	140	8	present	\N	\N
837	140	9	present	\N	\N
838	140	10	present	\N	\N
839	140	11	late	\N	\N
840	140	12	present	\N	\N
841	141	13	present	\N	\N
842	141	14	present	\N	\N
843	141	15	present	\N	\N
844	141	16	present	\N	\N
845	141	17	present	\N	\N
846	141	18	present	\N	\N
847	142	13	present	\N	\N
848	142	14	present	\N	\N
849	142	15	present	\N	\N
850	142	16	absent	\N	\N
851	142	17	present	\N	\N
852	142	18	present	\N	\N
853	143	13	present	\N	\N
854	143	14	excused	\N	\N
855	143	15	present	\N	\N
856	143	16	absent	\N	\N
857	143	17	present	\N	\N
858	143	18	present	\N	\N
859	144	13	present	\N	\N
860	144	14	late	\N	\N
861	144	15	present	\N	\N
862	144	16	present	\N	\N
863	144	17	present	\N	\N
864	144	18	absent	\N	\N
865	145	13	present	\N	\N
866	145	14	present	\N	\N
867	145	15	present	\N	\N
868	145	16	excused	\N	\N
869	145	17	present	\N	\N
870	145	18	present	\N	\N
871	146	13	present	\N	\N
872	146	14	present	\N	\N
873	146	15	present	\N	\N
874	146	16	excused	\N	\N
875	146	17	present	\N	\N
876	146	18	present	\N	\N
877	147	13	present	\N	\N
878	147	14	present	\N	\N
879	147	15	present	\N	\N
880	147	16	present	\N	\N
881	147	17	present	\N	\N
882	147	18	present	\N	\N
883	148	13	present	\N	\N
884	148	14	present	\N	\N
885	148	15	present	\N	\N
886	148	16	excused	\N	\N
887	148	17	present	\N	\N
888	148	18	present	\N	\N
889	149	13	present	\N	\N
890	149	14	present	\N	\N
891	149	15	present	\N	\N
892	149	16	late	\N	\N
893	149	17	present	\N	\N
894	149	18	present	\N	\N
895	150	13	present	\N	\N
896	150	14	present	\N	\N
897	150	15	absent	\N	\N
898	150	16	present	\N	\N
899	150	17	present	\N	\N
900	150	18	absent	\N	\N
901	151	19	present	\N	\N
902	151	20	late	\N	\N
903	151	21	present	\N	\N
904	151	22	present	\N	\N
905	151	23	present	\N	\N
906	151	24	present	\N	\N
907	152	19	present	\N	\N
908	152	20	present	\N	\N
909	152	21	present	\N	\N
910	152	22	present	\N	\N
911	152	23	present	\N	\N
912	152	24	present	\N	\N
913	153	19	present	\N	\N
914	153	20	present	\N	\N
915	153	21	present	\N	\N
916	153	22	present	\N	\N
917	153	23	present	\N	\N
918	153	24	present	\N	\N
919	154	19	present	\N	\N
920	154	20	present	\N	\N
921	154	21	present	\N	\N
922	154	22	present	\N	\N
923	154	23	present	\N	\N
924	154	24	present	\N	\N
925	155	19	present	\N	\N
926	155	20	present	\N	\N
927	155	21	present	\N	\N
928	155	22	present	\N	\N
929	155	23	present	\N	\N
930	155	24	present	\N	\N
931	156	19	present	\N	\N
932	156	20	absent	\N	\N
933	156	21	present	\N	\N
934	156	22	present	\N	\N
935	156	23	excused	\N	\N
936	156	24	present	\N	\N
937	157	19	present	\N	\N
938	157	20	present	\N	\N
939	157	21	present	\N	\N
940	157	22	present	\N	\N
941	157	23	present	\N	\N
942	157	24	present	\N	\N
943	158	19	present	\N	\N
944	158	20	present	\N	\N
945	158	21	present	\N	\N
946	158	22	present	\N	\N
947	158	23	absent	\N	\N
948	158	24	present	\N	\N
949	159	19	present	\N	\N
950	159	20	present	\N	\N
951	159	21	present	\N	\N
952	159	22	present	\N	\N
953	159	23	present	\N	\N
954	159	24	present	\N	\N
955	160	19	present	\N	\N
956	160	20	present	\N	\N
957	160	21	present	\N	\N
958	160	22	present	\N	\N
959	160	23	present	\N	\N
960	160	24	present	\N	\N
961	161	25	present	\N	\N
962	161	26	present	\N	\N
963	161	27	present	\N	\N
964	161	28	present	\N	\N
965	161	29	late	\N	\N
966	161	30	present	\N	\N
967	162	25	present	\N	\N
968	162	26	present	\N	\N
969	162	27	present	\N	\N
970	162	28	present	\N	\N
971	162	29	absent	\N	\N
972	162	30	absent	\N	\N
973	163	25	present	\N	\N
974	163	26	present	\N	\N
975	163	27	present	\N	\N
976	163	28	present	\N	\N
977	163	29	present	\N	\N
978	163	30	present	\N	\N
979	164	25	late	\N	\N
980	164	26	excused	\N	\N
981	164	27	present	\N	\N
982	164	28	present	\N	\N
983	164	29	present	\N	\N
984	164	30	present	\N	\N
985	165	25	present	\N	\N
986	165	26	late	\N	\N
987	165	27	present	\N	\N
988	165	28	present	\N	\N
989	165	29	absent	\N	\N
990	165	30	excused	\N	\N
991	166	25	present	\N	\N
992	166	26	present	\N	\N
993	166	27	present	\N	\N
994	166	28	absent	\N	\N
995	166	29	present	\N	\N
996	166	30	present	\N	\N
997	167	25	present	\N	\N
998	167	26	present	\N	\N
999	167	27	present	\N	\N
1000	167	28	present	\N	\N
1001	167	29	absent	\N	\N
1002	167	30	present	\N	\N
1003	168	25	present	\N	\N
1004	168	26	absent	\N	\N
1005	168	27	present	\N	\N
1006	168	28	present	\N	\N
1007	168	29	absent	\N	\N
1008	168	30	present	\N	\N
1009	169	25	present	\N	\N
1010	169	26	present	\N	\N
1011	169	27	present	\N	\N
1012	169	28	present	\N	\N
1013	169	29	present	\N	\N
1014	169	30	present	\N	\N
1015	170	25	present	\N	\N
1016	170	26	present	\N	\N
1017	170	27	present	\N	\N
1018	170	28	present	\N	\N
1019	170	29	absent	\N	\N
1020	170	30	late	\N	\N
1021	171	31	present	\N	\N
1022	171	32	present	\N	\N
1023	171	33	present	\N	\N
1024	171	34	present	\N	\N
1025	171	35	present	\N	\N
1026	171	36	present	\N	\N
1027	172	31	present	\N	\N
1028	172	32	present	\N	\N
1029	172	33	present	\N	\N
1030	172	34	present	\N	\N
1031	172	35	present	\N	\N
1032	172	36	present	\N	\N
1033	173	31	present	\N	\N
1034	173	32	present	\N	\N
1035	173	33	present	\N	\N
1036	173	34	present	\N	\N
1037	173	35	present	\N	\N
1038	173	36	present	\N	\N
1039	174	31	present	\N	\N
1040	174	32	present	\N	\N
1041	174	33	present	\N	\N
1042	174	34	present	\N	\N
1043	174	35	present	\N	\N
1044	174	36	present	\N	\N
1045	175	31	present	\N	\N
1046	175	32	present	\N	\N
1047	175	33	present	\N	\N
1048	175	34	present	\N	\N
1049	175	35	present	\N	\N
1050	175	36	late	\N	\N
1051	176	31	present	\N	\N
1052	176	32	present	\N	\N
1053	176	33	present	\N	\N
1054	176	34	present	\N	\N
1055	176	35	excused	\N	\N
1056	176	36	excused	\N	\N
1057	177	31	present	\N	\N
1058	177	32	present	\N	\N
1059	177	33	present	\N	\N
1060	177	34	present	\N	\N
1061	177	35	present	\N	\N
1062	177	36	present	\N	\N
1063	178	31	present	\N	\N
1064	178	32	present	\N	\N
1065	178	33	present	\N	\N
1066	178	34	excused	\N	\N
1067	178	35	present	\N	\N
1068	178	36	present	\N	\N
1069	179	31	present	\N	\N
1070	179	32	present	\N	\N
1071	179	33	present	\N	\N
1072	179	34	present	\N	\N
1073	179	35	present	\N	\N
1074	179	36	present	\N	\N
1075	180	31	present	\N	\N
1076	180	32	present	\N	\N
1077	180	33	present	\N	\N
1078	180	34	present	\N	\N
1079	180	35	present	\N	\N
1080	180	36	present	\N	\N
1081	181	37	present	\N	\N
1082	181	38	present	\N	\N
1083	181	39	present	\N	\N
1084	181	40	present	\N	\N
1085	181	41	present	\N	\N
1086	181	42	present	\N	\N
1087	182	37	present	\N	\N
1088	182	38	present	\N	\N
1089	182	39	present	\N	\N
1090	182	40	present	\N	\N
1091	182	41	present	\N	\N
1092	182	42	present	\N	\N
1093	183	37	present	\N	\N
1094	183	38	present	\N	\N
1095	183	39	present	\N	\N
1096	183	40	present	\N	\N
1097	183	41	present	\N	\N
1098	183	42	present	\N	\N
1099	184	37	present	\N	\N
1100	184	38	present	\N	\N
1101	184	39	present	\N	\N
1102	184	40	present	\N	\N
1103	184	41	present	\N	\N
1104	184	42	present	\N	\N
1105	185	37	present	\N	\N
1106	185	38	late	\N	\N
1107	185	39	present	\N	\N
1108	185	40	present	\N	\N
1109	185	41	present	\N	\N
1110	185	42	present	\N	\N
1111	186	37	present	\N	\N
1112	186	38	present	\N	\N
1113	186	39	present	\N	\N
1114	186	40	present	\N	\N
1115	186	41	present	\N	\N
1116	186	42	present	\N	\N
1117	187	37	present	\N	\N
1118	187	38	present	\N	\N
1119	187	39	present	\N	\N
1120	187	40	present	\N	\N
1121	187	41	present	\N	\N
1122	187	42	present	\N	\N
1123	188	37	absent	\N	\N
1124	188	38	present	\N	\N
1125	188	39	present	\N	\N
1126	188	40	present	\N	\N
1127	188	41	present	\N	\N
1128	188	42	present	\N	\N
1129	189	37	present	\N	\N
1130	189	38	present	\N	\N
1131	189	39	present	\N	\N
1132	189	40	present	\N	\N
1133	189	41	present	\N	\N
1134	189	42	present	\N	\N
1135	190	37	present	\N	\N
1136	190	38	present	\N	\N
1137	190	39	present	\N	\N
1138	190	40	present	\N	\N
1139	190	41	present	\N	\N
1140	190	42	present	\N	\N
1141	191	43	present	\N	\N
1142	191	44	present	\N	\N
1143	191	45	present	\N	\N
1144	191	46	present	\N	\N
1145	191	47	present	\N	\N
1146	191	48	present	\N	\N
1147	192	43	present	\N	\N
1148	192	44	present	\N	\N
1149	192	45	present	\N	\N
1150	192	46	present	\N	\N
1151	192	47	absent	\N	\N
1152	192	48	absent	\N	\N
1153	193	43	present	\N	\N
1154	193	44	present	\N	\N
1155	193	45	present	\N	\N
1156	193	46	excused	\N	\N
1157	193	47	present	\N	\N
1158	193	48	present	\N	\N
1159	194	43	present	\N	\N
1160	194	44	present	\N	\N
1161	194	45	present	\N	\N
1162	194	46	present	\N	\N
1163	194	47	present	\N	\N
1164	194	48	excused	\N	\N
1165	195	43	present	\N	\N
1166	195	44	present	\N	\N
1167	195	45	present	\N	\N
1168	195	46	present	\N	\N
1169	195	47	absent	\N	\N
1170	195	48	present	\N	\N
1171	196	43	present	\N	\N
1172	196	44	present	\N	\N
1173	196	45	present	\N	\N
1174	196	46	present	\N	\N
1175	196	47	absent	\N	\N
1176	196	48	present	\N	\N
1177	197	43	present	\N	\N
1178	197	44	present	\N	\N
1179	197	45	present	\N	\N
1180	197	46	present	\N	\N
1181	197	47	excused	\N	\N
1182	197	48	absent	\N	\N
1183	198	43	absent	\N	\N
1184	198	44	present	\N	\N
1185	198	45	present	\N	\N
1186	198	46	present	\N	\N
1187	198	47	present	\N	\N
1188	198	48	excused	\N	\N
1189	199	43	present	\N	\N
1190	199	44	present	\N	\N
1191	199	45	present	\N	\N
1192	199	46	absent	\N	\N
1193	199	47	late	\N	\N
1194	199	48	absent	\N	\N
1195	200	43	present	\N	\N
1196	200	44	present	\N	\N
1197	200	45	present	\N	\N
1198	200	46	excused	\N	\N
1199	200	47	excused	\N	\N
1200	200	48	excused	\N	\N
1201	201	49	present	\N	\N
1202	201	50	present	\N	\N
1203	201	51	present	\N	\N
1204	201	52	present	\N	\N
1205	201	53	present	\N	\N
1206	201	54	present	\N	\N
1207	202	49	present	\N	\N
1208	202	50	present	\N	\N
1209	202	51	present	\N	\N
1210	202	52	present	\N	\N
1211	202	53	present	\N	\N
1212	202	54	present	\N	\N
1213	203	49	present	\N	\N
1214	203	50	present	\N	\N
1215	203	51	present	\N	\N
1216	203	52	present	\N	\N
1217	203	53	late	\N	\N
1218	203	54	present	\N	\N
1219	204	49	excused	\N	\N
1220	204	50	present	\N	\N
1221	204	51	present	\N	\N
1222	204	52	present	\N	\N
1223	204	53	excused	\N	\N
1224	204	54	present	\N	\N
1225	205	49	present	\N	\N
1226	205	50	present	\N	\N
1227	205	51	present	\N	\N
1228	205	52	present	\N	\N
1229	205	53	excused	\N	\N
1230	205	54	present	\N	\N
1231	206	49	late	\N	\N
1232	206	50	present	\N	\N
1233	206	51	present	\N	\N
1234	206	52	present	\N	\N
1235	206	53	present	\N	\N
1236	206	54	present	\N	\N
1237	207	49	present	\N	\N
1238	207	50	present	\N	\N
1239	207	51	present	\N	\N
1240	207	52	present	\N	\N
1241	207	53	excused	\N	\N
1242	207	54	present	\N	\N
1243	208	49	absent	\N	\N
1244	208	50	present	\N	\N
1245	208	51	present	\N	\N
1246	208	52	present	\N	\N
1247	208	53	present	\N	\N
1248	208	54	present	\N	\N
1249	209	49	absent	\N	\N
1250	209	50	present	\N	\N
1251	209	51	present	\N	\N
1252	209	52	present	\N	\N
1253	209	53	absent	\N	\N
1254	209	54	present	\N	\N
1255	210	49	absent	\N	\N
1256	210	50	present	\N	\N
1257	210	51	present	\N	\N
1258	210	52	present	\N	\N
1259	210	53	present	\N	\N
1260	210	54	present	\N	\N
1261	211	55	present	\N	\N
1262	211	56	present	\N	\N
1263	211	57	late	\N	\N
1264	211	58	present	\N	\N
1265	211	59	present	\N	\N
1266	211	60	present	\N	\N
1267	212	55	present	\N	\N
1268	212	56	present	\N	\N
1269	212	57	absent	\N	\N
1270	212	58	present	\N	\N
1271	212	59	present	\N	\N
1272	212	60	present	\N	\N
1273	213	55	present	\N	\N
1274	213	56	excused	\N	\N
1275	213	57	absent	\N	\N
1276	213	58	late	\N	\N
1277	213	59	present	\N	\N
1278	213	60	present	\N	\N
1279	214	55	present	\N	\N
1280	214	56	present	\N	\N
1281	214	57	present	\N	\N
1282	214	58	present	\N	\N
1283	214	59	present	\N	\N
1284	214	60	present	\N	\N
1285	215	55	present	\N	\N
1286	215	56	present	\N	\N
1287	215	57	late	\N	\N
1288	215	58	present	\N	\N
1289	215	59	present	\N	\N
1290	215	60	absent	\N	\N
1291	216	55	present	\N	\N
1292	216	56	present	\N	\N
1293	216	57	late	\N	\N
1294	216	58	present	\N	\N
1295	216	59	present	\N	\N
1296	216	60	excused	\N	\N
1297	217	55	present	\N	\N
1298	217	56	absent	\N	\N
1299	217	57	present	\N	\N
1300	217	58	present	\N	\N
1301	217	59	present	\N	\N
1302	217	60	excused	\N	\N
1303	218	55	present	\N	\N
1304	218	56	present	\N	\N
1305	218	57	excused	\N	\N
1306	218	58	present	\N	\N
1307	218	59	present	\N	\N
1308	218	60	absent	\N	\N
1309	219	55	present	\N	\N
1310	219	56	present	\N	\N
1311	219	57	absent	\N	\N
1312	219	58	present	\N	\N
1313	219	59	present	\N	\N
1314	219	60	present	\N	\N
1315	220	55	present	\N	\N
1316	220	56	excused	\N	\N
1317	220	57	absent	\N	\N
1318	220	58	absent	\N	\N
1319	220	59	present	\N	\N
1320	220	60	absent	\N	\N
1321	221	61	present	\N	\N
1322	221	62	present	\N	\N
1323	221	63	present	\N	\N
1324	221	64	present	\N	\N
1325	221	65	present	\N	\N
1326	221	66	present	\N	\N
1327	222	61	present	\N	\N
1328	222	62	present	\N	\N
1329	222	63	present	\N	\N
1330	222	64	present	\N	\N
1331	222	65	present	\N	\N
1332	222	66	present	\N	\N
1333	223	61	present	\N	\N
1334	223	62	present	\N	\N
1335	223	63	present	\N	\N
1336	223	64	present	\N	\N
1337	223	65	present	\N	\N
1338	223	66	present	\N	\N
1339	224	61	present	\N	\N
1340	224	62	present	\N	\N
1341	224	63	present	\N	\N
1342	224	64	absent	\N	\N
1343	224	65	present	\N	\N
1344	224	66	present	\N	\N
1345	225	61	present	\N	\N
1346	225	62	late	\N	\N
1347	225	63	present	\N	\N
1348	225	64	present	\N	\N
1349	225	65	present	\N	\N
1350	225	66	present	\N	\N
1351	226	61	present	\N	\N
1352	226	62	excused	\N	\N
1353	226	63	present	\N	\N
1354	226	64	present	\N	\N
1355	226	65	present	\N	\N
1356	226	66	present	\N	\N
1357	227	61	present	\N	\N
1358	227	62	present	\N	\N
1359	227	63	present	\N	\N
1360	227	64	present	\N	\N
1361	227	65	present	\N	\N
1362	227	66	present	\N	\N
1363	228	61	present	\N	\N
1364	228	62	present	\N	\N
1365	228	63	present	\N	\N
1366	228	64	present	\N	\N
1367	228	65	present	\N	\N
1368	228	66	present	\N	\N
1369	229	61	present	\N	\N
1370	229	62	present	\N	\N
1371	229	63	present	\N	\N
1372	229	64	present	\N	\N
1373	229	65	present	\N	\N
1374	229	66	present	\N	\N
1375	230	61	present	\N	\N
1376	230	62	present	\N	\N
1377	230	63	present	\N	\N
1378	230	64	present	\N	\N
1379	230	65	present	\N	\N
1380	230	66	present	\N	\N
1381	231	67	present	\N	\N
1382	231	68	present	\N	\N
1383	231	69	present	\N	\N
1384	231	70	present	\N	\N
1385	231	71	present	\N	\N
1386	231	72	late	\N	\N
1387	232	67	present	\N	\N
1388	232	68	present	\N	\N
1389	232	69	present	\N	\N
1390	232	70	excused	\N	\N
1391	232	71	present	\N	\N
1392	232	72	present	\N	\N
1393	233	67	present	\N	\N
1394	233	68	late	\N	\N
1395	233	69	present	\N	\N
1396	233	70	absent	\N	\N
1397	233	71	present	\N	\N
1398	233	72	absent	\N	\N
1399	234	67	present	\N	\N
1400	234	68	present	\N	\N
1401	234	69	present	\N	\N
1402	234	70	absent	\N	\N
1403	234	71	present	\N	\N
1404	234	72	present	\N	\N
1405	235	67	present	\N	\N
1406	235	68	present	\N	\N
1407	235	69	present	\N	\N
1408	235	70	present	\N	\N
1409	235	71	present	\N	\N
1410	235	72	present	\N	\N
1411	236	67	present	\N	\N
1412	236	68	late	\N	\N
1413	236	69	present	\N	\N
1414	236	70	present	\N	\N
1415	236	71	present	\N	\N
1416	236	72	excused	\N	\N
1417	237	67	present	\N	\N
1418	237	68	present	\N	\N
1419	237	69	present	\N	\N
1420	237	70	late	\N	\N
1421	237	71	present	\N	\N
1422	237	72	present	\N	\N
1423	238	67	present	\N	\N
1424	238	68	present	\N	\N
1425	238	69	present	\N	\N
1426	238	70	present	\N	\N
1427	238	71	present	\N	\N
1428	238	72	excused	\N	\N
1429	239	67	present	\N	\N
1430	239	68	present	\N	\N
1431	239	69	present	\N	\N
1432	239	70	absent	\N	\N
1433	239	71	present	\N	\N
1434	239	72	late	\N	\N
1435	240	67	present	\N	\N
1436	240	68	present	\N	\N
1437	240	69	present	\N	\N
1438	240	70	absent	\N	\N
1439	240	71	present	\N	\N
1440	240	72	absent	\N	\N
1441	241	1	absent	\N	\N
1442	241	2	present	\N	\N
1443	241	3	present	\N	\N
1444	241	4	present	\N	\N
1445	241	5	present	\N	\N
1446	241	6	present	\N	\N
1447	242	1	present	\N	\N
1448	242	2	absent	\N	\N
1449	242	3	excused	\N	\N
1450	242	4	present	\N	\N
1451	242	5	present	\N	\N
1452	242	6	late	\N	\N
1453	243	1	absent	\N	\N
1454	243	2	present	\N	\N
1455	243	3	excused	\N	\N
1456	243	4	present	\N	\N
1457	243	5	present	\N	\N
1458	243	6	present	\N	\N
1459	244	1	absent	\N	\N
1460	244	2	present	\N	\N
1461	244	3	absent	\N	\N
1462	244	4	present	\N	\N
1463	244	5	present	\N	\N
1464	244	6	present	\N	\N
1465	245	1	late	\N	\N
1466	245	2	present	\N	\N
1467	245	3	present	\N	\N
1468	245	4	present	\N	\N
1469	245	5	present	\N	\N
1470	245	6	present	\N	\N
1471	246	1	excused	\N	\N
1472	246	2	present	\N	\N
1473	246	3	present	\N	\N
1474	246	4	absent	\N	\N
1475	246	5	present	\N	\N
1476	246	6	present	\N	\N
1477	247	1	present	\N	\N
1478	247	2	present	\N	\N
1479	247	3	present	\N	\N
1480	247	4	present	\N	\N
1481	247	5	present	\N	\N
1482	247	6	present	\N	\N
1483	248	1	present	\N	\N
1484	248	2	present	\N	\N
1485	248	3	excused	\N	\N
1486	248	4	excused	\N	\N
1487	248	5	excused	\N	\N
1488	248	6	present	\N	\N
1489	249	1	present	\N	\N
1490	249	2	present	\N	\N
1491	249	3	excused	\N	\N
1492	249	4	absent	\N	\N
1493	249	5	present	\N	\N
1494	249	6	present	\N	\N
1495	250	1	absent	\N	\N
1496	250	2	present	\N	\N
1497	250	3	absent	\N	\N
1498	250	4	present	\N	\N
1499	250	5	present	\N	\N
1500	250	6	present	\N	\N
1501	251	7	present	\N	\N
1502	251	8	present	\N	\N
1503	251	9	present	\N	\N
1504	251	10	late	\N	\N
1505	251	11	present	\N	\N
1506	251	12	present	\N	\N
1507	252	7	present	\N	\N
1508	252	8	excused	\N	\N
1509	252	9	present	\N	\N
1510	252	10	present	\N	\N
1511	252	11	present	\N	\N
1512	252	12	present	\N	\N
1513	253	7	present	\N	\N
1514	253	8	present	\N	\N
1515	253	9	present	\N	\N
1516	253	10	present	\N	\N
1517	253	11	present	\N	\N
1518	253	12	present	\N	\N
1519	254	7	present	\N	\N
1520	254	8	present	\N	\N
1521	254	9	present	\N	\N
1522	254	10	present	\N	\N
1523	254	11	present	\N	\N
1524	254	12	absent	\N	\N
1525	255	7	present	\N	\N
1526	255	8	late	\N	\N
1527	255	9	present	\N	\N
1528	255	10	present	\N	\N
1529	255	11	present	\N	\N
1530	255	12	present	\N	\N
1531	256	7	present	\N	\N
1532	256	8	present	\N	\N
1533	256	9	present	\N	\N
1534	256	10	present	\N	\N
1535	256	11	present	\N	\N
1536	256	12	present	\N	\N
1537	257	7	present	\N	\N
1538	257	8	present	\N	\N
1539	257	9	present	\N	\N
1540	257	10	present	\N	\N
1541	257	11	present	\N	\N
1542	257	12	present	\N	\N
1543	258	7	present	\N	\N
1544	258	8	present	\N	\N
1545	258	9	present	\N	\N
1546	258	10	present	\N	\N
1547	258	11	present	\N	\N
1548	258	12	present	\N	\N
1549	259	7	present	\N	\N
1550	259	8	present	\N	\N
1551	259	9	present	\N	\N
1552	259	10	present	\N	\N
1553	259	11	present	\N	\N
1554	259	12	present	\N	\N
1555	260	7	present	\N	\N
1556	260	8	present	\N	\N
1557	260	9	present	\N	\N
1558	260	10	present	\N	\N
1559	260	11	present	\N	\N
1560	260	12	present	\N	\N
1561	261	13	present	\N	\N
1562	261	14	present	\N	\N
1563	261	15	present	\N	\N
1564	261	16	present	\N	\N
1565	261	17	present	\N	\N
1566	261	18	present	\N	\N
1567	262	13	present	\N	\N
1568	262	14	present	\N	\N
1569	262	15	present	\N	\N
1570	262	16	absent	\N	\N
1571	262	17	present	\N	\N
1572	262	18	excused	\N	\N
1573	263	13	present	\N	\N
1574	263	14	present	\N	\N
1575	263	15	present	\N	\N
1576	263	16	present	\N	\N
1577	263	17	present	\N	\N
1578	263	18	absent	\N	\N
1579	264	13	present	\N	\N
1580	264	14	present	\N	\N
1581	264	15	present	\N	\N
1582	264	16	present	\N	\N
1583	264	17	present	\N	\N
1584	264	18	absent	\N	\N
1585	265	13	present	\N	\N
1586	265	14	present	\N	\N
1587	265	15	present	\N	\N
1588	265	16	present	\N	\N
1589	265	17	present	\N	\N
1590	265	18	excused	\N	\N
1591	266	13	present	\N	\N
1592	266	14	present	\N	\N
1593	266	15	present	\N	\N
1594	266	16	present	\N	\N
1595	266	17	present	\N	\N
1596	266	18	present	\N	\N
1597	267	13	present	\N	\N
1598	267	14	present	\N	\N
1599	267	15	present	\N	\N
1600	267	16	present	\N	\N
1601	267	17	present	\N	\N
1602	267	18	present	\N	\N
1603	268	13	present	\N	\N
1604	268	14	present	\N	\N
1605	268	15	present	\N	\N
1606	268	16	present	\N	\N
1607	268	17	present	\N	\N
1608	268	18	present	\N	\N
1609	269	13	present	\N	\N
1610	269	14	present	\N	\N
1611	269	15	present	\N	\N
1612	269	16	present	\N	\N
1613	269	17	present	\N	\N
1614	269	18	absent	\N	\N
1615	270	13	present	\N	\N
1616	270	14	absent	\N	\N
1617	270	15	present	\N	\N
1618	270	16	present	\N	\N
1619	270	17	present	\N	\N
1620	270	18	excused	\N	\N
1621	271	19	present	\N	\N
1622	271	20	absent	\N	\N
1623	271	21	absent	\N	\N
1624	271	22	present	\N	\N
1625	271	23	present	\N	\N
1626	271	24	present	\N	\N
1627	272	19	present	\N	\N
1628	272	20	present	\N	\N
1629	272	21	present	\N	\N
1630	272	22	present	\N	\N
1631	272	23	present	\N	\N
1632	272	24	present	\N	\N
1633	273	19	absent	\N	\N
1634	273	20	present	\N	\N
1635	273	21	present	\N	\N
1636	273	22	present	\N	\N
1637	273	23	present	\N	\N
1638	273	24	present	\N	\N
1639	274	19	present	\N	\N
1640	274	20	present	\N	\N
1641	274	21	present	\N	\N
1642	274	22	present	\N	\N
1643	274	23	present	\N	\N
1644	274	24	present	\N	\N
1645	275	19	excused	\N	\N
1646	275	20	present	\N	\N
1647	275	21	present	\N	\N
1648	275	22	present	\N	\N
1649	275	23	present	\N	\N
1650	275	24	present	\N	\N
1651	276	19	present	\N	\N
1652	276	20	present	\N	\N
1653	276	21	present	\N	\N
1654	276	22	present	\N	\N
1655	276	23	present	\N	\N
1656	276	24	present	\N	\N
1657	277	19	present	\N	\N
1658	277	20	present	\N	\N
1659	277	21	present	\N	\N
1660	277	22	present	\N	\N
1661	277	23	present	\N	\N
1662	277	24	present	\N	\N
1663	278	19	present	\N	\N
1664	278	20	present	\N	\N
1665	278	21	present	\N	\N
1666	278	22	present	\N	\N
1667	278	23	present	\N	\N
1668	278	24	present	\N	\N
1669	279	19	present	\N	\N
1670	279	20	present	\N	\N
1671	279	21	present	\N	\N
1672	279	22	present	\N	\N
1673	279	23	present	\N	\N
1674	279	24	absent	\N	\N
1675	280	19	present	\N	\N
1676	280	20	present	\N	\N
1677	280	21	present	\N	\N
1678	280	22	present	\N	\N
1679	280	23	present	\N	\N
1680	280	24	present	\N	\N
1681	281	25	present	\N	\N
1682	281	26	present	\N	\N
1683	281	27	present	\N	\N
1684	281	28	present	\N	\N
1685	281	29	absent	\N	\N
1686	281	30	present	\N	\N
1687	282	25	present	\N	\N
1688	282	26	present	\N	\N
1689	282	27	present	\N	\N
1690	282	28	present	\N	\N
1691	282	29	absent	\N	\N
1692	282	30	absent	\N	\N
1693	283	25	present	\N	\N
1694	283	26	present	\N	\N
1695	283	27	present	\N	\N
1696	283	28	present	\N	\N
1697	283	29	present	\N	\N
1698	283	30	present	\N	\N
1699	284	25	present	\N	\N
1700	284	26	present	\N	\N
1701	284	27	present	\N	\N
1702	284	28	present	\N	\N
1703	284	29	present	\N	\N
1704	284	30	late	\N	\N
1705	285	25	present	\N	\N
1706	285	26	present	\N	\N
1707	285	27	present	\N	\N
1708	285	28	present	\N	\N
1709	285	29	present	\N	\N
1710	285	30	excused	\N	\N
1711	286	25	present	\N	\N
1712	286	26	present	\N	\N
1713	286	27	present	\N	\N
1714	286	28	present	\N	\N
1715	286	29	present	\N	\N
1716	286	30	absent	\N	\N
1717	287	25	present	\N	\N
1718	287	26	present	\N	\N
1719	287	27	present	\N	\N
1720	287	28	present	\N	\N
1721	287	29	absent	\N	\N
1722	287	30	late	\N	\N
1723	288	25	present	\N	\N
1724	288	26	present	\N	\N
1725	288	27	present	\N	\N
1726	288	28	present	\N	\N
1727	288	29	present	\N	\N
1728	288	30	late	\N	\N
1729	289	25	present	\N	\N
1730	289	26	present	\N	\N
1731	289	27	present	\N	\N
1732	289	28	present	\N	\N
1733	289	29	present	\N	\N
1734	289	30	present	\N	\N
1735	290	25	present	\N	\N
1736	290	26	present	\N	\N
1737	290	27	present	\N	\N
1738	290	28	present	\N	\N
1739	290	29	present	\N	\N
1740	290	30	present	\N	\N
1741	291	31	present	\N	\N
1742	291	32	absent	\N	\N
1743	291	33	present	\N	\N
1744	291	34	excused	\N	\N
1745	291	35	present	\N	\N
1746	291	36	present	\N	\N
1747	292	31	present	\N	\N
1748	292	32	present	\N	\N
1749	292	33	late	\N	\N
1750	292	34	present	\N	\N
1751	292	35	present	\N	\N
1752	292	36	present	\N	\N
1753	293	31	present	\N	\N
1754	293	32	present	\N	\N
1755	293	33	late	\N	\N
1756	293	34	present	\N	\N
1757	293	35	present	\N	\N
1758	293	36	present	\N	\N
1759	294	31	excused	\N	\N
1760	294	32	present	\N	\N
1761	294	33	present	\N	\N
1762	294	34	present	\N	\N
1763	294	35	present	\N	\N
1764	294	36	present	\N	\N
1765	295	31	present	\N	\N
1766	295	32	present	\N	\N
1767	295	33	excused	\N	\N
1768	295	34	present	\N	\N
1769	295	35	present	\N	\N
1770	295	36	present	\N	\N
1771	296	31	present	\N	\N
1772	296	32	present	\N	\N
1773	296	33	present	\N	\N
1774	296	34	present	\N	\N
1775	296	35	present	\N	\N
1776	296	36	present	\N	\N
1777	297	31	present	\N	\N
1778	297	32	present	\N	\N
1779	297	33	present	\N	\N
1780	297	34	present	\N	\N
1781	297	35	present	\N	\N
1782	297	36	present	\N	\N
1783	298	31	present	\N	\N
1784	298	32	present	\N	\N
1785	298	33	present	\N	\N
1786	298	34	present	\N	\N
1787	298	35	present	\N	\N
1788	298	36	present	\N	\N
1789	299	31	present	\N	\N
1790	299	32	present	\N	\N
1791	299	33	present	\N	\N
1792	299	34	present	\N	\N
1793	299	35	present	\N	\N
1794	299	36	present	\N	\N
1795	300	31	present	\N	\N
1796	300	32	present	\N	\N
1797	300	33	present	\N	\N
1798	300	34	present	\N	\N
1799	300	35	present	\N	\N
1800	300	36	present	\N	\N
1801	301	37	excused	\N	\N
1802	301	38	present	\N	\N
1803	301	39	present	\N	\N
1804	301	40	present	\N	\N
1805	301	41	present	\N	\N
1806	301	42	present	\N	\N
1807	302	37	present	\N	\N
1808	302	38	present	\N	\N
1809	302	39	present	\N	\N
1810	302	40	present	\N	\N
1811	302	41	present	\N	\N
1812	302	42	present	\N	\N
1813	303	37	present	\N	\N
1814	303	38	present	\N	\N
1815	303	39	present	\N	\N
1816	303	40	present	\N	\N
1817	303	41	present	\N	\N
1818	303	42	present	\N	\N
1819	304	37	present	\N	\N
1820	304	38	present	\N	\N
1821	304	39	present	\N	\N
1822	304	40	present	\N	\N
1823	304	41	present	\N	\N
1824	304	42	present	\N	\N
1825	305	37	present	\N	\N
1826	305	38	present	\N	\N
1827	305	39	present	\N	\N
1828	305	40	present	\N	\N
1829	305	41	present	\N	\N
1830	305	42	present	\N	\N
1831	306	37	present	\N	\N
1832	306	38	present	\N	\N
1833	306	39	present	\N	\N
1834	306	40	present	\N	\N
1835	306	41	present	\N	\N
1836	306	42	present	\N	\N
1837	307	37	present	\N	\N
1838	307	38	present	\N	\N
1839	307	39	present	\N	\N
1840	307	40	present	\N	\N
1841	307	41	present	\N	\N
1842	307	42	present	\N	\N
1843	308	37	present	\N	\N
1844	308	38	present	\N	\N
1845	308	39	absent	\N	\N
1846	308	40	present	\N	\N
1847	308	41	present	\N	\N
1848	308	42	absent	\N	\N
1849	309	37	present	\N	\N
1850	309	38	present	\N	\N
1851	309	39	present	\N	\N
1852	309	40	present	\N	\N
1853	309	41	present	\N	\N
1854	309	42	present	\N	\N
1855	310	37	present	\N	\N
1856	310	38	present	\N	\N
1857	310	39	present	\N	\N
1858	310	40	present	\N	\N
1859	310	41	present	\N	\N
1860	310	42	present	\N	\N
1861	311	43	present	\N	\N
1862	311	44	present	\N	\N
1863	311	45	present	\N	\N
1864	311	46	absent	\N	\N
1865	311	47	present	\N	\N
1866	311	48	present	\N	\N
1867	312	43	present	\N	\N
1868	312	44	present	\N	\N
1869	312	45	present	\N	\N
1870	312	46	present	\N	\N
1871	312	47	present	\N	\N
1872	312	48	present	\N	\N
1873	313	43	present	\N	\N
1874	313	44	present	\N	\N
1875	313	45	present	\N	\N
1876	313	46	present	\N	\N
1877	313	47	absent	\N	\N
1878	313	48	absent	\N	\N
1879	314	43	present	\N	\N
1880	314	44	present	\N	\N
1881	314	45	present	\N	\N
1882	314	46	present	\N	\N
1883	314	47	present	\N	\N
1884	314	48	present	\N	\N
1885	315	43	excused	\N	\N
1886	315	44	present	\N	\N
1887	315	45	present	\N	\N
1888	315	46	present	\N	\N
1889	315	47	excused	\N	\N
1890	315	48	present	\N	\N
1891	316	43	present	\N	\N
1892	316	44	present	\N	\N
1893	316	45	present	\N	\N
1894	316	46	late	\N	\N
1895	316	47	present	\N	\N
1896	316	48	present	\N	\N
1897	317	43	present	\N	\N
1898	317	44	present	\N	\N
1899	317	45	excused	\N	\N
1900	317	46	excused	\N	\N
1901	317	47	present	\N	\N
1902	317	48	present	\N	\N
1903	318	43	present	\N	\N
1904	318	44	present	\N	\N
1905	318	45	present	\N	\N
1906	318	46	absent	\N	\N
1907	318	47	late	\N	\N
1908	318	48	late	\N	\N
1909	319	43	present	\N	\N
1910	319	44	present	\N	\N
1911	319	45	present	\N	\N
1912	319	46	present	\N	\N
1913	319	47	present	\N	\N
1914	319	48	absent	\N	\N
1915	320	43	present	\N	\N
1916	320	44	present	\N	\N
1917	320	45	present	\N	\N
1918	320	46	present	\N	\N
1919	320	47	absent	\N	\N
1920	320	48	present	\N	\N
1921	321	49	present	\N	\N
1922	321	50	present	\N	\N
1923	321	51	present	\N	\N
1924	321	52	present	\N	\N
1925	321	53	excused	\N	\N
1926	321	54	present	\N	\N
1927	322	49	late	\N	\N
1928	322	50	late	\N	\N
1929	322	51	present	\N	\N
1930	322	52	present	\N	\N
1931	322	53	absent	\N	\N
1932	322	54	present	\N	\N
1933	323	49	present	\N	\N
1934	323	50	present	\N	\N
1935	323	51	present	\N	\N
1936	323	52	present	\N	\N
1937	323	53	absent	\N	\N
1938	323	54	present	\N	\N
1939	324	49	late	\N	\N
1940	324	50	present	\N	\N
1941	324	51	present	\N	\N
1942	324	52	present	\N	\N
1943	324	53	absent	\N	\N
1944	324	54	present	\N	\N
1945	325	49	excused	\N	\N
1946	325	50	late	\N	\N
1947	325	51	absent	\N	\N
1948	325	52	present	\N	\N
1949	325	53	excused	\N	\N
1950	325	54	present	\N	\N
1951	326	49	late	\N	\N
1952	326	50	present	\N	\N
1953	326	51	present	\N	\N
1954	326	52	present	\N	\N
1955	326	53	present	\N	\N
1956	326	54	present	\N	\N
1957	327	49	absent	\N	\N
1958	327	50	present	\N	\N
1959	327	51	present	\N	\N
1960	327	52	present	\N	\N
1961	327	53	present	\N	\N
1962	327	54	present	\N	\N
1963	328	49	late	\N	\N
1964	328	50	present	\N	\N
1965	328	51	late	\N	\N
1966	328	52	present	\N	\N
1967	328	53	absent	\N	\N
1968	328	54	absent	\N	\N
1969	329	49	present	\N	\N
1970	329	50	present	\N	\N
1971	329	51	present	\N	\N
1972	329	52	present	\N	\N
1973	329	53	present	\N	\N
1974	329	54	present	\N	\N
1975	330	49	excused	\N	\N
1976	330	50	present	\N	\N
1977	330	51	present	\N	\N
1978	330	52	present	\N	\N
1979	330	53	present	\N	\N
1980	330	54	present	\N	\N
1981	331	55	late	\N	\N
1982	331	56	present	\N	\N
1983	331	57	late	\N	\N
1984	331	58	present	\N	\N
1985	331	59	present	\N	\N
1986	331	60	absent	\N	\N
1987	332	55	present	\N	\N
1988	332	56	present	\N	\N
1989	332	57	excused	\N	\N
1990	332	58	present	\N	\N
1991	332	59	present	\N	\N
1992	332	60	present	\N	\N
1993	333	55	present	\N	\N
1994	333	56	present	\N	\N
1995	333	57	present	\N	\N
1996	333	58	present	\N	\N
1997	333	59	present	\N	\N
1998	333	60	present	\N	\N
1999	334	55	present	\N	\N
2000	334	56	present	\N	\N
2001	334	57	present	\N	\N
2002	334	58	present	\N	\N
2003	334	59	present	\N	\N
2004	334	60	present	\N	\N
2005	335	55	present	\N	\N
2006	335	56	present	\N	\N
2007	335	57	present	\N	\N
2008	335	58	present	\N	\N
2009	335	59	present	\N	\N
2010	335	60	present	\N	\N
2011	336	55	present	\N	\N
2012	336	56	present	\N	\N
2013	336	57	present	\N	\N
2014	336	58	present	\N	\N
2015	336	59	present	\N	\N
2016	336	60	present	\N	\N
2017	337	55	present	\N	\N
2018	337	56	present	\N	\N
2019	337	57	present	\N	\N
2020	337	58	present	\N	\N
2021	337	59	present	\N	\N
2022	337	60	present	\N	\N
2023	338	55	present	\N	\N
2024	338	56	present	\N	\N
2025	338	57	excused	\N	\N
2026	338	58	present	\N	\N
2027	338	59	present	\N	\N
2028	338	60	present	\N	\N
2029	339	55	present	\N	\N
2030	339	56	present	\N	\N
2031	339	57	excused	\N	\N
2032	339	58	present	\N	\N
2033	339	59	present	\N	\N
2034	339	60	absent	\N	\N
2035	340	55	present	\N	\N
2036	340	56	present	\N	\N
2037	340	57	present	\N	\N
2038	340	58	present	\N	\N
2039	340	59	present	\N	\N
2040	340	60	absent	\N	\N
2041	341	61	present	\N	\N
2042	341	62	present	\N	\N
2043	341	63	present	\N	\N
2044	341	64	present	\N	\N
2045	341	65	present	\N	\N
2046	341	66	present	\N	\N
2047	342	61	present	\N	\N
2048	342	62	present	\N	\N
2049	342	63	present	\N	\N
2050	342	64	present	\N	\N
2051	342	65	present	\N	\N
2052	342	66	present	\N	\N
2053	343	61	present	\N	\N
2054	343	62	present	\N	\N
2055	343	63	present	\N	\N
2056	343	64	present	\N	\N
2057	343	65	present	\N	\N
2058	343	66	present	\N	\N
2059	344	61	present	\N	\N
2060	344	62	present	\N	\N
2061	344	63	present	\N	\N
2062	344	64	present	\N	\N
2063	344	65	present	\N	\N
2064	344	66	present	\N	\N
2065	345	61	present	\N	\N
2066	345	62	present	\N	\N
2067	345	63	present	\N	\N
2068	345	64	present	\N	\N
2069	345	65	late	\N	\N
2070	345	66	present	\N	\N
2071	346	61	late	\N	\N
2072	346	62	present	\N	\N
2073	346	63	present	\N	\N
2074	346	64	present	\N	\N
2075	346	65	present	\N	\N
2076	346	66	present	\N	\N
2077	347	61	present	\N	\N
2078	347	62	present	\N	\N
2079	347	63	present	\N	\N
2080	347	64	present	\N	\N
2081	347	65	present	\N	\N
2082	347	66	present	\N	\N
2083	348	61	present	\N	\N
2084	348	62	present	\N	\N
2085	348	63	present	\N	\N
2086	348	64	present	\N	\N
2087	348	65	present	\N	\N
2088	348	66	present	\N	\N
2089	349	61	present	\N	\N
2090	349	62	present	\N	\N
2091	349	63	present	\N	\N
2092	349	64	present	\N	\N
2093	349	65	present	\N	\N
2094	349	66	present	\N	\N
2095	350	61	present	\N	\N
2096	350	62	present	\N	\N
2097	350	63	present	\N	\N
2098	350	64	present	\N	\N
2099	350	65	present	\N	\N
2100	350	66	present	\N	\N
2101	351	67	present	\N	\N
2102	351	68	absent	\N	\N
2103	351	69	present	\N	\N
2104	351	70	late	\N	\N
2105	351	71	present	\N	\N
2106	351	72	late	\N	\N
2107	352	67	present	\N	\N
2108	352	68	absent	\N	\N
2109	352	69	present	\N	\N
2110	352	70	absent	\N	\N
2111	352	71	present	\N	\N
2112	352	72	late	\N	\N
2113	353	67	present	\N	\N
2114	353	68	present	\N	\N
2115	353	69	late	\N	\N
2116	353	70	late	\N	\N
2117	353	71	present	\N	\N
2118	353	72	present	\N	\N
2119	354	67	present	\N	\N
2120	354	68	present	\N	\N
2121	354	69	present	\N	\N
2122	354	70	absent	\N	\N
2123	354	71	present	\N	\N
2124	354	72	absent	\N	\N
2125	355	67	present	\N	\N
2126	355	68	absent	\N	\N
2127	355	69	present	\N	\N
2128	355	70	excused	\N	\N
2129	355	71	present	\N	\N
2130	355	72	present	\N	\N
2131	356	67	late	\N	\N
2132	356	68	present	\N	\N
2133	356	69	present	\N	\N
2134	356	70	present	\N	\N
2135	356	71	present	\N	\N
2136	356	72	absent	\N	\N
2137	357	67	present	\N	\N
2138	357	68	present	\N	\N
2139	357	69	present	\N	\N
2140	357	70	late	\N	\N
2141	357	71	present	\N	\N
2142	357	72	excused	\N	\N
2143	358	67	present	\N	\N
2144	358	68	present	\N	\N
2145	358	69	present	\N	\N
2146	358	70	present	\N	\N
2147	358	71	present	\N	\N
2148	358	72	present	\N	\N
2149	359	67	present	\N	\N
2150	359	68	present	\N	\N
2151	359	69	present	\N	\N
2152	359	70	late	\N	\N
2153	359	71	present	\N	\N
2154	359	72	absent	\N	\N
2155	360	67	present	\N	\N
2156	360	68	present	\N	\N
2157	360	69	present	\N	\N
2158	360	70	excused	\N	\N
2159	360	71	present	\N	\N
2160	360	72	present	\N	\N
2161	361	1	present	\N	\N
2162	361	2	absent	\N	\N
2163	361	3	present	\N	\N
2164	361	4	present	\N	\N
2165	361	5	present	\N	\N
2166	361	6	absent	\N	\N
2167	362	1	absent	\N	\N
2168	362	2	absent	\N	\N
2169	362	3	present	\N	\N
2170	362	4	late	\N	\N
2171	362	5	present	\N	\N
2172	362	6	present	\N	\N
2173	363	1	present	\N	\N
2174	363	2	absent	\N	\N
2175	363	3	absent	\N	\N
2176	363	4	absent	\N	\N
2177	363	5	present	\N	\N
2178	363	6	present	\N	\N
2179	364	1	present	\N	\N
2180	364	2	absent	\N	\N
2181	364	3	absent	\N	\N
2182	364	4	present	\N	\N
2183	364	5	present	\N	\N
2184	364	6	present	\N	\N
2185	365	1	present	\N	\N
2186	365	2	present	\N	\N
2187	365	3	present	\N	\N
2188	365	4	absent	\N	\N
2189	365	5	present	\N	\N
2190	365	6	present	\N	\N
2191	366	1	present	\N	\N
2192	366	2	absent	\N	\N
2193	366	3	excused	\N	\N
2194	366	4	present	\N	\N
2195	366	5	present	\N	\N
2196	366	6	present	\N	\N
2197	367	1	late	\N	\N
2198	367	2	absent	\N	\N
2199	367	3	absent	\N	\N
2200	367	4	present	\N	\N
2201	367	5	present	\N	\N
2202	367	6	late	\N	\N
2203	368	1	present	\N	\N
2204	368	2	present	\N	\N
2205	368	3	excused	\N	\N
2206	368	4	absent	\N	\N
2207	368	5	present	\N	\N
2208	368	6	present	\N	\N
2209	369	1	present	\N	\N
2210	369	2	late	\N	\N
2211	369	3	excused	\N	\N
2212	369	4	present	\N	\N
2213	369	5	present	\N	\N
2214	369	6	present	\N	\N
2215	370	1	late	\N	\N
2216	370	2	present	\N	\N
2217	370	3	absent	\N	\N
2218	370	4	present	\N	\N
2219	370	5	present	\N	\N
2220	370	6	present	\N	\N
2221	371	7	present	\N	\N
2222	371	8	absent	\N	\N
2223	371	9	present	\N	\N
2224	371	10	present	\N	\N
2225	371	11	present	\N	\N
2226	371	12	present	\N	\N
2227	372	7	present	\N	\N
2228	372	8	present	\N	\N
2229	372	9	present	\N	\N
2230	372	10	present	\N	\N
2231	372	11	present	\N	\N
2232	372	12	present	\N	\N
2233	373	7	present	\N	\N
2234	373	8	present	\N	\N
2235	373	9	present	\N	\N
2236	373	10	present	\N	\N
2237	373	11	present	\N	\N
2238	373	12	present	\N	\N
2239	374	7	present	\N	\N
2240	374	8	present	\N	\N
2241	374	9	present	\N	\N
2242	374	10	present	\N	\N
2243	374	11	present	\N	\N
2244	374	12	present	\N	\N
2245	375	7	present	\N	\N
2246	375	8	present	\N	\N
2247	375	9	present	\N	\N
2248	375	10	present	\N	\N
2249	375	11	present	\N	\N
2250	375	12	present	\N	\N
2251	376	7	late	\N	\N
2252	376	8	present	\N	\N
2253	376	9	present	\N	\N
2254	376	10	present	\N	\N
2255	376	11	present	\N	\N
2256	376	12	present	\N	\N
2257	377	7	present	\N	\N
2258	377	8	present	\N	\N
2259	377	9	present	\N	\N
2260	377	10	present	\N	\N
2261	377	11	present	\N	\N
2262	377	12	present	\N	\N
2263	378	7	present	\N	\N
2264	378	8	present	\N	\N
2265	378	9	present	\N	\N
2266	378	10	present	\N	\N
2267	378	11	present	\N	\N
2268	378	12	present	\N	\N
2269	379	7	present	\N	\N
2270	379	8	present	\N	\N
2271	379	9	present	\N	\N
2272	379	10	late	\N	\N
2273	379	11	present	\N	\N
2274	379	12	present	\N	\N
2275	380	7	present	\N	\N
2276	380	8	present	\N	\N
2277	380	9	present	\N	\N
2278	380	10	present	\N	\N
2279	380	11	present	\N	\N
2280	380	12	present	\N	\N
2281	381	13	present	\N	\N
2282	381	14	present	\N	\N
2283	381	15	present	\N	\N
2284	381	16	present	\N	\N
2285	381	17	present	\N	\N
2286	381	18	absent	\N	\N
2287	382	13	present	\N	\N
2288	382	14	present	\N	\N
2289	382	15	present	\N	\N
2290	382	16	late	\N	\N
2291	382	17	present	\N	\N
2292	382	18	present	\N	\N
2293	383	13	present	\N	\N
2294	383	14	present	\N	\N
2295	383	15	present	\N	\N
2296	383	16	absent	\N	\N
2297	383	17	present	\N	\N
2298	383	18	excused	\N	\N
2299	384	13	present	\N	\N
2300	384	14	present	\N	\N
2301	384	15	present	\N	\N
2302	384	16	present	\N	\N
2303	384	17	present	\N	\N
2304	384	18	present	\N	\N
2305	385	13	present	\N	\N
2306	385	14	present	\N	\N
2307	385	15	present	\N	\N
2308	385	16	present	\N	\N
2309	385	17	present	\N	\N
2310	385	18	present	\N	\N
2311	386	13	present	\N	\N
2312	386	14	late	\N	\N
2313	386	15	present	\N	\N
2314	386	16	excused	\N	\N
2315	386	17	present	\N	\N
2316	386	18	present	\N	\N
2317	387	13	present	\N	\N
2318	387	14	present	\N	\N
2319	387	15	present	\N	\N
2320	387	16	present	\N	\N
2321	387	17	present	\N	\N
2322	387	18	present	\N	\N
2323	388	13	present	\N	\N
2324	388	14	absent	\N	\N
2325	388	15	present	\N	\N
2326	388	16	absent	\N	\N
2327	388	17	present	\N	\N
2328	388	18	present	\N	\N
2329	389	13	present	\N	\N
2330	389	14	absent	\N	\N
2331	389	15	present	\N	\N
2332	389	16	absent	\N	\N
2333	389	17	present	\N	\N
2334	389	18	absent	\N	\N
2335	390	13	present	\N	\N
2336	390	14	present	\N	\N
2337	390	15	present	\N	\N
2338	390	16	absent	\N	\N
2339	390	17	present	\N	\N
2340	390	18	present	\N	\N
2341	391	19	present	\N	\N
2342	391	20	present	\N	\N
2343	391	21	present	\N	\N
2344	391	22	present	\N	\N
2345	391	23	present	\N	\N
2346	391	24	present	\N	\N
2347	392	19	present	\N	\N
2348	392	20	present	\N	\N
2349	392	21	present	\N	\N
2350	392	22	present	\N	\N
2351	392	23	present	\N	\N
2352	392	24	present	\N	\N
2353	393	19	present	\N	\N
2354	393	20	present	\N	\N
2355	393	21	present	\N	\N
2356	393	22	present	\N	\N
2357	393	23	present	\N	\N
2358	393	24	present	\N	\N
2359	394	19	present	\N	\N
2360	394	20	present	\N	\N
2361	394	21	present	\N	\N
2362	394	22	present	\N	\N
2363	394	23	present	\N	\N
2364	394	24	present	\N	\N
2365	395	19	present	\N	\N
2366	395	20	present	\N	\N
2367	395	21	present	\N	\N
2368	395	22	present	\N	\N
2369	395	23	present	\N	\N
2370	395	24	present	\N	\N
2371	396	19	present	\N	\N
2372	396	20	present	\N	\N
2373	396	21	present	\N	\N
2374	396	22	present	\N	\N
2375	396	23	present	\N	\N
2376	396	24	present	\N	\N
2377	397	19	present	\N	\N
2378	397	20	present	\N	\N
2379	397	21	present	\N	\N
2380	397	22	present	\N	\N
2381	397	23	present	\N	\N
2382	397	24	present	\N	\N
2383	398	19	present	\N	\N
2384	398	20	present	\N	\N
2385	398	21	present	\N	\N
2386	398	22	present	\N	\N
2387	398	23	absent	\N	\N
2388	398	24	present	\N	\N
2389	399	19	present	\N	\N
2390	399	20	present	\N	\N
2391	399	21	present	\N	\N
2392	399	22	present	\N	\N
2393	399	23	present	\N	\N
2394	399	24	present	\N	\N
2395	400	19	present	\N	\N
2396	400	20	present	\N	\N
2397	400	21	present	\N	\N
2398	400	22	present	\N	\N
2399	400	23	present	\N	\N
2400	400	24	present	\N	\N
2401	401	25	present	\N	\N
2402	401	26	present	\N	\N
2403	401	27	present	\N	\N
2404	401	28	present	\N	\N
2405	401	29	excused	\N	\N
2406	401	30	present	\N	\N
2407	402	25	present	\N	\N
2408	402	26	present	\N	\N
2409	402	27	present	\N	\N
2410	402	28	present	\N	\N
2411	402	29	present	\N	\N
2412	402	30	absent	\N	\N
2413	403	25	late	\N	\N
2414	403	26	present	\N	\N
2415	403	27	present	\N	\N
2416	403	28	present	\N	\N
2417	403	29	present	\N	\N
2418	403	30	absent	\N	\N
2419	404	25	present	\N	\N
2420	404	26	present	\N	\N
2421	404	27	present	\N	\N
2422	404	28	present	\N	\N
2423	404	29	late	\N	\N
2424	404	30	excused	\N	\N
2425	405	25	present	\N	\N
2426	405	26	present	\N	\N
2427	405	27	present	\N	\N
2428	405	28	present	\N	\N
2429	405	29	present	\N	\N
2430	405	30	present	\N	\N
2431	406	25	present	\N	\N
2432	406	26	late	\N	\N
2433	406	27	present	\N	\N
2434	406	28	present	\N	\N
2435	406	29	present	\N	\N
2436	406	30	present	\N	\N
2437	407	25	present	\N	\N
2438	407	26	present	\N	\N
2439	407	27	present	\N	\N
2440	407	28	present	\N	\N
2441	407	29	present	\N	\N
2442	407	30	late	\N	\N
2443	408	25	present	\N	\N
2444	408	26	present	\N	\N
2445	408	27	present	\N	\N
2446	408	28	present	\N	\N
2447	408	29	present	\N	\N
2448	408	30	present	\N	\N
2449	409	25	present	\N	\N
2450	409	26	absent	\N	\N
2451	409	27	present	\N	\N
2452	409	28	present	\N	\N
2453	409	29	absent	\N	\N
2454	409	30	present	\N	\N
2455	410	25	present	\N	\N
2456	410	26	present	\N	\N
2457	410	27	present	\N	\N
2458	410	28	present	\N	\N
2459	410	29	absent	\N	\N
2460	410	30	present	\N	\N
2461	411	31	present	\N	\N
2462	411	32	present	\N	\N
2463	411	33	present	\N	\N
2464	411	34	present	\N	\N
2465	411	35	present	\N	\N
2466	411	36	present	\N	\N
2467	412	31	present	\N	\N
2468	412	32	present	\N	\N
2469	412	33	absent	\N	\N
2470	412	34	present	\N	\N
2471	412	35	absent	\N	\N
2472	412	36	present	\N	\N
2473	413	31	present	\N	\N
2474	413	32	present	\N	\N
2475	413	33	absent	\N	\N
2476	413	34	present	\N	\N
2477	413	35	absent	\N	\N
2478	413	36	present	\N	\N
2479	414	31	present	\N	\N
2480	414	32	present	\N	\N
2481	414	33	present	\N	\N
2482	414	34	present	\N	\N
2483	414	35	present	\N	\N
2484	414	36	present	\N	\N
2485	415	31	present	\N	\N
2486	415	32	present	\N	\N
2487	415	33	present	\N	\N
2488	415	34	absent	\N	\N
2489	415	35	present	\N	\N
2490	415	36	present	\N	\N
2491	416	31	present	\N	\N
2492	416	32	present	\N	\N
2493	416	33	present	\N	\N
2494	416	34	present	\N	\N
2495	416	35	present	\N	\N
2496	416	36	present	\N	\N
2497	417	31	excused	\N	\N
2498	417	32	present	\N	\N
2499	417	33	present	\N	\N
2500	417	34	present	\N	\N
2501	417	35	present	\N	\N
2502	417	36	present	\N	\N
2503	418	31	present	\N	\N
2504	418	32	present	\N	\N
2505	418	33	present	\N	\N
2506	418	34	present	\N	\N
2507	418	35	present	\N	\N
2508	418	36	absent	\N	\N
2509	419	31	late	\N	\N
2510	419	32	present	\N	\N
2511	419	33	present	\N	\N
2512	419	34	present	\N	\N
2513	419	35	present	\N	\N
2514	419	36	present	\N	\N
2515	420	31	present	\N	\N
2516	420	32	present	\N	\N
2517	420	33	present	\N	\N
2518	420	34	present	\N	\N
2519	420	35	present	\N	\N
2520	420	36	present	\N	\N
2521	421	37	present	\N	\N
2522	421	38	present	\N	\N
2523	421	39	present	\N	\N
2524	421	40	excused	\N	\N
2525	421	41	present	\N	\N
2526	421	42	present	\N	\N
2527	422	37	present	\N	\N
2528	422	38	present	\N	\N
2529	422	39	present	\N	\N
2530	422	40	present	\N	\N
2531	422	41	present	\N	\N
2532	422	42	present	\N	\N
2533	423	37	present	\N	\N
2534	423	38	present	\N	\N
2535	423	39	present	\N	\N
2536	423	40	present	\N	\N
2537	423	41	present	\N	\N
2538	423	42	present	\N	\N
2539	424	37	present	\N	\N
2540	424	38	present	\N	\N
2541	424	39	present	\N	\N
2542	424	40	present	\N	\N
2543	424	41	present	\N	\N
2544	424	42	present	\N	\N
2545	425	37	absent	\N	\N
2546	425	38	present	\N	\N
2547	425	39	present	\N	\N
2548	425	40	present	\N	\N
2549	425	41	present	\N	\N
2550	425	42	present	\N	\N
2551	426	37	present	\N	\N
2552	426	38	late	\N	\N
2553	426	39	absent	\N	\N
2554	426	40	present	\N	\N
2555	426	41	present	\N	\N
2556	426	42	absent	\N	\N
2557	427	37	present	\N	\N
2558	427	38	present	\N	\N
2559	427	39	present	\N	\N
2560	427	40	present	\N	\N
2561	427	41	present	\N	\N
2562	427	42	present	\N	\N
2563	428	37	present	\N	\N
2564	428	38	excused	\N	\N
2565	428	39	present	\N	\N
2566	428	40	present	\N	\N
2567	428	41	absent	\N	\N
2568	428	42	present	\N	\N
2569	429	37	present	\N	\N
2570	429	38	present	\N	\N
2571	429	39	present	\N	\N
2572	429	40	present	\N	\N
2573	429	41	present	\N	\N
2574	429	42	present	\N	\N
2575	430	37	present	\N	\N
2576	430	38	present	\N	\N
2577	430	39	present	\N	\N
2578	430	40	present	\N	\N
2579	430	41	present	\N	\N
2580	430	42	present	\N	\N
2581	431	43	present	\N	\N
2582	431	44	present	\N	\N
2583	431	45	present	\N	\N
2584	431	46	excused	\N	\N
2585	431	47	present	\N	\N
2586	431	48	present	\N	\N
2587	432	43	present	\N	\N
2588	432	44	present	\N	\N
2589	432	45	present	\N	\N
2590	432	46	present	\N	\N
2591	432	47	present	\N	\N
2592	432	48	absent	\N	\N
2593	433	43	present	\N	\N
2594	433	44	present	\N	\N
2595	433	45	present	\N	\N
2596	433	46	present	\N	\N
2597	433	47	absent	\N	\N
2598	433	48	present	\N	\N
2599	434	43	present	\N	\N
2600	434	44	present	\N	\N
2601	434	45	present	\N	\N
2602	434	46	present	\N	\N
2603	434	47	present	\N	\N
2604	434	48	excused	\N	\N
2605	435	43	present	\N	\N
2606	435	44	present	\N	\N
2607	435	45	present	\N	\N
2608	435	46	present	\N	\N
2609	435	47	present	\N	\N
2610	435	48	present	\N	\N
2611	436	43	present	\N	\N
2612	436	44	present	\N	\N
2613	436	45	present	\N	\N
2614	436	46	present	\N	\N
2615	436	47	present	\N	\N
2616	436	48	absent	\N	\N
2617	437	43	present	\N	\N
2618	437	44	present	\N	\N
2619	437	45	present	\N	\N
2620	437	46	excused	\N	\N
2621	437	47	present	\N	\N
2622	437	48	present	\N	\N
2623	438	43	present	\N	\N
2624	438	44	present	\N	\N
2625	438	45	present	\N	\N
2626	438	46	present	\N	\N
2627	438	47	late	\N	\N
2628	438	48	present	\N	\N
2629	439	43	present	\N	\N
2630	439	44	present	\N	\N
2631	439	45	present	\N	\N
2632	439	46	absent	\N	\N
2633	439	47	present	\N	\N
2634	439	48	present	\N	\N
2635	440	43	present	\N	\N
2636	440	44	present	\N	\N
2637	440	45	present	\N	\N
2638	440	46	present	\N	\N
2639	440	47	present	\N	\N
2640	440	48	excused	\N	\N
2641	441	49	present	\N	\N
2642	441	50	present	\N	\N
2643	441	51	present	\N	\N
2644	441	52	present	\N	\N
2645	441	53	absent	\N	\N
2646	441	54	present	\N	\N
2647	442	49	late	\N	\N
2648	442	50	present	\N	\N
2649	442	51	present	\N	\N
2650	442	52	present	\N	\N
2651	442	53	absent	\N	\N
2652	442	54	present	\N	\N
2653	443	49	present	\N	\N
2654	443	50	present	\N	\N
2655	443	51	present	\N	\N
2656	443	52	present	\N	\N
2657	443	53	excused	\N	\N
2658	443	54	present	\N	\N
2659	444	49	absent	\N	\N
2660	444	50	present	\N	\N
2661	444	51	present	\N	\N
2662	444	52	present	\N	\N
2663	444	53	present	\N	\N
2664	444	54	present	\N	\N
2665	445	49	present	\N	\N
2666	445	50	present	\N	\N
2667	445	51	present	\N	\N
2668	445	52	present	\N	\N
2669	445	53	excused	\N	\N
2670	445	54	late	\N	\N
2671	446	49	present	\N	\N
2672	446	50	present	\N	\N
2673	446	51	present	\N	\N
2674	446	52	present	\N	\N
2675	446	53	present	\N	\N
2676	446	54	present	\N	\N
2677	447	49	present	\N	\N
2678	447	50	present	\N	\N
2679	447	51	present	\N	\N
2680	447	52	present	\N	\N
2681	447	53	excused	\N	\N
2682	447	54	present	\N	\N
2683	448	49	present	\N	\N
2684	448	50	present	\N	\N
2685	448	51	present	\N	\N
2686	448	52	present	\N	\N
2687	448	53	present	\N	\N
2688	448	54	present	\N	\N
2689	449	49	absent	\N	\N
2690	449	50	excused	\N	\N
2691	449	51	present	\N	\N
2692	449	52	present	\N	\N
2693	449	53	present	\N	\N
2694	449	54	present	\N	\N
2695	450	49	present	\N	\N
2696	450	50	present	\N	\N
2697	450	51	present	\N	\N
2698	450	52	present	\N	\N
2699	450	53	absent	\N	\N
2700	450	54	present	\N	\N
2701	451	55	absent	\N	\N
2702	451	56	present	\N	\N
2703	451	57	late	\N	\N
2704	451	58	present	\N	\N
2705	451	59	present	\N	\N
2706	451	60	present	\N	\N
2707	452	55	present	\N	\N
2708	452	56	present	\N	\N
2709	452	57	present	\N	\N
2710	452	58	absent	\N	\N
2711	452	59	present	\N	\N
2712	452	60	late	\N	\N
2713	453	55	present	\N	\N
2714	453	56	present	\N	\N
2715	453	57	late	\N	\N
2716	453	58	late	\N	\N
2717	453	59	present	\N	\N
2718	453	60	absent	\N	\N
2719	454	55	present	\N	\N
2720	454	56	present	\N	\N
2721	454	57	present	\N	\N
2722	454	58	present	\N	\N
2723	454	59	present	\N	\N
2724	454	60	present	\N	\N
2725	455	55	present	\N	\N
2726	455	56	present	\N	\N
2727	455	57	present	\N	\N
2728	455	58	present	\N	\N
2729	455	59	present	\N	\N
2730	455	60	present	\N	\N
2731	456	55	absent	\N	\N
2732	456	56	present	\N	\N
2733	456	57	present	\N	\N
2734	456	58	present	\N	\N
2735	456	59	present	\N	\N
2736	456	60	present	\N	\N
2737	457	55	present	\N	\N
2738	457	56	present	\N	\N
2739	457	57	excused	\N	\N
2740	457	58	absent	\N	\N
2741	457	59	present	\N	\N
2742	457	60	present	\N	\N
2743	458	55	absent	\N	\N
2744	458	56	present	\N	\N
2745	458	57	absent	\N	\N
2746	458	58	present	\N	\N
2747	458	59	present	\N	\N
2748	458	60	excused	\N	\N
2749	459	55	present	\N	\N
2750	459	56	present	\N	\N
2751	459	57	present	\N	\N
2752	459	58	present	\N	\N
2753	459	59	present	\N	\N
2754	459	60	present	\N	\N
2755	460	55	present	\N	\N
2756	460	56	present	\N	\N
2757	460	57	excused	\N	\N
2758	460	58	present	\N	\N
2759	460	59	present	\N	\N
2760	460	60	excused	\N	\N
2761	461	61	present	\N	\N
2762	461	62	present	\N	\N
2763	461	63	late	\N	\N
2764	461	64	present	\N	\N
2765	461	65	present	\N	\N
2766	461	66	present	\N	\N
2767	462	61	present	\N	\N
2768	462	62	present	\N	\N
2769	462	63	present	\N	\N
2770	462	64	present	\N	\N
2771	462	65	present	\N	\N
2772	462	66	absent	\N	\N
2773	463	61	present	\N	\N
2774	463	62	present	\N	\N
2775	463	63	present	\N	\N
2776	463	64	present	\N	\N
2777	463	65	present	\N	\N
2778	463	66	present	\N	\N
2779	464	61	present	\N	\N
2780	464	62	present	\N	\N
2781	464	63	present	\N	\N
2782	464	64	present	\N	\N
2783	464	65	present	\N	\N
2784	464	66	present	\N	\N
2785	465	61	present	\N	\N
2786	465	62	present	\N	\N
2787	465	63	present	\N	\N
2788	465	64	present	\N	\N
2789	465	65	present	\N	\N
2790	465	66	present	\N	\N
2791	466	61	present	\N	\N
2792	466	62	present	\N	\N
2793	466	63	present	\N	\N
2794	466	64	absent	\N	\N
2795	466	65	present	\N	\N
2796	466	66	present	\N	\N
2797	467	61	present	\N	\N
2798	467	62	present	\N	\N
2799	467	63	present	\N	\N
2800	467	64	present	\N	\N
2801	467	65	present	\N	\N
2802	467	66	present	\N	\N
2803	468	61	present	\N	\N
2804	468	62	excused	\N	\N
2805	468	63	present	\N	\N
2806	468	64	present	\N	\N
2807	468	65	present	\N	\N
2808	468	66	present	\N	\N
2809	469	61	present	\N	\N
2810	469	62	present	\N	\N
2811	469	63	present	\N	\N
2812	469	64	present	\N	\N
2813	469	65	present	\N	\N
2814	469	66	present	\N	\N
2815	470	61	present	\N	\N
2816	470	62	present	\N	\N
2817	470	63	present	\N	\N
2818	470	64	present	\N	\N
2819	470	65	present	\N	\N
2820	470	66	present	\N	\N
2821	471	67	present	\N	\N
2822	471	68	present	\N	\N
2823	471	69	present	\N	\N
2824	471	70	present	\N	\N
2825	471	71	late	\N	\N
2826	471	72	present	\N	\N
2827	472	67	present	\N	\N
2828	472	68	absent	\N	\N
2829	472	69	present	\N	\N
2830	472	70	absent	\N	\N
2831	472	71	present	\N	\N
2832	472	72	present	\N	\N
2833	473	67	present	\N	\N
2834	473	68	present	\N	\N
2835	473	69	present	\N	\N
2836	473	70	present	\N	\N
2837	473	71	present	\N	\N
2838	473	72	absent	\N	\N
2839	474	67	present	\N	\N
2840	474	68	present	\N	\N
2841	474	69	present	\N	\N
2842	474	70	present	\N	\N
2843	474	71	present	\N	\N
2844	474	72	absent	\N	\N
2845	475	67	present	\N	\N
2846	475	68	excused	\N	\N
2847	475	69	present	\N	\N
2848	475	70	present	\N	\N
2849	475	71	present	\N	\N
2850	475	72	absent	\N	\N
2851	476	67	present	\N	\N
2852	476	68	present	\N	\N
2853	476	69	present	\N	\N
2854	476	70	absent	\N	\N
2855	476	71	present	\N	\N
2856	476	72	absent	\N	\N
2857	477	67	present	\N	\N
2858	477	68	present	\N	\N
2859	477	69	present	\N	\N
2860	477	70	late	\N	\N
2861	477	71	present	\N	\N
2862	477	72	absent	\N	\N
2863	478	67	present	\N	\N
2864	478	68	present	\N	\N
2865	478	69	present	\N	\N
2866	478	70	excused	\N	\N
2867	478	71	present	\N	\N
2868	478	72	late	\N	\N
2869	479	67	present	\N	\N
2870	479	68	present	\N	\N
2871	479	69	present	\N	\N
2872	479	70	present	\N	\N
2873	479	71	present	\N	\N
2874	479	72	absent	\N	\N
2875	480	67	present	\N	\N
2876	480	68	present	\N	\N
2877	480	69	present	\N	\N
2878	480	70	absent	\N	\N
2879	480	71	present	\N	\N
2880	480	72	absent	\N	\N
\.


--
-- Data for Name: audit_logs; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.audit_logs (audit_id, user_id, db_user, table_name, operation, record_id, old_data, new_data, created_at) FROM stdin;
960	\N	su_admin	users	UPDATE	1	{"email": "admin@smart.edu", "login": "admin", "role_id": 1, "user_id": 1, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": null, "reset_expires": null}	{"email": "admin@smart.edu", "login": "admin", "role_id": 1, "user_id": 1, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": "2026-12-14T21:56:47.334+05:00", "reset_expires": null}	2026-12-14 21:56:47.334+05
961	\N	su_admin	users	UPDATE	2	{"email": "teacher01@smart.edu", "login": "teacher01", "role_id": 2, "user_id": 2, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": null, "reset_expires": null}	{"email": "teacher01@smart.edu", "login": "teacher01", "role_id": 2, "user_id": 2, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": "2026-12-14T21:56:50.831712+05:00", "reset_expires": null}	2026-12-14 21:56:50.831712+05
962	\N	su_admin	users	UPDATE	16	{"email": "student001@smart.edu", "login": "student001", "role_id": 3, "user_id": 16, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": null, "reset_expires": null}	{"email": "student001@smart.edu", "login": "student001", "role_id": 3, "user_id": 16, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": "2026-12-14T21:56:51.785356+05:00", "reset_expires": null}	2026-12-14 21:56:51.785356+05
963	\N	su_admin	users	UPDATE	1	{"email": "admin@smart.edu", "login": "admin", "role_id": 1, "user_id": 1, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": "2026-12-14T21:56:47.334+05:00", "reset_expires": null}	{"email": "admin@smart.edu", "login": "admin", "role_id": 1, "user_id": 1, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": "2026-12-14T21:57:10.838923+05:00", "reset_expires": null}	2026-12-14 21:57:10.838923+05
964	\N	su_admin	users	UPDATE	2	{"email": "teacher01@smart.edu", "login": "teacher01", "role_id": 2, "user_id": 2, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": "2026-12-14T21:56:50.831712+05:00", "reset_expires": null}	{"email": "teacher01@smart.edu", "login": "teacher01", "role_id": 2, "user_id": 2, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": "2026-12-14T21:57:14.38346+05:00", "reset_expires": null}	2026-12-14 21:57:14.38346+05
965	\N	su_admin	users	UPDATE	16	{"email": "student001@smart.edu", "login": "student001", "role_id": 3, "user_id": 16, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": "2026-12-14T21:56:51.785356+05:00", "reset_expires": null}	{"email": "student001@smart.edu", "login": "student001", "role_id": 3, "user_id": 16, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": "2026-12-14T21:57:15.382092+05:00", "reset_expires": null}	2026-12-14 21:57:15.382092+05
966	\N	su_admin	users	UPDATE	1	{"email": "admin@smart.edu", "login": "admin", "role_id": 1, "user_id": 1, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": "2026-12-14T21:57:10.838923+05:00", "reset_expires": null}	{"email": "admin@smart.edu", "login": "admin", "role_id": 1, "user_id": 1, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": "2026-12-14T21:57:27.651036+05:00", "reset_expires": null}	2026-12-14 21:57:27.651036+05
967	\N	su_admin	users	UPDATE	2	{"email": "teacher01@smart.edu", "login": "teacher01", "role_id": 2, "user_id": 2, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": "2026-12-14T21:57:14.38346+05:00", "reset_expires": null}	{"email": "teacher01@smart.edu", "login": "teacher01", "role_id": 2, "user_id": 2, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": "2026-12-14T21:57:31.131901+05:00", "reset_expires": null}	2026-12-14 21:57:31.131901+05
968	\N	su_admin	users	UPDATE	16	{"email": "student001@smart.edu", "login": "student001", "role_id": 3, "user_id": 16, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": "2026-12-14T21:57:15.382092+05:00", "reset_expires": null}	{"email": "student001@smart.edu", "login": "student001", "role_id": 3, "user_id": 16, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": "2026-12-14T21:57:32.135744+05:00", "reset_expires": null}	2026-12-14 21:57:32.135744+05
969	\N	su_admin	users	UPDATE	1	{"email": "admin@smart.edu", "login": "admin", "role_id": 1, "user_id": 1, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": "2026-12-14T21:57:27.651036+05:00", "reset_expires": null}	{"email": "admin@smart.edu", "login": "admin", "role_id": 1, "user_id": 1, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": "2026-12-14T21:58:36.68003+05:00", "reset_expires": null}	2026-12-14 21:58:36.68003+05
970	\N	su_admin	users	UPDATE	2	{"email": "teacher01@smart.edu", "login": "teacher01", "role_id": 2, "user_id": 2, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": "2026-12-14T21:57:31.131901+05:00", "reset_expires": null}	{"email": "teacher01@smart.edu", "login": "teacher01", "role_id": 2, "user_id": 2, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": "2026-12-14T21:58:40.813347+05:00", "reset_expires": null}	2026-12-14 21:58:40.813347+05
971	\N	su_admin	users	UPDATE	16	{"email": "student001@smart.edu", "login": "student001", "role_id": 3, "user_id": 16, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": "2026-12-14T21:57:32.135744+05:00", "reset_expires": null}	{"email": "student001@smart.edu", "login": "student001", "role_id": 3, "user_id": 16, "created_at": "2026-12-14T21:56:30.882178+05:00", "is_blocked": false, "is_approved": true, "failed_logins": 0, "last_login_at": "2026-12-14T21:58:41.840185+05:00", "reset_expires": null}	2026-12-14 21:58:41.840185+05
\.


--
-- Data for Name: classrooms; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.classrooms (room_id, number, building, capacity) FROM stdin;
1	101	Главный корпус	20
2	104	Главный корпус	40
3	107	Главный корпус	30
4	110	Главный корпус	25
5	113	Главный корпус	40
6	116	Главный корпус	30
7	119	Корпус Б	30
8	122	Корпус Б	30
9	125	Корпус Б	40
10	128	Корпус Б	60
\.


--
-- Data for Name: curriculum; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.curriculum (specialty_id, subject_id, semester) FROM stdin;
1	1	1
1	2	2
1	10	1
1	14	2
1	3	1
2	1	1
2	2	2
2	12	1
2	14	2
2	6	1
3	1	1
3	2	2
3	4	1
3	10	2
3	13	1
4	1	1
4	2	2
4	14	1
4	5	2
4	11	1
5	1	1
5	2	2
5	13	1
5	5	2
5	14	1
6	1	1
6	2	2
6	9	1
6	8	2
6	5	1
7	1	1
7	2	2
7	10	1
7	14	2
7	6	1
8	1	1
8	2	2
8	10	1
8	11	2
8	7	1
9	1	1
9	2	2
9	11	1
9	9	2
9	6	1
10	1	1
10	2	2
10	14	1
10	11	2
10	7	1
11	1	1
11	2	2
11	5	1
11	8	2
11	3	1
12	1	1
12	2	2
12	12	1
12	13	2
12	4	1
\.


--
-- Data for Name: deleted_archive; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.deleted_archive (archive_id, table_name, record_id, data, deleted_by, deleted_at, restored_at) FROM stdin;
\.


--
-- Data for Name: enrollments; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.enrollments (enrollment_id, student_id, subject_id, status, enrolled_at) FROM stdin;
1	1	1	active	2026-12-14
2	1	2	active	2026-12-14
3	1	10	active	2026-12-14
4	1	14	active	2026-12-14
5	1	3	active	2026-12-14
6	2	1	active	2026-12-14
7	2	2	active	2026-12-14
8	2	10	active	2026-12-14
9	2	14	active	2026-12-14
10	2	3	active	2026-12-14
11	3	1	active	2026-12-14
12	3	2	active	2026-12-14
13	3	10	active	2026-12-14
14	3	14	active	2026-12-14
15	3	3	active	2026-12-14
16	4	1	active	2026-12-14
17	4	2	active	2026-12-14
18	4	10	active	2026-12-14
19	4	14	active	2026-12-14
20	4	3	active	2026-12-14
21	5	1	active	2026-12-14
22	5	2	active	2026-12-14
23	5	10	active	2026-12-14
24	5	14	active	2026-12-14
25	5	3	active	2026-12-14
26	6	1	active	2026-12-14
27	6	2	active	2026-12-14
28	6	10	active	2026-12-14
29	6	14	active	2026-12-14
30	6	3	active	2026-12-14
31	7	1	active	2026-12-14
32	7	2	active	2026-12-14
33	7	12	active	2026-12-14
34	7	14	active	2026-12-14
35	7	6	active	2026-12-14
36	8	1	active	2026-12-14
37	8	2	active	2026-12-14
38	8	12	active	2026-12-14
39	8	14	active	2026-12-14
40	8	6	active	2026-12-14
41	9	1	active	2026-12-14
42	9	2	active	2026-12-14
43	9	12	active	2026-12-14
44	9	14	active	2026-12-14
45	9	6	active	2026-12-14
46	10	1	active	2026-12-14
47	10	2	active	2026-12-14
48	10	12	active	2026-12-14
49	10	14	active	2026-12-14
50	10	6	active	2026-12-14
51	11	1	active	2026-12-14
52	11	2	active	2026-12-14
53	11	12	active	2026-12-14
54	11	14	active	2026-12-14
55	11	6	active	2026-12-14
56	12	1	active	2026-12-14
57	12	2	active	2026-12-14
58	12	12	active	2026-12-14
59	12	14	active	2026-12-14
60	12	6	active	2026-12-14
61	13	1	active	2026-12-14
62	13	2	active	2026-12-14
63	13	4	active	2026-12-14
64	13	10	active	2026-12-14
65	13	13	active	2026-12-14
66	14	1	active	2026-12-14
67	14	2	active	2026-12-14
68	14	4	active	2026-12-14
69	14	10	active	2026-12-14
70	14	13	active	2026-12-14
71	15	1	active	2026-12-14
72	15	2	active	2026-12-14
73	15	4	active	2026-12-14
74	15	10	active	2026-12-14
75	15	13	active	2026-12-14
76	16	1	active	2026-12-14
77	16	2	active	2026-12-14
78	16	4	active	2026-12-14
79	16	10	active	2026-12-14
80	16	13	active	2026-12-14
81	17	1	active	2026-12-14
82	17	2	active	2026-12-14
83	17	4	active	2026-12-14
84	17	10	active	2026-12-14
85	17	13	active	2026-12-14
86	18	1	active	2026-12-14
87	18	2	active	2026-12-14
88	18	4	active	2026-12-14
89	18	10	active	2026-12-14
90	18	13	active	2026-12-14
91	19	1	active	2026-12-14
92	19	2	active	2026-12-14
93	19	14	active	2026-12-14
94	19	5	active	2026-12-14
95	19	11	active	2026-12-14
96	20	1	active	2026-12-14
97	20	2	active	2026-12-14
98	20	14	active	2026-12-14
99	20	5	active	2026-12-14
100	20	11	active	2026-12-14
101	21	1	active	2026-12-14
102	21	2	active	2026-12-14
103	21	14	active	2026-12-14
104	21	5	active	2026-12-14
105	21	11	active	2026-12-14
106	22	1	active	2026-12-14
107	22	2	active	2026-12-14
108	22	14	active	2026-12-14
109	22	5	active	2026-12-14
110	22	11	active	2026-12-14
111	23	1	active	2026-12-14
112	23	2	active	2026-12-14
113	23	14	active	2026-12-14
114	23	5	active	2026-12-14
115	23	11	active	2026-12-14
116	24	1	active	2026-12-14
117	24	2	active	2026-12-14
118	24	14	active	2026-12-14
119	24	5	active	2026-12-14
120	24	11	active	2026-12-14
121	25	1	active	2026-12-14
122	25	2	active	2026-12-14
123	25	13	active	2026-12-14
124	25	5	active	2026-12-14
125	25	14	active	2026-12-14
126	26	1	active	2026-12-14
127	26	2	active	2026-12-14
128	26	13	active	2026-12-14
129	26	5	active	2026-12-14
130	26	14	active	2026-12-14
131	27	1	active	2026-12-14
132	27	2	active	2026-12-14
133	27	13	active	2026-12-14
134	27	5	active	2026-12-14
135	27	14	active	2026-12-14
136	28	1	active	2026-12-14
137	28	2	active	2026-12-14
138	28	13	active	2026-12-14
139	28	5	active	2026-12-14
140	28	14	active	2026-12-14
141	29	1	active	2026-12-14
142	29	2	active	2026-12-14
143	29	13	active	2026-12-14
144	29	5	active	2026-12-14
145	29	14	active	2026-12-14
146	30	1	active	2026-12-14
147	30	2	active	2026-12-14
148	30	13	active	2026-12-14
149	30	5	active	2026-12-14
150	30	14	active	2026-12-14
151	31	1	active	2026-12-14
152	31	2	active	2026-12-14
153	31	9	active	2026-12-14
154	31	8	active	2026-12-14
155	31	5	active	2026-12-14
156	32	1	active	2026-12-14
157	32	2	active	2026-12-14
158	32	9	active	2026-12-14
159	32	8	active	2026-12-14
160	32	5	active	2026-12-14
161	33	1	active	2026-12-14
162	33	2	active	2026-12-14
163	33	9	active	2026-12-14
164	33	8	active	2026-12-14
165	33	5	active	2026-12-14
166	34	1	active	2026-12-14
167	34	2	active	2026-12-14
168	34	9	active	2026-12-14
169	34	8	active	2026-12-14
170	34	5	active	2026-12-14
171	35	1	active	2026-12-14
172	35	2	active	2026-12-14
173	35	9	active	2026-12-14
174	35	8	active	2026-12-14
175	35	5	active	2026-12-14
176	36	1	active	2026-12-14
177	36	2	active	2026-12-14
178	36	9	active	2026-12-14
179	36	8	active	2026-12-14
180	36	5	active	2026-12-14
181	37	1	active	2026-12-14
182	37	2	active	2026-12-14
183	37	10	active	2026-12-14
184	37	14	active	2026-12-14
185	37	6	active	2026-12-14
186	38	1	active	2026-12-14
187	38	2	active	2026-12-14
188	38	10	active	2026-12-14
189	38	14	active	2026-12-14
190	38	6	active	2026-12-14
191	39	1	active	2026-12-14
192	39	2	active	2026-12-14
193	39	10	active	2026-12-14
194	39	14	active	2026-12-14
195	39	6	active	2026-12-14
196	40	1	active	2026-12-14
197	40	2	active	2026-12-14
198	40	10	active	2026-12-14
199	40	14	active	2026-12-14
200	40	6	active	2026-12-14
201	41	1	active	2026-12-14
202	41	2	active	2026-12-14
203	41	10	active	2026-12-14
204	41	14	active	2026-12-14
205	41	6	active	2026-12-14
206	42	1	active	2026-12-14
207	42	2	active	2026-12-14
208	42	10	active	2026-12-14
209	42	14	active	2026-12-14
210	42	6	active	2026-12-14
211	43	1	active	2026-12-14
212	43	2	active	2026-12-14
213	43	10	active	2026-12-14
214	43	11	active	2026-12-14
215	43	7	active	2026-12-14
216	44	1	active	2026-12-14
217	44	2	active	2026-12-14
218	44	10	active	2026-12-14
219	44	11	active	2026-12-14
220	44	7	active	2026-12-14
221	45	1	active	2026-12-14
222	45	2	active	2026-12-14
223	45	10	active	2026-12-14
224	45	11	active	2026-12-14
225	45	7	active	2026-12-14
226	46	1	active	2026-12-14
227	46	2	active	2026-12-14
228	46	10	active	2026-12-14
229	46	11	active	2026-12-14
230	46	7	active	2026-12-14
231	47	1	active	2026-12-14
232	47	2	active	2026-12-14
233	47	10	active	2026-12-14
234	47	11	active	2026-12-14
235	47	7	active	2026-12-14
236	48	1	active	2026-12-14
237	48	2	active	2026-12-14
238	48	10	active	2026-12-14
239	48	11	active	2026-12-14
240	48	7	active	2026-12-14
241	49	1	active	2026-12-14
242	49	2	active	2026-12-14
243	49	11	active	2026-12-14
244	49	9	active	2026-12-14
245	49	6	active	2026-12-14
246	50	1	active	2026-12-14
247	50	2	active	2026-12-14
248	50	11	active	2026-12-14
249	50	9	active	2026-12-14
250	50	6	active	2026-12-14
251	51	1	active	2026-12-14
252	51	2	active	2026-12-14
253	51	11	active	2026-12-14
254	51	9	active	2026-12-14
255	51	6	active	2026-12-14
256	52	1	active	2026-12-14
257	52	2	active	2026-12-14
258	52	11	active	2026-12-14
259	52	9	active	2026-12-14
260	52	6	active	2026-12-14
261	53	1	active	2026-12-14
262	53	2	active	2026-12-14
263	53	11	active	2026-12-14
264	53	9	active	2026-12-14
265	53	6	active	2026-12-14
266	54	1	active	2026-12-14
267	54	2	active	2026-12-14
268	54	11	active	2026-12-14
269	54	9	active	2026-12-14
270	54	6	active	2026-12-14
271	55	1	active	2026-12-14
272	55	2	active	2026-12-14
273	55	14	active	2026-12-14
274	55	11	active	2026-12-14
275	55	7	active	2026-12-14
276	56	1	active	2026-12-14
277	56	2	active	2026-12-14
278	56	14	active	2026-12-14
279	56	11	active	2026-12-14
280	56	7	active	2026-12-14
281	57	1	active	2026-12-14
282	57	2	active	2026-12-14
283	57	14	active	2026-12-14
284	57	11	active	2026-12-14
285	57	7	active	2026-12-14
286	58	1	active	2026-12-14
287	58	2	active	2026-12-14
288	58	14	active	2026-12-14
289	58	11	active	2026-12-14
290	58	7	active	2026-12-14
291	59	1	active	2026-12-14
292	59	2	active	2026-12-14
293	59	14	active	2026-12-14
294	59	11	active	2026-12-14
295	59	7	active	2026-12-14
296	60	1	active	2026-12-14
297	60	2	active	2026-12-14
298	60	14	active	2026-12-14
299	60	11	active	2026-12-14
300	60	7	active	2026-12-14
301	61	1	active	2026-12-14
302	61	2	active	2026-12-14
303	61	5	active	2026-12-14
304	61	8	active	2026-12-14
305	61	3	active	2026-12-14
306	62	1	active	2026-12-14
307	62	2	active	2026-12-14
308	62	5	active	2026-12-14
309	62	8	active	2026-12-14
310	62	3	active	2026-12-14
311	63	1	active	2026-12-14
312	63	2	active	2026-12-14
313	63	5	active	2026-12-14
314	63	8	active	2026-12-14
315	63	3	active	2026-12-14
316	64	1	active	2026-12-14
317	64	2	active	2026-12-14
318	64	5	active	2026-12-14
319	64	8	active	2026-12-14
320	64	3	active	2026-12-14
321	65	1	active	2026-12-14
322	65	2	active	2026-12-14
323	65	5	active	2026-12-14
324	65	8	active	2026-12-14
325	65	3	active	2026-12-14
326	66	1	active	2026-12-14
327	66	2	active	2026-12-14
328	66	5	active	2026-12-14
329	66	8	active	2026-12-14
330	66	3	active	2026-12-14
331	67	1	active	2026-12-14
332	67	2	active	2026-12-14
333	67	12	active	2026-12-14
334	67	13	active	2026-12-14
335	67	4	active	2026-12-14
336	68	1	active	2026-12-14
337	68	2	active	2026-12-14
338	68	12	active	2026-12-14
339	68	13	active	2026-12-14
340	68	4	active	2026-12-14
341	69	1	active	2026-12-14
342	69	2	active	2026-12-14
343	69	12	active	2026-12-14
344	69	13	active	2026-12-14
345	69	4	active	2026-12-14
346	70	1	active	2026-12-14
347	70	2	active	2026-12-14
348	70	12	active	2026-12-14
349	70	13	active	2026-12-14
350	70	4	active	2026-12-14
351	71	1	active	2026-12-14
352	71	2	active	2026-12-14
353	71	12	active	2026-12-14
354	71	13	active	2026-12-14
355	71	4	active	2026-12-14
356	72	1	active	2026-12-14
357	72	2	active	2026-12-14
358	72	12	active	2026-12-14
359	72	13	active	2026-12-14
360	72	4	active	2026-12-14
\.


--
-- Data for Name: exam_attempts; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.exam_attempts (attempt_id, exam_id, student_id, started_at, deadline, finished_at, status) FROM stdin;
\.


--
-- Data for Name: exam_results; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.exam_results (attempt_id, exam_id, student_id, points, max_points, percent, passed, created_at) FROM stdin;
\.


--
-- Data for Name: exams; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.exams (exam_id, subject_id, group_id, created_by, title, start_time, available_until, duration_min, max_attempts, pass_percent) FROM stdin;
1	1	1	6	Рубежный контроль: Базы данных	2026-12-13 21:56:31.44066+05	2027-02-12 21:56:31.44066+05	20	2	50
2	1	2	6	Рубежный контроль: Базы данных	2026-12-13 21:56:31.44066+05	2027-02-12 21:56:31.44066+05	20	2	50
3	2	1	7	Тест: Математика	2026-12-13 21:56:31.44066+05	2027-02-12 21:56:31.44066+05	20	2	50
\.


--
-- Data for Name: faculties; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.faculties (faculty_id, name, dean) FROM stdin;
1	Факультет информационных технологий	Ахметов Б.К.
2	Экономический факультет	Серикова А.Н.
3	Юридический факультет	Нурланов Е.Т.
4	Инженерный факультет	Иванов С.П.
5	Факультет иностранных языков	Кузнецова Л.В.
6	Педагогический факультет	Омарова Г.Ж.
\.


--
-- Data for Name: grade_history; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.grade_history (history_id, grade_id, student_id, subject_id, action, old_score, new_score, changed_by, db_user, changed_at) FROM stdin;
\.


--
-- Data for Name: grades; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.grades (grade_id, student_id, subject_id, teacher_id, grade_type, score, grade_date, comment) FROM stdin;
1	1	1	6	current	57.00	2026-12-01	\N
2	1	1	6	current	18.30	2026-12-01	\N
3	1	1	6	midterm	68.90	2026-12-01	\N
4	1	1	6	current	60.10	2026-12-10	\N
5	2	1	6	current	54.30	2026-12-03	\N
6	2	1	6	current	60.70	2026-12-08	\N
7	2	1	6	midterm	27.30	2026-12-11	\N
8	2	1	6	current	44.20	2026-11-21	\N
9	3	1	6	current	51.00	2026-11-23	\N
10	3	1	6	current	45.30	2026-11-22	\N
11	3	1	6	midterm	58.60	2026-11-19	\N
12	4	1	6	current	38.40	2026-12-03	\N
13	4	1	6	current	55.80	2026-11-25	\N
14	4	1	6	midterm	50.80	2026-11-22	\N
15	4	1	6	current	44.10	2026-11-16	\N
16	4	1	6	final	50.30	2026-11-17	\N
17	5	1	6	current	72.00	2026-12-06	\N
18	5	1	6	current	65.60	2026-11-17	\N
19	5	1	6	midterm	64.60	2026-11-29	\N
20	6	1	6	current	50.90	2026-11-20	\N
21	6	1	6	current	69.40	2026-11-26	\N
22	6	1	6	midterm	47.50	2026-12-04	\N
23	1	2	7	current	49.90	2026-11-20	\N
24	1	2	7	current	40.80	2026-12-03	\N
25	1	2	7	midterm	70.20	2026-11-16	\N
26	1	2	7	current	72.20	2026-12-01	\N
27	1	2	7	final	39.70	2026-11-18	\N
28	2	2	7	current	26.10	2026-11-29	\N
29	2	2	7	current	35.60	2026-11-20	\N
30	2	2	7	midterm	51.70	2026-11-29	\N
31	2	2	7	current	39.50	2026-12-04	\N
32	3	2	7	current	59.50	2026-11-22	\N
33	3	2	7	current	47.70	2026-11-19	\N
34	3	2	7	midterm	42.80	2026-11-24	\N
35	4	2	7	current	50.80	2026-12-10	\N
36	4	2	7	current	39.40	2026-11-21	\N
37	4	2	7	midterm	46.40	2026-11-26	\N
38	4	2	7	current	41.80	2026-12-10	\N
39	4	2	7	final	31.90	2026-12-03	\N
40	5	2	7	current	58.00	2026-12-06	\N
41	5	2	7	current	71.50	2026-12-11	\N
42	5	2	7	midterm	72.00	2026-12-09	\N
43	6	2	7	current	65.20	2026-12-03	\N
44	6	2	7	current	74.90	2026-11-26	\N
45	6	2	7	midterm	83.20	2026-11-21	\N
46	1	10	10	current	66.70	2026-11-25	\N
47	1	10	10	current	48.60	2026-11-25	\N
48	1	10	10	midterm	41.70	2026-11-25	\N
49	1	10	10	current	51.70	2026-11-24	\N
50	1	10	10	final	53.50	2026-11-23	\N
51	2	10	10	current	45.60	2026-12-01	\N
52	2	10	10	current	33.80	2026-12-09	\N
53	2	10	10	midterm	38.00	2026-12-11	\N
54	3	10	10	current	55.70	2026-11-23	\N
55	3	10	10	current	70.10	2026-11-30	\N
56	3	10	10	midterm	43.00	2026-12-09	\N
57	3	10	10	current	55.20	2026-12-04	\N
58	3	10	10	final	36.30	2026-11-28	\N
59	4	10	10	current	61.00	2026-11-26	\N
60	4	10	10	current	36.20	2026-11-22	\N
61	4	10	10	midterm	60.60	2026-11-27	\N
62	5	10	10	current	75.30	2026-11-19	\N
63	5	10	10	current	71.90	2026-11-18	\N
64	5	10	10	midterm	64.70	2026-12-10	\N
65	6	10	10	current	50.30	2026-11-20	\N
66	6	10	10	current	67.80	2026-12-03	\N
67	6	10	10	midterm	55.30	2026-11-19	\N
68	1	14	5	current	42.30	2026-11-26	\N
69	1	14	5	current	58.30	2026-11-19	\N
70	1	14	5	midterm	41.20	2026-11-29	\N
71	1	14	5	current	52.10	2026-11-21	\N
72	1	14	5	final	44.60	2026-12-07	\N
73	2	14	5	current	60.20	2026-11-28	\N
74	2	14	5	current	38.30	2026-12-03	\N
75	2	14	5	midterm	42.10	2026-12-03	\N
76	3	14	5	current	65.00	2026-12-08	\N
77	3	14	5	current	66.20	2026-12-05	\N
78	3	14	5	midterm	44.10	2026-11-26	\N
79	3	14	5	current	41.50	2026-11-22	\N
80	3	14	5	final	55.80	2026-11-24	\N
81	4	14	5	current	34.30	2026-12-04	\N
82	4	14	5	current	34.80	2026-11-25	\N
83	4	14	5	midterm	46.40	2026-11-25	\N
84	5	14	5	current	100.00	2026-11-18	\N
85	5	14	5	current	82.70	2026-12-04	\N
86	5	14	5	midterm	49.10	2026-11-16	\N
87	5	14	5	current	64.20	2026-11-24	\N
88	5	14	5	final	68.50	2026-12-01	\N
89	6	14	5	current	59.60	2026-12-06	\N
90	6	14	5	current	80.70	2026-11-20	\N
91	6	14	5	midterm	82.70	2026-11-16	\N
92	6	14	5	current	65.80	2026-12-10	\N
93	6	14	5	final	77.50	2026-12-04	\N
94	1	3	8	current	42.50	2026-12-02	\N
95	1	3	8	current	65.10	2026-11-23	\N
96	1	3	8	midterm	51.10	2026-11-26	\N
97	2	3	8	current	57.10	2026-12-04	\N
98	2	3	8	current	46.00	2026-12-11	\N
99	2	3	8	midterm	38.40	2026-11-17	\N
100	2	3	8	current	47.10	2026-11-23	\N
101	2	3	8	final	36.20	2026-11-24	\N
102	3	3	8	current	46.10	2026-11-16	\N
103	3	3	8	current	63.00	2026-12-10	\N
104	3	3	8	midterm	49.90	2026-11-30	\N
105	4	3	8	current	37.70	2026-11-25	\N
106	4	3	8	current	50.20	2026-12-04	\N
107	4	3	8	midterm	28.10	2026-11-26	\N
108	4	3	8	current	42.00	2026-11-23	\N
109	5	3	8	current	60.30	2026-12-07	\N
110	5	3	8	current	75.40	2026-12-10	\N
111	5	3	8	midterm	67.30	2026-11-19	\N
112	6	3	8	current	57.40	2026-12-03	\N
113	6	3	8	current	67.10	2026-11-23	\N
114	6	3	8	midterm	53.40	2026-11-17	\N
115	7	1	6	current	100.00	2026-12-11	\N
116	7	1	6	current	80.00	2026-11-16	\N
117	7	1	6	midterm	83.30	2026-11-27	\N
118	7	1	6	current	71.00	2026-12-08	\N
119	8	1	6	current	66.70	2026-11-19	\N
120	8	1	6	current	89.10	2026-11-16	\N
121	8	1	6	midterm	93.50	2026-12-01	\N
122	9	1	6	current	84.90	2026-12-10	\N
123	9	1	6	current	75.80	2026-12-09	\N
124	9	1	6	midterm	82.70	2026-11-26	\N
125	10	1	6	current	67.60	2026-12-10	\N
126	10	1	6	current	56.00	2026-11-17	\N
127	10	1	6	midterm	63.30	2026-12-08	\N
128	10	1	6	current	70.30	2026-11-23	\N
129	10	1	6	final	53.30	2026-11-18	\N
130	11	1	6	current	75.60	2026-12-04	\N
131	11	1	6	current	92.50	2026-12-06	\N
132	11	1	6	midterm	91.20	2026-12-09	\N
133	12	1	6	current	70.70	2026-11-17	\N
134	12	1	6	current	94.70	2026-12-06	\N
135	12	1	6	midterm	74.40	2026-12-05	\N
136	7	2	7	current	81.50	2026-12-06	\N
137	7	2	7	current	87.30	2026-11-28	\N
138	7	2	7	midterm	89.40	2026-11-28	\N
139	7	2	7	current	87.20	2026-11-21	\N
140	8	2	7	current	83.20	2026-12-05	\N
141	8	2	7	current	85.60	2026-12-06	\N
142	8	2	7	midterm	69.70	2026-11-27	\N
143	8	2	7	current	100.00	2026-12-07	\N
144	9	2	7	current	68.80	2026-12-08	\N
145	9	2	7	current	67.00	2026-12-06	\N
146	9	2	7	midterm	82.70	2026-11-19	\N
147	9	2	7	current	73.00	2026-11-25	\N
148	9	2	7	final	83.80	2026-11-23	\N
149	10	2	7	current	66.80	2026-11-30	\N
150	10	2	7	current	66.40	2026-11-20	\N
151	10	2	7	midterm	61.50	2026-12-01	\N
152	11	2	7	current	82.20	2026-12-11	\N
153	11	2	7	current	80.40	2026-12-05	\N
154	11	2	7	midterm	100.00	2026-11-17	\N
155	11	2	7	current	100.00	2026-11-23	\N
156	12	2	7	current	90.50	2026-11-22	\N
157	12	2	7	current	84.60	2026-11-23	\N
158	12	2	7	midterm	95.30	2026-11-26	\N
159	7	12	3	current	65.40	2026-11-26	\N
160	7	12	3	current	67.20	2026-11-17	\N
161	7	12	3	midterm	74.60	2026-12-04	\N
162	8	12	3	current	89.40	2026-11-24	\N
163	8	12	3	current	91.70	2026-11-25	\N
164	8	12	3	midterm	78.70	2026-12-09	\N
165	8	12	3	current	89.80	2026-12-04	\N
166	9	12	3	current	86.50	2026-11-24	\N
167	9	12	3	current	98.60	2026-11-17	\N
168	9	12	3	midterm	75.70	2026-11-22	\N
169	9	12	3	current	77.70	2026-11-17	\N
170	10	12	3	current	34.30	2026-11-26	\N
171	10	12	3	current	69.50	2026-12-03	\N
172	10	12	3	midterm	68.10	2026-12-06	\N
173	10	12	3	current	81.70	2026-11-29	\N
174	11	12	3	current	94.40	2026-12-09	\N
175	11	12	3	current	88.60	2026-11-28	\N
176	11	12	3	midterm	88.70	2026-11-23	\N
177	11	12	3	current	89.00	2026-11-29	\N
178	11	12	3	final	100.00	2026-11-20	\N
179	12	12	3	current	63.50	2026-11-26	\N
180	12	12	3	current	100.00	2026-12-09	\N
181	12	12	3	midterm	100.00	2026-11-20	\N
182	12	12	3	current	83.00	2026-11-19	\N
183	12	12	3	final	89.50	2026-11-29	\N
184	7	14	14	current	96.80	2026-12-10	\N
185	7	14	14	current	95.80	2026-11-26	\N
186	7	14	14	midterm	94.50	2026-11-16	\N
187	7	14	14	current	83.30	2026-11-26	\N
188	7	14	14	final	91.70	2026-11-18	\N
189	8	14	14	current	81.40	2026-12-06	\N
190	8	14	14	current	91.60	2026-12-06	\N
191	8	14	14	midterm	74.20	2026-12-06	\N
192	8	14	14	current	95.90	2026-11-28	\N
193	8	14	14	final	80.40	2026-11-25	\N
194	9	14	14	current	92.00	2026-11-20	\N
195	9	14	14	current	91.20	2026-12-02	\N
196	9	14	14	midterm	100.00	2026-11-26	\N
197	9	14	14	current	89.10	2026-11-22	\N
198	9	14	14	final	65.10	2026-11-25	\N
199	10	14	14	current	68.50	2026-11-27	\N
200	10	14	14	current	55.30	2026-11-28	\N
201	10	14	14	midterm	80.50	2026-12-10	\N
202	11	14	14	current	95.80	2026-12-04	\N
203	11	14	14	current	72.20	2026-11-17	\N
204	11	14	14	midterm	100.00	2026-11-21	\N
205	11	14	14	current	96.80	2026-12-09	\N
206	12	14	14	current	100.00	2026-12-05	\N
207	12	14	14	current	74.40	2026-11-23	\N
208	12	14	14	midterm	97.80	2026-11-19	\N
209	12	14	14	current	77.30	2026-12-01	\N
210	12	14	14	final	87.80	2026-11-18	\N
211	7	6	11	current	91.50	2026-12-05	\N
212	7	6	11	current	82.10	2026-11-19	\N
213	7	6	11	midterm	78.20	2026-12-02	\N
214	8	6	11	current	86.20	2026-11-26	\N
215	8	6	11	current	76.50	2026-12-11	\N
216	8	6	11	midterm	73.00	2026-12-09	\N
217	8	6	11	current	86.00	2026-12-02	\N
218	9	6	11	current	76.20	2026-11-22	\N
219	9	6	11	current	70.00	2026-12-02	\N
220	9	6	11	midterm	72.60	2026-12-05	\N
221	9	6	11	current	87.40	2026-11-20	\N
222	10	6	11	current	80.90	2026-12-05	\N
223	10	6	11	current	64.40	2026-12-05	\N
224	10	6	11	midterm	59.20	2026-11-26	\N
225	10	6	11	current	67.70	2026-12-04	\N
226	11	6	11	current	93.90	2026-12-08	\N
227	11	6	11	current	99.60	2026-11-27	\N
228	11	6	11	midterm	100.00	2026-11-20	\N
229	12	6	11	current	100.00	2026-11-18	\N
230	12	6	11	current	66.90	2026-11-24	\N
231	12	6	11	midterm	100.00	2026-11-19	\N
232	13	1	6	current	71.70	2026-11-24	\N
233	13	1	6	current	87.10	2026-12-11	\N
234	13	1	6	midterm	76.60	2026-12-08	\N
235	14	1	6	current	68.60	2026-12-04	\N
236	14	1	6	current	48.70	2026-12-04	\N
237	14	1	6	midterm	55.60	2026-12-08	\N
238	14	1	6	current	49.00	2026-12-04	\N
239	14	1	6	final	40.30	2026-12-10	\N
240	15	1	6	current	91.10	2026-11-29	\N
241	15	1	6	current	87.40	2026-11-27	\N
242	15	1	6	midterm	94.20	2026-11-26	\N
243	15	1	6	current	81.50	2026-11-26	\N
244	15	1	6	final	62.00	2026-12-10	\N
245	16	1	6	current	42.60	2026-11-20	\N
246	16	1	6	current	64.00	2026-11-23	\N
247	16	1	6	midterm	46.90	2026-11-19	\N
248	16	1	6	current	45.70	2026-11-29	\N
249	16	1	6	final	52.90	2026-12-02	\N
250	17	1	6	current	83.30	2026-11-28	\N
251	17	1	6	current	85.60	2026-12-09	\N
252	17	1	6	midterm	65.30	2026-12-04	\N
253	17	1	6	current	85.70	2026-11-30	\N
254	17	1	6	final	71.10	2026-12-10	\N
255	18	1	6	current	45.60	2026-11-25	\N
256	18	1	6	current	51.20	2026-12-04	\N
257	18	1	6	midterm	45.60	2026-12-03	\N
258	13	2	2	current	72.70	2026-11-23	\N
259	13	2	2	current	68.70	2026-12-08	\N
260	13	2	2	midterm	93.90	2026-12-03	\N
261	13	2	2	current	85.60	2026-11-25	\N
262	14	2	2	current	59.90	2026-11-30	\N
263	14	2	2	current	64.40	2026-12-04	\N
264	14	2	2	midterm	88.80	2026-11-29	\N
265	15	2	2	current	64.40	2026-12-08	\N
266	15	2	2	current	70.20	2026-12-02	\N
267	15	2	2	midterm	80.10	2026-12-09	\N
268	15	2	2	current	79.70	2026-11-18	\N
269	16	2	2	current	67.60	2026-11-24	\N
270	16	2	2	current	58.40	2026-11-18	\N
271	16	2	2	midterm	52.70	2026-11-19	\N
272	17	2	2	current	86.40	2026-11-16	\N
273	17	2	2	current	86.60	2026-11-24	\N
274	17	2	2	midterm	95.00	2026-12-04	\N
275	18	2	2	current	52.70	2026-11-19	\N
276	18	2	2	current	45.90	2026-11-24	\N
277	18	2	2	midterm	42.50	2026-11-23	\N
278	13	4	9	current	77.00	2026-12-06	\N
279	13	4	9	current	62.00	2026-11-18	\N
280	13	4	9	midterm	73.90	2026-11-16	\N
281	14	4	9	current	66.10	2026-12-01	\N
282	14	4	9	current	62.90	2026-12-10	\N
283	14	4	9	midterm	60.80	2026-12-07	\N
284	14	4	9	current	71.40	2026-12-02	\N
285	14	4	9	final	53.00	2026-11-18	\N
286	15	4	9	current	79.00	2026-11-28	\N
287	15	4	9	current	69.20	2026-12-10	\N
288	15	4	9	midterm	82.70	2026-12-02	\N
289	15	4	9	current	71.30	2026-11-24	\N
290	15	4	9	final	65.40	2026-11-27	\N
291	16	4	9	current	54.50	2026-11-19	\N
292	16	4	9	current	38.60	2026-11-24	\N
293	16	4	9	midterm	45.00	2026-11-20	\N
294	17	4	9	current	100.00	2026-11-25	\N
295	17	4	9	current	84.80	2026-11-18	\N
296	17	4	9	midterm	100.00	2026-12-11	\N
297	17	4	9	current	100.00	2026-11-25	\N
298	18	4	9	current	52.30	2026-11-27	\N
299	18	4	9	current	39.10	2026-12-04	\N
300	18	4	9	midterm	52.40	2026-11-20	\N
301	13	10	10	current	80.00	2026-11-24	\N
302	13	10	10	current	99.60	2026-11-29	\N
303	13	10	10	midterm	55.60	2026-12-06	\N
304	14	10	10	current	56.70	2026-11-18	\N
305	14	10	10	current	62.50	2026-11-19	\N
306	14	10	10	midterm	56.80	2026-12-07	\N
307	15	10	10	current	49.10	2026-12-05	\N
308	15	10	10	current	73.70	2026-11-30	\N
309	15	10	10	midterm	56.80	2026-12-07	\N
310	15	10	10	current	53.80	2026-11-24	\N
311	16	10	10	current	50.10	2026-11-21	\N
312	16	10	10	current	62.20	2026-12-11	\N
313	16	10	10	midterm	51.80	2026-12-10	\N
314	16	10	10	current	59.40	2026-12-08	\N
315	16	10	10	final	83.30	2026-11-24	\N
316	17	10	10	current	69.90	2026-12-06	\N
317	17	10	10	current	77.60	2026-11-27	\N
318	17	10	10	midterm	95.50	2026-12-05	\N
319	18	10	10	current	28.40	2026-11-23	\N
320	18	10	10	current	34.60	2026-11-17	\N
321	18	10	10	midterm	51.90	2026-12-05	\N
322	18	10	10	current	40.80	2026-12-05	\N
323	13	13	4	current	71.50	2026-11-18	\N
324	13	13	4	current	74.70	2026-11-17	\N
325	13	13	4	midterm	93.60	2026-11-29	\N
326	14	13	4	current	64.00	2026-12-05	\N
327	14	13	4	current	77.70	2026-11-26	\N
328	14	13	4	midterm	49.50	2026-12-03	\N
329	14	13	4	current	56.90	2026-11-28	\N
330	15	13	4	current	86.10	2026-12-04	\N
331	15	13	4	current	66.50	2026-11-24	\N
332	15	13	4	midterm	76.70	2026-12-02	\N
333	16	13	4	current	60.10	2026-11-26	\N
334	16	13	4	current	67.80	2026-11-22	\N
335	16	13	4	midterm	36.30	2026-12-05	\N
336	17	13	4	current	83.00	2026-11-23	\N
337	17	13	4	current	88.10	2026-12-05	\N
338	17	13	4	midterm	100.00	2026-12-03	\N
339	17	13	4	current	82.90	2026-12-08	\N
340	18	13	4	current	49.10	2026-11-19	\N
341	18	13	4	current	51.70	2026-12-02	\N
342	18	13	4	midterm	25.20	2026-11-29	\N
343	18	13	4	current	41.80	2026-11-21	\N
344	18	13	4	final	12.10	2026-11-24	\N
345	19	1	6	current	41.10	2026-11-24	\N
346	19	1	6	current	85.80	2026-11-23	\N
347	19	1	6	midterm	72.30	2026-12-08	\N
348	20	1	6	current	52.40	2026-12-04	\N
349	20	1	6	current	85.50	2026-12-01	\N
350	20	1	6	midterm	80.00	2026-11-17	\N
351	20	1	6	current	67.70	2026-11-24	\N
352	20	1	6	final	85.60	2026-12-11	\N
353	21	1	6	current	75.90	2026-11-21	\N
354	21	1	6	current	76.50	2026-12-01	\N
355	21	1	6	midterm	94.30	2026-12-01	\N
356	22	1	6	current	61.80	2026-11-24	\N
357	22	1	6	current	73.90	2026-11-21	\N
358	22	1	6	midterm	48.60	2026-12-05	\N
359	23	1	6	current	76.60	2026-12-06	\N
360	23	1	6	current	70.50	2026-12-06	\N
361	23	1	6	midterm	68.60	2026-11-23	\N
362	23	1	6	current	78.40	2026-12-06	\N
363	23	1	6	final	83.00	2026-12-09	\N
364	24	1	6	current	62.50	2026-11-17	\N
365	24	1	6	current	56.30	2026-11-26	\N
366	24	1	6	midterm	86.90	2026-11-24	\N
367	24	1	6	current	75.40	2026-12-05	\N
368	19	2	7	current	62.50	2026-11-26	\N
369	19	2	7	current	73.40	2026-12-05	\N
370	19	2	7	midterm	56.10	2026-12-10	\N
371	19	2	7	current	71.10	2026-11-20	\N
372	19	2	7	final	79.90	2026-11-23	\N
373	20	2	7	current	83.90	2026-11-18	\N
374	20	2	7	current	83.90	2026-12-01	\N
375	20	2	7	midterm	88.90	2026-12-05	\N
376	20	2	7	current	63.20	2026-11-17	\N
377	20	2	7	final	84.70	2026-11-24	\N
378	21	2	7	current	73.60	2026-12-01	\N
379	21	2	7	current	91.20	2026-12-07	\N
380	21	2	7	midterm	70.90	2026-11-29	\N
381	21	2	7	current	76.70	2026-12-04	\N
382	21	2	7	final	80.20	2026-12-06	\N
383	22	2	7	current	68.60	2026-11-22	\N
384	22	2	7	current	69.20	2026-11-24	\N
385	22	2	7	midterm	59.40	2026-11-16	\N
386	22	2	7	current	49.40	2026-11-25	\N
387	22	2	7	final	79.20	2026-11-18	\N
388	23	2	7	current	81.90	2026-11-30	\N
389	23	2	7	current	77.10	2026-12-05	\N
390	23	2	7	midterm	73.70	2026-11-21	\N
391	23	2	7	current	63.70	2026-11-29	\N
392	23	2	7	final	76.50	2026-11-22	\N
393	24	2	7	current	80.30	2026-11-30	\N
394	24	2	7	current	87.80	2026-12-07	\N
395	24	2	7	midterm	72.30	2026-11-29	\N
396	19	14	14	current	47.40	2026-12-01	\N
397	19	14	14	current	66.40	2026-12-01	\N
398	19	14	14	midterm	63.30	2026-12-08	\N
399	20	14	14	current	86.30	2026-11-24	\N
400	20	14	14	current	61.90	2026-11-29	\N
401	20	14	14	midterm	79.40	2026-12-08	\N
402	20	14	14	current	73.60	2026-11-21	\N
403	20	14	14	final	70.50	2026-12-01	\N
404	21	14	14	current	75.10	2026-11-17	\N
405	21	14	14	current	69.80	2026-11-28	\N
406	21	14	14	midterm	80.00	2026-11-21	\N
407	21	14	14	current	89.00	2026-11-19	\N
408	21	14	14	final	86.60	2026-12-10	\N
409	22	14	14	current	73.10	2026-12-02	\N
410	22	14	14	current	60.50	2026-12-08	\N
411	22	14	14	midterm	69.00	2026-12-03	\N
412	22	14	14	current	67.10	2026-11-16	\N
413	23	14	14	current	100.00	2026-11-20	\N
414	23	14	14	current	75.50	2026-12-09	\N
415	23	14	14	midterm	93.40	2026-12-06	\N
416	23	14	14	current	100.00	2026-11-21	\N
417	23	14	14	final	89.00	2026-11-24	\N
418	24	14	14	current	94.40	2026-11-29	\N
419	24	14	14	current	70.40	2026-11-24	\N
420	24	14	14	midterm	71.60	2026-11-23	\N
421	24	14	14	current	70.00	2026-11-26	\N
422	19	5	5	current	52.60	2026-11-19	\N
423	19	5	5	current	62.40	2026-11-19	\N
424	19	5	5	midterm	55.20	2026-12-08	\N
425	20	5	5	current	75.40	2026-12-04	\N
426	20	5	5	current	74.50	2026-11-24	\N
427	20	5	5	midterm	82.60	2026-12-10	\N
428	20	5	5	current	95.00	2026-11-25	\N
429	21	5	5	current	77.40	2026-11-22	\N
430	21	5	5	current	92.00	2026-12-06	\N
431	21	5	5	midterm	88.50	2026-11-20	\N
432	21	5	5	current	97.80	2026-11-22	\N
433	22	5	5	current	69.10	2026-11-23	\N
434	22	5	5	current	63.00	2026-12-01	\N
435	22	5	5	midterm	50.30	2026-12-02	\N
436	22	5	5	current	72.50	2026-11-27	\N
437	22	5	5	final	73.90	2026-11-21	\N
438	23	5	5	current	82.10	2026-11-20	\N
439	23	5	5	current	94.70	2026-11-25	\N
440	23	5	5	midterm	97.70	2026-12-04	\N
441	23	5	5	current	69.20	2026-12-07	\N
442	23	5	5	final	76.70	2026-11-22	\N
443	24	5	5	current	70.40	2026-12-06	\N
444	24	5	5	current	82.50	2026-11-26	\N
445	24	5	5	midterm	78.50	2026-12-10	\N
446	19	11	2	current	74.20	2026-11-26	\N
447	19	11	2	current	45.20	2026-11-26	\N
448	19	11	2	midterm	53.70	2026-11-26	\N
449	20	11	2	current	76.60	2026-12-10	\N
450	20	11	2	current	93.20	2026-12-03	\N
451	20	11	2	midterm	75.80	2026-11-22	\N
452	20	11	2	current	86.50	2026-12-03	\N
453	20	11	2	final	68.10	2026-12-11	\N
454	21	11	2	current	71.40	2026-12-02	\N
455	21	11	2	current	83.60	2026-11-29	\N
456	21	11	2	midterm	77.20	2026-11-25	\N
457	22	11	2	current	76.40	2026-11-21	\N
458	22	11	2	current	72.80	2026-11-16	\N
459	22	11	2	midterm	59.50	2026-11-23	\N
460	22	11	2	current	73.20	2026-11-28	\N
461	23	11	2	current	73.50	2026-12-02	\N
462	23	11	2	current	86.40	2026-12-04	\N
463	23	11	2	midterm	73.30	2026-11-18	\N
464	23	11	2	current	58.80	2026-12-01	\N
465	24	11	2	current	69.10	2026-11-24	\N
466	24	11	2	current	90.20	2026-11-18	\N
467	24	11	2	midterm	64.10	2026-11-17	\N
468	24	11	2	current	64.80	2026-11-29	\N
469	24	11	2	final	66.70	2026-12-02	\N
470	25	1	6	current	83.20	2026-12-08	\N
471	25	1	6	current	68.60	2026-11-19	\N
472	25	1	6	midterm	79.10	2026-12-11	\N
473	26	1	6	current	79.60	2026-11-26	\N
474	26	1	6	current	61.20	2026-12-04	\N
475	26	1	6	midterm	98.30	2026-12-11	\N
476	26	1	6	current	97.10	2026-11-26	\N
477	27	1	6	current	71.80	2026-11-21	\N
478	27	1	6	current	70.20	2026-11-18	\N
479	27	1	6	midterm	84.90	2026-11-18	\N
480	28	1	6	current	79.40	2026-11-24	\N
481	28	1	6	current	75.30	2026-11-25	\N
482	28	1	6	midterm	96.70	2026-12-10	\N
483	29	1	6	current	34.60	2026-12-07	\N
484	29	1	6	current	19.10	2026-12-01	\N
485	29	1	6	midterm	40.70	2026-11-25	\N
486	29	1	6	current	39.70	2026-11-30	\N
487	30	1	6	current	61.70	2026-11-28	\N
488	30	1	6	current	77.60	2026-12-05	\N
489	30	1	6	midterm	63.40	2026-12-04	\N
490	25	2	2	current	73.60	2026-12-02	\N
491	25	2	2	current	76.50	2026-11-26	\N
492	25	2	2	midterm	86.90	2026-12-06	\N
493	25	2	2	current	91.50	2026-11-26	\N
494	25	2	2	final	78.50	2026-11-16	\N
495	26	2	2	current	84.30	2026-11-16	\N
496	26	2	2	current	69.80	2026-11-19	\N
497	26	2	2	midterm	84.60	2026-11-19	\N
498	27	2	2	current	96.70	2026-11-19	\N
499	27	2	2	current	84.80	2026-12-06	\N
500	27	2	2	midterm	85.20	2026-11-27	\N
501	27	2	2	current	81.60	2026-12-01	\N
502	28	2	2	current	81.00	2026-11-23	\N
503	28	2	2	current	71.00	2026-11-28	\N
504	28	2	2	midterm	64.40	2026-12-06	\N
505	28	2	2	current	80.60	2026-12-08	\N
506	28	2	2	final	56.80	2026-12-11	\N
507	29	2	2	current	20.50	2026-12-06	\N
508	29	2	2	current	48.80	2026-11-28	\N
509	29	2	2	midterm	37.00	2026-12-10	\N
510	29	2	2	current	16.10	2026-11-17	\N
511	29	2	2	final	26.40	2026-12-09	\N
512	30	2	2	current	60.10	2026-11-23	\N
513	30	2	2	current	62.80	2026-12-01	\N
514	30	2	2	midterm	53.60	2026-11-30	\N
515	25	13	13	current	100.00	2026-11-24	\N
516	25	13	13	current	78.60	2026-11-19	\N
517	25	13	13	midterm	73.60	2026-12-01	\N
518	25	13	13	current	70.00	2026-11-20	\N
519	25	13	13	final	47.00	2026-12-01	\N
520	26	13	13	current	78.00	2026-12-07	\N
521	26	13	13	current	67.60	2026-11-28	\N
522	26	13	13	midterm	84.50	2026-12-10	\N
523	26	13	13	current	82.40	2026-11-24	\N
524	27	13	13	current	100.00	2026-12-03	\N
525	27	13	13	current	84.10	2026-11-22	\N
526	27	13	13	midterm	83.90	2026-12-04	\N
527	27	13	13	current	81.60	2026-12-07	\N
528	27	13	13	final	69.30	2026-12-09	\N
529	28	13	13	current	75.00	2026-11-29	\N
530	28	13	13	current	71.80	2026-11-23	\N
531	28	13	13	midterm	91.40	2026-11-25	\N
532	29	13	13	current	15.40	2026-11-24	\N
533	29	13	13	current	31.40	2026-11-22	\N
534	29	13	13	midterm	67.60	2026-11-21	\N
535	29	13	13	current	21.80	2026-12-09	\N
536	30	13	13	current	49.80	2026-11-23	\N
537	30	13	13	current	72.00	2026-11-25	\N
538	30	13	13	midterm	62.80	2026-11-19	\N
539	25	5	5	current	79.80	2026-12-01	\N
540	25	5	5	current	99.40	2026-12-06	\N
541	25	5	5	midterm	77.80	2026-12-01	\N
542	25	5	5	current	77.20	2026-11-19	\N
543	26	5	5	current	100.00	2026-11-28	\N
544	26	5	5	current	90.90	2026-11-21	\N
545	26	5	5	midterm	57.80	2026-12-10	\N
546	27	5	5	current	80.80	2026-12-08	\N
547	27	5	5	current	88.70	2026-12-11	\N
548	27	5	5	midterm	74.10	2026-11-18	\N
549	28	5	5	current	85.20	2026-11-29	\N
550	28	5	5	current	67.40	2026-11-29	\N
551	28	5	5	midterm	80.80	2026-11-27	\N
552	28	5	5	current	81.70	2026-12-11	\N
553	28	5	5	final	95.40	2026-11-22	\N
554	29	5	5	current	18.30	2026-12-06	\N
555	29	5	5	current	38.90	2026-12-09	\N
556	29	5	5	midterm	17.80	2026-11-22	\N
557	29	5	5	current	29.70	2026-11-29	\N
558	29	5	5	final	49.90	2026-11-25	\N
559	30	5	5	current	33.50	2026-11-21	\N
560	30	5	5	current	54.70	2026-11-19	\N
561	30	5	5	midterm	53.10	2026-11-25	\N
562	25	14	5	current	70.60	2026-12-01	\N
563	25	14	5	current	75.90	2026-11-20	\N
564	25	14	5	midterm	57.10	2026-12-06	\N
565	25	14	5	current	60.80	2026-11-28	\N
566	26	14	5	current	80.00	2026-11-20	\N
567	26	14	5	current	82.30	2026-11-20	\N
568	26	14	5	midterm	78.60	2026-12-10	\N
569	27	14	5	current	83.30	2026-12-11	\N
570	27	14	5	current	57.90	2026-12-03	\N
571	27	14	5	midterm	92.30	2026-11-27	\N
572	27	14	5	current	76.00	2026-11-18	\N
573	27	14	5	final	92.70	2026-12-03	\N
574	28	14	5	current	86.50	2026-11-20	\N
575	28	14	5	current	100.00	2026-11-24	\N
576	28	14	5	midterm	76.70	2026-12-07	\N
577	29	14	5	current	25.50	2026-12-10	\N
578	29	14	5	current	25.70	2026-11-26	\N
579	29	14	5	midterm	35.80	2026-11-29	\N
580	29	14	5	current	42.50	2026-12-07	\N
581	29	14	5	final	30.40	2026-12-02	\N
582	30	14	5	current	65.10	2026-11-21	\N
583	30	14	5	current	58.00	2026-11-29	\N
584	30	14	5	midterm	66.10	2026-11-23	\N
585	31	1	1	current	43.20	2026-12-10	\N
586	31	1	1	current	54.50	2026-12-08	\N
587	31	1	1	midterm	50.50	2026-12-07	\N
588	32	1	1	current	70.50	2026-12-03	\N
589	32	1	1	current	68.50	2026-11-18	\N
590	32	1	1	midterm	77.50	2026-11-26	\N
591	32	1	1	current	69.40	2026-12-02	\N
592	32	1	1	final	48.10	2026-12-08	\N
593	33	1	1	current	79.50	2026-12-05	\N
594	33	1	1	current	76.30	2026-11-16	\N
595	33	1	1	midterm	91.10	2026-12-07	\N
596	34	1	1	current	75.30	2026-12-07	\N
597	34	1	1	current	72.60	2026-11-20	\N
598	34	1	1	midterm	77.60	2026-12-05	\N
599	34	1	1	current	72.10	2026-11-20	\N
600	35	1	1	current	53.60	2026-11-28	\N
601	35	1	1	current	83.00	2026-11-23	\N
602	35	1	1	midterm	51.00	2026-11-22	\N
603	35	1	1	current	67.60	2026-11-27	\N
604	36	1	1	current	79.00	2026-11-29	\N
605	36	1	1	current	80.20	2026-11-30	\N
606	36	1	1	midterm	89.80	2026-11-22	\N
607	36	1	1	current	94.40	2026-11-30	\N
608	36	1	1	final	41.30	2026-11-24	\N
609	31	2	7	current	63.50	2026-11-29	\N
610	31	2	7	current	55.70	2026-11-17	\N
611	31	2	7	midterm	75.80	2026-11-21	\N
612	31	2	7	current	78.20	2026-11-26	\N
613	32	2	7	current	75.40	2026-11-19	\N
614	32	2	7	current	88.90	2026-11-26	\N
615	32	2	7	midterm	73.50	2026-12-06	\N
616	32	2	7	current	91.00	2026-11-20	\N
617	32	2	7	final	60.00	2026-11-28	\N
618	33	2	7	current	79.60	2026-12-11	\N
619	33	2	7	current	100.00	2026-12-03	\N
620	33	2	7	midterm	70.30	2026-12-04	\N
621	33	2	7	current	86.70	2026-12-03	\N
622	34	2	7	current	74.60	2026-12-10	\N
623	34	2	7	current	55.30	2026-12-03	\N
624	34	2	7	midterm	80.20	2026-11-22	\N
625	34	2	7	current	71.30	2026-12-06	\N
626	34	2	7	final	80.20	2026-11-16	\N
627	35	2	7	current	77.40	2026-12-09	\N
628	35	2	7	current	78.50	2026-11-17	\N
629	35	2	7	midterm	79.40	2026-12-05	\N
630	36	2	7	current	74.10	2026-12-03	\N
631	36	2	7	current	81.60	2026-12-01	\N
632	36	2	7	midterm	68.90	2026-12-02	\N
633	36	2	7	current	61.00	2026-11-21	\N
634	31	9	9	current	73.40	2026-11-16	\N
635	31	9	9	current	64.60	2026-11-30	\N
636	31	9	9	midterm	54.90	2026-12-02	\N
637	32	9	9	current	58.00	2026-12-04	\N
638	32	9	9	current	62.20	2026-12-08	\N
639	32	9	9	midterm	82.40	2026-11-18	\N
640	32	9	9	current	86.00	2026-11-16	\N
641	33	9	9	current	71.70	2026-11-19	\N
642	33	9	9	current	66.60	2026-12-11	\N
643	33	9	9	midterm	73.30	2026-12-07	\N
644	34	9	9	current	89.30	2026-12-02	\N
645	34	9	9	current	71.90	2026-12-07	\N
646	34	9	9	midterm	54.10	2026-11-17	\N
647	34	9	9	current	71.20	2026-11-18	\N
648	35	9	9	current	88.50	2026-11-30	\N
649	35	9	9	current	76.80	2026-11-16	\N
650	35	9	9	midterm	77.80	2026-11-29	\N
651	35	9	9	current	70.00	2026-12-09	\N
652	35	9	9	final	62.20	2026-11-16	\N
653	36	9	9	current	55.10	2026-11-24	\N
654	36	9	9	current	73.50	2026-11-26	\N
655	36	9	9	midterm	73.70	2026-11-27	\N
656	31	8	8	current	65.70	2026-12-02	\N
657	31	8	8	current	62.50	2026-11-18	\N
658	31	8	8	midterm	54.10	2026-12-01	\N
659	31	8	8	current	82.60	2026-11-22	\N
660	31	8	8	final	67.50	2026-11-29	\N
661	32	8	8	current	62.70	2026-11-23	\N
662	32	8	8	current	89.10	2026-11-20	\N
663	32	8	8	midterm	57.80	2026-11-16	\N
664	33	8	8	current	81.20	2026-11-17	\N
665	33	8	8	current	63.60	2026-11-27	\N
666	33	8	8	midterm	73.70	2026-11-30	\N
667	34	8	8	current	85.00	2026-11-23	\N
668	34	8	8	current	59.30	2026-11-22	\N
669	34	8	8	midterm	85.30	2026-11-27	\N
670	34	8	8	current	70.40	2026-12-01	\N
671	35	8	8	current	80.70	2026-11-20	\N
672	35	8	8	current	63.30	2026-12-03	\N
673	35	8	8	midterm	67.10	2026-11-24	\N
674	35	8	8	current	87.50	2026-12-09	\N
675	35	8	8	final	78.60	2026-11-24	\N
676	36	8	8	current	75.90	2026-11-22	\N
677	36	8	8	current	81.60	2026-11-25	\N
678	36	8	8	midterm	54.30	2026-11-17	\N
679	36	8	8	current	63.70	2026-11-22	\N
680	36	8	8	final	62.90	2026-11-25	\N
681	31	5	5	current	57.50	2026-11-24	\N
682	31	5	5	current	70.60	2026-11-29	\N
683	31	5	5	midterm	54.10	2026-12-02	\N
684	32	5	5	current	68.10	2026-11-21	\N
685	32	5	5	current	62.50	2026-11-27	\N
686	32	5	5	midterm	75.30	2026-11-23	\N
687	32	5	5	current	56.80	2026-12-11	\N
688	32	5	5	final	73.10	2026-11-24	\N
689	33	5	5	current	77.40	2026-11-17	\N
690	33	5	5	current	75.00	2026-12-05	\N
691	33	5	5	midterm	96.60	2026-11-25	\N
692	34	5	5	current	67.90	2026-11-25	\N
693	34	5	5	current	90.60	2026-12-06	\N
694	34	5	5	midterm	66.40	2026-12-01	\N
695	34	5	5	current	76.50	2026-12-04	\N
696	34	5	5	final	82.20	2026-12-01	\N
697	35	5	5	current	90.60	2026-12-06	\N
698	35	5	5	current	81.40	2026-11-26	\N
699	35	5	5	midterm	77.20	2026-12-06	\N
700	35	5	5	current	69.30	2026-11-18	\N
701	36	5	5	current	82.50	2026-11-26	\N
702	36	5	5	current	79.90	2026-12-08	\N
703	36	5	5	midterm	63.20	2026-11-17	\N
704	36	5	5	current	55.60	2026-11-18	\N
705	37	1	1	current	65.30	2026-11-26	\N
706	37	1	1	current	75.20	2026-11-27	\N
707	37	1	1	midterm	80.00	2026-12-10	\N
708	37	1	1	current	84.20	2026-11-29	\N
709	38	1	1	current	78.20	2026-12-03	\N
710	38	1	1	current	71.40	2026-11-22	\N
711	38	1	1	midterm	76.70	2026-12-09	\N
712	38	1	1	current	73.00	2026-12-03	\N
713	38	1	1	final	77.50	2026-11-29	\N
714	39	1	1	current	100.00	2026-12-03	\N
715	39	1	1	current	72.20	2026-11-20	\N
716	39	1	1	midterm	71.60	2026-12-03	\N
717	39	1	1	current	77.30	2026-12-06	\N
718	40	1	1	current	77.80	2026-11-21	\N
719	40	1	1	current	52.30	2026-12-02	\N
720	40	1	1	midterm	52.00	2026-11-25	\N
721	40	1	1	current	72.60	2026-12-07	\N
722	41	1	1	current	73.30	2026-12-10	\N
723	41	1	1	current	100.00	2026-11-26	\N
724	41	1	1	midterm	100.00	2026-11-25	\N
725	42	1	1	current	71.90	2026-12-06	\N
726	42	1	1	current	64.10	2026-11-19	\N
727	42	1	1	midterm	63.80	2026-11-28	\N
728	37	2	2	current	75.20	2026-11-24	\N
729	37	2	2	current	79.00	2026-11-24	\N
730	37	2	2	midterm	58.70	2026-11-21	\N
731	38	2	2	current	100.00	2026-12-08	\N
732	38	2	2	current	63.40	2026-11-27	\N
733	38	2	2	midterm	79.90	2026-12-06	\N
734	38	2	2	current	79.70	2026-12-07	\N
735	38	2	2	final	68.20	2026-11-21	\N
736	39	2	2	current	86.20	2026-11-30	\N
737	39	2	2	current	68.30	2026-12-04	\N
738	39	2	2	midterm	82.00	2026-11-23	\N
739	39	2	2	current	97.50	2026-11-29	\N
740	40	2	2	current	79.30	2026-11-27	\N
741	40	2	2	current	75.00	2026-12-10	\N
742	40	2	2	midterm	73.80	2026-11-23	\N
743	40	2	2	current	54.60	2026-12-01	\N
744	40	2	2	final	73.40	2026-12-11	\N
745	41	2	2	current	100.00	2026-11-23	\N
746	41	2	2	current	83.90	2026-12-07	\N
747	41	2	2	midterm	88.50	2026-12-08	\N
748	42	2	2	current	65.70	2026-11-27	\N
749	42	2	2	current	79.70	2026-11-19	\N
750	42	2	2	midterm	66.40	2026-11-20	\N
751	42	2	2	current	70.10	2026-12-07	\N
752	37	10	10	current	55.90	2026-11-17	\N
753	37	10	10	current	68.50	2026-12-04	\N
754	37	10	10	midterm	71.10	2026-12-01	\N
755	37	10	10	current	42.10	2026-12-04	\N
756	37	10	10	final	66.10	2026-11-30	\N
757	38	10	10	current	64.60	2026-11-27	\N
758	38	10	10	current	95.10	2026-12-08	\N
759	38	10	10	midterm	68.60	2026-11-21	\N
760	38	10	10	current	85.80	2026-11-21	\N
761	39	10	10	current	87.00	2026-11-30	\N
762	39	10	10	current	73.30	2026-11-20	\N
763	39	10	10	midterm	95.00	2026-12-06	\N
764	39	10	10	current	90.90	2026-12-01	\N
765	39	10	10	final	87.40	2026-11-20	\N
766	40	10	10	current	59.30	2026-12-11	\N
767	40	10	10	current	68.40	2026-12-04	\N
768	40	10	10	midterm	64.80	2026-12-04	\N
769	40	10	10	current	68.90	2026-11-22	\N
770	41	10	10	current	100.00	2026-11-19	\N
771	41	10	10	current	80.20	2026-11-30	\N
772	41	10	10	midterm	94.10	2026-11-25	\N
773	41	10	10	current	76.80	2026-11-26	\N
774	42	10	10	current	88.40	2026-12-10	\N
775	42	10	10	current	77.10	2026-11-27	\N
776	42	10	10	midterm	73.40	2026-11-22	\N
777	42	10	10	current	63.30	2026-12-09	\N
778	42	10	10	final	67.50	2026-12-05	\N
779	37	14	14	current	81.00	2026-12-04	\N
780	37	14	14	current	75.30	2026-11-18	\N
781	37	14	14	midterm	63.20	2026-11-21	\N
782	37	14	14	current	63.00	2026-11-30	\N
783	37	14	14	final	59.70	2026-12-06	\N
784	38	14	14	current	72.60	2026-11-23	\N
785	38	14	14	current	81.40	2026-11-17	\N
786	38	14	14	midterm	80.00	2026-11-27	\N
787	38	14	14	current	79.60	2026-12-03	\N
788	39	14	14	current	80.30	2026-11-27	\N
789	39	14	14	current	74.00	2026-11-19	\N
790	39	14	14	midterm	71.10	2026-11-17	\N
791	39	14	14	current	95.10	2026-11-21	\N
792	40	14	14	current	65.90	2026-11-22	\N
793	40	14	14	current	62.50	2026-11-26	\N
794	40	14	14	midterm	71.40	2026-11-18	\N
795	40	14	14	current	69.70	2026-12-10	\N
796	40	14	14	final	47.40	2026-11-21	\N
797	41	14	14	current	98.40	2026-11-23	\N
798	41	14	14	current	100.00	2026-11-20	\N
799	41	14	14	midterm	84.10	2026-12-02	\N
800	42	14	14	current	83.50	2026-11-25	\N
801	42	14	14	current	80.90	2026-11-30	\N
802	42	14	14	midterm	73.40	2026-12-03	\N
803	42	14	14	current	69.70	2026-12-02	\N
804	37	6	6	current	53.70	2026-12-03	\N
805	37	6	6	current	73.30	2026-11-20	\N
806	37	6	6	midterm	46.00	2026-11-22	\N
807	38	6	6	current	68.70	2026-11-20	\N
808	38	6	6	current	77.30	2026-11-18	\N
809	38	6	6	midterm	55.60	2026-11-18	\N
810	38	6	6	current	62.40	2026-11-22	\N
811	38	6	6	final	75.60	2026-11-27	\N
812	39	6	6	current	93.60	2026-11-28	\N
813	39	6	6	current	75.90	2026-11-27	\N
814	39	6	6	midterm	94.60	2026-11-24	\N
815	39	6	6	current	84.40	2026-11-28	\N
816	40	6	6	current	58.60	2026-11-30	\N
817	40	6	6	current	52.30	2026-11-28	\N
818	40	6	6	midterm	61.50	2026-12-09	\N
819	40	6	6	current	64.20	2026-11-17	\N
820	41	6	6	current	85.10	2026-11-22	\N
821	41	6	6	current	82.80	2026-11-30	\N
822	41	6	6	midterm	100.00	2026-11-29	\N
823	42	6	6	current	79.70	2026-12-06	\N
824	42	6	6	current	80.20	2026-12-05	\N
825	42	6	6	midterm	95.50	2026-11-19	\N
826	42	6	6	current	64.90	2026-12-01	\N
827	42	6	6	final	74.90	2026-11-30	\N
828	43	1	1	current	59.20	2026-11-30	\N
829	43	1	1	current	65.40	2026-11-20	\N
830	43	1	1	midterm	70.00	2026-11-25	\N
831	43	1	1	current	63.60	2026-12-09	\N
832	44	1	1	current	77.60	2026-11-30	\N
833	44	1	1	current	66.60	2026-11-17	\N
834	44	1	1	midterm	74.20	2026-12-07	\N
835	44	1	1	current	54.90	2026-12-03	\N
836	45	1	1	current	69.30	2026-11-17	\N
837	45	1	1	current	71.00	2026-11-18	\N
838	45	1	1	midterm	79.70	2026-11-30	\N
839	46	1	1	current	33.20	2026-12-04	\N
840	46	1	1	current	35.60	2026-12-10	\N
841	46	1	1	midterm	12.70	2026-11-20	\N
842	46	1	1	current	18.70	2026-11-24	\N
843	47	1	1	current	63.60	2026-11-29	\N
844	47	1	1	current	55.60	2026-12-01	\N
845	47	1	1	midterm	57.80	2026-12-02	\N
846	47	1	1	current	73.50	2026-12-06	\N
847	47	1	1	final	56.90	2026-11-16	\N
848	48	1	1	current	45.80	2026-11-21	\N
849	48	1	1	current	49.30	2026-12-04	\N
850	48	1	1	midterm	56.20	2026-12-06	\N
851	48	1	1	current	62.30	2026-12-11	\N
852	43	2	7	current	60.30	2026-12-09	\N
853	43	2	7	current	57.10	2026-11-22	\N
854	43	2	7	midterm	82.20	2026-12-07	\N
855	43	2	7	current	54.10	2026-11-17	\N
856	44	2	7	current	78.10	2026-11-22	\N
857	44	2	7	current	60.30	2026-11-23	\N
858	44	2	7	midterm	75.50	2026-12-02	\N
859	44	2	7	current	67.00	2026-12-03	\N
860	45	2	7	current	67.70	2026-11-18	\N
861	45	2	7	current	70.40	2026-12-07	\N
862	45	2	7	midterm	70.20	2026-11-20	\N
863	46	2	7	current	37.80	2026-11-16	\N
864	46	2	7	current	33.80	2026-11-29	\N
865	46	2	7	midterm	34.40	2026-11-16	\N
866	46	2	7	current	26.40	2026-12-03	\N
867	47	2	7	current	43.50	2026-11-28	\N
868	47	2	7	current	53.60	2026-11-25	\N
869	47	2	7	midterm	59.70	2026-11-27	\N
870	48	2	7	current	59.10	2026-11-28	\N
871	48	2	7	current	74.20	2026-12-09	\N
872	48	2	7	midterm	48.70	2026-11-26	\N
873	43	10	10	current	59.60	2026-12-10	\N
874	43	10	10	current	52.20	2026-12-03	\N
875	43	10	10	midterm	73.90	2026-12-03	\N
876	44	10	10	current	72.20	2026-11-17	\N
877	44	10	10	current	54.10	2026-11-20	\N
878	44	10	10	midterm	68.90	2026-11-17	\N
879	44	10	10	current	57.30	2026-11-29	\N
880	45	10	10	current	80.60	2026-12-07	\N
881	45	10	10	current	59.90	2026-12-08	\N
882	45	10	10	midterm	87.60	2026-11-27	\N
883	45	10	10	current	62.90	2026-12-01	\N
884	46	10	10	current	30.20	2026-11-28	\N
885	46	10	10	current	34.10	2026-12-10	\N
886	46	10	10	midterm	38.90	2026-11-26	\N
887	46	10	10	current	14.20	2026-11-23	\N
888	46	10	10	final	38.00	2026-12-08	\N
889	47	10	10	current	60.80	2026-11-27	\N
890	47	10	10	current	59.50	2026-11-27	\N
891	47	10	10	midterm	53.20	2026-12-08	\N
892	47	10	10	current	51.00	2026-11-28	\N
893	47	10	10	final	66.30	2026-11-24	\N
894	48	10	10	current	70.00	2026-11-26	\N
895	48	10	10	current	55.90	2026-12-06	\N
896	48	10	10	midterm	47.50	2026-12-01	\N
897	48	10	10	current	83.20	2026-11-27	\N
898	43	11	2	current	55.30	2026-11-20	\N
899	43	11	2	current	58.80	2026-12-01	\N
900	43	11	2	midterm	59.60	2026-11-30	\N
901	44	11	2	current	64.60	2026-12-03	\N
902	44	11	2	current	42.40	2026-12-02	\N
903	44	11	2	midterm	66.60	2026-11-21	\N
904	44	11	2	current	70.60	2026-11-17	\N
905	45	11	2	current	73.70	2026-11-24	\N
906	45	11	2	current	83.50	2026-11-30	\N
907	45	11	2	midterm	76.90	2026-12-06	\N
908	45	11	2	current	76.20	2026-11-18	\N
909	46	11	2	current	27.50	2026-11-28	\N
910	46	11	2	current	44.20	2026-11-16	\N
911	46	11	2	midterm	27.80	2026-12-11	\N
912	47	11	2	current	58.90	2026-11-25	\N
913	47	11	2	current	58.90	2026-11-16	\N
914	47	11	2	midterm	52.30	2026-12-02	\N
915	47	11	2	current	76.90	2026-11-22	\N
916	48	11	2	current	61.40	2026-12-10	\N
917	48	11	2	current	55.90	2026-11-18	\N
918	48	11	2	midterm	61.20	2026-12-05	\N
919	43	7	7	current	60.60	2026-12-06	\N
920	43	7	7	current	57.30	2026-11-24	\N
921	43	7	7	midterm	68.90	2026-11-17	\N
922	43	7	7	current	60.00	2026-11-19	\N
923	44	7	7	current	38.30	2026-12-04	\N
924	44	7	7	current	71.00	2026-12-01	\N
925	44	7	7	midterm	73.30	2026-12-08	\N
926	44	7	7	current	67.70	2026-12-05	\N
927	44	7	7	final	62.10	2026-11-16	\N
928	45	7	7	current	66.00	2026-12-05	\N
929	45	7	7	current	68.70	2026-12-04	\N
930	45	7	7	midterm	94.40	2026-11-21	\N
931	45	7	7	current	71.20	2026-12-03	\N
932	45	7	7	final	66.00	2026-12-09	\N
933	46	7	7	current	20.70	2026-12-10	\N
934	46	7	7	current	23.40	2026-11-29	\N
935	46	7	7	midterm	27.00	2026-11-17	\N
936	46	7	7	current	36.70	2026-11-29	\N
937	46	7	7	final	52.70	2026-11-28	\N
938	47	7	7	current	59.60	2026-12-03	\N
939	47	7	7	current	69.60	2026-12-08	\N
940	47	7	7	midterm	47.10	2026-11-20	\N
941	47	7	7	current	44.10	2026-11-16	\N
942	48	7	7	current	54.10	2026-11-27	\N
943	48	7	7	current	32.80	2026-11-29	\N
944	48	7	7	midterm	37.50	2026-11-26	\N
945	49	1	6	current	64.10	2026-12-04	\N
946	49	1	6	current	54.60	2026-11-26	\N
947	49	1	6	midterm	57.20	2026-12-09	\N
948	49	1	6	current	45.00	2026-11-19	\N
949	50	1	6	current	97.90	2026-11-22	\N
950	50	1	6	current	69.30	2026-12-06	\N
951	50	1	6	midterm	78.80	2026-12-03	\N
952	50	1	6	current	83.90	2026-12-07	\N
953	50	1	6	final	91.40	2026-11-17	\N
954	51	1	6	current	63.00	2026-11-23	\N
955	51	1	6	current	71.80	2026-11-16	\N
956	51	1	6	midterm	64.00	2026-12-01	\N
957	52	1	6	current	88.70	2026-11-29	\N
958	52	1	6	current	43.40	2026-11-28	\N
959	52	1	6	midterm	74.00	2026-11-21	\N
960	53	1	6	current	48.80	2026-11-29	\N
961	53	1	6	current	47.60	2026-11-25	\N
962	53	1	6	midterm	41.60	2026-12-09	\N
963	53	1	6	current	42.30	2026-11-16	\N
964	54	1	6	current	79.70	2026-12-06	\N
965	54	1	6	current	64.70	2026-12-04	\N
966	54	1	6	midterm	61.10	2026-11-23	\N
967	54	1	6	current	91.50	2026-12-02	\N
968	49	2	2	current	67.00	2026-12-01	\N
969	49	2	2	current	67.10	2026-11-18	\N
970	49	2	2	midterm	41.20	2026-12-10	\N
971	50	2	2	current	61.00	2026-11-23	\N
972	50	2	2	current	86.60	2026-12-09	\N
973	50	2	2	midterm	88.30	2026-12-10	\N
974	50	2	2	current	75.40	2026-11-27	\N
975	51	2	2	current	56.00	2026-11-28	\N
976	51	2	2	current	87.00	2026-12-04	\N
977	51	2	2	midterm	66.80	2026-12-11	\N
978	51	2	2	current	77.60	2026-12-07	\N
979	51	2	2	final	75.20	2026-12-07	\N
980	52	2	2	current	72.70	2026-11-27	\N
981	52	2	2	current	68.50	2026-12-07	\N
982	52	2	2	midterm	53.20	2026-12-07	\N
983	53	2	2	current	42.30	2026-12-06	\N
984	53	2	2	current	41.80	2026-12-02	\N
985	53	2	2	midterm	54.20	2026-12-07	\N
986	53	2	2	current	35.90	2026-12-02	\N
987	53	2	2	final	21.00	2026-11-19	\N
988	54	2	2	current	79.90	2026-12-02	\N
989	54	2	2	current	71.90	2026-11-27	\N
990	54	2	2	midterm	87.80	2026-11-21	\N
991	54	2	2	current	88.10	2026-11-30	\N
992	49	11	11	current	48.00	2026-11-17	\N
993	49	11	11	current	52.60	2026-11-17	\N
994	49	11	11	midterm	72.00	2026-11-20	\N
995	49	11	11	current	39.10	2026-12-07	\N
996	49	11	11	final	63.10	2026-12-09	\N
997	50	11	11	current	81.50	2026-11-25	\N
998	50	11	11	current	100.00	2026-12-10	\N
999	50	11	11	midterm	95.80	2026-11-27	\N
1000	50	11	11	current	93.80	2026-11-16	\N
1001	51	11	11	current	71.60	2026-11-22	\N
1002	51	11	11	current	86.80	2026-11-17	\N
1003	51	11	11	midterm	72.10	2026-12-10	\N
1004	51	11	11	current	74.70	2026-12-06	\N
1005	52	11	11	current	58.90	2026-11-21	\N
1006	52	11	11	current	49.60	2026-12-02	\N
1007	52	11	11	midterm	80.60	2026-12-09	\N
1008	53	11	11	current	38.10	2026-11-28	\N
1009	53	11	11	current	36.80	2026-11-27	\N
1010	53	11	11	midterm	28.80	2026-11-30	\N
1011	53	11	11	current	27.60	2026-11-30	\N
1012	53	11	11	final	31.40	2026-12-05	\N
1013	54	11	11	current	83.90	2026-12-09	\N
1014	54	11	11	current	83.20	2026-11-27	\N
1015	54	11	11	midterm	86.50	2026-11-29	\N
1016	54	11	11	current	89.80	2026-11-27	\N
1017	54	11	11	final	94.90	2026-11-25	\N
1018	49	9	9	current	52.20	2026-12-04	\N
1019	49	9	9	current	53.50	2026-11-26	\N
1020	49	9	9	midterm	58.80	2026-12-06	\N
1021	49	9	9	current	31.30	2026-12-05	\N
1022	49	9	9	final	52.10	2026-11-18	\N
1023	50	9	9	current	96.50	2026-11-22	\N
1024	50	9	9	current	75.90	2026-12-01	\N
1025	50	9	9	midterm	89.40	2026-12-03	\N
1026	50	9	9	current	73.00	2026-11-21	\N
1027	51	9	9	current	77.30	2026-12-08	\N
1028	51	9	9	current	51.00	2026-12-01	\N
1029	51	9	9	midterm	69.80	2026-12-02	\N
1030	51	9	9	current	84.20	2026-11-17	\N
1031	51	9	9	final	76.40	2026-11-17	\N
1032	52	9	9	current	70.80	2026-12-11	\N
1033	52	9	9	current	75.90	2026-11-19	\N
1034	52	9	9	midterm	54.10	2026-11-25	\N
1035	52	9	9	current	72.90	2026-12-07	\N
1036	52	9	9	final	71.50	2026-12-11	\N
1037	53	9	9	current	40.80	2026-11-29	\N
1038	53	9	9	current	57.40	2026-11-19	\N
1039	53	9	9	midterm	26.00	2026-12-08	\N
1040	54	9	9	current	60.20	2026-11-25	\N
1041	54	9	9	current	85.80	2026-11-30	\N
1042	54	9	9	midterm	55.70	2026-12-07	\N
1043	54	9	9	current	78.00	2026-11-21	\N
1044	49	6	11	current	43.60	2026-12-06	\N
1045	49	6	11	current	61.90	2026-12-01	\N
1046	49	6	11	midterm	65.30	2026-11-24	\N
1047	50	6	11	current	77.20	2026-11-29	\N
1048	50	6	11	current	94.50	2026-12-08	\N
1049	50	6	11	midterm	96.30	2026-11-28	\N
1050	50	6	11	current	88.20	2026-12-10	\N
1051	51	6	11	current	62.10	2026-11-19	\N
1052	51	6	11	current	64.90	2026-12-02	\N
1053	51	6	11	midterm	78.70	2026-12-06	\N
1054	52	6	11	current	67.80	2026-11-29	\N
1055	52	6	11	current	77.20	2026-12-02	\N
1056	52	6	11	midterm	75.60	2026-11-29	\N
1057	52	6	11	current	78.80	2026-11-25	\N
1058	52	6	11	final	77.90	2026-12-06	\N
1059	53	6	11	current	24.30	2026-11-25	\N
1060	53	6	11	current	48.80	2026-11-17	\N
1061	53	6	11	midterm	42.40	2026-12-08	\N
1062	53	6	11	current	28.20	2026-12-04	\N
1063	53	6	11	final	48.00	2026-12-06	\N
1064	54	6	11	current	97.80	2026-11-21	\N
1065	54	6	11	current	78.90	2026-12-06	\N
1066	54	6	11	midterm	64.80	2026-11-23	\N
1067	55	1	1	current	42.50	2026-12-08	\N
1068	55	1	1	current	44.20	2026-11-17	\N
1069	55	1	1	midterm	68.20	2026-12-03	\N
1070	55	1	1	current	66.10	2026-11-23	\N
1071	55	1	1	final	58.60	2026-11-18	\N
1072	56	1	1	current	84.20	2026-12-07	\N
1073	56	1	1	current	91.70	2026-11-28	\N
1074	56	1	1	midterm	72.80	2026-11-21	\N
1075	56	1	1	current	63.30	2026-12-01	\N
1076	56	1	1	final	65.50	2026-12-11	\N
1077	57	1	1	current	66.10	2026-12-08	\N
1078	57	1	1	current	45.30	2026-12-09	\N
1079	57	1	1	midterm	66.40	2026-11-19	\N
1080	57	1	1	current	52.40	2026-11-18	\N
1081	57	1	1	final	34.70	2026-12-09	\N
1082	58	1	1	current	73.10	2026-12-05	\N
1083	58	1	1	current	76.00	2026-12-06	\N
1084	58	1	1	midterm	58.30	2026-11-23	\N
1085	58	1	1	current	78.40	2026-11-27	\N
1086	59	1	1	current	61.90	2026-11-26	\N
1087	59	1	1	current	52.60	2026-11-25	\N
1088	59	1	1	midterm	64.00	2026-12-06	\N
1089	59	1	1	current	78.10	2026-11-26	\N
1090	60	1	1	current	46.60	2026-11-24	\N
1091	60	1	1	current	48.50	2026-12-04	\N
1092	60	1	1	midterm	32.00	2026-11-20	\N
1093	60	1	1	current	42.60	2026-11-27	\N
1094	55	2	2	current	56.80	2026-11-23	\N
1095	55	2	2	current	67.00	2026-12-01	\N
1096	55	2	2	midterm	69.90	2026-11-26	\N
1097	55	2	2	current	61.50	2026-11-19	\N
1098	56	2	2	current	61.60	2026-11-17	\N
1099	56	2	2	current	57.30	2026-12-09	\N
1100	56	2	2	midterm	68.50	2026-12-05	\N
1101	57	2	2	current	44.50	2026-11-18	\N
1102	57	2	2	current	48.70	2026-11-18	\N
1103	57	2	2	midterm	60.10	2026-11-19	\N
1104	57	2	2	current	38.20	2026-11-29	\N
1105	57	2	2	final	59.20	2026-12-06	\N
1106	58	2	2	current	89.90	2026-12-04	\N
1107	58	2	2	current	61.40	2026-12-10	\N
1108	58	2	2	midterm	77.20	2026-12-09	\N
1109	58	2	2	current	81.40	2026-12-03	\N
1110	58	2	2	final	75.10	2026-11-29	\N
1111	59	2	2	current	67.70	2026-11-19	\N
1112	59	2	2	current	63.40	2026-11-22	\N
1113	59	2	2	midterm	73.70	2026-11-18	\N
1114	59	2	2	current	69.40	2026-11-29	\N
1115	59	2	2	final	65.40	2026-11-27	\N
1116	60	2	2	current	37.60	2026-11-18	\N
1117	60	2	2	current	48.10	2026-12-06	\N
1118	60	2	2	midterm	42.80	2026-11-27	\N
1119	55	14	14	current	66.10	2026-11-24	\N
1120	55	14	14	current	55.30	2026-11-16	\N
1121	55	14	14	midterm	69.70	2026-11-16	\N
1122	55	14	14	current	47.10	2026-11-20	\N
1123	55	14	14	final	54.60	2026-11-26	\N
1124	56	14	14	current	88.00	2026-12-11	\N
1125	56	14	14	current	66.20	2026-11-17	\N
1126	56	14	14	midterm	63.70	2026-12-07	\N
1127	56	14	14	current	67.90	2026-12-08	\N
1128	57	14	14	current	56.70	2026-12-10	\N
1129	57	14	14	current	49.70	2026-11-27	\N
1130	57	14	14	midterm	41.30	2026-11-27	\N
1131	57	14	14	current	27.00	2026-12-08	\N
1132	58	14	14	current	75.60	2026-11-22	\N
1133	58	14	14	current	77.60	2026-12-11	\N
1134	58	14	14	midterm	85.00	2026-11-17	\N
1135	58	14	14	current	74.50	2026-12-01	\N
1136	58	14	14	final	88.00	2026-11-24	\N
1137	59	14	14	current	73.30	2026-11-22	\N
1138	59	14	14	current	63.70	2026-11-20	\N
1139	59	14	14	midterm	64.20	2026-11-17	\N
1140	60	14	14	current	54.80	2026-12-07	\N
1141	60	14	14	current	53.20	2026-11-27	\N
1142	60	14	14	midterm	56.50	2026-11-21	\N
1143	60	14	14	current	32.20	2026-11-24	\N
1144	55	11	11	current	63.40	2026-12-02	\N
1145	55	11	11	current	61.90	2026-12-08	\N
1146	55	11	11	midterm	74.70	2026-12-06	\N
1147	56	11	11	current	64.60	2026-11-28	\N
1148	56	11	11	current	82.00	2026-11-17	\N
1149	56	11	11	midterm	65.00	2026-12-08	\N
1150	56	11	11	current	67.10	2026-11-17	\N
1151	57	11	11	current	59.80	2026-11-29	\N
1152	57	11	11	current	60.00	2026-11-27	\N
1153	57	11	11	midterm	58.20	2026-11-16	\N
1154	57	11	11	current	58.60	2026-11-27	\N
1155	57	11	11	final	51.30	2026-11-20	\N
1156	58	11	11	current	82.90	2026-12-07	\N
1157	58	11	11	current	81.20	2026-11-25	\N
1158	58	11	11	midterm	85.60	2026-12-07	\N
1159	58	11	11	current	76.30	2026-11-24	\N
1160	59	11	11	current	86.50	2026-11-26	\N
1161	59	11	11	current	69.50	2026-12-10	\N
1162	59	11	11	midterm	83.60	2026-11-24	\N
1163	59	11	11	current	73.00	2026-12-04	\N
1164	59	11	11	final	77.50	2026-11-22	\N
1165	60	11	11	current	28.90	2026-12-10	\N
1166	60	11	11	current	43.10	2026-11-20	\N
1167	60	11	11	midterm	30.60	2026-11-26	\N
1168	60	11	11	current	44.90	2026-11-18	\N
1169	55	7	12	current	61.70	2026-11-19	\N
1170	55	7	12	current	56.30	2026-11-17	\N
1171	55	7	12	midterm	61.20	2026-12-06	\N
1172	56	7	12	current	93.10	2026-12-04	\N
1173	56	7	12	current	83.60	2026-12-08	\N
1174	56	7	12	midterm	70.90	2026-12-05	\N
1175	56	7	12	current	59.90	2026-11-27	\N
1176	56	7	12	final	64.90	2026-11-30	\N
1177	57	7	12	current	30.80	2026-11-30	\N
1178	57	7	12	current	65.30	2026-11-16	\N
1179	57	7	12	midterm	56.50	2026-11-24	\N
1180	58	7	12	current	78.70	2026-12-09	\N
1181	58	7	12	current	63.90	2026-12-06	\N
1182	58	7	12	midterm	81.90	2026-11-17	\N
1183	58	7	12	current	69.60	2026-11-16	\N
1184	58	7	12	final	81.70	2026-11-19	\N
1185	59	7	12	current	77.70	2026-12-06	\N
1186	59	7	12	current	51.60	2026-11-16	\N
1187	59	7	12	midterm	71.10	2026-12-05	\N
1188	59	7	12	current	63.30	2026-11-30	\N
1189	59	7	12	final	72.10	2026-12-10	\N
1190	60	7	12	current	49.60	2026-11-25	\N
1191	60	7	12	current	41.40	2026-12-06	\N
1192	60	7	12	midterm	76.00	2026-11-23	\N
1193	60	7	12	current	34.60	2026-11-16	\N
1194	60	7	12	final	46.30	2026-11-28	\N
1195	61	1	1	current	64.80	2026-12-06	\N
1196	61	1	1	current	80.10	2026-11-19	\N
1197	61	1	1	midterm	81.60	2026-11-16	\N
1198	62	1	1	current	81.60	2026-11-17	\N
1199	62	1	1	current	94.80	2026-11-30	\N
1200	62	1	1	midterm	100.00	2026-11-25	\N
1201	62	1	1	current	100.00	2026-11-26	\N
1202	62	1	1	final	94.70	2026-11-17	\N
1203	63	1	1	current	80.60	2026-11-18	\N
1204	63	1	1	current	76.10	2026-12-02	\N
1205	63	1	1	midterm	85.40	2026-12-03	\N
1206	63	1	1	current	55.10	2026-12-06	\N
1207	64	1	1	current	100.00	2026-11-28	\N
1208	64	1	1	current	100.00	2026-11-27	\N
1209	64	1	1	midterm	91.00	2026-12-06	\N
1210	64	1	1	current	100.00	2026-12-10	\N
1211	65	1	1	current	59.60	2026-12-04	\N
1212	65	1	1	current	45.80	2026-12-07	\N
1213	65	1	1	midterm	65.00	2026-11-27	\N
1214	66	1	1	current	71.80	2026-12-05	\N
1215	66	1	1	current	61.30	2026-11-28	\N
1216	66	1	1	midterm	35.70	2026-11-27	\N
1217	66	1	1	current	45.60	2026-11-19	\N
1218	61	2	2	current	75.60	2026-11-23	\N
1219	61	2	2	current	72.70	2026-12-07	\N
1220	61	2	2	midterm	100.00	2026-11-22	\N
1221	61	2	2	current	92.60	2026-11-28	\N
1222	62	2	2	current	92.90	2026-11-29	\N
1223	62	2	2	current	100.00	2026-12-01	\N
1224	62	2	2	midterm	100.00	2026-11-16	\N
1225	63	2	2	current	76.30	2026-11-21	\N
1226	63	2	2	current	72.30	2026-12-04	\N
1227	63	2	2	midterm	67.70	2026-12-03	\N
1228	64	2	2	current	100.00	2026-11-30	\N
1229	64	2	2	current	87.20	2026-12-07	\N
1230	64	2	2	midterm	100.00	2026-11-27	\N
1231	65	2	2	current	57.10	2026-11-17	\N
1232	65	2	2	current	33.90	2026-11-30	\N
1233	65	2	2	midterm	71.50	2026-11-19	\N
1234	65	2	2	current	63.10	2026-12-10	\N
1235	65	2	2	final	61.40	2026-12-05	\N
1236	66	2	2	current	45.50	2026-11-16	\N
1237	66	2	2	current	67.90	2026-11-21	\N
1238	66	2	2	midterm	56.90	2026-11-20	\N
1239	66	2	2	current	69.60	2026-12-08	\N
1240	66	2	2	final	55.60	2026-12-07	\N
1241	61	5	10	current	83.60	2026-12-05	\N
1242	61	5	10	current	72.80	2026-11-27	\N
1243	61	5	10	midterm	77.50	2026-12-10	\N
1244	61	5	10	current	75.40	2026-11-30	\N
1245	62	5	10	current	100.00	2026-12-08	\N
1246	62	5	10	current	99.20	2026-11-21	\N
1247	62	5	10	midterm	85.50	2026-11-19	\N
1248	63	5	10	current	70.20	2026-11-24	\N
1249	63	5	10	current	67.20	2026-12-10	\N
1250	63	5	10	midterm	62.70	2026-11-18	\N
1251	63	5	10	current	79.40	2026-11-27	\N
1252	63	5	10	final	74.20	2026-12-04	\N
1253	64	5	10	current	73.20	2026-12-11	\N
1254	64	5	10	current	82.50	2026-12-08	\N
1255	64	5	10	midterm	95.60	2026-11-30	\N
1256	64	5	10	current	100.00	2026-11-30	\N
1257	65	5	10	current	60.40	2026-12-02	\N
1258	65	5	10	current	55.60	2026-12-10	\N
1259	65	5	10	midterm	53.20	2026-12-10	\N
1260	65	5	10	current	60.10	2026-11-21	\N
1261	66	5	10	current	76.10	2026-11-28	\N
1262	66	5	10	current	58.70	2026-11-20	\N
1263	66	5	10	midterm	62.50	2026-12-10	\N
1264	61	8	8	current	70.40	2026-11-17	\N
1265	61	8	8	current	81.30	2026-11-23	\N
1266	61	8	8	midterm	67.20	2026-12-02	\N
1267	61	8	8	current	70.70	2026-12-09	\N
1268	61	8	8	final	56.40	2026-11-28	\N
1269	62	8	8	current	100.00	2026-11-21	\N
1270	62	8	8	current	83.40	2026-11-25	\N
1271	62	8	8	midterm	100.00	2026-11-28	\N
1272	63	8	8	current	80.10	2026-12-11	\N
1273	63	8	8	current	79.40	2026-12-11	\N
1274	63	8	8	midterm	78.80	2026-11-19	\N
1275	63	8	8	current	61.40	2026-12-08	\N
1276	64	8	8	current	100.00	2026-11-20	\N
1277	64	8	8	current	100.00	2026-12-10	\N
1278	64	8	8	midterm	100.00	2026-11-21	\N
1279	64	8	8	current	98.80	2026-11-28	\N
1280	64	8	8	final	100.00	2026-12-01	\N
1281	65	8	8	current	72.10	2026-11-19	\N
1282	65	8	8	current	58.80	2026-12-03	\N
1283	65	8	8	midterm	57.30	2026-12-10	\N
1284	65	8	8	current	74.40	2026-12-03	\N
1285	65	8	8	final	62.40	2026-11-16	\N
1286	66	8	8	current	50.50	2026-12-03	\N
1287	66	8	8	current	59.90	2026-12-05	\N
1288	66	8	8	midterm	49.90	2026-11-18	\N
1289	66	8	8	current	58.40	2026-12-09	\N
1290	61	3	3	current	87.60	2026-11-25	\N
1291	61	3	3	current	60.10	2026-11-16	\N
1292	61	3	3	midterm	71.20	2026-12-08	\N
1293	61	3	3	current	92.10	2026-11-20	\N
1294	61	3	3	final	80.70	2026-12-10	\N
1295	62	3	3	current	100.00	2026-11-25	\N
1296	62	3	3	current	100.00	2026-12-10	\N
1297	62	3	3	midterm	100.00	2026-11-29	\N
1298	63	3	3	current	84.90	2026-11-23	\N
1299	63	3	3	current	93.90	2026-11-16	\N
1300	63	3	3	midterm	82.70	2026-11-21	\N
1301	63	3	3	current	86.80	2026-12-04	\N
1302	63	3	3	final	69.90	2026-12-03	\N
1303	64	3	3	current	87.40	2026-12-02	\N
1304	64	3	3	current	82.00	2026-11-26	\N
1305	64	3	3	midterm	95.90	2026-12-01	\N
1306	64	3	3	current	89.60	2026-12-01	\N
1307	64	3	3	final	100.00	2026-11-20	\N
1308	65	3	3	current	77.10	2026-11-18	\N
1309	65	3	3	current	72.50	2026-12-04	\N
1310	65	3	3	midterm	62.60	2026-11-16	\N
1311	66	3	3	current	68.20	2026-11-16	\N
1312	66	3	3	current	59.20	2026-11-18	\N
1313	66	3	3	midterm	41.60	2026-12-11	\N
1314	66	3	3	current	47.90	2026-11-17	\N
1315	66	3	3	final	56.20	2026-11-23	\N
1316	67	1	6	current	87.80	2026-11-29	\N
1317	67	1	6	current	77.80	2026-11-18	\N
1318	67	1	6	midterm	73.20	2026-12-08	\N
1319	68	1	6	current	74.90	2026-11-27	\N
1320	68	1	6	current	65.90	2026-12-11	\N
1321	68	1	6	midterm	84.20	2026-12-05	\N
1322	69	1	6	current	97.60	2026-12-05	\N
1323	69	1	6	current	86.10	2026-11-23	\N
1324	69	1	6	midterm	70.40	2026-12-07	\N
1325	69	1	6	current	90.70	2026-11-19	\N
1326	70	1	6	current	41.80	2026-12-02	\N
1327	70	1	6	current	52.30	2026-12-09	\N
1328	70	1	6	midterm	37.20	2026-11-27	\N
1329	70	1	6	current	59.80	2026-11-24	\N
1330	71	1	6	current	74.90	2026-11-28	\N
1331	71	1	6	current	84.20	2026-11-28	\N
1332	71	1	6	midterm	90.50	2026-11-26	\N
1333	71	1	6	current	100.00	2026-11-16	\N
1334	71	1	6	final	91.60	2026-11-29	\N
1335	72	1	6	current	72.60	2026-11-26	\N
1336	72	1	6	current	52.10	2026-11-25	\N
1337	72	1	6	midterm	68.10	2026-12-11	\N
1338	67	2	2	current	75.80	2026-11-24	\N
1339	67	2	2	current	55.10	2026-12-10	\N
1340	67	2	2	midterm	66.40	2026-12-03	\N
1341	68	2	2	current	94.90	2026-11-29	\N
1342	68	2	2	current	94.60	2026-12-05	\N
1343	68	2	2	midterm	97.30	2026-12-10	\N
1344	69	2	2	current	99.30	2026-11-22	\N
1345	69	2	2	current	72.10	2026-12-07	\N
1346	69	2	2	midterm	91.40	2026-11-28	\N
1347	69	2	2	current	89.90	2026-12-06	\N
1348	69	2	2	final	82.60	2026-12-04	\N
1349	70	2	2	current	54.00	2026-11-21	\N
1350	70	2	2	current	42.70	2026-11-20	\N
1351	70	2	2	midterm	49.80	2026-11-20	\N
1352	71	2	2	current	82.90	2026-11-17	\N
1353	71	2	2	current	63.90	2026-11-22	\N
1354	71	2	2	midterm	79.90	2026-12-11	\N
1355	71	2	2	current	49.70	2026-11-26	\N
1356	72	2	2	current	72.60	2026-12-09	\N
1357	72	2	2	current	64.90	2026-12-06	\N
1358	72	2	2	midterm	69.90	2026-12-04	\N
1359	72	2	2	current	56.20	2026-11-24	\N
1360	72	2	2	final	43.50	2026-11-29	\N
1361	67	12	3	current	74.10	2026-12-06	\N
1362	67	12	3	current	78.70	2026-12-06	\N
1363	67	12	3	midterm	91.80	2026-11-22	\N
1364	68	12	3	current	86.70	2026-11-17	\N
1365	68	12	3	current	100.00	2026-11-17	\N
1366	68	12	3	midterm	89.80	2026-11-23	\N
1367	68	12	3	current	76.60	2026-12-02	\N
1368	69	12	3	current	58.60	2026-11-20	\N
1369	69	12	3	current	79.40	2026-11-26	\N
1370	69	12	3	midterm	91.50	2026-11-27	\N
1371	70	12	3	current	34.20	2026-12-02	\N
1372	70	12	3	current	54.80	2026-11-30	\N
1373	70	12	3	midterm	48.40	2026-11-28	\N
1374	70	12	3	current	47.40	2026-11-17	\N
1375	71	12	3	current	100.00	2026-12-02	\N
1376	71	12	3	current	81.80	2026-12-01	\N
1377	71	12	3	midterm	80.10	2026-11-30	\N
1378	71	12	3	current	81.40	2026-11-23	\N
1379	72	12	3	current	83.30	2026-11-28	\N
1380	72	12	3	current	61.90	2026-11-24	\N
1381	72	12	3	midterm	67.60	2026-12-10	\N
1382	67	13	13	current	75.50	2026-11-17	\N
1383	67	13	13	current	77.20	2026-11-25	\N
1384	67	13	13	midterm	78.00	2026-11-23	\N
1385	67	13	13	current	70.50	2026-12-06	\N
1386	67	13	13	final	75.40	2026-11-26	\N
1387	68	13	13	current	64.10	2026-12-09	\N
1388	68	13	13	current	65.60	2026-12-02	\N
1389	68	13	13	midterm	94.10	2026-11-16	\N
1390	69	13	13	current	97.60	2026-11-25	\N
1391	69	13	13	current	75.50	2026-12-03	\N
1392	69	13	13	midterm	82.30	2026-11-16	\N
1393	70	13	13	current	42.00	2026-11-28	\N
1394	70	13	13	current	37.50	2026-12-08	\N
1395	70	13	13	midterm	50.40	2026-11-29	\N
1396	70	13	13	current	45.80	2026-12-03	\N
1397	71	13	13	current	94.50	2026-11-24	\N
1398	71	13	13	current	77.90	2026-11-16	\N
1399	71	13	13	midterm	85.70	2026-12-07	\N
1400	72	13	13	current	63.40	2026-12-08	\N
1401	72	13	13	current	66.20	2026-12-11	\N
1402	72	13	13	midterm	52.40	2026-12-11	\N
1403	72	13	13	current	47.00	2026-11-20	\N
1404	67	4	9	current	58.10	2026-12-08	\N
1405	67	4	9	current	69.10	2026-12-04	\N
1406	67	4	9	midterm	80.50	2026-12-10	\N
1407	68	4	9	current	72.80	2026-11-27	\N
1408	68	4	9	current	76.80	2026-11-30	\N
1409	68	4	9	midterm	74.20	2026-11-29	\N
1410	68	4	9	current	100.00	2026-12-11	\N
1411	69	4	9	current	88.60	2026-12-05	\N
1412	69	4	9	current	60.40	2026-12-08	\N
1413	69	4	9	midterm	90.00	2026-11-21	\N
1414	69	4	9	current	76.40	2026-11-17	\N
1415	69	4	9	final	78.50	2026-11-19	\N
1416	70	4	9	current	55.00	2026-11-18	\N
1417	70	4	9	current	56.70	2026-11-26	\N
1418	70	4	9	midterm	51.40	2026-11-27	\N
1419	70	4	9	current	37.70	2026-12-10	\N
1420	70	4	9	final	55.50	2026-11-27	\N
1421	71	4	9	current	91.90	2026-11-18	\N
1422	71	4	9	current	90.30	2026-11-20	\N
1423	71	4	9	midterm	77.60	2026-11-27	\N
1424	71	4	9	current	89.40	2026-11-25	\N
1425	72	4	9	current	63.20	2026-12-09	\N
1426	72	4	9	current	63.00	2026-12-02	\N
1427	72	4	9	midterm	43.50	2026-12-06	\N
1428	72	4	9	current	32.90	2026-12-05	\N
\.


--
-- Data for Name: login_history; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.login_history (login_id, user_id, login_name, success, ip_address, created_at) FROM stdin;
1	1	admin	t	127.0.0.1	2026-12-14 21:56:47.334+05
2	2	teacher01	t	127.0.0.1	2026-12-14 21:56:50.831712+05
3	16	student001	t	127.0.0.1	2026-12-14 21:56:51.785356+05
4	1	admin	t	127.0.0.1	2026-12-14 21:57:10.838923+05
5	2	teacher01	t	127.0.0.1	2026-12-14 21:57:14.38346+05
6	16	student001	t	127.0.0.1	2026-12-14 21:57:15.382092+05
7	1	admin	t	127.0.0.1	2026-12-14 21:57:27.651036+05
8	2	teacher01	t	127.0.0.1	2026-12-14 21:57:31.131901+05
9	16	student001	t	127.0.0.1	2026-12-14 21:57:32.135744+05
10	1	admin	t	127.0.0.1	2026-12-14 21:58:36.68003+05
11	2	teacher01	t	127.0.0.1	2026-12-14 21:58:40.813347+05
12	16	student001	t	127.0.0.1	2026-12-14 21:58:41.840185+05
\.


--
-- Data for Name: notifications; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.notifications (notification_id, user_id, sender_id, kind, title, body, is_read, created_at) FROM stdin;
1	17	\N	low_gpa	Низкий средний балл	Ваш средний балл 43.27 ниже порога 50. Обратитесь к преподавателям.	f	2026-12-14 21:56:30.958027+05
2	19	\N	low_gpa	Низкий средний балл	Ваш средний балл 44.05 ниже порога 50. Обратитесь к преподавателям.	f	2026-12-14 21:56:30.958027+05
3	33	\N	low_gpa	Низкий средний балл	Ваш средний балл 42.38 ниже порога 50. Обратитесь к преподавателям.	f	2026-12-14 21:56:30.958027+05
4	44	\N	low_gpa	Низкий средний балл	Ваш средний балл 31.90 ниже порога 50. Обратитесь к преподавателям.	f	2026-12-14 21:56:30.958027+05
5	61	\N	low_gpa	Низкий средний балл	Ваш средний балл 30.86 ниже порога 50. Обратитесь к преподавателям.	f	2026-12-14 21:56:30.958027+05
6	68	\N	low_gpa	Низкий средний балл	Ваш средний балл 38.82 ниже порога 50. Обратитесь к преподавателям.	f	2026-12-14 21:56:30.958027+05
7	75	\N	low_gpa	Низкий средний балл	Ваш средний балл 44.52 ниже порога 50. Обратитесь к преподавателям.	f	2026-12-14 21:56:30.958027+05
8	85	\N	low_gpa	Низкий средний балл	Ваш средний балл 47.72 ниже порога 50. Обратитесь к преподавателям.	f	2026-12-14 21:56:30.958027+05
9	16	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
10	17	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
11	18	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
12	19	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
13	20	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
14	21	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
15	22	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
16	23	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
17	24	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
18	25	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
19	26	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
20	27	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
21	28	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
22	29	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
23	30	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
24	31	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
25	32	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
26	33	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
27	34	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
28	35	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
29	36	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
30	37	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
31	38	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
32	39	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
33	40	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
34	41	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
35	42	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
36	43	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
37	44	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
38	45	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
39	46	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
40	47	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
41	48	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
42	49	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
43	50	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
44	51	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
45	52	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
46	53	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
47	54	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
48	55	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
49	56	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
50	57	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
51	58	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
52	59	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
53	60	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
54	61	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
55	62	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
56	63	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
57	64	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
58	65	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
59	66	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
60	67	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
61	68	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
62	69	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
63	70	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
64	71	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
65	72	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
66	73	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
67	74	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
68	75	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
69	76	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
70	77	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
71	78	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
72	79	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
73	80	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
74	81	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
75	82	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
76	83	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
77	84	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
78	85	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
79	86	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
80	87	1	info	Добро пожаловать в SMART UNIVERSITY	Расписание и оценки доступны в личном кабинете.	f	2026-12-14 21:56:31.443217+05
\.


--
-- Data for Name: questions; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.questions (question_id, exam_id, text, points) FROM stdin;
1	1	Какая нормальная форма устраняет транзитивные зависимости неключевых атрибутов?	1.00
2	1	Какие команды управляют транзакциями в SQL?	1.00
3	1	Какое ограничение гарантирует уникальность значений и допускает NULL (в PostgreSQL)?	1.00
4	1	Какой оператор показывает план выполнения запроса в PostgreSQL?	1.00
5	1	Что ускоряют индексы?	1.00
6	2	Какая нормальная форма устраняет транзитивные зависимости неключевых атрибутов?	1.00
7	2	Какие команды управляют транзакциями в SQL?	1.00
8	2	Какое ограничение гарантирует уникальность значений и допускает NULL (в PostgreSQL)?	1.00
9	2	Какой оператор показывает план выполнения запроса в PostgreSQL?	1.00
10	2	Что ускоряют индексы?	1.00
11	3	Чему равна производная функции sin(x)?	1.00
12	3	Чему равен определенный интеграл от 0 до 1 функции 2x?	1.00
13	3	Какие из чисел простые?	1.00
14	3	Сколько корней имеет уравнение x^2 - 4 = 0?	1.00
15	3	Чему равен определитель единичной матрицы 3x3?	1.00
\.


--
-- Data for Name: roles; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.roles (role_id, name, description) FROM stdin;
1	admin	Администратор
2	teacher	Преподаватель
3	student	Студент
\.


--
-- Data for Name: schedule; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.schedule (lesson_id, group_id, subject_id, teacher_id, room_id, lesson_date, start_time, end_time, lesson_type) FROM stdin;
1	1	1	6	1	2026-11-19	12:30:00	14:00:00	lecture
2	1	1	6	1	2026-11-20	12:30:00	14:00:00	practice
3	1	2	7	1	2026-11-17	14:10:00	15:40:00	lecture
4	1	2	7	1	2026-11-18	12:30:00	14:00:00	practice
5	1	10	10	1	2026-11-16	08:30:00	10:00:00	lecture
6	1	10	10	1	2026-11-18	14:10:00	15:40:00	practice
7	1	14	5	1	2026-11-17	10:10:00	11:40:00	lecture
8	1	14	5	1	2026-11-20	10:10:00	11:40:00	practice
9	1	3	8	1	2026-11-16	10:10:00	11:40:00	lecture
10	1	3	8	1	2026-11-20	08:30:00	10:00:00	practice
11	2	1	6	1	2026-11-20	14:10:00	15:40:00	lecture
12	2	1	6	1	2026-11-19	08:30:00	10:00:00	practice
13	2	2	7	1	2026-11-17	08:30:00	10:00:00	lecture
14	2	2	7	1	2026-11-16	12:30:00	14:00:00	practice
15	2	12	3	2	2026-11-18	12:30:00	14:00:00	lecture
16	2	12	3	1	2026-11-19	10:10:00	11:40:00	practice
17	2	14	14	2	2026-11-16	08:30:00	10:00:00	lecture
18	2	14	14	2	2026-11-19	12:30:00	14:00:00	practice
19	2	6	11	2	2026-11-20	10:10:00	11:40:00	lecture
20	2	6	11	1	2026-11-17	12:30:00	14:00:00	practice
21	3	1	6	3	2026-11-20	10:10:00	11:40:00	lecture
22	3	1	6	2	2026-11-17	12:30:00	14:00:00	practice
23	3	2	2	2	2026-11-20	08:30:00	10:00:00	lecture
24	3	2	2	2	2026-11-16	12:30:00	14:00:00	practice
25	3	4	9	2	2026-11-20	12:30:00	14:00:00	lecture
26	3	4	9	2	2026-11-19	10:10:00	11:40:00	practice
27	3	10	10	2	2026-11-20	14:10:00	15:40:00	lecture
28	3	10	10	1	2026-11-19	14:10:00	15:40:00	practice
29	3	13	4	2	2026-11-16	10:10:00	11:40:00	lecture
30	3	13	4	2	2026-11-17	08:30:00	10:00:00	practice
31	4	1	6	2	2026-11-17	14:10:00	15:40:00	lecture
32	4	1	6	3	2026-11-16	08:30:00	10:00:00	practice
33	4	2	7	4	2026-11-20	10:10:00	11:40:00	lecture
34	4	2	7	2	2026-11-18	14:10:00	15:40:00	practice
35	4	14	14	2	2026-11-19	14:10:00	15:40:00	lecture
36	4	14	14	3	2026-11-20	14:10:00	15:40:00	practice
37	4	5	5	3	2026-11-19	12:30:00	14:00:00	lecture
38	4	5	5	3	2026-11-17	08:30:00	10:00:00	practice
39	4	11	2	2	2026-11-17	10:10:00	11:40:00	lecture
40	4	11	2	3	2026-11-19	10:10:00	11:40:00	practice
41	5	1	6	3	2026-11-20	08:30:00	10:00:00	lecture
42	5	1	6	1	2026-11-18	10:10:00	11:40:00	practice
43	5	2	2	2	2026-11-19	08:30:00	10:00:00	lecture
44	5	2	2	3	2026-11-18	14:10:00	15:40:00	practice
45	5	13	13	4	2026-11-17	08:30:00	10:00:00	lecture
46	5	13	13	4	2026-11-16	08:30:00	10:00:00	practice
47	5	5	5	4	2026-11-19	10:10:00	11:40:00	lecture
48	5	5	5	1	2026-11-18	08:30:00	10:00:00	practice
49	5	14	5	3	2026-11-19	14:10:00	15:40:00	lecture
50	5	14	5	3	2026-11-16	12:30:00	14:00:00	practice
51	6	1	1	2	2026-11-18	10:10:00	11:40:00	lecture
52	6	1	1	4	2026-11-20	08:30:00	10:00:00	practice
53	6	2	7	3	2026-11-20	12:30:00	14:00:00	lecture
54	6	2	7	3	2026-11-19	08:30:00	10:00:00	practice
55	6	9	9	4	2026-11-19	14:10:00	15:40:00	lecture
56	6	9	9	3	2026-11-18	12:30:00	14:00:00	practice
57	6	8	8	3	2026-11-17	10:10:00	11:40:00	lecture
58	6	8	8	5	2026-11-19	10:10:00	11:40:00	practice
59	6	5	5	1	2026-11-16	14:10:00	15:40:00	lecture
60	6	5	5	3	2026-11-17	14:10:00	15:40:00	practice
61	7	1	1	4	2026-11-17	10:10:00	11:40:00	lecture
62	7	1	1	5	2026-11-20	10:10:00	11:40:00	practice
63	7	2	2	2	2026-11-18	08:30:00	10:00:00	lecture
64	7	2	2	5	2026-11-17	08:30:00	10:00:00	practice
65	7	10	10	3	2026-11-16	10:10:00	11:40:00	lecture
66	7	10	10	4	2026-11-20	12:30:00	14:00:00	practice
67	7	14	14	4	2026-11-16	12:30:00	14:00:00	lecture
68	7	14	14	4	2026-11-19	08:30:00	10:00:00	practice
69	7	6	6	5	2026-11-19	14:10:00	15:40:00	lecture
70	7	6	6	4	2026-11-18	14:10:00	15:40:00	practice
71	8	1	1	5	2026-11-16	12:30:00	14:00:00	lecture
72	8	1	1	3	2026-11-18	08:30:00	10:00:00	practice
73	8	2	7	3	2026-11-17	12:30:00	14:00:00	lecture
74	8	2	7	2	2026-11-16	14:10:00	15:40:00	practice
75	8	10	10	4	2026-11-18	12:30:00	14:00:00	lecture
76	8	10	10	4	2026-11-17	14:10:00	15:40:00	practice
77	8	11	2	6	2026-11-20	10:10:00	11:40:00	lecture
78	8	11	2	4	2026-11-19	12:30:00	14:00:00	practice
79	8	7	7	5	2026-11-17	10:10:00	11:40:00	lecture
80	8	7	7	5	2026-11-20	08:30:00	10:00:00	practice
81	9	1	6	3	2026-11-16	14:10:00	15:40:00	lecture
82	9	1	6	5	2026-11-18	12:30:00	14:00:00	practice
83	9	2	2	4	2026-11-17	12:30:00	14:00:00	lecture
84	9	2	2	5	2026-11-16	08:30:00	10:00:00	practice
85	9	11	11	6	2026-11-19	14:10:00	15:40:00	lecture
86	9	11	11	5	2026-11-17	14:10:00	15:40:00	practice
87	9	9	9	6	2026-11-17	10:10:00	11:40:00	lecture
88	9	9	9	3	2026-11-18	10:10:00	11:40:00	practice
89	9	6	11	6	2026-11-19	10:10:00	11:40:00	lecture
90	9	6	11	6	2026-11-17	08:30:00	10:00:00	practice
91	10	1	1	6	2026-11-17	14:10:00	15:40:00	lecture
92	10	1	1	6	2026-11-16	08:30:00	10:00:00	practice
93	10	2	2	5	2026-11-20	12:30:00	14:00:00	lecture
94	10	2	2	4	2026-11-18	10:10:00	11:40:00	practice
95	10	14	14	7	2026-11-20	10:10:00	11:40:00	lecture
96	10	14	14	7	2026-11-19	10:10:00	11:40:00	practice
97	10	11	11	6	2026-11-20	08:30:00	10:00:00	lecture
98	10	11	11	5	2026-11-19	12:30:00	14:00:00	practice
99	10	7	12	5	2026-11-17	12:30:00	14:00:00	lecture
100	10	7	12	4	2026-11-18	08:30:00	10:00:00	practice
101	11	1	1	4	2026-11-20	14:10:00	15:40:00	lecture
102	11	1	1	5	2026-11-19	08:30:00	10:00:00	practice
103	11	2	2	4	2026-11-16	10:10:00	11:40:00	lecture
104	11	2	2	6	2026-11-18	12:30:00	14:00:00	practice
105	11	5	10	7	2026-11-20	08:30:00	10:00:00	lecture
106	11	5	10	7	2026-11-17	08:30:00	10:00:00	practice
107	11	8	8	7	2026-11-16	08:30:00	10:00:00	lecture
108	11	8	8	5	2026-11-18	14:10:00	15:40:00	practice
109	11	3	3	4	2026-11-16	14:10:00	15:40:00	lecture
110	11	3	3	6	2026-11-19	12:30:00	14:00:00	practice
111	12	1	6	6	2026-11-16	12:30:00	14:00:00	lecture
112	12	1	6	7	2026-11-17	10:10:00	11:40:00	practice
113	12	2	2	7	2026-11-19	14:10:00	15:40:00	lecture
114	12	2	2	5	2026-11-16	14:10:00	15:40:00	practice
115	12	12	3	5	2026-11-16	10:10:00	11:40:00	lecture
116	12	12	3	8	2026-11-20	10:10:00	11:40:00	practice
117	12	13	13	5	2026-11-18	08:30:00	10:00:00	lecture
118	12	13	13	8	2026-11-20	08:30:00	10:00:00	practice
119	12	4	9	7	2026-11-19	12:30:00	14:00:00	lecture
120	12	4	9	8	2026-11-17	08:30:00	10:00:00	practice
121	1	1	6	1	2026-11-26	12:30:00	14:00:00	lecture
122	1	1	6	1	2026-11-27	12:30:00	14:00:00	practice
123	1	2	7	1	2026-11-24	14:10:00	15:40:00	lecture
124	1	2	7	1	2026-11-25	12:30:00	14:00:00	practice
125	1	10	10	1	2026-11-23	08:30:00	10:00:00	lecture
126	1	10	10	1	2026-11-25	14:10:00	15:40:00	practice
127	1	14	5	1	2026-11-24	10:10:00	11:40:00	lecture
128	1	14	5	1	2026-11-27	10:10:00	11:40:00	practice
129	1	3	8	1	2026-11-23	10:10:00	11:40:00	lecture
130	1	3	8	1	2026-11-27	08:30:00	10:00:00	practice
131	2	1	6	1	2026-11-27	14:10:00	15:40:00	lecture
132	2	1	6	1	2026-11-26	08:30:00	10:00:00	practice
133	2	2	7	1	2026-11-24	08:30:00	10:00:00	lecture
134	2	2	7	1	2026-11-23	12:30:00	14:00:00	practice
135	2	12	3	2	2026-11-25	12:30:00	14:00:00	lecture
136	2	12	3	1	2026-11-26	10:10:00	11:40:00	practice
137	2	14	14	2	2026-11-23	08:30:00	10:00:00	lecture
138	2	14	14	2	2026-11-26	12:30:00	14:00:00	practice
139	2	6	11	2	2026-11-27	10:10:00	11:40:00	lecture
140	2	6	11	1	2026-11-24	12:30:00	14:00:00	practice
141	3	1	6	3	2026-11-27	10:10:00	11:40:00	lecture
142	3	1	6	2	2026-11-24	12:30:00	14:00:00	practice
143	3	2	2	2	2026-11-27	08:30:00	10:00:00	lecture
144	3	2	2	2	2026-11-23	12:30:00	14:00:00	practice
145	3	4	9	2	2026-11-27	12:30:00	14:00:00	lecture
146	3	4	9	2	2026-11-26	10:10:00	11:40:00	practice
147	3	10	10	2	2026-11-27	14:10:00	15:40:00	lecture
148	3	10	10	1	2026-11-26	14:10:00	15:40:00	practice
149	3	13	4	2	2026-11-23	10:10:00	11:40:00	lecture
150	3	13	4	2	2026-11-24	08:30:00	10:00:00	practice
151	4	1	6	2	2026-11-24	14:10:00	15:40:00	lecture
152	4	1	6	3	2026-11-23	08:30:00	10:00:00	practice
153	4	2	7	4	2026-11-27	10:10:00	11:40:00	lecture
154	4	2	7	2	2026-11-25	14:10:00	15:40:00	practice
155	4	14	14	2	2026-11-26	14:10:00	15:40:00	lecture
156	4	14	14	3	2026-11-27	14:10:00	15:40:00	practice
157	4	5	5	3	2026-11-26	12:30:00	14:00:00	lecture
158	4	5	5	3	2026-11-24	08:30:00	10:00:00	practice
159	4	11	2	2	2026-11-24	10:10:00	11:40:00	lecture
160	4	11	2	3	2026-11-26	10:10:00	11:40:00	practice
161	5	1	6	3	2026-11-27	08:30:00	10:00:00	lecture
162	5	1	6	1	2026-11-25	10:10:00	11:40:00	practice
163	5	2	2	2	2026-11-26	08:30:00	10:00:00	lecture
164	5	2	2	3	2026-11-25	14:10:00	15:40:00	practice
165	5	13	13	4	2026-11-24	08:30:00	10:00:00	lecture
166	5	13	13	4	2026-11-23	08:30:00	10:00:00	practice
167	5	5	5	4	2026-11-26	10:10:00	11:40:00	lecture
168	5	5	5	1	2026-11-25	08:30:00	10:00:00	practice
169	5	14	5	3	2026-11-26	14:10:00	15:40:00	lecture
170	5	14	5	3	2026-11-23	12:30:00	14:00:00	practice
171	6	1	1	2	2026-11-25	10:10:00	11:40:00	lecture
172	6	1	1	4	2026-11-27	08:30:00	10:00:00	practice
173	6	2	7	3	2026-11-27	12:30:00	14:00:00	lecture
174	6	2	7	3	2026-11-26	08:30:00	10:00:00	practice
175	6	9	9	4	2026-11-26	14:10:00	15:40:00	lecture
176	6	9	9	3	2026-11-25	12:30:00	14:00:00	practice
177	6	8	8	3	2026-11-24	10:10:00	11:40:00	lecture
178	6	8	8	5	2026-11-26	10:10:00	11:40:00	practice
179	6	5	5	1	2026-11-23	14:10:00	15:40:00	lecture
180	6	5	5	3	2026-11-24	14:10:00	15:40:00	practice
181	7	1	1	4	2026-11-24	10:10:00	11:40:00	lecture
182	7	1	1	5	2026-11-27	10:10:00	11:40:00	practice
183	7	2	2	2	2026-11-25	08:30:00	10:00:00	lecture
184	7	2	2	5	2026-11-24	08:30:00	10:00:00	practice
185	7	10	10	3	2026-11-23	10:10:00	11:40:00	lecture
186	7	10	10	4	2026-11-27	12:30:00	14:00:00	practice
187	7	14	14	4	2026-11-23	12:30:00	14:00:00	lecture
188	7	14	14	4	2026-11-26	08:30:00	10:00:00	practice
189	7	6	6	5	2026-11-26	14:10:00	15:40:00	lecture
190	7	6	6	4	2026-11-25	14:10:00	15:40:00	practice
191	8	1	1	5	2026-11-23	12:30:00	14:00:00	lecture
192	8	1	1	3	2026-11-25	08:30:00	10:00:00	practice
193	8	2	7	3	2026-11-24	12:30:00	14:00:00	lecture
194	8	2	7	2	2026-11-23	14:10:00	15:40:00	practice
195	8	10	10	4	2026-11-25	12:30:00	14:00:00	lecture
196	8	10	10	4	2026-11-24	14:10:00	15:40:00	practice
197	8	11	2	6	2026-11-27	10:10:00	11:40:00	lecture
198	8	11	2	4	2026-11-26	12:30:00	14:00:00	practice
199	8	7	7	5	2026-11-24	10:10:00	11:40:00	lecture
200	8	7	7	5	2026-11-27	08:30:00	10:00:00	practice
201	9	1	6	3	2026-11-23	14:10:00	15:40:00	lecture
202	9	1	6	5	2026-11-25	12:30:00	14:00:00	practice
203	9	2	2	4	2026-11-24	12:30:00	14:00:00	lecture
204	9	2	2	5	2026-11-23	08:30:00	10:00:00	practice
205	9	11	11	6	2026-11-26	14:10:00	15:40:00	lecture
206	9	11	11	5	2026-11-24	14:10:00	15:40:00	practice
207	9	9	9	6	2026-11-24	10:10:00	11:40:00	lecture
208	9	9	9	3	2026-11-25	10:10:00	11:40:00	practice
209	9	6	11	6	2026-11-26	10:10:00	11:40:00	lecture
210	9	6	11	6	2026-11-24	08:30:00	10:00:00	practice
211	10	1	1	6	2026-11-24	14:10:00	15:40:00	lecture
212	10	1	1	6	2026-11-23	08:30:00	10:00:00	practice
213	10	2	2	5	2026-11-27	12:30:00	14:00:00	lecture
214	10	2	2	4	2026-11-25	10:10:00	11:40:00	practice
215	10	14	14	7	2026-11-27	10:10:00	11:40:00	lecture
216	10	14	14	7	2026-11-26	10:10:00	11:40:00	practice
217	10	11	11	6	2026-11-27	08:30:00	10:00:00	lecture
218	10	11	11	5	2026-11-26	12:30:00	14:00:00	practice
219	10	7	12	5	2026-11-24	12:30:00	14:00:00	lecture
220	10	7	12	4	2026-11-25	08:30:00	10:00:00	practice
221	11	1	1	4	2026-11-27	14:10:00	15:40:00	lecture
222	11	1	1	5	2026-11-26	08:30:00	10:00:00	practice
223	11	2	2	4	2026-11-23	10:10:00	11:40:00	lecture
224	11	2	2	6	2026-11-25	12:30:00	14:00:00	practice
225	11	5	10	7	2026-11-27	08:30:00	10:00:00	lecture
226	11	5	10	7	2026-11-24	08:30:00	10:00:00	practice
227	11	8	8	7	2026-11-23	08:30:00	10:00:00	lecture
228	11	8	8	5	2026-11-25	14:10:00	15:40:00	practice
229	11	3	3	4	2026-11-23	14:10:00	15:40:00	lecture
230	11	3	3	6	2026-11-26	12:30:00	14:00:00	practice
231	12	1	6	6	2026-11-23	12:30:00	14:00:00	lecture
232	12	1	6	7	2026-11-24	10:10:00	11:40:00	practice
233	12	2	2	7	2026-11-26	14:10:00	15:40:00	lecture
234	12	2	2	5	2026-11-23	14:10:00	15:40:00	practice
235	12	12	3	5	2026-11-23	10:10:00	11:40:00	lecture
236	12	12	3	8	2026-11-27	10:10:00	11:40:00	practice
237	12	13	13	5	2026-11-25	08:30:00	10:00:00	lecture
238	12	13	13	8	2026-11-27	08:30:00	10:00:00	practice
239	12	4	9	7	2026-11-26	12:30:00	14:00:00	lecture
240	12	4	9	8	2026-11-24	08:30:00	10:00:00	practice
241	1	1	6	1	2026-12-03	12:30:00	14:00:00	lecture
242	1	1	6	1	2026-12-04	12:30:00	14:00:00	practice
243	1	2	7	1	2026-12-01	14:10:00	15:40:00	lecture
244	1	2	7	1	2026-12-02	12:30:00	14:00:00	practice
245	1	10	10	1	2026-11-30	08:30:00	10:00:00	lecture
246	1	10	10	1	2026-12-02	14:10:00	15:40:00	practice
247	1	14	5	1	2026-12-01	10:10:00	11:40:00	lecture
248	1	14	5	1	2026-12-04	10:10:00	11:40:00	practice
249	1	3	8	1	2026-11-30	10:10:00	11:40:00	lecture
250	1	3	8	1	2026-12-04	08:30:00	10:00:00	practice
251	2	1	6	1	2026-12-04	14:10:00	15:40:00	lecture
252	2	1	6	1	2026-12-03	08:30:00	10:00:00	practice
253	2	2	7	1	2026-12-01	08:30:00	10:00:00	lecture
254	2	2	7	1	2026-11-30	12:30:00	14:00:00	practice
255	2	12	3	2	2026-12-02	12:30:00	14:00:00	lecture
256	2	12	3	1	2026-12-03	10:10:00	11:40:00	practice
257	2	14	14	2	2026-11-30	08:30:00	10:00:00	lecture
258	2	14	14	2	2026-12-03	12:30:00	14:00:00	practice
259	2	6	11	2	2026-12-04	10:10:00	11:40:00	lecture
260	2	6	11	1	2026-12-01	12:30:00	14:00:00	practice
261	3	1	6	3	2026-12-04	10:10:00	11:40:00	lecture
262	3	1	6	2	2026-12-01	12:30:00	14:00:00	practice
263	3	2	2	2	2026-12-04	08:30:00	10:00:00	lecture
264	3	2	2	2	2026-11-30	12:30:00	14:00:00	practice
265	3	4	9	2	2026-12-04	12:30:00	14:00:00	lecture
266	3	4	9	2	2026-12-03	10:10:00	11:40:00	practice
267	3	10	10	2	2026-12-04	14:10:00	15:40:00	lecture
268	3	10	10	1	2026-12-03	14:10:00	15:40:00	practice
269	3	13	4	2	2026-11-30	10:10:00	11:40:00	lecture
270	3	13	4	2	2026-12-01	08:30:00	10:00:00	practice
271	4	1	6	2	2026-12-01	14:10:00	15:40:00	lecture
272	4	1	6	3	2026-11-30	08:30:00	10:00:00	practice
273	4	2	7	4	2026-12-04	10:10:00	11:40:00	lecture
274	4	2	7	2	2026-12-02	14:10:00	15:40:00	practice
275	4	14	14	2	2026-12-03	14:10:00	15:40:00	lecture
276	4	14	14	3	2026-12-04	14:10:00	15:40:00	practice
277	4	5	5	3	2026-12-03	12:30:00	14:00:00	lecture
278	4	5	5	3	2026-12-01	08:30:00	10:00:00	practice
279	4	11	2	2	2026-12-01	10:10:00	11:40:00	lecture
280	4	11	2	3	2026-12-03	10:10:00	11:40:00	practice
281	5	1	6	3	2026-12-04	08:30:00	10:00:00	lecture
282	5	1	6	1	2026-12-02	10:10:00	11:40:00	practice
283	5	2	2	2	2026-12-03	08:30:00	10:00:00	lecture
284	5	2	2	3	2026-12-02	14:10:00	15:40:00	practice
285	5	13	13	4	2026-12-01	08:30:00	10:00:00	lecture
286	5	13	13	4	2026-11-30	08:30:00	10:00:00	practice
287	5	5	5	4	2026-12-03	10:10:00	11:40:00	lecture
288	5	5	5	1	2026-12-02	08:30:00	10:00:00	practice
289	5	14	5	3	2026-12-03	14:10:00	15:40:00	lecture
290	5	14	5	3	2026-11-30	12:30:00	14:00:00	practice
291	6	1	1	2	2026-12-02	10:10:00	11:40:00	lecture
292	6	1	1	4	2026-12-04	08:30:00	10:00:00	practice
293	6	2	7	3	2026-12-04	12:30:00	14:00:00	lecture
294	6	2	7	3	2026-12-03	08:30:00	10:00:00	practice
295	6	9	9	4	2026-12-03	14:10:00	15:40:00	lecture
296	6	9	9	3	2026-12-02	12:30:00	14:00:00	practice
297	6	8	8	3	2026-12-01	10:10:00	11:40:00	lecture
298	6	8	8	5	2026-12-03	10:10:00	11:40:00	practice
299	6	5	5	1	2026-11-30	14:10:00	15:40:00	lecture
300	6	5	5	3	2026-12-01	14:10:00	15:40:00	practice
301	7	1	1	4	2026-12-01	10:10:00	11:40:00	lecture
302	7	1	1	5	2026-12-04	10:10:00	11:40:00	practice
303	7	2	2	2	2026-12-02	08:30:00	10:00:00	lecture
304	7	2	2	5	2026-12-01	08:30:00	10:00:00	practice
305	7	10	10	3	2026-11-30	10:10:00	11:40:00	lecture
306	7	10	10	4	2026-12-04	12:30:00	14:00:00	practice
307	7	14	14	4	2026-11-30	12:30:00	14:00:00	lecture
308	7	14	14	4	2026-12-03	08:30:00	10:00:00	practice
309	7	6	6	5	2026-12-03	14:10:00	15:40:00	lecture
310	7	6	6	4	2026-12-02	14:10:00	15:40:00	practice
311	8	1	1	5	2026-11-30	12:30:00	14:00:00	lecture
312	8	1	1	3	2026-12-02	08:30:00	10:00:00	practice
313	8	2	7	3	2026-12-01	12:30:00	14:00:00	lecture
314	8	2	7	2	2026-11-30	14:10:00	15:40:00	practice
315	8	10	10	4	2026-12-02	12:30:00	14:00:00	lecture
316	8	10	10	4	2026-12-01	14:10:00	15:40:00	practice
317	8	11	2	6	2026-12-04	10:10:00	11:40:00	lecture
318	8	11	2	4	2026-12-03	12:30:00	14:00:00	practice
319	8	7	7	5	2026-12-01	10:10:00	11:40:00	lecture
320	8	7	7	5	2026-12-04	08:30:00	10:00:00	practice
321	9	1	6	3	2026-11-30	14:10:00	15:40:00	lecture
322	9	1	6	5	2026-12-02	12:30:00	14:00:00	practice
323	9	2	2	4	2026-12-01	12:30:00	14:00:00	lecture
324	9	2	2	5	2026-11-30	08:30:00	10:00:00	practice
325	9	11	11	6	2026-12-03	14:10:00	15:40:00	lecture
326	9	11	11	5	2026-12-01	14:10:00	15:40:00	practice
327	9	9	9	6	2026-12-01	10:10:00	11:40:00	lecture
328	9	9	9	3	2026-12-02	10:10:00	11:40:00	practice
329	9	6	11	6	2026-12-03	10:10:00	11:40:00	lecture
330	9	6	11	6	2026-12-01	08:30:00	10:00:00	practice
331	10	1	1	6	2026-12-01	14:10:00	15:40:00	lecture
332	10	1	1	6	2026-11-30	08:30:00	10:00:00	practice
333	10	2	2	5	2026-12-04	12:30:00	14:00:00	lecture
334	10	2	2	4	2026-12-02	10:10:00	11:40:00	practice
335	10	14	14	7	2026-12-04	10:10:00	11:40:00	lecture
336	10	14	14	7	2026-12-03	10:10:00	11:40:00	practice
337	10	11	11	6	2026-12-04	08:30:00	10:00:00	lecture
338	10	11	11	5	2026-12-03	12:30:00	14:00:00	practice
339	10	7	12	5	2026-12-01	12:30:00	14:00:00	lecture
340	10	7	12	4	2026-12-02	08:30:00	10:00:00	practice
341	11	1	1	4	2026-12-04	14:10:00	15:40:00	lecture
342	11	1	1	5	2026-12-03	08:30:00	10:00:00	practice
343	11	2	2	4	2026-11-30	10:10:00	11:40:00	lecture
344	11	2	2	6	2026-12-02	12:30:00	14:00:00	practice
345	11	5	10	7	2026-12-04	08:30:00	10:00:00	lecture
346	11	5	10	7	2026-12-01	08:30:00	10:00:00	practice
347	11	8	8	7	2026-11-30	08:30:00	10:00:00	lecture
348	11	8	8	5	2026-12-02	14:10:00	15:40:00	practice
349	11	3	3	4	2026-11-30	14:10:00	15:40:00	lecture
350	11	3	3	6	2026-12-03	12:30:00	14:00:00	practice
351	12	1	6	6	2026-11-30	12:30:00	14:00:00	lecture
352	12	1	6	7	2026-12-01	10:10:00	11:40:00	practice
353	12	2	2	7	2026-12-03	14:10:00	15:40:00	lecture
354	12	2	2	5	2026-11-30	14:10:00	15:40:00	practice
355	12	12	3	5	2026-11-30	10:10:00	11:40:00	lecture
356	12	12	3	8	2026-12-04	10:10:00	11:40:00	practice
357	12	13	13	5	2026-12-02	08:30:00	10:00:00	lecture
358	12	13	13	8	2026-12-04	08:30:00	10:00:00	practice
359	12	4	9	7	2026-12-03	12:30:00	14:00:00	lecture
360	12	4	9	8	2026-12-01	08:30:00	10:00:00	practice
361	1	1	6	1	2026-12-10	12:30:00	14:00:00	lecture
362	1	1	6	1	2026-12-11	12:30:00	14:00:00	practice
363	1	2	7	1	2026-12-08	14:10:00	15:40:00	lecture
364	1	2	7	1	2026-12-09	12:30:00	14:00:00	practice
365	1	10	10	1	2026-12-07	08:30:00	10:00:00	lecture
366	1	10	10	1	2026-12-09	14:10:00	15:40:00	practice
367	1	14	5	1	2026-12-08	10:10:00	11:40:00	lecture
368	1	14	5	1	2026-12-11	10:10:00	11:40:00	practice
369	1	3	8	1	2026-12-07	10:10:00	11:40:00	lecture
370	1	3	8	1	2026-12-11	08:30:00	10:00:00	practice
371	2	1	6	1	2026-12-11	14:10:00	15:40:00	lecture
372	2	1	6	1	2026-12-10	08:30:00	10:00:00	practice
373	2	2	7	1	2026-12-08	08:30:00	10:00:00	lecture
374	2	2	7	1	2026-12-07	12:30:00	14:00:00	practice
375	2	12	3	2	2026-12-09	12:30:00	14:00:00	lecture
376	2	12	3	1	2026-12-10	10:10:00	11:40:00	practice
377	2	14	14	2	2026-12-07	08:30:00	10:00:00	lecture
378	2	14	14	2	2026-12-10	12:30:00	14:00:00	practice
379	2	6	11	2	2026-12-11	10:10:00	11:40:00	lecture
380	2	6	11	1	2026-12-08	12:30:00	14:00:00	practice
381	3	1	6	3	2026-12-11	10:10:00	11:40:00	lecture
382	3	1	6	2	2026-12-08	12:30:00	14:00:00	practice
383	3	2	2	2	2026-12-11	08:30:00	10:00:00	lecture
384	3	2	2	2	2026-12-07	12:30:00	14:00:00	practice
385	3	4	9	2	2026-12-11	12:30:00	14:00:00	lecture
386	3	4	9	2	2026-12-10	10:10:00	11:40:00	practice
387	3	10	10	2	2026-12-11	14:10:00	15:40:00	lecture
388	3	10	10	1	2026-12-10	14:10:00	15:40:00	practice
389	3	13	4	2	2026-12-07	10:10:00	11:40:00	lecture
390	3	13	4	2	2026-12-08	08:30:00	10:00:00	practice
391	4	1	6	2	2026-12-08	14:10:00	15:40:00	lecture
392	4	1	6	3	2026-12-07	08:30:00	10:00:00	practice
393	4	2	7	4	2026-12-11	10:10:00	11:40:00	lecture
394	4	2	7	2	2026-12-09	14:10:00	15:40:00	practice
395	4	14	14	2	2026-12-10	14:10:00	15:40:00	lecture
396	4	14	14	3	2026-12-11	14:10:00	15:40:00	practice
397	4	5	5	3	2026-12-10	12:30:00	14:00:00	lecture
398	4	5	5	3	2026-12-08	08:30:00	10:00:00	practice
399	4	11	2	2	2026-12-08	10:10:00	11:40:00	lecture
400	4	11	2	3	2026-12-10	10:10:00	11:40:00	practice
401	5	1	6	3	2026-12-11	08:30:00	10:00:00	lecture
402	5	1	6	1	2026-12-09	10:10:00	11:40:00	practice
403	5	2	2	2	2026-12-10	08:30:00	10:00:00	lecture
404	5	2	2	3	2026-12-09	14:10:00	15:40:00	practice
405	5	13	13	4	2026-12-08	08:30:00	10:00:00	lecture
406	5	13	13	4	2026-12-07	08:30:00	10:00:00	practice
407	5	5	5	4	2026-12-10	10:10:00	11:40:00	lecture
408	5	5	5	1	2026-12-09	08:30:00	10:00:00	practice
409	5	14	5	3	2026-12-10	14:10:00	15:40:00	lecture
410	5	14	5	3	2026-12-07	12:30:00	14:00:00	practice
411	6	1	1	2	2026-12-09	10:10:00	11:40:00	lecture
412	6	1	1	4	2026-12-11	08:30:00	10:00:00	practice
413	6	2	7	3	2026-12-11	12:30:00	14:00:00	lecture
414	6	2	7	3	2026-12-10	08:30:00	10:00:00	practice
415	6	9	9	4	2026-12-10	14:10:00	15:40:00	lecture
416	6	9	9	3	2026-12-09	12:30:00	14:00:00	practice
417	6	8	8	3	2026-12-08	10:10:00	11:40:00	lecture
418	6	8	8	5	2026-12-10	10:10:00	11:40:00	practice
419	6	5	5	1	2026-12-07	14:10:00	15:40:00	lecture
420	6	5	5	3	2026-12-08	14:10:00	15:40:00	practice
421	7	1	1	4	2026-12-08	10:10:00	11:40:00	lecture
422	7	1	1	5	2026-12-11	10:10:00	11:40:00	practice
423	7	2	2	2	2026-12-09	08:30:00	10:00:00	lecture
424	7	2	2	5	2026-12-08	08:30:00	10:00:00	practice
425	7	10	10	3	2026-12-07	10:10:00	11:40:00	lecture
426	7	10	10	4	2026-12-11	12:30:00	14:00:00	practice
427	7	14	14	4	2026-12-07	12:30:00	14:00:00	lecture
428	7	14	14	4	2026-12-10	08:30:00	10:00:00	practice
429	7	6	6	5	2026-12-10	14:10:00	15:40:00	lecture
430	7	6	6	4	2026-12-09	14:10:00	15:40:00	practice
431	8	1	1	5	2026-12-07	12:30:00	14:00:00	lecture
432	8	1	1	3	2026-12-09	08:30:00	10:00:00	practice
433	8	2	7	3	2026-12-08	12:30:00	14:00:00	lecture
434	8	2	7	2	2026-12-07	14:10:00	15:40:00	practice
435	8	10	10	4	2026-12-09	12:30:00	14:00:00	lecture
436	8	10	10	4	2026-12-08	14:10:00	15:40:00	practice
437	8	11	2	6	2026-12-11	10:10:00	11:40:00	lecture
438	8	11	2	4	2026-12-10	12:30:00	14:00:00	practice
439	8	7	7	5	2026-12-08	10:10:00	11:40:00	lecture
440	8	7	7	5	2026-12-11	08:30:00	10:00:00	practice
441	9	1	6	3	2026-12-07	14:10:00	15:40:00	lecture
442	9	1	6	5	2026-12-09	12:30:00	14:00:00	practice
443	9	2	2	4	2026-12-08	12:30:00	14:00:00	lecture
444	9	2	2	5	2026-12-07	08:30:00	10:00:00	practice
445	9	11	11	6	2026-12-10	14:10:00	15:40:00	lecture
446	9	11	11	5	2026-12-08	14:10:00	15:40:00	practice
447	9	9	9	6	2026-12-08	10:10:00	11:40:00	lecture
448	9	9	9	3	2026-12-09	10:10:00	11:40:00	practice
449	9	6	11	6	2026-12-10	10:10:00	11:40:00	lecture
450	9	6	11	6	2026-12-08	08:30:00	10:00:00	practice
451	10	1	1	6	2026-12-08	14:10:00	15:40:00	lecture
452	10	1	1	6	2026-12-07	08:30:00	10:00:00	practice
453	10	2	2	5	2026-12-11	12:30:00	14:00:00	lecture
454	10	2	2	4	2026-12-09	10:10:00	11:40:00	practice
455	10	14	14	7	2026-12-11	10:10:00	11:40:00	lecture
456	10	14	14	7	2026-12-10	10:10:00	11:40:00	practice
457	10	11	11	6	2026-12-11	08:30:00	10:00:00	lecture
458	10	11	11	5	2026-12-10	12:30:00	14:00:00	practice
459	10	7	12	5	2026-12-08	12:30:00	14:00:00	lecture
460	10	7	12	4	2026-12-09	08:30:00	10:00:00	practice
461	11	1	1	4	2026-12-11	14:10:00	15:40:00	lecture
462	11	1	1	5	2026-12-10	08:30:00	10:00:00	practice
463	11	2	2	4	2026-12-07	10:10:00	11:40:00	lecture
464	11	2	2	6	2026-12-09	12:30:00	14:00:00	practice
465	11	5	10	7	2026-12-11	08:30:00	10:00:00	lecture
466	11	5	10	7	2026-12-08	08:30:00	10:00:00	practice
467	11	8	8	7	2026-12-07	08:30:00	10:00:00	lecture
468	11	8	8	5	2026-12-09	14:10:00	15:40:00	practice
469	11	3	3	4	2026-12-07	14:10:00	15:40:00	lecture
470	11	3	3	6	2026-12-10	12:30:00	14:00:00	practice
471	12	1	6	6	2026-12-07	12:30:00	14:00:00	lecture
472	12	1	6	7	2026-12-08	10:10:00	11:40:00	practice
473	12	2	2	7	2026-12-10	14:10:00	15:40:00	lecture
474	12	2	2	5	2026-12-07	14:10:00	15:40:00	practice
475	12	12	3	5	2026-12-07	10:10:00	11:40:00	lecture
476	12	12	3	8	2026-12-11	10:10:00	11:40:00	practice
477	12	13	13	5	2026-12-09	08:30:00	10:00:00	lecture
478	12	13	13	8	2026-12-11	08:30:00	10:00:00	practice
479	12	4	9	7	2026-12-10	12:30:00	14:00:00	lecture
480	12	4	9	8	2026-12-08	08:30:00	10:00:00	practice
481	1	1	6	1	2026-12-17	12:30:00	14:00:00	lecture
482	1	1	6	1	2026-12-18	12:30:00	14:00:00	practice
483	1	2	7	1	2026-12-15	14:10:00	15:40:00	lecture
484	1	2	7	1	2026-12-16	12:30:00	14:00:00	practice
485	1	10	10	1	2026-12-14	08:30:00	10:00:00	lecture
486	1	10	10	1	2026-12-16	14:10:00	15:40:00	practice
487	1	14	5	1	2026-12-15	10:10:00	11:40:00	lecture
488	1	14	5	1	2026-12-18	10:10:00	11:40:00	practice
489	1	3	8	1	2026-12-14	10:10:00	11:40:00	lecture
490	1	3	8	1	2026-12-18	08:30:00	10:00:00	practice
491	2	1	6	1	2026-12-18	14:10:00	15:40:00	lecture
492	2	1	6	1	2026-12-17	08:30:00	10:00:00	practice
493	2	2	7	1	2026-12-15	08:30:00	10:00:00	lecture
494	2	2	7	1	2026-12-14	12:30:00	14:00:00	practice
495	2	12	3	2	2026-12-16	12:30:00	14:00:00	lecture
496	2	12	3	1	2026-12-17	10:10:00	11:40:00	practice
497	2	14	14	2	2026-12-14	08:30:00	10:00:00	lecture
498	2	14	14	2	2026-12-17	12:30:00	14:00:00	practice
499	2	6	11	2	2026-12-18	10:10:00	11:40:00	lecture
500	2	6	11	1	2026-12-15	12:30:00	14:00:00	practice
501	3	1	6	3	2026-12-18	10:10:00	11:40:00	lecture
502	3	1	6	2	2026-12-15	12:30:00	14:00:00	practice
503	3	2	2	2	2026-12-18	08:30:00	10:00:00	lecture
504	3	2	2	2	2026-12-14	12:30:00	14:00:00	practice
505	3	4	9	2	2026-12-18	12:30:00	14:00:00	lecture
506	3	4	9	2	2026-12-17	10:10:00	11:40:00	practice
507	3	10	10	2	2026-12-18	14:10:00	15:40:00	lecture
508	3	10	10	1	2026-12-17	14:10:00	15:40:00	practice
509	3	13	4	2	2026-12-14	10:10:00	11:40:00	lecture
510	3	13	4	2	2026-12-15	08:30:00	10:00:00	practice
511	4	1	6	2	2026-12-15	14:10:00	15:40:00	lecture
512	4	1	6	3	2026-12-14	08:30:00	10:00:00	practice
513	4	2	7	4	2026-12-18	10:10:00	11:40:00	lecture
514	4	2	7	2	2026-12-16	14:10:00	15:40:00	practice
515	4	14	14	2	2026-12-17	14:10:00	15:40:00	lecture
516	4	14	14	3	2026-12-18	14:10:00	15:40:00	practice
517	4	5	5	3	2026-12-17	12:30:00	14:00:00	lecture
518	4	5	5	3	2026-12-15	08:30:00	10:00:00	practice
519	4	11	2	2	2026-12-15	10:10:00	11:40:00	lecture
520	4	11	2	3	2026-12-17	10:10:00	11:40:00	practice
521	5	1	6	3	2026-12-18	08:30:00	10:00:00	lecture
522	5	1	6	1	2026-12-16	10:10:00	11:40:00	practice
523	5	2	2	2	2026-12-17	08:30:00	10:00:00	lecture
524	5	2	2	3	2026-12-16	14:10:00	15:40:00	practice
525	5	13	13	4	2026-12-15	08:30:00	10:00:00	lecture
526	5	13	13	4	2026-12-14	08:30:00	10:00:00	practice
527	5	5	5	4	2026-12-17	10:10:00	11:40:00	lecture
528	5	5	5	1	2026-12-16	08:30:00	10:00:00	practice
529	5	14	5	3	2026-12-17	14:10:00	15:40:00	lecture
530	5	14	5	3	2026-12-14	12:30:00	14:00:00	practice
531	6	1	1	2	2026-12-16	10:10:00	11:40:00	lecture
532	6	1	1	4	2026-12-18	08:30:00	10:00:00	practice
533	6	2	7	3	2026-12-18	12:30:00	14:00:00	lecture
534	6	2	7	3	2026-12-17	08:30:00	10:00:00	practice
535	6	9	9	4	2026-12-17	14:10:00	15:40:00	lecture
536	6	9	9	3	2026-12-16	12:30:00	14:00:00	practice
537	6	8	8	3	2026-12-15	10:10:00	11:40:00	lecture
538	6	8	8	5	2026-12-17	10:10:00	11:40:00	practice
539	6	5	5	1	2026-12-14	14:10:00	15:40:00	lecture
540	6	5	5	3	2026-12-15	14:10:00	15:40:00	practice
541	7	1	1	4	2026-12-15	10:10:00	11:40:00	lecture
542	7	1	1	5	2026-12-18	10:10:00	11:40:00	practice
543	7	2	2	2	2026-12-16	08:30:00	10:00:00	lecture
544	7	2	2	5	2026-12-15	08:30:00	10:00:00	practice
545	7	10	10	3	2026-12-14	10:10:00	11:40:00	lecture
546	7	10	10	4	2026-12-18	12:30:00	14:00:00	practice
547	7	14	14	4	2026-12-14	12:30:00	14:00:00	lecture
548	7	14	14	4	2026-12-17	08:30:00	10:00:00	practice
549	7	6	6	5	2026-12-17	14:10:00	15:40:00	lecture
550	7	6	6	4	2026-12-16	14:10:00	15:40:00	practice
551	8	1	1	5	2026-12-14	12:30:00	14:00:00	lecture
552	8	1	1	3	2026-12-16	08:30:00	10:00:00	practice
553	8	2	7	3	2026-12-15	12:30:00	14:00:00	lecture
554	8	2	7	2	2026-12-14	14:10:00	15:40:00	practice
555	8	10	10	4	2026-12-16	12:30:00	14:00:00	lecture
556	8	10	10	4	2026-12-15	14:10:00	15:40:00	practice
557	8	11	2	6	2026-12-18	10:10:00	11:40:00	lecture
558	8	11	2	4	2026-12-17	12:30:00	14:00:00	practice
559	8	7	7	5	2026-12-15	10:10:00	11:40:00	lecture
560	8	7	7	5	2026-12-18	08:30:00	10:00:00	practice
561	9	1	6	3	2026-12-14	14:10:00	15:40:00	lecture
562	9	1	6	5	2026-12-16	12:30:00	14:00:00	practice
563	9	2	2	4	2026-12-15	12:30:00	14:00:00	lecture
564	9	2	2	5	2026-12-14	08:30:00	10:00:00	practice
565	9	11	11	6	2026-12-17	14:10:00	15:40:00	lecture
566	9	11	11	5	2026-12-15	14:10:00	15:40:00	practice
567	9	9	9	6	2026-12-15	10:10:00	11:40:00	lecture
568	9	9	9	3	2026-12-16	10:10:00	11:40:00	practice
569	9	6	11	6	2026-12-17	10:10:00	11:40:00	lecture
570	9	6	11	6	2026-12-15	08:30:00	10:00:00	practice
571	10	1	1	6	2026-12-15	14:10:00	15:40:00	lecture
572	10	1	1	6	2026-12-14	08:30:00	10:00:00	practice
573	10	2	2	5	2026-12-18	12:30:00	14:00:00	lecture
574	10	2	2	4	2026-12-16	10:10:00	11:40:00	practice
575	10	14	14	7	2026-12-18	10:10:00	11:40:00	lecture
576	10	14	14	7	2026-12-17	10:10:00	11:40:00	practice
577	10	11	11	6	2026-12-18	08:30:00	10:00:00	lecture
578	10	11	11	5	2026-12-17	12:30:00	14:00:00	practice
579	10	7	12	5	2026-12-15	12:30:00	14:00:00	lecture
580	10	7	12	4	2026-12-16	08:30:00	10:00:00	practice
581	11	1	1	4	2026-12-18	14:10:00	15:40:00	lecture
582	11	1	1	5	2026-12-17	08:30:00	10:00:00	practice
583	11	2	2	4	2026-12-14	10:10:00	11:40:00	lecture
584	11	2	2	6	2026-12-16	12:30:00	14:00:00	practice
585	11	5	10	7	2026-12-18	08:30:00	10:00:00	lecture
586	11	5	10	7	2026-12-15	08:30:00	10:00:00	practice
587	11	8	8	7	2026-12-14	08:30:00	10:00:00	lecture
588	11	8	8	5	2026-12-16	14:10:00	15:40:00	practice
589	11	3	3	4	2026-12-14	14:10:00	15:40:00	lecture
590	11	3	3	6	2026-12-17	12:30:00	14:00:00	practice
591	12	1	6	6	2026-12-14	12:30:00	14:00:00	lecture
592	12	1	6	7	2026-12-15	10:10:00	11:40:00	practice
593	12	2	2	7	2026-12-17	14:10:00	15:40:00	lecture
594	12	2	2	5	2026-12-14	14:10:00	15:40:00	practice
595	12	12	3	5	2026-12-14	10:10:00	11:40:00	lecture
596	12	12	3	8	2026-12-18	10:10:00	11:40:00	practice
597	12	13	13	5	2026-12-16	08:30:00	10:00:00	lecture
598	12	13	13	8	2026-12-18	08:30:00	10:00:00	practice
599	12	4	9	7	2026-12-17	12:30:00	14:00:00	lecture
600	12	4	9	8	2026-12-15	08:30:00	10:00:00	practice
601	1	1	6	1	2026-12-24	12:30:00	14:00:00	lecture
602	1	1	6	1	2026-12-25	12:30:00	14:00:00	practice
603	1	2	7	1	2026-12-22	14:10:00	15:40:00	lecture
604	1	2	7	1	2026-12-23	12:30:00	14:00:00	practice
605	1	10	10	1	2026-12-21	08:30:00	10:00:00	lecture
606	1	10	10	1	2026-12-23	14:10:00	15:40:00	practice
607	1	14	5	1	2026-12-22	10:10:00	11:40:00	lecture
608	1	14	5	1	2026-12-25	10:10:00	11:40:00	practice
609	1	3	8	1	2026-12-21	10:10:00	11:40:00	lecture
610	1	3	8	1	2026-12-25	08:30:00	10:00:00	practice
611	2	1	6	1	2026-12-25	14:10:00	15:40:00	lecture
612	2	1	6	1	2026-12-24	08:30:00	10:00:00	practice
613	2	2	7	1	2026-12-22	08:30:00	10:00:00	lecture
614	2	2	7	1	2026-12-21	12:30:00	14:00:00	practice
615	2	12	3	2	2026-12-23	12:30:00	14:00:00	lecture
616	2	12	3	1	2026-12-24	10:10:00	11:40:00	practice
617	2	14	14	2	2026-12-21	08:30:00	10:00:00	lecture
618	2	14	14	2	2026-12-24	12:30:00	14:00:00	practice
619	2	6	11	2	2026-12-25	10:10:00	11:40:00	lecture
620	2	6	11	1	2026-12-22	12:30:00	14:00:00	practice
621	3	1	6	3	2026-12-25	10:10:00	11:40:00	lecture
622	3	1	6	2	2026-12-22	12:30:00	14:00:00	practice
623	3	2	2	2	2026-12-25	08:30:00	10:00:00	lecture
624	3	2	2	2	2026-12-21	12:30:00	14:00:00	practice
625	3	4	9	2	2026-12-25	12:30:00	14:00:00	lecture
626	3	4	9	2	2026-12-24	10:10:00	11:40:00	practice
627	3	10	10	2	2026-12-25	14:10:00	15:40:00	lecture
628	3	10	10	1	2026-12-24	14:10:00	15:40:00	practice
629	3	13	4	2	2026-12-21	10:10:00	11:40:00	lecture
630	3	13	4	2	2026-12-22	08:30:00	10:00:00	practice
631	4	1	6	2	2026-12-22	14:10:00	15:40:00	lecture
632	4	1	6	3	2026-12-21	08:30:00	10:00:00	practice
633	4	2	7	4	2026-12-25	10:10:00	11:40:00	lecture
634	4	2	7	2	2026-12-23	14:10:00	15:40:00	practice
635	4	14	14	2	2026-12-24	14:10:00	15:40:00	lecture
636	4	14	14	3	2026-12-25	14:10:00	15:40:00	practice
637	4	5	5	3	2026-12-24	12:30:00	14:00:00	lecture
638	4	5	5	3	2026-12-22	08:30:00	10:00:00	practice
639	4	11	2	2	2026-12-22	10:10:00	11:40:00	lecture
640	4	11	2	3	2026-12-24	10:10:00	11:40:00	practice
641	5	1	6	3	2026-12-25	08:30:00	10:00:00	lecture
642	5	1	6	1	2026-12-23	10:10:00	11:40:00	practice
643	5	2	2	2	2026-12-24	08:30:00	10:00:00	lecture
644	5	2	2	3	2026-12-23	14:10:00	15:40:00	practice
645	5	13	13	4	2026-12-22	08:30:00	10:00:00	lecture
646	5	13	13	4	2026-12-21	08:30:00	10:00:00	practice
647	5	5	5	4	2026-12-24	10:10:00	11:40:00	lecture
648	5	5	5	1	2026-12-23	08:30:00	10:00:00	practice
649	5	14	5	3	2026-12-24	14:10:00	15:40:00	lecture
650	5	14	5	3	2026-12-21	12:30:00	14:00:00	practice
651	6	1	1	2	2026-12-23	10:10:00	11:40:00	lecture
652	6	1	1	4	2026-12-25	08:30:00	10:00:00	practice
653	6	2	7	3	2026-12-25	12:30:00	14:00:00	lecture
654	6	2	7	3	2026-12-24	08:30:00	10:00:00	practice
655	6	9	9	4	2026-12-24	14:10:00	15:40:00	lecture
656	6	9	9	3	2026-12-23	12:30:00	14:00:00	practice
657	6	8	8	3	2026-12-22	10:10:00	11:40:00	lecture
658	6	8	8	5	2026-12-24	10:10:00	11:40:00	practice
659	6	5	5	1	2026-12-21	14:10:00	15:40:00	lecture
660	6	5	5	3	2026-12-22	14:10:00	15:40:00	practice
661	7	1	1	4	2026-12-22	10:10:00	11:40:00	lecture
662	7	1	1	5	2026-12-25	10:10:00	11:40:00	practice
663	7	2	2	2	2026-12-23	08:30:00	10:00:00	lecture
664	7	2	2	5	2026-12-22	08:30:00	10:00:00	practice
665	7	10	10	3	2026-12-21	10:10:00	11:40:00	lecture
666	7	10	10	4	2026-12-25	12:30:00	14:00:00	practice
667	7	14	14	4	2026-12-21	12:30:00	14:00:00	lecture
668	7	14	14	4	2026-12-24	08:30:00	10:00:00	practice
669	7	6	6	5	2026-12-24	14:10:00	15:40:00	lecture
670	7	6	6	4	2026-12-23	14:10:00	15:40:00	practice
671	8	1	1	5	2026-12-21	12:30:00	14:00:00	lecture
672	8	1	1	3	2026-12-23	08:30:00	10:00:00	practice
673	8	2	7	3	2026-12-22	12:30:00	14:00:00	lecture
674	8	2	7	2	2026-12-21	14:10:00	15:40:00	practice
675	8	10	10	4	2026-12-23	12:30:00	14:00:00	lecture
676	8	10	10	4	2026-12-22	14:10:00	15:40:00	practice
677	8	11	2	6	2026-12-25	10:10:00	11:40:00	lecture
678	8	11	2	4	2026-12-24	12:30:00	14:00:00	practice
679	8	7	7	5	2026-12-22	10:10:00	11:40:00	lecture
680	8	7	7	5	2026-12-25	08:30:00	10:00:00	practice
681	9	1	6	3	2026-12-21	14:10:00	15:40:00	lecture
682	9	1	6	5	2026-12-23	12:30:00	14:00:00	practice
683	9	2	2	4	2026-12-22	12:30:00	14:00:00	lecture
684	9	2	2	5	2026-12-21	08:30:00	10:00:00	practice
685	9	11	11	6	2026-12-24	14:10:00	15:40:00	lecture
686	9	11	11	5	2026-12-22	14:10:00	15:40:00	practice
687	9	9	9	6	2026-12-22	10:10:00	11:40:00	lecture
688	9	9	9	3	2026-12-23	10:10:00	11:40:00	practice
689	9	6	11	6	2026-12-24	10:10:00	11:40:00	lecture
690	9	6	11	6	2026-12-22	08:30:00	10:00:00	practice
691	10	1	1	6	2026-12-22	14:10:00	15:40:00	lecture
692	10	1	1	6	2026-12-21	08:30:00	10:00:00	practice
693	10	2	2	5	2026-12-25	12:30:00	14:00:00	lecture
694	10	2	2	4	2026-12-23	10:10:00	11:40:00	practice
695	10	14	14	7	2026-12-25	10:10:00	11:40:00	lecture
696	10	14	14	7	2026-12-24	10:10:00	11:40:00	practice
697	10	11	11	6	2026-12-25	08:30:00	10:00:00	lecture
698	10	11	11	5	2026-12-24	12:30:00	14:00:00	practice
699	10	7	12	5	2026-12-22	12:30:00	14:00:00	lecture
700	10	7	12	4	2026-12-23	08:30:00	10:00:00	practice
701	11	1	1	4	2026-12-25	14:10:00	15:40:00	lecture
702	11	1	1	5	2026-12-24	08:30:00	10:00:00	practice
703	11	2	2	4	2026-12-21	10:10:00	11:40:00	lecture
704	11	2	2	6	2026-12-23	12:30:00	14:00:00	practice
705	11	5	10	7	2026-12-25	08:30:00	10:00:00	lecture
706	11	5	10	7	2026-12-22	08:30:00	10:00:00	practice
707	11	8	8	7	2026-12-21	08:30:00	10:00:00	lecture
708	11	8	8	5	2026-12-23	14:10:00	15:40:00	practice
709	11	3	3	4	2026-12-21	14:10:00	15:40:00	lecture
710	11	3	3	6	2026-12-24	12:30:00	14:00:00	practice
711	12	1	6	6	2026-12-21	12:30:00	14:00:00	lecture
712	12	1	6	7	2026-12-22	10:10:00	11:40:00	practice
713	12	2	2	7	2026-12-24	14:10:00	15:40:00	lecture
714	12	2	2	5	2026-12-21	14:10:00	15:40:00	practice
715	12	12	3	5	2026-12-21	10:10:00	11:40:00	lecture
716	12	12	3	8	2026-12-25	10:10:00	11:40:00	practice
717	12	13	13	5	2026-12-23	08:30:00	10:00:00	lecture
718	12	13	13	8	2026-12-25	08:30:00	10:00:00	practice
719	12	4	9	7	2026-12-24	12:30:00	14:00:00	lecture
720	12	4	9	8	2026-12-22	08:30:00	10:00:00	practice
\.


--
-- Data for Name: specialties; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.specialties (specialty_id, faculty_id, code, name, years) FROM stdin;
1	1	6B06101	Информационные системы	4
2	1	6B06102	Программная инженерия	4
3	2	6B04101	Экономика	4
4	2	6B04102	Финансы и учет	4
5	3	6B04201	Юриспруденция	4
6	3	6B04202	Международное право	4
7	4	6B07101	Строительство	4
8	4	6B07102	Автоматизация и управление	4
9	5	6B02301	Переводческое дело	4
10	5	6B02302	Иностранная филология	4
11	6	6B01101	Педагогика и психология	4
12	6	6B01102	Начальное образование	4
\.


--
-- Data for Name: student_rating; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.student_rating (student_id, avg_score, attendance_pct, rating, updated_at) FROM stdin;
1	51.66	71.43	55.61	2026-12-14 21:56:31.447667+05
2	43.27	66.67	47.95	2026-12-14 21:56:31.447667+05
3	52.46	67.74	55.52	2026-12-14 21:56:31.447667+05
4	44.05	70.27	49.29	2026-12-14 21:56:31.447667+05
5	69.59	94.59	74.59	2026-12-14 21:56:31.447667+05
6	65.22	95.00	71.18	2026-12-14 21:56:31.447667+05
7	84.25	95.00	86.40	2026-12-14 21:56:31.447667+05
8	84.13	97.37	86.78	2026-12-14 21:56:31.447667+05
9	80.99	94.87	83.77	2026-12-14 21:56:31.447667+05
10	65.02	100.00	72.02	2026-12-14 21:56:31.447667+05
11	91.63	97.50	92.80	2026-12-14 21:56:31.447667+05
12	86.86	97.50	88.99	2026-12-14 21:56:31.447667+05
13	77.76	100.00	82.21	2026-12-14 21:56:31.447667+05
14	60.68	87.18	65.98	2026-12-14 21:56:31.447667+05
15	73.38	95.00	77.70	2026-12-14 21:56:31.447667+05
16	54.73	74.29	58.64	2026-12-14 21:56:31.447667+05
17	86.36	100.00	89.09	2026-12-14 21:56:31.447667+05
18	42.38	77.14	49.33	2026-12-14 21:56:31.447667+05
19	62.51	97.37	69.48	2026-12-14 21:56:31.447667+05
20	78.13	92.50	81.00	2026-12-14 21:56:31.447667+05
21	81.39	97.50	84.61	2026-12-14 21:56:31.447667+05
22	66.21	100.00	72.97	2026-12-14 21:56:31.447667+05
23	80.01	89.74	81.96	2026-12-14 21:56:31.447667+05
24	74.43	95.00	78.54	2026-12-14 21:56:31.447667+05
25	76.46	100.00	81.17	2026-12-14 21:56:31.447667+05
26	81.00	92.31	83.26	2026-12-14 21:56:31.447667+05
27	82.00	100.00	85.60	2026-12-14 21:56:31.447667+05
28	79.85	95.00	82.88	2026-12-14 21:56:31.447667+05
29	31.90	66.67	38.85	2026-12-14 21:56:31.447667+05
30	59.62	77.78	63.25	2026-12-14 21:56:31.447667+05
31	62.72	100.00	70.18	2026-12-14 21:56:31.447667+05
32	70.76	97.50	76.11	2026-12-14 21:56:31.447667+05
33	78.91	92.31	81.59	2026-12-14 21:56:31.447667+05
34	74.06	92.11	77.67	2026-12-14 21:56:31.447667+05
35	74.36	92.31	77.95	2026-12-14 21:56:31.447667+05
36	71.06	97.44	76.34	2026-12-14 21:56:31.447667+05
37	66.83	92.11	71.89	2026-12-14 21:56:31.447667+05
38	75.45	100.00	80.36	2026-12-14 21:56:31.447667+05
39	83.70	95.00	85.96	2026-12-14 21:56:31.447667+05
40	64.80	100.00	71.84	2026-12-14 21:56:31.447667+05
41	90.45	97.50	91.86	2026-12-14 21:56:31.447667+05
42	74.00	95.00	78.20	2026-12-14 21:56:31.447667+05
43	62.12	97.37	69.17	2026-12-14 21:56:31.447667+05
44	64.92	97.50	71.44	2026-12-14 21:56:31.447667+05
45	73.47	100.00	78.78	2026-12-14 21:56:31.447667+05
46	30.86	84.85	41.66	2026-12-14 21:56:31.447667+05
47	58.21	66.67	59.90	2026-12-14 21:56:31.447667+05
48	56.18	74.29	59.80	2026-12-14 21:56:31.447667+05
49	54.49	82.86	60.16	2026-12-14 21:56:31.447667+05
50	85.46	100.00	88.37	2026-12-14 21:56:31.447667+05
51	71.55	95.00	76.24	2026-12-14 21:56:31.447667+05
52	69.06	100.00	75.25	2026-12-14 21:56:31.447667+05
53	38.82	68.75	44.81	2026-12-14 21:56:31.447667+05
54	79.21	97.50	82.87	2026-12-14 21:56:31.447667+05
55	60.34	92.50	66.77	2026-12-14 21:56:31.447667+05
56	71.51	97.30	76.67	2026-12-14 21:56:31.447667+05
57	51.40	75.76	56.27	2026-12-14 21:56:31.447667+05
58	77.10	92.50	80.18	2026-12-14 21:56:31.447667+05
59	69.24	100.00	75.39	2026-12-14 21:56:31.447667+05
60	44.52	77.78	51.17	2026-12-14 21:56:31.447667+05
61	76.88	97.44	80.99	2026-12-14 21:56:31.447667+05
62	96.01	100.00	96.81	2026-12-14 21:56:31.447667+05
63	75.48	100.00	80.38	2026-12-14 21:56:31.447667+05
64	94.44	95.00	94.55	2026-12-14 21:56:31.447667+05
65	61.20	100.00	68.96	2026-12-14 21:56:31.447667+05
66	57.10	97.50	65.18	2026-12-14 21:56:31.447667+05
67	74.41	100.00	79.53	2026-12-14 21:56:31.447667+05
68	83.09	89.74	84.42	2026-12-14 21:56:31.447667+05
69	82.95	97.50	85.86	2026-12-14 21:56:31.447667+05
70	47.72	74.29	53.03	2026-12-14 21:56:31.447667+05
71	83.41	100.00	86.73	2026-12-14 21:56:31.447667+05
72	60.23	63.89	60.96	2026-12-14 21:56:31.447667+05
\.


--
-- Data for Name: students; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.students (student_id, user_id, full_name, birth_date, phone, email, student_card_no, group_id, admission_year, status, is_archived, archived_at) FROM stdin;
1	16	Ахметов Алмас Петрович	2003-06-22	+77476094766	student001@smart.edu	SU220001	1	2022	active	f	\N
2	17	Касымов Ерлан Петрович	2002-04-14	+77476644171	student002@smart.edu	SU220002	1	2022	active	f	\N
3	18	Тулегенова Айгерим Ерлановна	2002-03-02	+77471808451	student003@smart.edu	SU220003	1	2022	active	f	\N
4	19	Ахметова Динара Маратовна	2002-04-26	+77479671348	student004@smart.edu	SU220004	1	2022	academic_leave	f	\N
5	20	Тулегенов Тимур Иванович	2002-07-28	+77472319675	student005@smart.edu	SU220005	1	2022	active	f	\N
6	21	Исаева Светлана Ивановна	2003-08-06	+77476465836	student006@smart.edu	SU220006	1	2022	active	f	\N
7	22	Волков Динмухамед Серикович	2005-04-01	+77472562287	student007@smart.edu	SU230007	2	2023	active	f	\N
8	23	Касымов Алмас Асхатович	2005-06-18	+77474632979	student008@smart.edu	SU230008	2	2023	active	f	\N
9	24	Нурпеисов Андрей Асхатович	2003-05-22	+77473224963	student009@smart.edu	SU230009	2	2023	active	f	\N
10	25	Сейтқалиева Светлана Асхатовна	2003-03-21	+77472783754	student010@smart.edu	SU230010	2	2023	active	f	\N
11	26	Жумабаева Динара Асхатовна	2004-02-01	+77477906212	student011@smart.edu	SU230011	2	2023	active	f	\N
12	27	Ахметова Айгерим Сериковна	2005-01-10	+77473063938	student012@smart.edu	SU230012	2	2023	active	f	\N
13	28	Попова Камила Маратовна	2004-12-20	+77471637716	student013@smart.edu	SU240013	3	2024	active	f	\N
14	29	Беков Игорь Серикович	2004-06-28	+77479409777	student014@smart.edu	SU240014	3	2024	active	f	\N
15	30	Оспанова Айгерим Маратовна	2004-07-01	+77475721627	student015@smart.edu	SU240015	3	2024	active	f	\N
16	31	Бекова Ольга Петровна	2006-09-11	+77474312632	student016@smart.edu	SU240016	3	2024	active	f	\N
17	32	Петрова Мадина Сериковна	2006-09-12	+77476070765	student017@smart.edu	SU240017	3	2024	active	f	\N
18	33	Тулегенова Алия Ивановна	2004-04-25	+77473100642	student018@smart.edu	SU240018	3	2024	active	f	\N
19	34	Тулегенов Тимур Ерланович	2004-01-01	+77475644462	student019@smart.edu	SU220019	4	2022	active	f	\N
20	35	Иванова Мария Ерлановна	2002-01-21	+77479624272	student020@smart.edu	SU220020	4	2022	active	f	\N
21	36	Жумабаев Алмас Маратович	2004-11-08	+77478894436	student021@smart.edu	SU220021	4	2022	active	f	\N
22	37	Тулегенов Бауыржан Асхатович	2004-09-27	+77475626517	student022@smart.edu	SU220022	4	2022	active	f	\N
23	38	Попова Асель Ивановна	2002-10-10	+77474152477	student023@smart.edu	SU220023	4	2022	active	f	\N
24	39	Оспанов Динмухамед Петрович	2002-07-26	+77471629251	student024@smart.edu	SU220024	4	2022	active	f	\N
25	40	Волков Ерлан Маратович	2003-02-01	+77479949227	student025@smart.edu	SU230025	5	2023	active	f	\N
26	41	Сейтқалиева Наталья Ивановна	2003-09-26	+77473651537	student026@smart.edu	SU230026	5	2023	active	f	\N
27	42	Жумабаев Сергей Асхатович	2004-01-24	+77474183925	student027@smart.edu	SU230027	5	2023	active	f	\N
28	43	Смагулова Наталья Ерлановна	2003-11-01	+77479053266	student028@smart.edu	SU230028	5	2023	active	f	\N
29	44	Ахметова Динара Асхатовна	2003-03-06	+77471476776	student029@smart.edu	SU230029	5	2023	active	f	\N
30	45	Ахметов Динмухамед Асхатович	2005-06-10	+77474627088	student030@smart.edu	SU230030	5	2023	active	f	\N
31	46	Жумабаева Гульнара Сериковна	2004-02-13	+77475405213	student031@smart.edu	SU240031	6	2024	active	f	\N
32	47	Исаева Мадина Петровна	2004-04-27	+77477017607	student032@smart.edu	SU240032	6	2024	active	f	\N
33	48	Иванова Светлана Сериковна	2005-05-09	+77474792454	student033@smart.edu	SU240033	6	2024	active	f	\N
34	49	Исаева Наталья Асхатовна	2006-04-26	+77478767968	student034@smart.edu	SU240034	6	2024	active	f	\N
35	50	Оспанов Марат Петрович	2005-04-05	+77478410022	student035@smart.edu	SU240035	6	2024	active	f	\N
36	51	Жумабаева Мария Сериковна	2005-05-27	+77478456619	student036@smart.edu	SU240036	6	2024	active	f	\N
37	52	Смагулова Асель Сериковна	2003-05-19	+77478685037	student037@smart.edu	SU220037	7	2022	active	f	\N
38	53	Беков Аскар Серикович	2002-08-22	+77479668625	student038@smart.edu	SU220038	7	2022	active	f	\N
39	54	Тулегенова Жанар Ерлановна	2004-05-18	+77475230777	student039@smart.edu	SU220039	7	2022	active	f	\N
40	55	Исаева Мария Ивановна	2003-01-02	+77474688825	student040@smart.edu	SU220040	7	2022	active	f	\N
41	56	Нурпеисова Светлана Ивановна	2002-05-20	+77477198079	student041@smart.edu	SU220041	7	2022	active	f	\N
42	57	Петров Ерлан Асхатович	2004-08-07	+77473865173	student042@smart.edu	SU220042	7	2022	active	f	\N
43	58	Смагулов Данияр Серикович	2004-07-02	+77474108116	student043@smart.edu	SU230043	8	2023	active	f	\N
44	59	Исаев Игорь Маратович	2004-06-12	+77476332106	student044@smart.edu	SU230044	8	2023	active	f	\N
45	60	Сейтқалиев Игорь Иванович	2005-01-16	+77477143605	student045@smart.edu	SU230045	8	2023	active	f	\N
46	61	Тулегенова Елена Ерлановна	2003-01-27	+77477893064	student046@smart.edu	SU230046	8	2023	active	f	\N
47	62	Соколов Нурлан Петрович	2005-09-17	+77476454230	student047@smart.edu	SU230047	8	2023	active	f	\N
48	63	Касымова Светлана Асхатовна	2003-09-28	+77477422797	student048@smart.edu	SU230048	8	2023	active	f	\N
49	64	Кима Алия Ивановна	2004-09-05	+77479618145	student049@smart.edu	SU240049	9	2024	active	f	\N
50	65	Жумабаева Ольга Маратовна	2005-09-20	+77474171791	student050@smart.edu	SU240050	9	2024	active	f	\N
51	66	Смагулов Олжас Маратович	2004-01-26	+77471579214	student051@smart.edu	SU240051	9	2024	active	f	\N
52	67	Оспанова Динара Ивановна	2006-03-23	+77471899976	student052@smart.edu	SU240052	9	2024	active	f	\N
53	68	Исаев Сергей Серикович	2005-04-17	+77477109537	student053@smart.edu	SU240053	9	2024	active	f	\N
54	69	Смагулов Аскар Ерланович	2004-09-02	+77478899339	student054@smart.edu	SU240054	9	2024	active	f	\N
55	70	Волков Аскар Серикович	2004-09-07	+77472510852	student055@smart.edu	SU220055	10	2022	active	f	\N
56	71	Исаева Алия Асхатовна	2004-09-28	+77478079532	student056@smart.edu	SU220056	10	2022	active	f	\N
57	72	Соколов Игорь Маратович	2003-09-20	+77479083375	student057@smart.edu	SU220057	10	2022	active	f	\N
58	73	Иванова Ольга Маратовна	2002-10-23	+77473651916	student058@smart.edu	SU220058	10	2022	active	f	\N
59	74	Бекова Айгерим Петровна	2004-11-21	+77475508565	student059@smart.edu	SU220059	10	2022	active	f	\N
60	75	Попова Елена Асхатовна	2003-03-04	+77473415788	student060@smart.edu	SU220060	10	2022	active	f	\N
61	76	Сейтқалиева Жанар Маратовна	2003-06-25	+77475275784	student061@smart.edu	SU230061	11	2023	active	f	\N
62	77	Петрова Мария Асхатовна	2004-01-03	+77471702516	student062@smart.edu	SU230062	11	2023	active	f	\N
63	78	Попова Камила Ивановна	2003-01-05	+77476342084	student063@smart.edu	SU230063	11	2023	active	f	\N
64	79	Волкова Айгерим Сериковна	2003-02-25	+77479737793	student064@smart.edu	SU230064	11	2023	active	f	\N
65	80	Соколов Нурлан Ерланович	2004-12-15	+77475068994	student065@smart.edu	SU230065	11	2023	active	f	\N
66	81	Исаева Алия Петровна	2005-08-07	+77472907857	student066@smart.edu	SU230066	11	2023	active	f	\N
67	82	Исаев Руслан Иванович	2004-01-17	+77478808472	student067@smart.edu	SU240067	12	2024	active	f	\N
68	83	Бекова Мария Маратовна	2004-01-12	+77479724276	student068@smart.edu	SU240068	12	2024	active	f	\N
69	84	Нурпеисова Камила Сериковна	2004-03-15	+77477801489	student069@smart.edu	SU240069	12	2024	active	f	\N
70	85	Ахметова Алия Ерлановна	2006-05-25	+77473835302	student070@smart.edu	SU240070	12	2024	active	f	\N
71	86	Сейтқалиева Алия Маратовна	2004-12-18	+77472940945	student071@smart.edu	SU240071	12	2024	active	f	\N
72	87	Попова Мария Петровна	2004-01-28	+77474187727	student072@smart.edu	SU240072	12	2024	active	f	\N
\.


--
-- Data for Name: study_groups; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.study_groups (group_id, specialty_id, name, admission_year) FROM stdin;
1	1	ГР-01-22	2022
2	2	ГР-02-23	2023
3	3	ГР-03-24	2024
4	4	ГР-04-22	2022
5	5	ГР-05-23	2023
6	6	ГР-06-24	2024
7	7	ГР-07-22	2022
8	8	ГР-08-23	2023
9	9	ГР-09-24	2024
10	10	ГР-10-22	2022
11	11	ГР-11-23	2023
12	12	ГР-12-24	2024
\.


--
-- Data for Name: subjects; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.subjects (subject_id, code, name, credits, hours) FROM stdin;
1	DISC-001	Базы данных	3	45
2	DISC-002	Математика	5	75
3	DISC-003	Английский язык	3	45
4	DISC-004	Программирование	4	60
5	DISC-005	Информатика	6	90
6	DISC-006	Экономическая теория	6	90
7	DISC-007	Право	6	90
8	DISC-008	История Казахстана	4	60
9	DISC-009	Физика	3	45
10	DISC-010	Статистика	3	45
11	DISC-011	Менеджмент	3	45
12	DISC-012	Психология	5	75
13	DISC-013	Философия	3	45
14	DISC-014	Теория перевода	6	90
\.


--
-- Data for Name: teacher_subjects; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.teacher_subjects (assignment_id, teacher_id, subject_id, group_id) FROM stdin;
1	6	1	1
2	7	2	1
3	8	3	1
4	10	10	1
5	5	14	1
6	6	1	2
7	7	2	2
8	11	6	2
9	3	12	2
10	14	14	2
11	6	1	3
12	2	2	3
13	9	4	3
14	10	10	3
15	4	13	3
16	6	1	4
17	7	2	4
18	5	5	4
19	2	11	4
20	14	14	4
21	6	1	5
22	2	2	5
23	5	5	5
24	13	13	5
25	5	14	5
26	1	1	6
27	7	2	6
28	5	5	6
29	8	8	6
30	9	9	6
31	1	1	7
32	2	2	7
33	6	6	7
34	10	10	7
35	14	14	7
36	1	1	8
37	7	2	8
38	7	7	8
39	10	10	8
40	2	11	8
41	6	1	9
42	2	2	9
43	11	6	9
44	9	9	9
45	11	11	9
46	1	1	10
47	2	2	10
48	12	7	10
49	11	11	10
50	14	14	10
51	1	1	11
52	2	2	11
53	3	3	11
54	10	5	11
55	8	8	11
56	6	1	12
57	2	2	12
58	9	4	12
59	3	12	12
60	13	13	12
\.


--
-- Data for Name: teachers; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.teachers (teacher_id, user_id, full_name, faculty_id, "position", phone, email) FROM stdin;
1	2	Иванов Бауыржан Асхатович	1	Преподаватель	+77015900991	teacher01@smart.edu
2	3	Соколова Гульнара Ерлановна	2	Доцент	+77011415056	teacher02@smart.edu
3	4	Оспанов Аскар Иванович	3	Профессор	+77012521428	teacher03@smart.edu
4	5	Тулегенова Камила Петровна	4	Профессор	+77012953672	teacher04@smart.edu
5	6	Беков Сергей Петрович	5	Профессор	+77017679821	teacher05@smart.edu
6	7	Волкова Мария Ивановна	6	Профессор	+77019605863	teacher06@smart.edu
7	8	Ахметов Андрей Ерланович	1	Старший преподаватель	+77011820199	teacher07@smart.edu
8	9	Петрова Жанар Петровна	2	Профессор	+77018885968	teacher08@smart.edu
9	10	Смагулов Нурлан Ерланович	3	Преподаватель	+77018663770	teacher09@smart.edu
10	11	Исаева Жанар Петровна	4	Доцент	+77017745788	teacher10@smart.edu
11	12	Соколов Сергей Маратович	5	Профессор	+77017743569	teacher11@smart.edu
12	13	Бекова Алия Асхатовна	6	Доцент	+77011155640	teacher12@smart.edu
13	14	Сейтқалиев Ерлан Маратович	1	Профессор	+77019772618	teacher13@smart.edu
14	15	Исаева Ольга Ерлановна	2	Доцент	+77019146498	teacher14@smart.edu
\.


--
-- Data for Name: users; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.users (user_id, login, password_hash, email, role_id, is_approved, is_blocked, failed_logins, reset_token, reset_expires, created_at, last_login_at) FROM stdin;
3	teacher02	scrypt:32768:8:1$6nRAO2l6NwouCQTC$97fc97cf662fbc1566b28c2372eeacc7d45400536602310a976a17fbbee9ac41010290f9ff5a8bb279ca0aea467249c5792099a4a96c40d64911c5cc17e90b16	teacher02@smart.edu	2	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
4	teacher03	scrypt:32768:8:1$6nRAO2l6NwouCQTC$97fc97cf662fbc1566b28c2372eeacc7d45400536602310a976a17fbbee9ac41010290f9ff5a8bb279ca0aea467249c5792099a4a96c40d64911c5cc17e90b16	teacher03@smart.edu	2	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
5	teacher04	scrypt:32768:8:1$6nRAO2l6NwouCQTC$97fc97cf662fbc1566b28c2372eeacc7d45400536602310a976a17fbbee9ac41010290f9ff5a8bb279ca0aea467249c5792099a4a96c40d64911c5cc17e90b16	teacher04@smart.edu	2	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
6	teacher05	scrypt:32768:8:1$6nRAO2l6NwouCQTC$97fc97cf662fbc1566b28c2372eeacc7d45400536602310a976a17fbbee9ac41010290f9ff5a8bb279ca0aea467249c5792099a4a96c40d64911c5cc17e90b16	teacher05@smart.edu	2	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
7	teacher06	scrypt:32768:8:1$6nRAO2l6NwouCQTC$97fc97cf662fbc1566b28c2372eeacc7d45400536602310a976a17fbbee9ac41010290f9ff5a8bb279ca0aea467249c5792099a4a96c40d64911c5cc17e90b16	teacher06@smart.edu	2	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
8	teacher07	scrypt:32768:8:1$6nRAO2l6NwouCQTC$97fc97cf662fbc1566b28c2372eeacc7d45400536602310a976a17fbbee9ac41010290f9ff5a8bb279ca0aea467249c5792099a4a96c40d64911c5cc17e90b16	teacher07@smart.edu	2	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
9	teacher08	scrypt:32768:8:1$6nRAO2l6NwouCQTC$97fc97cf662fbc1566b28c2372eeacc7d45400536602310a976a17fbbee9ac41010290f9ff5a8bb279ca0aea467249c5792099a4a96c40d64911c5cc17e90b16	teacher08@smart.edu	2	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
10	teacher09	scrypt:32768:8:1$6nRAO2l6NwouCQTC$97fc97cf662fbc1566b28c2372eeacc7d45400536602310a976a17fbbee9ac41010290f9ff5a8bb279ca0aea467249c5792099a4a96c40d64911c5cc17e90b16	teacher09@smart.edu	2	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
11	teacher10	scrypt:32768:8:1$6nRAO2l6NwouCQTC$97fc97cf662fbc1566b28c2372eeacc7d45400536602310a976a17fbbee9ac41010290f9ff5a8bb279ca0aea467249c5792099a4a96c40d64911c5cc17e90b16	teacher10@smart.edu	2	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
12	teacher11	scrypt:32768:8:1$6nRAO2l6NwouCQTC$97fc97cf662fbc1566b28c2372eeacc7d45400536602310a976a17fbbee9ac41010290f9ff5a8bb279ca0aea467249c5792099a4a96c40d64911c5cc17e90b16	teacher11@smart.edu	2	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
13	teacher12	scrypt:32768:8:1$6nRAO2l6NwouCQTC$97fc97cf662fbc1566b28c2372eeacc7d45400536602310a976a17fbbee9ac41010290f9ff5a8bb279ca0aea467249c5792099a4a96c40d64911c5cc17e90b16	teacher12@smart.edu	2	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
14	teacher13	scrypt:32768:8:1$6nRAO2l6NwouCQTC$97fc97cf662fbc1566b28c2372eeacc7d45400536602310a976a17fbbee9ac41010290f9ff5a8bb279ca0aea467249c5792099a4a96c40d64911c5cc17e90b16	teacher13@smart.edu	2	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
15	teacher14	scrypt:32768:8:1$6nRAO2l6NwouCQTC$97fc97cf662fbc1566b28c2372eeacc7d45400536602310a976a17fbbee9ac41010290f9ff5a8bb279ca0aea467249c5792099a4a96c40d64911c5cc17e90b16	teacher14@smart.edu	2	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
17	student002	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student002@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
18	student003	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student003@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
19	student004	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student004@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
20	student005	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student005@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
21	student006	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student006@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
22	student007	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student007@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
23	student008	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student008@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
24	student009	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student009@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
25	student010	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student010@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
26	student011	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student011@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
27	student012	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student012@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
28	student013	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student013@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
29	student014	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student014@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
30	student015	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student015@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
31	student016	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student016@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
2	teacher01	scrypt:32768:8:1$6nRAO2l6NwouCQTC$97fc97cf662fbc1566b28c2372eeacc7d45400536602310a976a17fbbee9ac41010290f9ff5a8bb279ca0aea467249c5792099a4a96c40d64911c5cc17e90b16	teacher01@smart.edu	2	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	2026-12-14 21:58:40.813347+05
16	student001	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student001@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	2026-12-14 21:58:41.840185+05
32	student017	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student017@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
33	student018	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student018@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
34	student019	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student019@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
35	student020	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student020@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
36	student021	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student021@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
37	student022	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student022@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
38	student023	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student023@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
39	student024	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student024@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
40	student025	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student025@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
41	student026	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student026@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
42	student027	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student027@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
43	student028	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student028@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
44	student029	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student029@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
45	student030	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student030@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
46	student031	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student031@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
47	student032	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student032@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
48	student033	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student033@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
49	student034	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student034@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
50	student035	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student035@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
51	student036	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student036@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
52	student037	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student037@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
53	student038	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student038@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
54	student039	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student039@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
55	student040	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student040@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
56	student041	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student041@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
57	student042	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student042@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
58	student043	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student043@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
59	student044	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student044@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
60	student045	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student045@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
61	student046	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student046@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
62	student047	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student047@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
63	student048	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student048@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
64	student049	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student049@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
65	student050	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student050@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
66	student051	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student051@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
67	student052	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student052@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
68	student053	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student053@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
69	student054	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student054@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
70	student055	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student055@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
71	student056	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student056@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
72	student057	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student057@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
73	student058	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student058@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
74	student059	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student059@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
75	student060	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student060@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
76	student061	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student061@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
77	student062	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student062@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
78	student063	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student063@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
79	student064	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student064@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
80	student065	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student065@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
81	student066	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student066@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
82	student067	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student067@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
83	student068	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student068@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
84	student069	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student069@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
85	student070	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student070@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
86	student071	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student071@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
87	student072	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	student072@smart.edu	3	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
88	newuser	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	newuser@smart.edu	3	f	f	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
89	blocked_demo	scrypt:32768:8:1$ZygwZRHxNGS6IKf7$4c9eb938dc3dcd334f5133e07661e60c8d50ffbebc98a31639ada1199e8ff71b64b0c4b0a7cc824dcb9150e0245d048277908c193973084bd671f1c01486c3bc	blocked@smart.edu	3	t	t	0	\N	\N	2026-12-14 21:56:30.882178+05	\N
1	admin	scrypt:32768:8:1$WMaUOcHHdfoALiWe$20fb1d8e5f7fb61d30ba3a4b407995166ede584c55bf6c495229eba4bd2689161028a64602501f0fbcd7930a7459551a82307cf41d98db2bfdda039b42d839c4	admin@smart.edu	1	t	f	0	\N	\N	2026-12-14 21:56:30.882178+05	2026-12-14 21:58:36.68003+05
\.


--
-- Name: academic_debts_debt_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.academic_debts_debt_id_seq', 67, true);


--
-- Name: answers_answer_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.answers_answer_id_seq', 60, true);


--
-- Name: attendance_attendance_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.attendance_attendance_id_seq', 2880, true);


--
-- Name: audit_logs_audit_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.audit_logs_audit_id_seq', 971, true);


--
-- Name: classrooms_room_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.classrooms_room_id_seq', 10, true);


--
-- Name: deleted_archive_archive_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.deleted_archive_archive_id_seq', 1, false);


--
-- Name: enrollments_enrollment_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.enrollments_enrollment_id_seq', 360, true);


--
-- Name: exam_attempts_attempt_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.exam_attempts_attempt_id_seq', 1, false);


--
-- Name: exams_exam_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.exams_exam_id_seq', 3, true);


--
-- Name: faculties_faculty_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.faculties_faculty_id_seq', 6, true);


--
-- Name: grade_history_history_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.grade_history_history_id_seq', 1428, true);


--
-- Name: grades_grade_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.grades_grade_id_seq', 1428, true);


--
-- Name: login_history_login_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.login_history_login_id_seq', 12, true);


--
-- Name: notifications_notification_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.notifications_notification_id_seq', 80, true);


--
-- Name: questions_question_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.questions_question_id_seq', 15, true);


--
-- Name: schedule_lesson_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.schedule_lesson_id_seq', 720, true);


--
-- Name: specialties_specialty_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.specialties_specialty_id_seq', 12, true);


--
-- Name: students_student_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.students_student_id_seq', 72, true);


--
-- Name: study_groups_group_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.study_groups_group_id_seq', 12, true);


--
-- Name: subjects_subject_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.subjects_subject_id_seq', 14, true);


--
-- Name: teacher_subjects_assignment_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.teacher_subjects_assignment_id_seq', 60, true);


--
-- Name: teachers_teacher_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.teachers_teacher_id_seq', 14, true);


--
-- Name: users_user_id_seq; Type: SEQUENCE SET; Schema: public; Owner: -
--

SELECT pg_catalog.setval('public.users_user_id_seq', 89, true);


--
-- Name: academic_debts academic_debts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.academic_debts
    ADD CONSTRAINT academic_debts_pkey PRIMARY KEY (debt_id);


--
-- Name: academic_debts academic_debts_student_id_subject_id_reason_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.academic_debts
    ADD CONSTRAINT academic_debts_student_id_subject_id_reason_key UNIQUE (student_id, subject_id, reason);


--
-- Name: answers answers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.answers
    ADD CONSTRAINT answers_pkey PRIMARY KEY (answer_id);


--
-- Name: app_settings app_settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.app_settings
    ADD CONSTRAINT app_settings_pkey PRIMARY KEY (key);


--
-- Name: attempt_answers attempt_answers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.attempt_answers
    ADD CONSTRAINT attempt_answers_pkey PRIMARY KEY (attempt_id, question_id, answer_id);


--
-- Name: attendance attendance_lesson_id_student_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.attendance
    ADD CONSTRAINT attendance_lesson_id_student_id_key UNIQUE (lesson_id, student_id);


--
-- Name: attendance attendance_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.attendance
    ADD CONSTRAINT attendance_pkey PRIMARY KEY (attendance_id);


--
-- Name: audit_logs audit_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_logs
    ADD CONSTRAINT audit_logs_pkey PRIMARY KEY (audit_id);


--
-- Name: classrooms classrooms_building_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.classrooms
    ADD CONSTRAINT classrooms_building_number_key UNIQUE (building, number);


--
-- Name: classrooms classrooms_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.classrooms
    ADD CONSTRAINT classrooms_pkey PRIMARY KEY (room_id);


--
-- Name: curriculum curriculum_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.curriculum
    ADD CONSTRAINT curriculum_pkey PRIMARY KEY (specialty_id, subject_id);


--
-- Name: deleted_archive deleted_archive_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.deleted_archive
    ADD CONSTRAINT deleted_archive_pkey PRIMARY KEY (archive_id);


--
-- Name: enrollments enrollments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.enrollments
    ADD CONSTRAINT enrollments_pkey PRIMARY KEY (enrollment_id);


--
-- Name: enrollments enrollments_student_id_subject_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.enrollments
    ADD CONSTRAINT enrollments_student_id_subject_id_key UNIQUE (student_id, subject_id);


--
-- Name: exam_attempts exam_attempts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.exam_attempts
    ADD CONSTRAINT exam_attempts_pkey PRIMARY KEY (attempt_id);


--
-- Name: exam_results exam_results_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.exam_results
    ADD CONSTRAINT exam_results_pkey PRIMARY KEY (attempt_id);


--
-- Name: exams exams_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.exams
    ADD CONSTRAINT exams_pkey PRIMARY KEY (exam_id);


--
-- Name: faculties faculties_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.faculties
    ADD CONSTRAINT faculties_name_key UNIQUE (name);


--
-- Name: faculties faculties_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.faculties
    ADD CONSTRAINT faculties_pkey PRIMARY KEY (faculty_id);


--
-- Name: grade_history grade_history_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.grade_history
    ADD CONSTRAINT grade_history_pkey PRIMARY KEY (history_id);


--
-- Name: grades grades_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.grades
    ADD CONSTRAINT grades_pkey PRIMARY KEY (grade_id);


--
-- Name: login_history login_history_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.login_history
    ADD CONSTRAINT login_history_pkey PRIMARY KEY (login_id);


--
-- Name: notifications notifications_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT notifications_pkey PRIMARY KEY (notification_id);


--
-- Name: questions questions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.questions
    ADD CONSTRAINT questions_pkey PRIMARY KEY (question_id);


--
-- Name: roles roles_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.roles
    ADD CONSTRAINT roles_name_key UNIQUE (name);


--
-- Name: roles roles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.roles
    ADD CONSTRAINT roles_pkey PRIMARY KEY (role_id);


--
-- Name: schedule schedule_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.schedule
    ADD CONSTRAINT schedule_pkey PRIMARY KEY (lesson_id);


--
-- Name: specialties specialties_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.specialties
    ADD CONSTRAINT specialties_code_key UNIQUE (code);


--
-- Name: specialties specialties_faculty_id_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.specialties
    ADD CONSTRAINT specialties_faculty_id_name_key UNIQUE (faculty_id, name);


--
-- Name: specialties specialties_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.specialties
    ADD CONSTRAINT specialties_pkey PRIMARY KEY (specialty_id);


--
-- Name: student_rating student_rating_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.student_rating
    ADD CONSTRAINT student_rating_pkey PRIMARY KEY (student_id);


--
-- Name: students students_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.students
    ADD CONSTRAINT students_pkey PRIMARY KEY (student_id);


--
-- Name: students students_student_card_no_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.students
    ADD CONSTRAINT students_student_card_no_key UNIQUE (student_card_no);


--
-- Name: students students_user_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.students
    ADD CONSTRAINT students_user_id_key UNIQUE (user_id);


--
-- Name: study_groups study_groups_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.study_groups
    ADD CONSTRAINT study_groups_name_key UNIQUE (name);


--
-- Name: study_groups study_groups_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.study_groups
    ADD CONSTRAINT study_groups_pkey PRIMARY KEY (group_id);


--
-- Name: subjects subjects_code_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.subjects
    ADD CONSTRAINT subjects_code_key UNIQUE (code);


--
-- Name: subjects subjects_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.subjects
    ADD CONSTRAINT subjects_name_key UNIQUE (name);


--
-- Name: subjects subjects_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.subjects
    ADD CONSTRAINT subjects_pkey PRIMARY KEY (subject_id);


--
-- Name: teacher_subjects teacher_subjects_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teacher_subjects
    ADD CONSTRAINT teacher_subjects_pkey PRIMARY KEY (assignment_id);


--
-- Name: teacher_subjects teacher_subjects_subject_id_group_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teacher_subjects
    ADD CONSTRAINT teacher_subjects_subject_id_group_id_key UNIQUE (subject_id, group_id);


--
-- Name: teachers teachers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teachers
    ADD CONSTRAINT teachers_pkey PRIMARY KEY (teacher_id);


--
-- Name: teachers teachers_user_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teachers
    ADD CONSTRAINT teachers_user_id_key UNIQUE (user_id);


--
-- Name: users users_email_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_email_key UNIQUE (email);


--
-- Name: users users_login_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_login_key UNIQUE (login);


--
-- Name: users users_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (user_id);


--
-- Name: idx_attempts_exam_stud; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_attempts_exam_stud ON public.exam_attempts USING btree (exam_id, student_id);


--
-- Name: idx_attempts_open; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_attempts_open ON public.exam_attempts USING btree (deadline) WHERE ((status)::text = 'in_progress'::text);


--
-- Name: idx_attendance_student; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_attendance_student ON public.attendance USING btree (student_id);


--
-- Name: idx_audit_table_time; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_audit_table_time ON public.audit_logs USING btree (table_name, created_at DESC);


--
-- Name: idx_audit_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_audit_user ON public.audit_logs USING btree (user_id);


--
-- Name: idx_enroll_subject; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_enroll_subject ON public.enrollments USING btree (subject_id);


--
-- Name: idx_gradehist_grade; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_gradehist_grade ON public.grade_history USING btree (grade_id);


--
-- Name: idx_grades_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_grades_date ON public.grades USING btree (grade_date);


--
-- Name: idx_grades_student_subj; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_grades_student_subj ON public.grades USING btree (student_id, subject_id);


--
-- Name: idx_grades_subject; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_grades_subject ON public.grades USING btree (subject_id);


--
-- Name: idx_groups_specialty; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_groups_specialty ON public.study_groups USING btree (specialty_id);


--
-- Name: idx_login_hist_user; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_login_hist_user ON public.login_history USING btree (user_id, created_at DESC);


--
-- Name: idx_notif_user_unread; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_notif_user_unread ON public.notifications USING btree (user_id, is_read, created_at DESC);


--
-- Name: idx_results_student; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_results_student ON public.exam_results USING btree (student_id);


--
-- Name: idx_schedule_group_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_schedule_group_date ON public.schedule USING btree (group_id, lesson_date, start_time);


--
-- Name: idx_schedule_room_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_schedule_room_date ON public.schedule USING btree (room_id, lesson_date, start_time);


--
-- Name: idx_schedule_teacher_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_schedule_teacher_date ON public.schedule USING btree (teacher_id, lesson_date, start_time);


--
-- Name: idx_specialties_fac; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_specialties_fac ON public.specialties USING btree (faculty_id);


--
-- Name: idx_students_group; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_students_group ON public.students USING btree (group_id);


--
-- Name: idx_students_name; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_students_name ON public.students USING btree (lower((full_name)::text) text_pattern_ops);


--
-- Name: idx_students_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_students_status ON public.students USING btree (status) WHERE (NOT is_archived);


--
-- Name: idx_ts_teacher; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_ts_teacher ON public.teacher_subjects USING btree (teacher_id);


--
-- Name: attempt_answers attempt_answers_lock; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER attempt_answers_lock BEFORE INSERT OR DELETE OR UPDATE ON public.attempt_answers FOR EACH ROW EXECUTE FUNCTION public.trg_attempt_answers_lock();


--
-- Name: attendance attendance_after; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER attendance_after AFTER INSERT OR DELETE OR UPDATE ON public.attendance FOR EACH ROW EXECUTE FUNCTION public.trg_attendance_after();


--
-- Name: attendance attendance_check; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER attendance_check BEFORE INSERT OR UPDATE ON public.attendance FOR EACH ROW EXECUTE FUNCTION public.trg_attendance_check();


--
-- Name: exams audit_exams; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_exams AFTER INSERT OR DELETE OR UPDATE ON public.exams FOR EACH ROW EXECUTE FUNCTION public.trg_audit('exam_id');


--
-- Name: schedule audit_schedule; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_schedule AFTER INSERT OR DELETE OR UPDATE ON public.schedule FOR EACH ROW EXECUTE FUNCTION public.trg_audit('lesson_id');


--
-- Name: students audit_students; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_students AFTER INSERT OR DELETE OR UPDATE ON public.students FOR EACH ROW EXECUTE FUNCTION public.trg_audit('student_id');


--
-- Name: teacher_subjects audit_teacher_subjects; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_teacher_subjects AFTER INSERT OR DELETE OR UPDATE ON public.teacher_subjects FOR EACH ROW EXECUTE FUNCTION public.trg_audit('assignment_id');


--
-- Name: teachers audit_teachers; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_teachers AFTER INSERT OR DELETE OR UPDATE ON public.teachers FOR EACH ROW EXECUTE FUNCTION public.trg_audit('teacher_id');


--
-- Name: users audit_users; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_users AFTER INSERT OR DELETE OR UPDATE ON public.users FOR EACH ROW EXECUTE FUNCTION public.trg_audit('user_id');


--
-- Name: grades grades_after; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER grades_after AFTER INSERT OR DELETE OR UPDATE ON public.grades FOR EACH ROW EXECUTE FUNCTION public.trg_grades_after();


--
-- Name: grades grades_check; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER grades_check BEFORE INSERT OR UPDATE ON public.grades FOR EACH ROW EXECUTE FUNCTION public.trg_grades_check();


--
-- Name: grades grades_history; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER grades_history AFTER INSERT OR DELETE OR UPDATE ON public.grades FOR EACH ROW EXECUTE FUNCTION public.trg_grades_history();


--
-- Name: schedule schedule_conflict; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER schedule_conflict BEFORE INSERT OR UPDATE ON public.schedule FOR EACH ROW EXECUTE FUNCTION public.trg_schedule_conflict();


--
-- Name: students students_archive; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER students_archive BEFORE DELETE ON public.students FOR EACH ROW EXECUTE FUNCTION public.trg_students_archive();


--
-- Name: students students_autoenroll; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER students_autoenroll AFTER INSERT ON public.students FOR EACH ROW EXECUTE FUNCTION public.trg_students_autoenroll();


--
-- Name: academic_debts academic_debts_student_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.academic_debts
    ADD CONSTRAINT academic_debts_student_id_fkey FOREIGN KEY (student_id) REFERENCES public.students(student_id) ON DELETE CASCADE;


--
-- Name: academic_debts academic_debts_subject_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.academic_debts
    ADD CONSTRAINT academic_debts_subject_id_fkey FOREIGN KEY (subject_id) REFERENCES public.subjects(subject_id) ON DELETE CASCADE;


--
-- Name: answers answers_question_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.answers
    ADD CONSTRAINT answers_question_id_fkey FOREIGN KEY (question_id) REFERENCES public.questions(question_id) ON DELETE CASCADE;


--
-- Name: attempt_answers attempt_answers_answer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.attempt_answers
    ADD CONSTRAINT attempt_answers_answer_id_fkey FOREIGN KEY (answer_id) REFERENCES public.answers(answer_id) ON DELETE CASCADE;


--
-- Name: attempt_answers attempt_answers_attempt_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.attempt_answers
    ADD CONSTRAINT attempt_answers_attempt_id_fkey FOREIGN KEY (attempt_id) REFERENCES public.exam_attempts(attempt_id) ON DELETE CASCADE;


--
-- Name: attempt_answers attempt_answers_question_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.attempt_answers
    ADD CONSTRAINT attempt_answers_question_id_fkey FOREIGN KEY (question_id) REFERENCES public.questions(question_id) ON DELETE CASCADE;


--
-- Name: attendance attendance_lesson_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.attendance
    ADD CONSTRAINT attendance_lesson_id_fkey FOREIGN KEY (lesson_id) REFERENCES public.schedule(lesson_id) ON DELETE CASCADE;


--
-- Name: attendance attendance_marked_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.attendance
    ADD CONSTRAINT attendance_marked_by_fkey FOREIGN KEY (marked_by) REFERENCES public.users(user_id) ON DELETE SET NULL;


--
-- Name: attendance attendance_student_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.attendance
    ADD CONSTRAINT attendance_student_id_fkey FOREIGN KEY (student_id) REFERENCES public.students(student_id) ON DELETE CASCADE;


--
-- Name: curriculum curriculum_specialty_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.curriculum
    ADD CONSTRAINT curriculum_specialty_id_fkey FOREIGN KEY (specialty_id) REFERENCES public.specialties(specialty_id) ON DELETE CASCADE;


--
-- Name: curriculum curriculum_subject_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.curriculum
    ADD CONSTRAINT curriculum_subject_id_fkey FOREIGN KEY (subject_id) REFERENCES public.subjects(subject_id) ON DELETE RESTRICT;


--
-- Name: enrollments enrollments_student_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.enrollments
    ADD CONSTRAINT enrollments_student_id_fkey FOREIGN KEY (student_id) REFERENCES public.students(student_id) ON DELETE CASCADE;


--
-- Name: enrollments enrollments_subject_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.enrollments
    ADD CONSTRAINT enrollments_subject_id_fkey FOREIGN KEY (subject_id) REFERENCES public.subjects(subject_id) ON DELETE RESTRICT;


--
-- Name: exam_attempts exam_attempts_exam_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.exam_attempts
    ADD CONSTRAINT exam_attempts_exam_id_fkey FOREIGN KEY (exam_id) REFERENCES public.exams(exam_id) ON DELETE CASCADE;


--
-- Name: exam_attempts exam_attempts_student_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.exam_attempts
    ADD CONSTRAINT exam_attempts_student_id_fkey FOREIGN KEY (student_id) REFERENCES public.students(student_id) ON DELETE CASCADE;


--
-- Name: exam_results exam_results_attempt_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.exam_results
    ADD CONSTRAINT exam_results_attempt_id_fkey FOREIGN KEY (attempt_id) REFERENCES public.exam_attempts(attempt_id) ON DELETE CASCADE;


--
-- Name: exam_results exam_results_exam_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.exam_results
    ADD CONSTRAINT exam_results_exam_id_fkey FOREIGN KEY (exam_id) REFERENCES public.exams(exam_id) ON DELETE CASCADE;


--
-- Name: exam_results exam_results_student_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.exam_results
    ADD CONSTRAINT exam_results_student_id_fkey FOREIGN KEY (student_id) REFERENCES public.students(student_id) ON DELETE CASCADE;


--
-- Name: exams exams_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.exams
    ADD CONSTRAINT exams_created_by_fkey FOREIGN KEY (created_by) REFERENCES public.teachers(teacher_id) ON DELETE SET NULL;


--
-- Name: exams exams_group_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.exams
    ADD CONSTRAINT exams_group_id_fkey FOREIGN KEY (group_id) REFERENCES public.study_groups(group_id) ON DELETE CASCADE;


--
-- Name: exams exams_subject_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.exams
    ADD CONSTRAINT exams_subject_id_fkey FOREIGN KEY (subject_id) REFERENCES public.subjects(subject_id) ON DELETE RESTRICT;


--
-- Name: grades grades_student_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.grades
    ADD CONSTRAINT grades_student_id_fkey FOREIGN KEY (student_id) REFERENCES public.students(student_id) ON DELETE RESTRICT;


--
-- Name: grades grades_subject_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.grades
    ADD CONSTRAINT grades_subject_id_fkey FOREIGN KEY (subject_id) REFERENCES public.subjects(subject_id) ON DELETE RESTRICT;


--
-- Name: grades grades_teacher_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.grades
    ADD CONSTRAINT grades_teacher_id_fkey FOREIGN KEY (teacher_id) REFERENCES public.teachers(teacher_id) ON DELETE SET NULL;


--
-- Name: login_history login_history_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.login_history
    ADD CONSTRAINT login_history_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(user_id) ON DELETE SET NULL;


--
-- Name: notifications notifications_sender_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT notifications_sender_id_fkey FOREIGN KEY (sender_id) REFERENCES public.users(user_id) ON DELETE SET NULL;


--
-- Name: notifications notifications_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT notifications_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(user_id) ON DELETE CASCADE;


--
-- Name: questions questions_exam_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.questions
    ADD CONSTRAINT questions_exam_id_fkey FOREIGN KEY (exam_id) REFERENCES public.exams(exam_id) ON DELETE CASCADE;


--
-- Name: schedule schedule_group_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.schedule
    ADD CONSTRAINT schedule_group_id_fkey FOREIGN KEY (group_id) REFERENCES public.study_groups(group_id) ON DELETE CASCADE;


--
-- Name: schedule schedule_room_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.schedule
    ADD CONSTRAINT schedule_room_id_fkey FOREIGN KEY (room_id) REFERENCES public.classrooms(room_id) ON DELETE RESTRICT;


--
-- Name: schedule schedule_subject_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.schedule
    ADD CONSTRAINT schedule_subject_id_fkey FOREIGN KEY (subject_id) REFERENCES public.subjects(subject_id) ON DELETE RESTRICT;


--
-- Name: schedule schedule_teacher_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.schedule
    ADD CONSTRAINT schedule_teacher_id_fkey FOREIGN KEY (teacher_id) REFERENCES public.teachers(teacher_id) ON DELETE RESTRICT;


--
-- Name: specialties specialties_faculty_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.specialties
    ADD CONSTRAINT specialties_faculty_id_fkey FOREIGN KEY (faculty_id) REFERENCES public.faculties(faculty_id) ON DELETE RESTRICT;


--
-- Name: student_rating student_rating_student_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.student_rating
    ADD CONSTRAINT student_rating_student_id_fkey FOREIGN KEY (student_id) REFERENCES public.students(student_id) ON DELETE CASCADE;


--
-- Name: students students_group_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.students
    ADD CONSTRAINT students_group_id_fkey FOREIGN KEY (group_id) REFERENCES public.study_groups(group_id) ON DELETE RESTRICT;


--
-- Name: students students_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.students
    ADD CONSTRAINT students_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(user_id) ON DELETE SET NULL;


--
-- Name: study_groups study_groups_specialty_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.study_groups
    ADD CONSTRAINT study_groups_specialty_id_fkey FOREIGN KEY (specialty_id) REFERENCES public.specialties(specialty_id) ON DELETE RESTRICT;


--
-- Name: teacher_subjects teacher_subjects_group_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teacher_subjects
    ADD CONSTRAINT teacher_subjects_group_id_fkey FOREIGN KEY (group_id) REFERENCES public.study_groups(group_id) ON DELETE CASCADE;


--
-- Name: teacher_subjects teacher_subjects_subject_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teacher_subjects
    ADD CONSTRAINT teacher_subjects_subject_id_fkey FOREIGN KEY (subject_id) REFERENCES public.subjects(subject_id) ON DELETE CASCADE;


--
-- Name: teacher_subjects teacher_subjects_teacher_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teacher_subjects
    ADD CONSTRAINT teacher_subjects_teacher_id_fkey FOREIGN KEY (teacher_id) REFERENCES public.teachers(teacher_id) ON DELETE CASCADE;


--
-- Name: teachers teachers_faculty_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teachers
    ADD CONSTRAINT teachers_faculty_id_fkey FOREIGN KEY (faculty_id) REFERENCES public.faculties(faculty_id) ON DELETE RESTRICT;


--
-- Name: teachers teachers_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teachers
    ADD CONSTRAINT teachers_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.users(user_id) ON DELETE SET NULL;


--
-- Name: users users_role_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_role_id_fkey FOREIGN KEY (role_id) REFERENCES public.roles(role_id);


--
-- Name: academic_debts; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.academic_debts ENABLE ROW LEVEL SECURITY;

--
-- Name: exam_attempts att2_reader; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY att2_reader ON public.exam_attempts FOR SELECT TO su_reader USING (true);


--
-- Name: exam_attempts att2_student; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY att2_student ON public.exam_attempts FOR SELECT TO su_student USING ((student_id = public.fn_cur_student()));


--
-- Name: exam_attempts att2_teacher; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY att2_teacher ON public.exam_attempts FOR SELECT TO su_teacher USING ((public.fn_group_of(student_id) IN ( SELECT teacher_subjects.group_id
   FROM public.teacher_subjects
  WHERE (teacher_subjects.teacher_id = public.fn_cur_teacher()))));


--
-- Name: attendance att_reader; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY att_reader ON public.attendance FOR SELECT TO su_reader USING (true);


--
-- Name: attendance att_student; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY att_student ON public.attendance FOR SELECT TO su_student USING ((student_id = public.fn_cur_student()));


--
-- Name: attendance att_teacher; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY att_teacher ON public.attendance TO su_teacher USING ((EXISTS ( SELECT 1
   FROM public.schedule l
  WHERE ((l.lesson_id = attendance.lesson_id) AND (l.teacher_id = public.fn_cur_teacher()))))) WITH CHECK ((EXISTS ( SELECT 1
   FROM public.schedule l
  WHERE ((l.lesson_id = attendance.lesson_id) AND (l.teacher_id = public.fn_cur_teacher())))));


--
-- Name: attendance; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.attendance ENABLE ROW LEVEL SECURITY;

--
-- Name: academic_debts debt_reader; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY debt_reader ON public.academic_debts FOR SELECT TO su_reader USING (true);


--
-- Name: academic_debts debt_student; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY debt_student ON public.academic_debts FOR SELECT TO su_student USING ((student_id = public.fn_cur_student()));


--
-- Name: academic_debts debt_teacher; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY debt_teacher ON public.academic_debts FOR SELECT TO su_teacher USING (true);


--
-- Name: enrollments enr_reader; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY enr_reader ON public.enrollments FOR SELECT TO su_reader USING (true);


--
-- Name: enrollments enr_student; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY enr_student ON public.enrollments FOR SELECT TO su_student USING ((student_id = public.fn_cur_student()));


--
-- Name: enrollments enr_teacher; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY enr_teacher ON public.enrollments FOR SELECT TO su_teacher USING (true);


--
-- Name: enrollments; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.enrollments ENABLE ROW LEVEL SECURITY;

--
-- Name: exam_attempts; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.exam_attempts ENABLE ROW LEVEL SECURITY;

--
-- Name: exam_results; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.exam_results ENABLE ROW LEVEL SECURITY;

--
-- Name: grade_history gh_reader; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY gh_reader ON public.grade_history FOR SELECT TO su_reader USING (true);


--
-- Name: grade_history gh_teacher; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY gh_teacher ON public.grade_history FOR SELECT TO su_teacher USING ((EXISTS ( SELECT 1
   FROM public.teacher_subjects ts
  WHERE ((ts.teacher_id = public.fn_cur_teacher()) AND (ts.subject_id = grade_history.subject_id) AND (ts.group_id = public.fn_group_of(grade_history.student_id))))));


--
-- Name: grade_history; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.grade_history ENABLE ROW LEVEL SECURITY;

--
-- Name: grades; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.grades ENABLE ROW LEVEL SECURITY;

--
-- Name: grades grades_reader; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY grades_reader ON public.grades FOR SELECT TO su_reader USING (true);


--
-- Name: grades grades_student; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY grades_student ON public.grades FOR SELECT TO su_student USING ((student_id = public.fn_cur_student()));


--
-- Name: grades grades_teacher; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY grades_teacher ON public.grades TO su_teacher USING ((EXISTS ( SELECT 1
   FROM public.teacher_subjects ts
  WHERE ((ts.teacher_id = public.fn_cur_teacher()) AND (ts.subject_id = grades.subject_id) AND (ts.group_id = public.fn_group_of(grades.student_id)))))) WITH CHECK ((EXISTS ( SELECT 1
   FROM public.teacher_subjects ts
  WHERE ((ts.teacher_id = public.fn_cur_teacher()) AND (ts.subject_id = grades.subject_id) AND (ts.group_id = public.fn_group_of(grades.student_id))))));


--
-- Name: notifications notif_reader; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY notif_reader ON public.notifications FOR SELECT TO su_reader USING (true);


--
-- Name: notifications notif_student; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY notif_student ON public.notifications FOR SELECT TO su_student USING ((user_id = public.fn_cur_user()));


--
-- Name: notifications notif_student_upd; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY notif_student_upd ON public.notifications FOR UPDATE TO su_student USING ((user_id = public.fn_cur_user())) WITH CHECK ((user_id = public.fn_cur_user()));


--
-- Name: notifications notif_teacher; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY notif_teacher ON public.notifications TO su_teacher USING (((user_id = public.fn_cur_user()) OR (sender_id = public.fn_cur_user()))) WITH CHECK ((sender_id = public.fn_cur_user()));


--
-- Name: notifications; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.notifications ENABLE ROW LEVEL SECURITY;

--
-- Name: exam_results res_reader; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY res_reader ON public.exam_results FOR SELECT TO su_reader USING (true);


--
-- Name: exam_results res_student; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY res_student ON public.exam_results FOR SELECT TO su_student USING ((student_id = public.fn_cur_student()));


--
-- Name: exam_results res_teacher; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY res_teacher ON public.exam_results FOR SELECT TO su_teacher USING ((public.fn_group_of(student_id) IN ( SELECT teacher_subjects.group_id
   FROM public.teacher_subjects
  WHERE (teacher_subjects.teacher_id = public.fn_cur_teacher()))));


--
-- Name: students stud_reader; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stud_reader ON public.students FOR SELECT TO su_reader USING (true);


--
-- Name: students stud_student; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stud_student ON public.students FOR SELECT TO su_student USING ((student_id = public.fn_cur_student()));


--
-- Name: students stud_teacher; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stud_teacher ON public.students FOR SELECT TO su_teacher USING ((group_id IN ( SELECT teacher_subjects.group_id
   FROM public.teacher_subjects
  WHERE (teacher_subjects.teacher_id = public.fn_cur_teacher()))));


--
-- Name: students; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.students ENABLE ROW LEVEL SECURITY;

--
-- Name: SCHEMA public; Type: ACL; Schema: -; Owner: -
--

REVOKE USAGE ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO su_teacher;
GRANT USAGE ON SCHEMA public TO su_student;
GRANT USAGE ON SCHEMA public TO su_reader;


--
-- Name: FUNCTION fn_attendance_pct(p_student integer, p_subject integer); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.fn_attendance_pct(p_student integer, p_subject integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.fn_attendance_pct(p_student integer, p_subject integer) TO su_reader;
GRANT ALL ON FUNCTION public.fn_attendance_pct(p_student integer, p_subject integer) TO su_teacher;
GRANT ALL ON FUNCTION public.fn_attendance_pct(p_student integer, p_subject integer) TO su_student;


--
-- Name: FUNCTION fn_close_expired_attempts(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.fn_close_expired_attempts() FROM PUBLIC;
GRANT ALL ON FUNCTION public.fn_close_expired_attempts() TO su_teacher;
GRANT ALL ON FUNCTION public.fn_close_expired_attempts() TO su_student;


--
-- Name: FUNCTION fn_cur_student(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.fn_cur_student() FROM PUBLIC;
GRANT ALL ON FUNCTION public.fn_cur_student() TO su_teacher;
GRANT ALL ON FUNCTION public.fn_cur_student() TO su_student;


--
-- Name: FUNCTION fn_cur_teacher(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.fn_cur_teacher() FROM PUBLIC;
GRANT ALL ON FUNCTION public.fn_cur_teacher() TO su_teacher;
GRANT ALL ON FUNCTION public.fn_cur_teacher() TO su_student;


--
-- Name: FUNCTION fn_cur_user(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.fn_cur_user() FROM PUBLIC;
GRANT ALL ON FUNCTION public.fn_cur_user() TO su_teacher;
GRANT ALL ON FUNCTION public.fn_cur_user() TO su_student;


--
-- Name: FUNCTION fn_finish_attempt(p_attempt integer); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.fn_finish_attempt(p_attempt integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.fn_finish_attempt(p_attempt integer) TO su_student;


--
-- Name: FUNCTION fn_group_of(p_student integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.fn_group_of(p_student integer) TO su_teacher;
GRANT ALL ON FUNCTION public.fn_group_of(p_student integer) TO su_student;
GRANT ALL ON FUNCTION public.fn_group_of(p_student integer) TO su_reader;


--
-- Name: FUNCTION fn_recalc_all_ratings(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.fn_recalc_all_ratings() FROM PUBLIC;


--
-- Name: FUNCTION fn_recalc_rating(p_student integer); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.fn_recalc_rating(p_student integer) FROM PUBLIC;


--
-- Name: FUNCTION fn_refresh_debts(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.fn_refresh_debts() FROM PUBLIC;


--
-- Name: FUNCTION fn_save_answer(p_attempt integer, p_question integer, p_answers integer[]); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.fn_save_answer(p_attempt integer, p_question integer, p_answers integer[]) FROM PUBLIC;
GRANT ALL ON FUNCTION public.fn_save_answer(p_attempt integer, p_question integer, p_answers integer[]) TO su_student;


--
-- Name: FUNCTION fn_sender_name(p_user integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.fn_sender_name(p_user integer) TO su_teacher;
GRANT ALL ON FUNCTION public.fn_sender_name(p_user integer) TO su_student;


--
-- Name: FUNCTION fn_setting(p_key text, p_default numeric); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.fn_setting(p_key text, p_default numeric) FROM PUBLIC;
GRANT ALL ON FUNCTION public.fn_setting(p_key text, p_default numeric) TO su_reader;
GRANT ALL ON FUNCTION public.fn_setting(p_key text, p_default numeric) TO su_teacher;
GRANT ALL ON FUNCTION public.fn_setting(p_key text, p_default numeric) TO su_student;


--
-- Name: FUNCTION fn_start_attempt(p_exam integer, p_student integer); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.fn_start_attempt(p_exam integer, p_student integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.fn_start_attempt(p_exam integer, p_student integer) TO su_student;


--
-- Name: FUNCTION fn_student_avg(p_student integer, p_subject integer); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.fn_student_avg(p_student integer, p_subject integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.fn_student_avg(p_student integer, p_subject integer) TO su_reader;
GRANT ALL ON FUNCTION public.fn_student_avg(p_student integer, p_subject integer) TO su_teacher;
GRANT ALL ON FUNCTION public.fn_student_avg(p_student integer, p_subject integer) TO su_student;


--
-- Name: FUNCTION fn_student_place(p_student integer); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.fn_student_place(p_student integer) TO su_teacher;
GRANT ALL ON FUNCTION public.fn_student_place(p_student integer) TO su_student;
GRANT ALL ON FUNCTION public.fn_student_place(p_student integer) TO su_reader;


--
-- Name: FUNCTION fn_top_students(p_n integer); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.fn_top_students(p_n integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.fn_top_students(p_n integer) TO su_reader;
GRANT ALL ON FUNCTION public.fn_top_students(p_n integer) TO su_teacher;
GRANT ALL ON FUNCTION public.fn_top_students(p_n integer) TO su_student;


--
-- Name: FUNCTION trg_attempt_answers_lock(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.trg_attempt_answers_lock() FROM PUBLIC;


--
-- Name: FUNCTION trg_attendance_after(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.trg_attendance_after() FROM PUBLIC;


--
-- Name: FUNCTION trg_attendance_check(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.trg_attendance_check() FROM PUBLIC;


--
-- Name: FUNCTION trg_audit(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.trg_audit() FROM PUBLIC;


--
-- Name: FUNCTION trg_grades_after(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.trg_grades_after() FROM PUBLIC;


--
-- Name: FUNCTION trg_grades_check(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.trg_grades_check() FROM PUBLIC;


--
-- Name: FUNCTION trg_grades_history(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.trg_grades_history() FROM PUBLIC;


--
-- Name: FUNCTION trg_schedule_conflict(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.trg_schedule_conflict() FROM PUBLIC;


--
-- Name: FUNCTION trg_students_archive(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.trg_students_archive() FROM PUBLIC;


--
-- Name: FUNCTION trg_students_autoenroll(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.trg_students_autoenroll() FROM PUBLIC;


--
-- Name: TABLE academic_debts; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.academic_debts TO su_reader;
GRANT SELECT ON TABLE public.academic_debts TO su_teacher;
GRANT SELECT ON TABLE public.academic_debts TO su_student;


--
-- Name: SEQUENCE academic_debts_debt_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.academic_debts_debt_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.academic_debts_debt_id_seq TO su_student;


--
-- Name: TABLE answers; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.answers TO su_reader;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.answers TO su_teacher;


--
-- Name: COLUMN answers.answer_id; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT(answer_id) ON TABLE public.answers TO su_student;


--
-- Name: COLUMN answers.question_id; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT(question_id) ON TABLE public.answers TO su_student;


--
-- Name: COLUMN answers.text; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT(text) ON TABLE public.answers TO su_student;


--
-- Name: SEQUENCE answers_answer_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.answers_answer_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.answers_answer_id_seq TO su_student;


--
-- Name: TABLE app_settings; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.app_settings TO su_reader;
GRANT SELECT ON TABLE public.app_settings TO su_teacher;


--
-- Name: TABLE attempt_answers; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.attempt_answers TO su_reader;
GRANT SELECT ON TABLE public.attempt_answers TO su_teacher;
GRANT SELECT ON TABLE public.attempt_answers TO su_student;


--
-- Name: TABLE attendance; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.attendance TO su_reader;
GRANT SELECT,INSERT,UPDATE ON TABLE public.attendance TO su_teacher;
GRANT SELECT ON TABLE public.attendance TO su_student;


--
-- Name: SEQUENCE attendance_attendance_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.attendance_attendance_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.attendance_attendance_id_seq TO su_student;


--
-- Name: TABLE audit_logs; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.audit_logs TO su_reader;


--
-- Name: SEQUENCE audit_logs_audit_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.audit_logs_audit_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.audit_logs_audit_id_seq TO su_student;


--
-- Name: TABLE classrooms; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.classrooms TO su_reader;
GRANT SELECT ON TABLE public.classrooms TO su_teacher;
GRANT SELECT ON TABLE public.classrooms TO su_student;


--
-- Name: SEQUENCE classrooms_room_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.classrooms_room_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.classrooms_room_id_seq TO su_student;


--
-- Name: TABLE curriculum; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.curriculum TO su_reader;
GRANT SELECT ON TABLE public.curriculum TO su_teacher;
GRANT SELECT ON TABLE public.curriculum TO su_student;


--
-- Name: TABLE deleted_archive; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.deleted_archive TO su_reader;


--
-- Name: SEQUENCE deleted_archive_archive_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.deleted_archive_archive_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.deleted_archive_archive_id_seq TO su_student;


--
-- Name: TABLE enrollments; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.enrollments TO su_reader;
GRANT SELECT ON TABLE public.enrollments TO su_teacher;
GRANT SELECT ON TABLE public.enrollments TO su_student;


--
-- Name: SEQUENCE enrollments_enrollment_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.enrollments_enrollment_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.enrollments_enrollment_id_seq TO su_student;


--
-- Name: TABLE exam_attempts; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.exam_attempts TO su_reader;
GRANT SELECT ON TABLE public.exam_attempts TO su_teacher;
GRANT SELECT ON TABLE public.exam_attempts TO su_student;


--
-- Name: SEQUENCE exam_attempts_attempt_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.exam_attempts_attempt_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.exam_attempts_attempt_id_seq TO su_student;


--
-- Name: TABLE exam_results; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.exam_results TO su_reader;
GRANT SELECT ON TABLE public.exam_results TO su_teacher;
GRANT SELECT ON TABLE public.exam_results TO su_student;


--
-- Name: TABLE exams; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.exams TO su_reader;
GRANT SELECT,INSERT,UPDATE ON TABLE public.exams TO su_teacher;
GRANT SELECT ON TABLE public.exams TO su_student;


--
-- Name: SEQUENCE exams_exam_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.exams_exam_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.exams_exam_id_seq TO su_student;


--
-- Name: TABLE faculties; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.faculties TO su_reader;
GRANT SELECT ON TABLE public.faculties TO su_teacher;
GRANT SELECT ON TABLE public.faculties TO su_student;


--
-- Name: SEQUENCE faculties_faculty_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.faculties_faculty_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.faculties_faculty_id_seq TO su_student;


--
-- Name: TABLE grade_history; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.grade_history TO su_reader;
GRANT SELECT ON TABLE public.grade_history TO su_teacher;


--
-- Name: SEQUENCE grade_history_history_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.grade_history_history_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.grade_history_history_id_seq TO su_student;


--
-- Name: TABLE grades; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.grades TO su_reader;
GRANT SELECT,INSERT,UPDATE ON TABLE public.grades TO su_teacher;
GRANT SELECT ON TABLE public.grades TO su_student;


--
-- Name: SEQUENCE grades_grade_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.grades_grade_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.grades_grade_id_seq TO su_student;


--
-- Name: TABLE login_history; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.login_history TO su_reader;


--
-- Name: SEQUENCE login_history_login_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.login_history_login_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.login_history_login_id_seq TO su_student;


--
-- Name: TABLE notifications; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.notifications TO su_reader;
GRANT SELECT,INSERT,UPDATE ON TABLE public.notifications TO su_teacher;
GRANT SELECT ON TABLE public.notifications TO su_student;


--
-- Name: COLUMN notifications.is_read; Type: ACL; Schema: public; Owner: -
--

GRANT UPDATE(is_read) ON TABLE public.notifications TO su_student;


--
-- Name: SEQUENCE notifications_notification_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.notifications_notification_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.notifications_notification_id_seq TO su_student;


--
-- Name: TABLE questions; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.questions TO su_reader;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.questions TO su_teacher;
GRANT SELECT ON TABLE public.questions TO su_student;


--
-- Name: SEQUENCE questions_question_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.questions_question_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.questions_question_id_seq TO su_student;


--
-- Name: TABLE roles; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.roles TO su_reader;
GRANT SELECT ON TABLE public.roles TO su_teacher;
GRANT SELECT ON TABLE public.roles TO su_student;


--
-- Name: TABLE schedule; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.schedule TO su_reader;
GRANT SELECT ON TABLE public.schedule TO su_teacher;
GRANT SELECT ON TABLE public.schedule TO su_student;


--
-- Name: SEQUENCE schedule_lesson_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.schedule_lesson_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.schedule_lesson_id_seq TO su_student;


--
-- Name: TABLE specialties; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.specialties TO su_reader;
GRANT SELECT ON TABLE public.specialties TO su_teacher;
GRANT SELECT ON TABLE public.specialties TO su_student;


--
-- Name: SEQUENCE specialties_specialty_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.specialties_specialty_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.specialties_specialty_id_seq TO su_student;


--
-- Name: TABLE student_rating; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.student_rating TO su_reader;
GRANT SELECT ON TABLE public.student_rating TO su_teacher;
GRANT SELECT ON TABLE public.student_rating TO su_student;


--
-- Name: TABLE students; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.students TO su_reader;
GRANT SELECT ON TABLE public.students TO su_teacher;
GRANT SELECT ON TABLE public.students TO su_student;


--
-- Name: SEQUENCE students_student_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.students_student_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.students_student_id_seq TO su_student;


--
-- Name: TABLE study_groups; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.study_groups TO su_reader;
GRANT SELECT ON TABLE public.study_groups TO su_teacher;
GRANT SELECT ON TABLE public.study_groups TO su_student;


--
-- Name: SEQUENCE study_groups_group_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.study_groups_group_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.study_groups_group_id_seq TO su_student;


--
-- Name: TABLE subjects; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.subjects TO su_reader;
GRANT SELECT ON TABLE public.subjects TO su_teacher;
GRANT SELECT ON TABLE public.subjects TO su_student;


--
-- Name: SEQUENCE subjects_subject_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.subjects_subject_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.subjects_subject_id_seq TO su_student;


--
-- Name: TABLE teacher_subjects; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.teacher_subjects TO su_reader;
GRANT SELECT ON TABLE public.teacher_subjects TO su_teacher;


--
-- Name: SEQUENCE teacher_subjects_assignment_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.teacher_subjects_assignment_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.teacher_subjects_assignment_id_seq TO su_student;


--
-- Name: TABLE teachers; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.teachers TO su_reader;
GRANT SELECT ON TABLE public.teachers TO su_teacher;
GRANT SELECT ON TABLE public.teachers TO su_student;


--
-- Name: SEQUENCE teachers_teacher_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.teachers_teacher_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.teachers_teacher_id_seq TO su_student;


--
-- Name: SEQUENCE users_user_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT USAGE ON SEQUENCE public.users_user_id_seq TO su_teacher;
GRANT USAGE ON SEQUENCE public.users_user_id_seq TO su_student;


--
-- Name: TABLE v_attendance_stats; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.v_attendance_stats TO su_reader;
GRANT SELECT ON TABLE public.v_attendance_stats TO su_teacher;


--
-- Name: TABLE v_debts; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.v_debts TO su_reader;
GRANT SELECT ON TABLE public.v_debts TO su_teacher;


--
-- Name: TABLE v_exam_results; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.v_exam_results TO su_reader;
GRANT SELECT ON TABLE public.v_exam_results TO su_teacher;
GRANT SELECT ON TABLE public.v_exam_results TO su_student;


--
-- Name: TABLE v_faculty_performance; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.v_faculty_performance TO su_reader;
GRANT SELECT ON TABLE public.v_faculty_performance TO su_teacher;


--
-- Name: TABLE v_group_subject_performance; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.v_group_subject_performance TO su_reader;
GRANT SELECT ON TABLE public.v_group_subject_performance TO su_teacher;


--
-- Name: TABLE v_low_performers; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.v_low_performers TO su_reader;
GRANT SELECT ON TABLE public.v_low_performers TO su_teacher;


--
-- Name: TABLE v_rating; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.v_rating TO su_reader;
GRANT SELECT ON TABLE public.v_rating TO su_teacher;


--
-- Name: TABLE v_schedule_full; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.v_schedule_full TO su_reader;
GRANT SELECT ON TABLE public.v_schedule_full TO su_teacher;
GRANT SELECT ON TABLE public.v_schedule_full TO su_student;


--
-- Name: TABLE v_student_overview; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.v_student_overview TO su_reader;
GRANT SELECT ON TABLE public.v_student_overview TO su_teacher;
GRANT SELECT ON TABLE public.v_student_overview TO su_student;


--
-- Name: TABLE v_student_subject_perf; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.v_student_subject_perf TO su_reader;
GRANT SELECT ON TABLE public.v_student_subject_perf TO su_teacher;
GRANT SELECT ON TABLE public.v_student_subject_perf TO su_student;


--
-- Name: TABLE v_teacher_workload; Type: ACL; Schema: public; Owner: -
--

GRANT SELECT ON TABLE public.v_teacher_workload TO su_reader;
GRANT SELECT ON TABLE public.v_teacher_workload TO su_teacher;


--
-- PostgreSQL database dump complete
--

\unrestrict GKLY3cmmKqYSbEBembKMJNfGTQeU35Sxvct47IBh6RoyXzGaiLR16fxMd1mq5Xw

