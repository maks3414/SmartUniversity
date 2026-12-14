"""Сборка документации SMART UNIVERSITY в Word (docs/Документация_SMART_UNIVERSITY.docx)."""
import os, json, psycopg2, re
from docx import Document
from docx.shared import Pt, Cm, RGBColor
from docx.enum.text import WD_ALIGN_PARAGRAPH
from docx.enum.table import WD_TABLE_ALIGNMENT
from docx.oxml.ns import qn
from docx.oxml import OxmlElement
ROOT = os.path.join(os.path.dirname(__file__), '..'); D = lambda *p: os.path.join(ROOT, 'docs', *p)
cn = psycopg2.connect(host=os.environ.get('PGHOST', 'localhost'), dbname='smart_university', user='su_admin', password='admin_demo_pwd'); c = cn.cursor()
doc = Document()
st = doc.styles['Normal']; st.font.name = 'Calibri'; st.font.size = Pt(11); st.element.rPr.rFonts.set(qn('w:eastAsia'), 'Calibri')
for _n in ('Title', 'Heading 1', 'Heading 2', 'Heading 3', 'Heading 4'):
    try:
        _s = doc.styles[_n]; _s.font.color.rgb = RGBColor(0, 0, 0); _s.font.name = 'Calibri'
        _rf = _s.element.rPr.rFonts
        for _a in ('w:asciiTheme', 'w:hAnsiTheme', 'w:eastAsiaTheme', 'w:cstheme'):
            if _rf.get(qn(_a)) is not None: del _rf.attrib[qn(_a)]
        _rf.set(qn('w:ascii'), 'Calibri'); _rf.set(qn('w:hAnsi'), 'Calibri')
        _bd = _s.element.pPr.find(qn('w:pBdr')) if _s.element.pPr is not None else None
        if _bd is not None: _s.element.pPr.remove(_bd)
    except KeyError: pass
for s in doc.sections: s.left_margin = s.right_margin = Cm(2); s.top_margin = s.bottom_margin = Cm(2)
def shade(cell, color):
    tcPr = cell._tc.get_or_add_tcPr(); sh = OxmlElement('w:shd'); sh.set(qn('w:val'), 'clear'); sh.set(qn('w:fill'), color); tcPr.append(sh)
def H(t, l=1): return doc.add_heading(t, l)
def P(t, bold=False, italic=False, size=None, align=None):
    p = doc.add_paragraph(); r = p.add_run(t); r.bold = bold; r.italic = italic
    if size: r.font.size = Pt(size)
    if align: p.alignment = align
    return p
def B(t, lvl=0):
    p = doc.add_paragraph(style='List Bullet'); 
    if '**' in t:
        parts = t.split('**')
        for i, x in enumerate(parts): r = p.add_run(x); r.bold = i % 2 == 1
    else: p.add_run(t)
    return p
def CODE(t):
    p = doc.add_paragraph(); r = p.add_run(t); r.font.name = 'Consolas'; r.font.size = Pt(8.5); p.paragraph_format.left_indent = Cm(0.5); p.paragraph_format.space_after = Pt(2)
def T(head, rows, widths=None, size=9, hdr='333333'):
    t = doc.add_table(rows=1, cols=len(head)); t.style = 'Table Grid'; t.alignment = WD_TABLE_ALIGNMENT.CENTER
    for i, h in enumerate(head):
        cl = t.rows[0].cells[i]; cl.text = ''; r = cl.paragraphs[0].add_run(h); r.bold = True; r.font.size = Pt(size); r.font.color.rgb = RGBColor(255, 255, 255); shade(cl, hdr)
    for row in rows:
        cells = t.add_row().cells
        for i, v in enumerate(row):
            cells[i].text = ''; r = cells[i].paragraphs[0].add_run(str(v)); r.font.size = Pt(size)
            if v == 'PASS': r.font.color.rgb = RGBColor(0, 128, 0); r.bold = True
            if v == 'FAIL': r.font.color.rgb = RGBColor(200, 0, 0); r.bold = True
    if widths:
        t.autofit = False
        for i, w in enumerate(widths): t.columns[i].width = Cm(w)
        for row in t.rows:
            for i, w in enumerate(widths): row.cells[i].width = Cm(w)
    doc.add_paragraph(); return t
def read(name): return open(D('output', name), encoding='utf-8').read()

# ---------- Титул ----------
doc.add_picture(D('logo_black.png'), width=Cm(10)); doc.paragraphs[-1].alignment = WD_ALIGN_PARAGRAPH.CENTER
for _ in range(2): doc.add_paragraph()
P('ПРОЕКТНАЯ РАБОТА', True, size=14, align=WD_ALIGN_PARAGRAPH.CENTER)
P('SMART UNIVERSITY', True, size=32, align=WD_ALIGN_PARAGRAPH.CENTER)
P('Интеллектуальная информационная система управления университетом', size=16, align=WD_ALIGN_PARAGRAPH.CENTER)
P('Документация: проектирование БД, администрирование, отчет о тестировании, руководства пользователя и администратора', italic=True, align=WD_ALIGN_PARAGRAPH.CENTER)
for _ in range(4): doc.add_paragraph()
P('Дисциплина: «Системы управления базами данных (СУБД)»', align=WD_ALIGN_PARAGRAPH.CENTER)
P('Студент: Рудь Максим   Группа: 9-3-ПО-23', align=WD_ALIGN_PARAGRAPH.CENTER)
P('Технологии: Python 3 / Flask · PostgreSQL 16 · Bootstrap 5', align=WD_ALIGN_PARAGRAPH.CENTER)
P('2026', align=WD_ALIGN_PARAGRAPH.CENTER); doc.add_page_break()

# ---------- 1 ----------
H('1. Общая характеристика проекта')
P('SMART UNIVERSITY - веб-система автоматизации основных процессов университета: учет студентов и преподавателей, учебные группы и дисциплины, расписание, электронный журнал (оценки и посещаемость), онлайн-экзамены с автоматической проверкой, личный кабинет студента, отчеты и аналитика с экспортом в Excel.')
P('Ключевой принцип проекта - вся целостность и безопасность реализованы на уровне СУБД, а не только в приложении:')
for x in ['**Все данные** хранятся в PostgreSQL (29 таблиц, 3НФ); приложение не держит состояния кроме cookie-сессии.',
          '**Правила предметной области** - в БД: триггеры запрещают пересечения расписания, оценки не записанному на дисциплину студенту, правку ответов после окончания времени экзамена.',
          '**Права доступа** - роли СУБД su_admin / su_teacher / su_student / su_reader + политики Row Level Security: преподаватель физически не может изменить оценку вне своих групп и дисциплин, даже если обойдет веб-интерфейс.',
          '**Аудит** - триггеры пишут журнал INSERT/UPDATE/DELETE и историю изменения оценок с указанием пользователя приложения и времени.']: B(x)
H('1.1. Архитектура', 2)
P('Браузер → Flask (маршруты, шаблоны Jinja2/Bootstrap) → PostgreSQL. Приложение подключается как su_admin и для каждого запроса выполняет SET LOCAL ROLE su_teacher или su_student, а также передает в транзакцию идентификаторы пользователя (set_config app.user_id / app.teacher_id / app.student_id). Благодаря этому права и политики RLS применяются к действиям веб-пользователей, а триггеры и представления видят, «кто» действует.')
T(['Компонент', 'Выбор', 'Обоснование'], [['Backend', 'Python 3, Flask 3, psycopg2', 'Рекомендовано ТЗ; тонкий слой над SQL'], ['Frontend', 'HTML, Jinja2, Bootstrap 5, JS (таймер экзамена)', 'Адаптивный интерфейс без сборки'], ['СУБД', 'PostgreSQL 16', 'RLS, security_invoker-представления, процедуры, jsonb-аудит'], ['ER-диаграмма', 'Graphviz (из живой схемы БД) - docs/ER_diagram.png/.svg/.dot', 'Всегда соответствует реальной схеме'], ['Экспорт', 'openpyxl (Excel)', 'Отчеты → .xlsx'], ['Резервное копирование', 'pg_dump / pg_restore', 'Штатные средства PostgreSQL']], [3.5, 6, 7.5])

# ---------- 2 ER ----------
H('2. Проектирование базы данных')
H('2.1. ER-диаграмма', 2)
P('Диаграмма построена автоматически скриптом tools/gen_er.py по системному каталогу PostgreSQL (29 таблиц, 43 внешних ключа). Таблицы сгруппированы по модулям; «PK» - первичный ключ, «FK» - внешний ключ, «?» - допускается NULL. Векторная версия - docs/ER_diagram.svg.')
doc.add_picture(D('ER_diagram.png'), width=Cm(17)); doc.paragraphs[-1].alignment = WD_ALIGN_PARAGRAPH.CENTER
H('2.2. Основные связи', 2)
for x in ['faculties 1-N specialties 1-N study_groups 1-N students - иерархия факультет → специальность → группа → студент.',
          'users 1-1 students / teachers (необязательная связь: у учетной записи есть профиль студента или преподавателя); users N-1 roles.',
          'curriculum (специальность × дисциплина) - учебный план; enrollments (студент × дисциплина) - запись на дисциплину; teacher_subjects (преподаватель × дисциплина × группа) - назначение нагрузки. Это три связи M:N, разрешенные ассоциативными таблицами.',
          'schedule связывает группу, дисциплину, преподавателя и аудиторию; attendance (занятие × студент) - посещаемость.',
          'grades → students, subjects, teachers; grade_history хранит изменения оценок (без FK, чтобы история пережила удаление).',
          'exams 1-N questions 1-N answers; exam_attempts (экзамен × студент) 1-N attempt_answers; exam_results 1-1 exam_attempts.',
          'Сервисные: notifications, audit_logs, login_history, app_settings, student_rating (рейтинг), academic_debts (долги), deleted_archive (архив удаленных записей).']: B(x)
H('2.3. Словарь таблиц', 2)
purp = {'roles': 'Роли приложения (admin, teacher, student)', 'users': 'Учетные записи: логин, хеш пароля, статус активации/блокировки, токен сброса', 'login_history': 'История входов (успешных и неуспешных, IP)', 'faculties': 'Факультеты', 'specialties': 'Специальности факультетов', 'study_groups': 'Учебные группы (в ТЗ - Groups)', 'students': 'Карточки студентов (ФИО, билет, группа, статус, признак архива)', 'teachers': 'Преподаватели', 'subjects': 'Дисциплины (кредиты, часы)', 'curriculum': 'Учебный план специальностей', 'teacher_subjects': 'Назначение преподавателей на дисциплины в группах (TeacherSubjects)', 'enrollments': 'Запись студентов на дисциплины', 'classrooms': 'Аудитории', 'schedule': 'Расписание занятий', 'grades': 'Оценки (0-100)', 'grade_history': 'История изменения оценок: кто, когда, что', 'attendance': 'Посещаемость по занятиям', 'exams': 'Экзамены (окно доступа, длительность, лимит попыток)', 'questions': 'Вопросы экзамена', 'answers': 'Варианты ответа (один или несколько правильных)', 'exam_attempts': 'Попытки прохождения (дедлайн, статус)', 'attempt_answers': 'Выбранные студентом варианты', 'exam_results': 'Итоги попыток (баллы, %, сдан/не сдан) - ExamResults', 'notifications': 'Уведомления студентам', 'audit_logs': 'Журнал действий (jsonb старых/новых значений)', 'app_settings': 'Пороговые значения правил успеваемости', 'student_rating': 'Рейтинг студентов, пересчитывается триггерами', 'academic_debts': 'Список академических задолженностей', 'deleted_archive': 'Архив физически удаленных студентов для восстановления'}
c.execute("SELECT c.relname, count(a.attname) FROM pg_class c JOIN pg_attribute a ON a.attrelid=c.oid AND a.attnum>0 AND NOT a.attisdropped WHERE c.relnamespace='public'::regnamespace AND c.relkind='r' GROUP BY 1 ORDER BY 1")
T(['№', 'Таблица', 'Столбцов', 'Назначение'], [[i + 1, r[0], r[1], purp.get(r[0], '')] for i, r in enumerate(c.fetchall())], [1, 4, 2, 10])
H('2.4. Нормализация (до 3НФ) и принятые решения', 2)
for x in ['**1НФ:** все атрибуты атомарны (ФИО хранится одной строкой как отображаемое имя; телефон/email - по одному значению); у каждой таблицы есть первичный ключ.',
          '**2НФ:** в таблицах с составным ключом (curriculum, enrollments через UNIQUE, teacher_subjects, attempt_answers) неключевые атрибуты зависят от всего ключа (например, semester зависит от пары «специальность + дисциплина»).',
          '**3НФ:** отсутствуют транзитивные зависимости - название факультета не дублируется в студентах (студент → группа → специальность → факультет), название дисциплины хранится только в subjects, преподаватель/аудитория в schedule - только ссылками.',
          '**Намеренная денормализация (обоснована):** student_rating и academic_debts - вычисляемые таблицы-кэши (чтобы рейтинг и долги читались мгновенно); источником истины остаются grades/attendance, пересчет делают триггеры и fn_refresh_debts().',
          '**grade_history и audit_logs без внешних ключей** - журналы должны сохраняться при удалении исходных записей.',
          '**Дополнительные таблицы** сверх минимального списка ТЗ: curriculum, login_history, grade_history, exam_attempts, attempt_answers, app_settings, student_rating, academic_debts, deleted_archive.']: B(x)
H('2.5. Ограничения целостности', 2)
T(['Тип', 'Примеры в схеме'], [
 ['PRIMARY KEY', 'Во всех 29 таблицах (identity-ключи; составные - curriculum, attempt_answers)'],
 ['FOREIGN KEY', '43 связи; ON DELETE RESTRICT для справочников (нельзя удалить группу со студентами), CASCADE для зависимых данных (вопросы экзамена), SET NULL для необязательных (grades.teacher_id)'],
 ['UNIQUE', 'users.login, users.email, students.student_card_no, subjects.code, enrollments(student_id, subject_id), teacher_subjects(subject_id, group_id), attendance(lesson_id, student_id)'],
 ['NOT NULL', 'ФИО, дата рождения, группа, балл оценки, даты экзамена и т.д.'],
 ['CHECK', 'score 0-100; статусы (IN ...); birth_date в разумных пределах; end_time > start_time; available_until > start_time; credits 1-15; regexp для логина, телефона, e-mail'],
 ['Триггеры', 'Правила, не выражаемые CHECK (между таблицами): запись на дисциплину, конфликты расписания, права преподавателя, блокировка ответов']], [3.5, 13.5])

# ---------- 3 объекты ----------
H('3. Объекты БД: представления, функции, процедуры, триггеры, индексы')
H('3.1. Представления (11; требуется ≥5)', 2)
T(['Представление', 'Назначение'], [['v_student_overview', 'Карточка студента с группой, специальностью, факультетом'], ['v_student_subject_perf', 'Средний балл студента по дисциплинам'], ['v_teacher_workload', 'Учебная нагрузка преподавателей (назначения, часы, студенты)'], ['v_schedule_full', 'Расписание в читаемом виде (с названиями)'], ['v_rating', 'Рейтинг студентов с местом (RANK)'], ['v_faculty_performance', 'Успеваемость по факультетам'], ['v_group_subject_performance', 'Успеваемость по группам и дисциплинам'], ['v_low_performers', 'Студенты с низкой успеваемостью (порог из app_settings)'], ['v_attendance_stats', 'Статистика посещаемости по группам'], ['v_exam_results', 'Результаты экзаменов'], ['v_debts', 'Академические задолженности']], [5, 12])
P('Все представления созданы с WITH (security_invoker = true): они выполняются с правами вызывающего, поэтому политики RLS действуют и внутри представлений.', italic=True)
H('3.2. Функции и процедуры (27 функций + 5 процедур; требуется ≥5)', 2)
T(['Объект', 'Что делает'], [
 ['fn_student_avg(student, subject)', 'Средний балл студента (общий или по дисциплине)'], ['fn_attendance_pct(student, subject)', 'Процент посещаемости (опоздание = присутствие, уважительная причина исключается)'],
 ['fn_recalc_rating / fn_recalc_all_ratings', 'Рейтинг = 0.8·средний балл + 0.2·посещаемость; пересчет одного/всех студентов'], ['fn_top_students(n)', 'Топ-N студентов университета (доп. задание 7)'],
 ['fn_refresh_debts()', 'Формирование списка академических задолженностей по правилам (средний балл < порога или посещаемость < порога)'],
 ['fn_start_attempt(exam, student)', 'Начало попытки: проверка группы, окна доступа, лимита попыток; расчет дедлайна'], ['fn_save_answer(attempt, question, answers[])', 'Сохранение ответа; если время вышло - закрывает попытку и возвращает false'],
 ['fn_finish_attempt(attempt)', 'Автопроверка: вопрос засчитан, если множество выбранных вариантов совпало с множеством правильных; запись результата'], ['fn_close_expired_attempts()', 'Закрытие всех просроченных попыток'],
 ['fn_student_place, fn_sender_name, fn_setting, fn_cur_user/teacher/student, fn_group_of', 'Служебные (место в рейтинге, имя отправителя, настройки, контекст сессии)'],
 ['sp_enroll_group(group)', 'Записать всю группу на дисциплины учебного плана'], ['sp_transfer_student(student, group)', 'Перевод студента между группами одной транзакцией (атомарно)'],
 ['sp_archive_student / sp_unarchive_student', 'Мягкое архивирование и возврат студента'], ['sp_restore_deleted_student(archive)', 'Восстановление физически удаленного студента из deleted_archive']], [6.5, 10.5])
H('3.3. Триггеры (15; требуется ≥5)', 2)
T(['Триггер', 'Таблица / момент', 'Назначение'], [
 ['grades_check', 'grades BEFORE I/U', 'Запрет оценки студенту, не записанному на дисциплину; проверка, что преподаватель ведет дисциплину в группе студента (доп. 4)'],
 ['grades_history', 'grades AFTER I/U/D', 'История изменений оценок: кто, когда, старое/новое значение (доп. 3)'],
 ['grades_after', 'grades AFTER I/U/D', 'Автопересчет рейтинга (доп. 2) и уведомление студента при среднем балле ниже порога (доп. 1)'],
 ['attendance_check / attendance_after', 'attendance', 'Студент должен быть в группе занятия; преподаватель отмечает только свои занятия; пересчет рейтинга'],
 ['schedule_conflict', 'schedule BEFORE I/U', 'Запрет пересечений по преподавателю, аудитории и группе (доп. 5)'],
 ['attempt_answers_lock', 'attempt_answers BEFORE I/U/D', 'Запрет изменения ответов после завершения/истечения времени экзамена'],
 ['audit_students/teachers/users/schedule/exams/teacher_subjects', 'AFTER I/U/D', 'Аудит операций с jsonb старых и новых значений, пароли исключены (доп. 8)'],
 ['students_archive', 'students BEFORE DELETE', 'Копия удаляемого студента в deleted_archive (доп. 9)'],
 ['students_autoenroll', 'students AFTER INSERT', 'Автоматическая запись нового студента на дисциплины учебного плана']], [4.5, 4, 8.5])
H('3.4. Индексы', 2)
P('Помимо индексов первичных и уникальных ключей создано 22 дополнительных индекса под частые запросы: grades(student_id, subject_id) - журнал и средние баллы; attendance(student_id); schedule по (группа|преподаватель|аудитория, дата, время) - просмотр расписания и проверка конфликтов; students(lower(full_name) text_pattern_ops) - поиск по ФИО; частичный индекс students(status) WHERE NOT is_archived; частичный индекс exam_attempts(deadline) WHERE status=\'in_progress\' - поиск просроченных попыток; audit_logs(table_name, created_at DESC); notifications(user_id, is_read, created_at DESC) и др. Обоснование - в разделе 5.')

# ---------- 4 безопасность ----------
H('4. Роли СУБД и разграничение доступа (задания 1-4)')
T(['Роль СУБД', 'Назначение', 'Права'], [
 ['su_admin', 'Владелец БД; под ней работает приложение и администратор', 'Все права на объекты БД; не суперпользователь; может SET ROLE в остальные роли'],
 ['su_teacher', 'Преподаватель', 'SELECT по учебным данным; INSERT/UPDATE: grades, attendance, exams, questions, answers, notifications; DELETE только вопросов/ответов своих тестов. НЕТ: DELETE students/grades, любых прав на users и audit_logs, UPDATE students'],
 ['su_student', 'Студент', 'SELECT только своих данных (RLS); колонка answers.is_correct скрыта; прохождение экзамена только через функции fn_start_attempt / fn_save_answer / fn_finish_attempt; UPDATE notifications.is_read'],
 ['su_reader', 'Пользователь чтения (аналитик)', 'SELECT по таблицам и представлениям; НЕТ доступа к users (хеши паролей); любая запись запрещена']], [3, 4, 10])
H('4.1. Row Level Security (27 политик)', 2)
for x in ['**grades:** преподаватель видит и изменяет оценки только по парам (дисциплина, группа) из teacher_subjects с его teacher_id; студент - только свои; reader - чтение.',
          '**attendance:** преподаватель - только занятия, где он ведет; студент - только свою посещаемость.',
          '**students:** преподаватель видит студентов только своих групп; студент - только себя.',
          '**exam_results, exam_attempts, notifications, enrollments, academic_debts, grade_history** - аналогично.',
          'Владелец (su_admin) обходит RLS, поэтому администратор видит все. Контекст пользователя передается через set_config(\'app.teacher_id\', ..., true) - только на время транзакции.']: B(x)
H('4.2. Демонстрация (результат выполнения sql/08_permissions_demo.sql)', 2)
CODE(read('08_permissions_demo.txt').replace('\r', '')[:6000])
H('4.3. Безопасность веб-приложения', 2)
for x in ['Пароли - только хеш (Werkzeug scrypt, соль в хеше); минимум 8 символов.', 'Автоблокировка учетной записи после 5 неудачных входов; разблокировка администратором.',
          'Регистрация создает неактивную запись (is_approved=false) - вход только после активации администратором.', 'Восстановление пароля по одноразовому токену со сроком 30 минут (в демо ссылка выводится на экран вместо e-mail).',
          'CSRF-токен во всех POST-формах; параметризованные SQL-запросы (защита от SQL-инъекций); экранирование Jinja2 (защита от XSS); HttpOnly/SameSite cookie.', 'История входов (login_history) и журнал действий (audit_logs) доступны администратору.']: B(x)

# ---------- 5 администрирование ----------
H('5. Администрирование СУБД (задания 5-12)')
H('5.1. Резервное копирование (задание 5)', 2)
P('Скрипт tools/backup.sh создает две копии: custom-формат pg_dump -Fc (сжатая, для pg_restore, поддерживает выборочное восстановление) и текстовый SQL. Хранятся 14 последних копий; архив проверяется pg_restore --list. Для регулярного запуска: cron 0 3 * * * /путь/tools/backup.sh.')
CODE(read('09_backup.txt'))
H('5.2. Восстановление и проверка данных (задание 6)', 2)
P('Сценарий: проверочное восстановление в отдельную БД со сверкой числа строк → имитация аварии (TRUNCATE оценок и посещаемости) → восстановление рабочей БД из копии tools/restore.sh. После восстановления сохраняются данные, триггеры, представления и RLS-политики (проверено повторным запуском 64 автотестов).')
CODE(read('10_restore.txt'))
H('5.3. Журналирование (задание 7)', 2)
for x in ['audit_logs - INSERT/UPDATE/DELETE students, teachers, users, schedule, exams, teacher_subjects: пользователь приложения, роль БД, таблица, операция, jsonb старых/новых значений.', 'grade_history - каждое создание/изменение/удаление оценки.', 'login_history - все попытки входа.', 'Администратор просматривает журналы в разделе «Админ» веб-интерфейса.']: B(x)
H('5.4. Целостность данных и транзакции (задания 11, 12)', 2)
P('Скрипт sql/07_integrity_and_transactions.sql: 9 попыток нарушить ограничения (UNIQUE, FK, CHECK, NOT NULL, RESTRICT, триггер) - каждая отклонена СУБД; транзакции COMMIT, ROLLBACK, откат при ошибке в середине транзакции, атомарность процедуры sp_transfer_student.')
CODE(read('07_integrity_and_transactions.txt')[:5500])
H('5.5. Оптимизация запросов, EXPLAIN, производительность (задания 8-10, доп. 10)', 2)
P('Нагрузочная копия БД (smart_university_load) заполнена скриптом sql/09_loadtest_data.sql: 6 072 студента, 30 360 записей на дисциплины, 121 428 оценок, 134 380 отметок посещаемости, 50 000 записей аудита (в основных таблицах > 5000 строк). Скрипт tools/perf_test.py для каждого частого запроса выполняет EXPLAIN (ANALYZE, BUFFERS) без индекса и с индексом (лучшее из 5 запусков).')
CODE(read('11_loadtest_data.txt')[-420:])
res = read('12_explain_results.md').split('###')[0].strip().split('\n')
rows = [[x.strip() for x in l.strip('|').split('|')] for l in res[2:]]
T(['№', 'Запрос', 'Без индекса, мс', 'План до', 'С индексом, мс', 'План после', 'Ускорение'], rows, [1, 4.3, 1.9, 3, 1.9, 3.3, 1.6], size=8)
ex = read('12_explain_results.md')
m = re.search(r'### Q3.*?ДО.*?```\n(.*?)```.*?ПОСЛЕ.*?```\n(.*?)```', ex, re.S)
P('Пример плана выполнения (Q3 - посещаемость студента, 134 тыс. строк):', bold=True)
P('До (индекса нет):', italic=True); CODE(m.group(1).strip()); P('После (CREATE INDEX idx_attendance_student ON attendance(student_id)):', italic=True); CODE(m.group(2).strip())
P('Выводы:', bold=True)
for x in ['Q1-Q4: переход Seq Scan → Index/Bitmap Scan дает ускорение в десятки-сотни раз; без индекса время растет линейно с размером таблицы, с индексом - почти постоянно.',
          'Q1 «до»: даже без индекса на (student_id, subject_id) планировщик использовал bitmap-сканирование по idx_grades_subject, поэтому выигрыш составного индекса (×110) - это сужение выборки по обоим столбцам сразу.',
          'Q5 и Q6: выигрыш мал (×2.8 и ×1.2) - таблица расписания (720 строк) и сам запрос дешевые; в Q6 доминирует сканирование student_rating. Эти индексы нужны для масштабирования и проверки конфликтов расписания, а не для данного объема; это честная оценка, а не «подогнанный» результат.',
          'Каждый индекс замедляет запись и занимает место, поэтому созданы только индексы под реальные запросы приложения (фильтры, соединения, сортировки).']: B(x)
P('Нагрузочное тестирование pgbench (10 параллельных клиентов, 10 секунд, 3 запроса в транзакции: средний балл студента, посещаемость, рейтинг группы):', bold=True)
pb = read('13_pgbench.md').strip().split('\n'); T([x.strip() for x in pb[0].strip('|').split('|')], [[x.strip() for x in l.strip('|').split('|')] for l in pb[2:]], [9, 3, 5])
P('Индексы повысили пропускную способность примерно в 10 раз (с ≈200 до ≈2000 транзакций/с) и снизили среднюю задержку с ≈51 мс до ≈5 мс.')

# ---------- 6 доп. задания ----------
H('6. Выполнение дополнительных заданий повышенной сложности')
T(['№', 'Задание', 'Реализация'], [
 ['1', 'Уведомление при низком среднем балле', 'Триггер grades_after → notifications (kind=low_gpa), порог в app_settings; не чаще раза в сутки'],
 ['2', 'Рейтинг с автопересчетом', 'student_rating + fn_recalc_rating, вызывается триггерами grades_after/attendance_after; v_rating (RANK)'],
 ['3', 'История изменения оценок', 'grade_history + триггер grades_history; страница «история» у каждой оценки'],
 ['4', 'Запрет оценки без записи на дисциплину', 'Триггер grades_check (тест C05)'],
 ['5', 'Конфликты расписания', 'Триггер schedule_conflict: преподаватель / аудитория / группа (тесты D01-D04)'],
 ['6', 'Академические задолженности', 'fn_refresh_debts() по правилам из app_settings; страница отчета; пересчет при смене правил (тест H03-H04)'],
 ['7', 'Топ-10 студентов', 'fn_top_students(10), отчет «Рейтинг: топ-10» (тест H02)'],
 ['8', 'Аудит INSERT/UPDATE/DELETE', 'Триггеры trg_audit на 6 таблицах (тест G01-G03)'],
 ['9', 'Архивирование и восстановление записей', 'is_archived + sp_archive_student; удаление → deleted_archive → sp_restore_deleted_student (тесты F06-F09)'],
 ['10', 'Нагрузочное тестирование ≥ 5000 записей', 'Раздел 5.5: 121 тыс. оценок, 134 тыс. отметок, pgbench']], [1, 5.5, 10.5])

# ---------- 7 тестирование ----------
H('7. Отчет о тестировании')
res = json.load(open(os.path.join(ROOT, 'tests', 'results.json'), encoding='utf-8'))
p = sum(1 for r in res if r[3] == 'PASS')
P('Автотесты tests/test_system.py (Flask test client + прямые SQL-запросы под ролями СУБД) выполняются на временной копии БД. Итог: %d из %d тестов пройдены.' % (p, len(res)), bold=True)
T(['ID', 'Проверка', 'Ожидаемый результат', 'Итог'], [[r[0], r[1], r[2], r[3]] for r in res], [1.2, 7, 7, 1.5], size=8)
H('7.1. Найденные и исправленные дефекты', 2)
T(['№', 'Дефект (как проявился)', 'Причина', 'Исправление'], [
 ['1', 'У студента после входа - «permission denied for view v_student_overview»', 'Представления security_invoker требуют отдельного GRANT SELECT для роли', 'Добавлены GRANT на представления в 05_security.sql'],
 ['2', 'Страницы «Студенты» и «Расписание» падали: invalid input syntax for type integer: ""', 'Условие (%s=\'\' OR col=%s::int) - PostgreSQL приводит константу \'\' к int до проверки OR', 'Заменено на nullif(%s,\'\')::int IS NULL OR col = nullif(%s,\'\')::int'],
 ['3', 'У преподавателя - ошибка при открытии «Экзамены»', 'Нет EXECUTE на fn_close_expired_attempts для su_teacher', 'Добавлен GRANT EXECUTE'],
 ['4', 'Место студента в рейтинге всегда равно 1', 'RANK() считался поверх строк, оставшихся после RLS (студент видит только себя)', 'Функция fn_student_place (SECURITY DEFINER) возвращает только число'],
 ['5', 'У студента не открывались уведомления (permission denied for table users)', 'Запрос присоединял users для имени отправителя; студенту доступ к users закрыт намеренно', 'Функция fn_sender_name (SECURITY DEFINER) возвращает только имя'],
 ['6', 'Студент мог читать чужие записи enrollments / academic_debts напрямую в БД', 'Не было RLS на этих таблицах', 'Включена RLS и политики для student/teacher/reader'],
 ['7', 'Демо «оценка 1000» давало overflow, а не CHECK', 'numeric(5,2) < 1000', 'Демонстрационное значение заменено на 101']], [0.8, 5.5, 5.5, 5.2], size=8.5)

# ---------- 8 руководства ----------
H('8. Руководство администратора и установка')
H('8.1. Требования и запуск', 2)
for x in ['PostgreSQL 15+ (проверено на 16), Python 3.10+.', 'Создайте БД, роли, схему и тестовые данные: PGHOST=localhost SU_SUPER=postgres ./setup_db.sh', 'Установите зависимости: pip install -r requirements.txt', 'Запустите приложение: PGHOST=localhost python app/app.py → http://127.0.0.1:5000', 'Параметры подключения - переменные окружения: PGHOST, PGPORT, SU_DB, SU_DB_USER, SU_DB_PASSWORD, SU_SECRET (секрет сессии, в production обязательно сменить).']: B(x)
P('Скрипты SQL выполняются по порядку: 01_roles_and_db → 02_schema → 03_functions_triggers → 04_views → 05_security → 06_seed_data. Файлы 07-09 - демонстрации и нагрузочные данные (запускать на копии БД).')
H('8.2. Тестовые учетные записи (демо-пароли, не реальные)', 2)
T(['Роль', 'Логин', 'Пароль'], [['Администратор', 'admin', 'Admin#2026'], ['Преподаватель', 'teacher01 ... teacher14', 'Teacher#2026'], ['Студент', 'student001 ... student072', 'Student#2026'], ['Ожидает активации', 'newuser', 'Student#2026'], ['Заблокирован', 'blocked_demo', 'Student#2026']], [5, 6, 6])
P('Роли СУБД (демо-пароли в 01_roles_and_db.sql - сменить перед эксплуатацией): su_admin / admin_demo_pwd, su_teacher / teacher_demo_pwd, su_student / student_demo_pwd, su_reader / reader_demo_pwd.')
H('8.3. Типовые задачи администратора', 2)
for x in ['**Активировать заявку:** Админ → Пользователи → «Активировать».', '**Заблокировать / разблокировать / сбросить пароль** (временный Temp#12345) - там же.', '**Назначить нагрузку:** Преподаватели → карточка → «Назначить» (дисциплина + группа). Без назначения преподаватель не увидит группу в журнале.', '**Изменить правила успеваемости:** Админ → Правила успеваемости (порог уведомления, минимальный балл и посещаемость для задолженности) - долги пересчитываются сразу.', '**Журналы:** Админ → История входов / Журнал действий (фильтр по таблице).', '**Восстановить удаленного студента:** Админ → Архив удаленных → «Восстановить».', '**Резервная копия:** ./tools/backup.sh; восстановление: ./tools/restore.sh backup/файл.dump [база].', '**Обновить рейтинг и долги вручную:** SELECT fn_recalc_all_ratings(); SELECT fn_refresh_debts();']: B(x)
H('9. Руководство пользователя')
H('9.1. Студент', 2)
for x in ['Вход по логину/паролю. Если учетной записи нет - «Регистрация», затем дождитесь активации.', '**Кабинет:** личные данные и группа, средний балл, посещаемость, место в рейтинге, успеваемость по дисциплинам, академические задолженности (красным), ближайшие занятия, уведомления.', '**Расписание, Оценки, Посещаемость** - соответствующие разделы меню.', '**Экзамены:** «Начать» запускает попытку и таймер. Выберите один или несколько вариантов ответа, «Сохранить ответы» - промежуточное сохранение, «Завершить экзамен» - итог. По истечении времени попытка закрывается автоматически, ответы не принимаются. «Мои результаты» - история попыток.', '**Уведомления** - сообщения преподавателей, администрации и автоматические (низкий средний балл).']: B(x)
H('9.2. Преподаватель', 2)
for x in ['**Журнал:** на главной выберите пару «группа - дисциплина» → таблица студентов. Справа от студента введите балл и тип оценки → «+». Нажмите на балл, чтобы изменить (кто и когда менял - в «истории»).', '**Посещаемость:** «Мои занятия» → «Отметить» (присутствовал / опоздал / отсутствовал / уважительная + комментарий). Средний балл и % посещаемости считаются автоматически.', '**Экзамены:** «Создать экзамен» (окно доступа, длительность, число попыток, проходной %), затем добавление вопросов с 2-6 вариантами; отметьте один или несколько верных. «Результаты» - итоги студентов.', '**Отчеты** (с экспортом в Excel) и **Уведомления** группе. Преподаватель видит только свои группы и дисциплины; попытка выйти за пределы блокируется СУБД.']: B(x)
H('9.3. Администратор', 2)
for x in ['**Студенты:** поиск по ФИО/номеру билета, фильтры по факультету, специальности, группе, статусу; добавление, редактирование, архив, удаление (с копией в архиве удаленных).', '**Преподаватели, факультеты, специальности, группы, дисциплины, аудитории, учебные планы.**', '**Расписание:** просмотр по группе/преподавателю/аудитории; добавление занятия - при конфликте система показывает причину (преподаватель, аудитория или группа заняты).', '**Отчеты:** списки студентов, рейтинг и топ-10, низкая успеваемость, посещаемость, успеваемость по факультетам и группам/дисциплинам, результаты экзаменов, нагрузка преподавателей, задолженности; кнопка «Excel».']: B(x)

# ---------- 9 чеклист ----------
H('10. Контрольный список перед сдачей')
T(['Пункт', 'Статус', 'Где'], [
 ['ER-диаграмма и описание связей', 'Да', 'docs/ER_diagram.png/.svg, раздел 2'], ['≥ 20 связанных таблиц', 'Да 29', 'sql/02_schema.sql'], ['PK, FK, ограничения', 'Да', 'раздел 2.5'],
 ['Тестовые данные (≥50 студентов, ≥10 преподавателей, ≥5 факультетов, ≥5 групп, ≥10 дисциплин)', 'Да 72 / 14 / 6 / 12 / 14', 'sql/06_seed_data.sql'], ['Авторизация и роли', 'Да', 'app/app.py, тесты A, B'], ['Основные функциональные модули', 'Да', 'разделы 4.1-4.9 ТЗ'],
 ['≥ 5 VIEW / функций / триггеров', 'Да 11 / 32 / 15', 'sql/03, 04'], ['Индексы и транзакции', 'Да 68 индексов (22 доп.)', 'раздел 5.4-5.5'], ['Права пользователей СУБД', 'Да', 'раздел 4'], ['Резервная копия и проверка восстановления', 'Да', 'backup/, раздел 5.1-5.2'],
 ['SQL-скрипты и исходный код', 'Да', 'sql/, app/'], ['Документация и презентация', 'Да', 'этот документ, SMART_UNIVERSITY_презентация.pptx'], ['Дополнительные задания 1-10', 'Да все 10', 'раздел 6']], [8, 3.5, 5.5])
H('Приложение. Структура проекта', 1)
CODE('''smart_university/
├── setup_db.sh              установка БД одной командой
├── requirements.txt
├── app/                     Flask-приложение (app.py + templates/)
├── sql/                     01 роли и БД · 02 таблицы · 03 функции/триггеры · 04 views · 05 права и RLS
│                            06 тестовые данные · 07 целостность/транзакции · 08 права (демо) · 09 нагрузочные данные
├── tools/                   backup.sh · restore.sh · gen_seed.py · gen_er.py · perf_test.py · build_docs.py
├── tests/                   test_system.py (64 автотеста) + results.json
├── backup/                  резервные копии (.dump, .sql)
└── docs/                    ER-диаграмма, документация, результаты запусков (docs/output)''')
doc.save(D('Документация_SMART_UNIVERSITY.docx')); print('saved')
