-- =====================================================================
-- SMART UNIVERSITY. Шаг 2: таблицы, ключи, ограничения, индексы.
-- Выполняется владельцем БД (su_admin). Нормализация: 3НФ.
-- =====================================================================
SET client_min_messages = warning;
DROP SCHEMA IF EXISTS public CASCADE;
CREATE SCHEMA public;
REVOKE ALL ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO su_teacher, su_student, su_reader;

-- ---------- 1. Роли приложения и пользователи ----------
CREATE TABLE roles (
  role_id   smallint PRIMARY KEY,
  name      varchar(20) NOT NULL UNIQUE CHECK (name IN ('admin','teacher','student')),
  description text
);

CREATE TABLE users (
  user_id        integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  login          varchar(50)  NOT NULL UNIQUE CHECK (login ~ '^[A-Za-z0-9_.@-]{3,50}$'),
  password_hash  text         NOT NULL,                -- только хеш (werkzeug/scrypt)
  email          varchar(120) NOT NULL UNIQUE CHECK (email LIKE '%_@_%.__%'),
  role_id        smallint     NOT NULL REFERENCES roles(role_id),
  is_approved    boolean      NOT NULL DEFAULT false,  -- активация администратором
  is_blocked     boolean      NOT NULL DEFAULT false,
  failed_logins  smallint     NOT NULL DEFAULT 0,
  reset_token    varchar(64),
  reset_expires  timestamptz,
  created_at     timestamptz  NOT NULL DEFAULT now(),
  last_login_at  timestamptz
);

CREATE TABLE login_history (
  login_id   bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id    integer REFERENCES users(user_id) ON DELETE SET NULL,
  login_name varchar(50) NOT NULL,
  success    boolean NOT NULL,
  ip_address varchar(45),
  created_at timestamptz NOT NULL DEFAULT now()
);

-- ---------- 2. Оргструктура ----------
CREATE TABLE faculties (
  faculty_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  name       varchar(150) NOT NULL UNIQUE,
  dean       varchar(120)
);

CREATE TABLE specialties (
  specialty_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  faculty_id   integer NOT NULL REFERENCES faculties(faculty_id) ON DELETE RESTRICT,
  code         varchar(20)  NOT NULL UNIQUE,
  name         varchar(150) NOT NULL,
  years        smallint NOT NULL DEFAULT 4 CHECK (years BETWEEN 1 AND 7),
  UNIQUE (faculty_id, name)
);

CREATE TABLE study_groups (                -- «Groups» из ТЗ
  group_id       integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  specialty_id   integer NOT NULL REFERENCES specialties(specialty_id) ON DELETE RESTRICT,
  name           varchar(30) NOT NULL UNIQUE,
  admission_year smallint NOT NULL CHECK (admission_year BETWEEN 2000 AND 2100)
);

-- ---------- 3. Люди ----------
CREATE TABLE students (
  student_id     integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id        integer UNIQUE REFERENCES users(user_id) ON DELETE SET NULL,
  full_name      varchar(150) NOT NULL CHECK (length(trim(full_name)) >= 5),
  birth_date     date NOT NULL CHECK (birth_date BETWEEN DATE '1950-01-01' AND DATE '2012-12-31'),
  phone          varchar(25) CHECK (phone ~ '^[0-9+() -]{7,25}$'),
  email          varchar(120) CHECK (email LIKE '%_@_%.__%'),
  student_card_no varchar(20) NOT NULL UNIQUE,
  group_id       integer NOT NULL REFERENCES study_groups(group_id) ON DELETE RESTRICT,
  admission_year smallint NOT NULL CHECK (admission_year BETWEEN 2000 AND 2100),
  status         varchar(20) NOT NULL DEFAULT 'active'
                 CHECK (status IN ('active','academic_leave','expelled','graduated')),
  is_archived    boolean NOT NULL DEFAULT false,
  archived_at    timestamptz
);

CREATE TABLE teachers (
  teacher_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id    integer UNIQUE REFERENCES users(user_id) ON DELETE SET NULL,
  full_name  varchar(150) NOT NULL CHECK (length(trim(full_name)) >= 5),
  faculty_id integer NOT NULL REFERENCES faculties(faculty_id) ON DELETE RESTRICT,
  position   varchar(60) NOT NULL DEFAULT 'Преподаватель',
  phone      varchar(25) CHECK (phone ~ '^[0-9+() -]{7,25}$'),
  email      varchar(120) CHECK (email LIKE '%_@_%.__%')
);

-- ---------- 4. Учебный процесс ----------
CREATE TABLE subjects (
  subject_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  code       varchar(20)  NOT NULL UNIQUE,
  name       varchar(150) NOT NULL UNIQUE,
  credits    smallint NOT NULL CHECK (credits BETWEEN 1 AND 15),
  hours      smallint NOT NULL CHECK (hours BETWEEN 8 AND 400)
);

CREATE TABLE curriculum (                  -- учебный план: дисциплины специальности
  specialty_id integer NOT NULL REFERENCES specialties(specialty_id) ON DELETE CASCADE,
  subject_id   integer NOT NULL REFERENCES subjects(subject_id) ON DELETE RESTRICT,
  semester     smallint NOT NULL CHECK (semester BETWEEN 1 AND 14),
  PRIMARY KEY (specialty_id, subject_id)
);

CREATE TABLE teacher_subjects (            -- назначение: преподаватель × дисциплина × группа
  assignment_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  teacher_id    integer NOT NULL REFERENCES teachers(teacher_id) ON DELETE CASCADE,
  subject_id    integer NOT NULL REFERENCES subjects(subject_id) ON DELETE CASCADE,
  group_id      integer NOT NULL REFERENCES study_groups(group_id) ON DELETE CASCADE,
  UNIQUE (subject_id, group_id)            -- одну дисциплину в группе ведёт один преподаватель
);

CREATE TABLE enrollments (                 -- запись студента на дисциплину
  enrollment_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  student_id    integer NOT NULL REFERENCES students(student_id) ON DELETE CASCADE,
  subject_id    integer NOT NULL REFERENCES subjects(subject_id) ON DELETE RESTRICT,
  status        varchar(15) NOT NULL DEFAULT 'active' CHECK (status IN ('active','completed','dropped')),
  enrolled_at   date NOT NULL DEFAULT current_date,
  UNIQUE (student_id, subject_id)
);

CREATE TABLE classrooms (
  room_id  integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  number   varchar(10) NOT NULL,
  building varchar(30) NOT NULL DEFAULT 'Главный корпус',
  capacity smallint NOT NULL CHECK (capacity BETWEEN 1 AND 500),
  UNIQUE (building, number)
);

CREATE TABLE schedule (
  lesson_id   integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  group_id    integer NOT NULL REFERENCES study_groups(group_id) ON DELETE CASCADE,
  subject_id  integer NOT NULL REFERENCES subjects(subject_id) ON DELETE RESTRICT,
  teacher_id  integer NOT NULL REFERENCES teachers(teacher_id) ON DELETE RESTRICT,
  room_id     integer NOT NULL REFERENCES classrooms(room_id) ON DELETE RESTRICT,
  lesson_date date NOT NULL,
  start_time  time NOT NULL,
  end_time    time NOT NULL,
  lesson_type varchar(15) NOT NULL DEFAULT 'lecture' CHECK (lesson_type IN ('lecture','practice','lab')),
  CHECK (end_time > start_time)
);

-- ---------- 5. Журнал ----------
CREATE TABLE grades (
  grade_id   bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  student_id integer NOT NULL REFERENCES students(student_id) ON DELETE RESTRICT,
  subject_id integer NOT NULL REFERENCES subjects(subject_id) ON DELETE RESTRICT,
  teacher_id integer REFERENCES teachers(teacher_id) ON DELETE SET NULL,
  grade_type varchar(10) NOT NULL DEFAULT 'current' CHECK (grade_type IN ('current','midterm','final')),
  score      numeric(5,2) NOT NULL CHECK (score BETWEEN 0 AND 100),
  grade_date date NOT NULL DEFAULT current_date,
  comment    text
);

CREATE TABLE grade_history (               -- кто, когда и что изменил
  history_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  grade_id   bigint NOT NULL,              -- без FK: история переживает удаление оценки
  student_id integer NOT NULL,
  subject_id integer NOT NULL,
  action     varchar(6) NOT NULL CHECK (action IN ('INSERT','UPDATE','DELETE')),
  old_score  numeric(5,2),
  new_score  numeric(5,2),
  changed_by integer,                      -- users.user_id
  db_user    name NOT NULL DEFAULT current_user,
  changed_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE attendance (
  attendance_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  lesson_id  integer NOT NULL REFERENCES schedule(lesson_id) ON DELETE CASCADE,
  student_id integer NOT NULL REFERENCES students(student_id) ON DELETE CASCADE,
  status     varchar(10) NOT NULL CHECK (status IN ('present','absent','late','excused')),
  comment    text,
  marked_by  integer REFERENCES users(user_id) ON DELETE SET NULL,
  UNIQUE (lesson_id, student_id)
);

-- ---------- 6. Экзамены ----------
CREATE TABLE exams (
  exam_id         integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  subject_id      integer NOT NULL REFERENCES subjects(subject_id) ON DELETE RESTRICT,
  group_id        integer NOT NULL REFERENCES study_groups(group_id) ON DELETE CASCADE,
  created_by      integer REFERENCES teachers(teacher_id) ON DELETE SET NULL,
  title           varchar(150) NOT NULL,
  start_time      timestamptz NOT NULL,          -- с этого момента можно начать
  available_until timestamptz NOT NULL,          -- после этого начать нельзя
  duration_min    smallint NOT NULL CHECK (duration_min BETWEEN 1 AND 300),
  max_attempts    smallint NOT NULL DEFAULT 1 CHECK (max_attempts BETWEEN 1 AND 10),
  pass_percent    smallint NOT NULL DEFAULT 50 CHECK (pass_percent BETWEEN 0 AND 100),
  CHECK (available_until > start_time)
);

CREATE TABLE questions (
  question_id integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  exam_id     integer NOT NULL REFERENCES exams(exam_id) ON DELETE CASCADE,
  text        text NOT NULL,
  points      numeric(5,2) NOT NULL DEFAULT 1 CHECK (points > 0)
);

CREATE TABLE answers (                     -- варианты ответа; правильных может быть несколько
  answer_id   integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  question_id integer NOT NULL REFERENCES questions(question_id) ON DELETE CASCADE,
  text        text NOT NULL,
  is_correct  boolean NOT NULL DEFAULT false
);

CREATE TABLE exam_attempts (
  attempt_id  integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  exam_id     integer NOT NULL REFERENCES exams(exam_id) ON DELETE CASCADE,
  student_id  integer NOT NULL REFERENCES students(student_id) ON DELETE CASCADE,
  started_at  timestamptz NOT NULL DEFAULT now(),
  deadline    timestamptz NOT NULL,
  finished_at timestamptz,
  status      varchar(12) NOT NULL DEFAULT 'in_progress'
              CHECK (status IN ('in_progress','finished','expired')),
  CHECK (deadline > started_at)
);

CREATE TABLE attempt_answers (             -- выбранные студентом варианты
  attempt_id  integer NOT NULL REFERENCES exam_attempts(attempt_id) ON DELETE CASCADE,
  question_id integer NOT NULL REFERENCES questions(question_id) ON DELETE CASCADE,
  answer_id   integer NOT NULL REFERENCES answers(answer_id) ON DELETE CASCADE,
  PRIMARY KEY (attempt_id, question_id, answer_id)
);

CREATE TABLE exam_results (
  attempt_id  integer PRIMARY KEY REFERENCES exam_attempts(attempt_id) ON DELETE CASCADE,
  exam_id     integer NOT NULL REFERENCES exams(exam_id) ON DELETE CASCADE,
  student_id  integer NOT NULL REFERENCES students(student_id) ON DELETE CASCADE,
  points      numeric(7,2) NOT NULL CHECK (points >= 0),
  max_points  numeric(7,2) NOT NULL CHECK (max_points >= 0),
  percent     numeric(5,2) NOT NULL CHECK (percent BETWEEN 0 AND 100),
  passed      boolean NOT NULL,
  created_at  timestamptz NOT NULL DEFAULT now()
);

-- ---------- 7. Сервисные таблицы ----------
CREATE TABLE notifications (
  notification_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id    integer NOT NULL REFERENCES users(user_id) ON DELETE CASCADE,
  sender_id  integer REFERENCES users(user_id) ON DELETE SET NULL,   -- NULL = система
  kind       varchar(20) NOT NULL DEFAULT 'info' CHECK (kind IN ('info','low_gpa','debt','exam')),
  title      varchar(150) NOT NULL,
  body       text NOT NULL,
  is_read    boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE audit_logs (
  audit_id   bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id    integer,                        -- users.user_id (без FK — журнал неизменяем)
  db_user    name NOT NULL DEFAULT current_user,
  table_name varchar(40) NOT NULL,
  operation  varchar(6) NOT NULL CHECK (operation IN ('INSERT','UPDATE','DELETE')),
  record_id  text,
  old_data   jsonb,
  new_data   jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE app_settings (
  key   varchar(40) PRIMARY KEY,
  value text NOT NULL,
  description text
);

CREATE TABLE student_rating (              -- автоматически пересчитывается триггерами
  student_id     integer PRIMARY KEY REFERENCES students(student_id) ON DELETE CASCADE,
  avg_score      numeric(5,2) NOT NULL DEFAULT 0,
  attendance_pct numeric(5,2) NOT NULL DEFAULT 0,
  rating         numeric(5,2) NOT NULL DEFAULT 0,
  updated_at     timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE academic_debts (              -- формируется fn_refresh_debts()
  debt_id    integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  student_id integer NOT NULL REFERENCES students(student_id) ON DELETE CASCADE,
  subject_id integer NOT NULL REFERENCES subjects(subject_id) ON DELETE CASCADE,
  reason     varchar(20) NOT NULL CHECK (reason IN ('low_grade','low_attendance')),
  value      numeric(5,2) NOT NULL,
  detected_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (student_id, subject_id, reason)
);

CREATE TABLE deleted_archive (             -- архив удалённых записей (восстановление)
  archive_id  integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  table_name  varchar(40) NOT NULL,
  record_id   text NOT NULL,
  data        jsonb NOT NULL,
  deleted_by  integer,
  deleted_at  timestamptz NOT NULL DEFAULT now(),
  restored_at timestamptz
);

-- ---------- Индексы (кроме автоматических для PK/UNIQUE) ----------
CREATE INDEX idx_students_group     ON students(group_id);
CREATE INDEX idx_students_name      ON students(lower(full_name) text_pattern_ops);
CREATE INDEX idx_students_status    ON students(status) WHERE NOT is_archived;
CREATE INDEX idx_specialties_fac    ON specialties(faculty_id);
CREATE INDEX idx_groups_specialty   ON study_groups(specialty_id);
CREATE INDEX idx_grades_student_subj ON grades(student_id, subject_id);
CREATE INDEX idx_grades_subject     ON grades(subject_id);
CREATE INDEX idx_grades_date        ON grades(grade_date);
CREATE INDEX idx_attendance_student ON attendance(student_id);
CREATE INDEX idx_schedule_group_date   ON schedule(group_id, lesson_date, start_time);
CREATE INDEX idx_schedule_teacher_date ON schedule(teacher_id, lesson_date, start_time);
CREATE INDEX idx_schedule_room_date    ON schedule(room_id, lesson_date, start_time);
CREATE INDEX idx_enroll_subject     ON enrollments(subject_id);
CREATE INDEX idx_ts_teacher         ON teacher_subjects(teacher_id);
CREATE INDEX idx_attempts_exam_stud ON exam_attempts(exam_id, student_id);
CREATE INDEX idx_attempts_open      ON exam_attempts(deadline) WHERE status = 'in_progress';
CREATE INDEX idx_results_student    ON exam_results(student_id);
CREATE INDEX idx_notif_user_unread  ON notifications(user_id, is_read, created_at DESC);
CREATE INDEX idx_audit_table_time   ON audit_logs(table_name, created_at DESC);
CREATE INDEX idx_audit_user         ON audit_logs(user_id);
CREATE INDEX idx_gradehist_grade    ON grade_history(grade_id);
CREATE INDEX idx_login_hist_user    ON login_history(user_id, created_at DESC);
