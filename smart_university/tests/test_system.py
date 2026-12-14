"""Автотесты SMART UNIVERSITY. Запуск: python tests/test_system.py
Создает временную БД su_test из smart_university (шаблон), прогоняет сценарии и пишет docs/test_report.md."""
import os, sys, re, datetime as dt, subprocess
os.environ['SU_DB'] = 'su_test'
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, os.path.join(HERE, '..', 'app'))
import psycopg2, psycopg2.extras
HOST = os.environ.get('PGHOST', 'localhost')
adm = psycopg2.connect(host=HOST, dbname='postgres', user=os.environ.get('SU_SUPER', 'postgres')); adm.autocommit = True
c = adm.cursor(); c.execute("DROP DATABASE IF EXISTS su_test")
c.execute("CREATE DATABASE su_test TEMPLATE smart_university OWNER su_admin")
import app as A
A.app.config['TESTING'] = True
RES = []
def rec(tid, desc, expected, ok, detail=''):
    RES.append((tid, desc, expected, 'PASS' if ok else 'FAIL', detail)); print(('PASS' if ok else 'FAIL'), tid, desc, detail[:100])
def dbq(sql, p=None, user='su_admin', role=None):
    cn = psycopg2.connect(host=HOST, dbname='su_test', user='su_admin', cursor_factory=psycopg2.extras.RealDictCursor); cn.autocommit = True
    cur = cn.cursor()
    if role: cur.execute('SET ROLE ' + role)
    cur.execute(sql, p)
    try: r = cur.fetchall()
    except psycopg2.ProgrammingError: r = None
    cn.close(); return r
def client(login=None, pw=None):
    cl = A.app.test_client()
    if login:
        cl.get('/login'); 
        with cl.session_transaction() as s: s['csrf'] = 'tok'
        cl.post('/login', data={'login': login, 'password': pw, '_csrf': 'tok'})
        with cl.session_transaction() as s: s['csrf'] = 'tok'
    else:
        with cl.session_transaction() as s: s['csrf'] = 'tok'
    return cl
def post(cl, url, **d): d['_csrf'] = 'tok'; return cl.post(url, data=d, follow_redirects=True)
def flashes(resp): return re.sub(r'<[^>]+>', ' ', resp.get_data(as_text=True))
def sees(resp, text): return text in flashes(resp)
admin = client('admin', 'Admin#2026'); t1 = client('teacher01', 'Teacher#2026'); s1 = client('student001', 'Student#2026')

# ---------------- Авторизация
r = admin.get('/'); rec('A01', 'Вход администратора по логину и паролю', '200, панель администратора', r.status_code == 200 and (sees(r, 'Панель') and sees(r, 'администратора')))
bad = client(); r = post(bad, '/login', login='admin', password='wrong'); rec('A02', 'Вход с неверным паролем', 'Отказ, сообщение об ошибке', sees(r, 'Неверный логин'))
r = post(client(), '/login', login='newuser', password='Student#2026'); rec('A03', 'Вход неактивированного пользователя', 'Отказ: ожидает активации', sees(r, 'не активирована'))
r = post(client(), '/login', login='blocked_demo', password='Student#2026'); rec('A04', 'Вход заблокированного пользователя', 'Отказ: заблокирована', sees(r, 'заблокирована'))
cl = client(); post(cl, '/register', login='locktest', email='lock@smart.edu', password='Password#1', role='student')
rec('A05', 'Регистрация нового пользователя', 'Запись создана, is_approved=false', dbq("SELECT is_approved FROM users WHERE login='locktest'")[0]['is_approved'] is False)
uid = dbq("SELECT user_id FROM users WHERE login='locktest'")[0]['user_id']; post(admin, '/admin/users/%d/approve' % uid)
rec('A06', 'Активация учетной записи администратором', 'is_approved=true', dbq("SELECT is_approved FROM users WHERE user_id=%s", (uid,))[0]['is_approved'])
for _ in range(5): post(client(), '/login', login='locktest', password='bad')
rec('A07', 'Автоблокировка после 5 неудачных входов', 'is_blocked=true', dbq("SELECT is_blocked FROM users WHERE user_id=%s", (uid,))[0]['is_blocked'])
post(admin, '/admin/users/%d/unblock' % uid); r = post(client(), '/login', login='locktest', password='Password#1')
rec('A08', 'Разблокировка администратором и повторный вход', 'Вход успешен', sees(r, 'locktest'))
cl = client(); post(cl, '/forgot', email='lock@smart.edu'); tok = dbq("SELECT reset_token FROM users WHERE user_id=%s", (uid,))[0]['reset_token']
post(cl, '/reset/' + tok, password='NewPass#2026'); r = post(client(), '/login', login='locktest', password='NewPass#2026')
rec('A09', 'Восстановление пароля по токену', 'Вход с новым паролем', sees(r, 'locktest'))
h = dbq("SELECT password_hash FROM users WHERE login='admin'")[0]['password_hash']; rec('A10', 'Пароли хранятся только в виде хеша', 'Хеш scrypt/pbkdf2, не открытый текст', h.startswith(('scrypt:', 'pbkdf2:')) and 'Admin#2026' not in h, h[:20] + '...')
r = client().post('/login', data={'login': 'admin', 'password': 'Admin#2026'}); rec('A11', 'POST без CSRF-токена', 'HTTP 400', r.status_code == 400)
rec('A12', 'История входов фиксируется', 'Есть успешные и неуспешные записи', dbq("SELECT count(*) FILTER (WHERE success) s, count(*) FILTER (WHERE NOT success) f FROM login_history")[0]['f'] >= 6)

# ---------------- Разграничение доступа (веб)
rec('B01', 'Анонимный пользователь → /students', 'Редирект на /login', client().get('/students').status_code == 302)
rec('B02', 'Студент открывает список студентов', 'HTTP 403', s1.get('/students').status_code == 403)
rec('B03', 'Преподаватель открывает /admin/users', 'HTTP 403', t1.get('/admin/users').status_code == 403)
rec('B04', 'Студент открывает отчеты', 'HTTP 403', s1.get('/reports').status_code == 403)
pages = {'admin': ['/', '/students', '/students?q=Иванов', '/students/1', '/teachers', '/teachers/1', '/ref/faculties', '/ref/specialties', '/ref/groups', '/ref/subjects', '/ref/classrooms', '/curriculum', '/schedule', '/exams', '/exams/1', '/exams/1/results', '/reports', '/admin/users', '/admin/logins', '/admin/audit', '/admin/deleted', '/admin/settings', '/notify', '/schedule/new', '/students/new', '/teachers/new', '/exams/new', '/journal/1/1'] + ['/reports/' + k for k in A.REPORTS],
         'teacher': ['/', '/my/lessons', '/students', '/schedule', '/exams', '/exams/new', '/reports', '/notify', '/teachers', '/reports/top', '/reports/workload'],
         'student': ['/', '/schedule', '/my/grades', '/my/attendance', '/exams', '/my/exams', '/notifications']}
bad_pages = []
for role, cl_ in (('admin', admin), ('teacher', t1), ('student', s1)):
    for p in pages[role]:
        code = cl_.get(p).status_code
        if code != 200: bad_pages.append((role, p, code))
rec('B05', 'Все страницы модулей доступны своей роли (%d URL)' % sum(len(v) for v in pages.values()), 'HTTP 200', not bad_pages, str(bad_pages))

# ---------------- Журнал и права
tch = dbq("SELECT t.teacher_id, ts.subject_id, ts.group_id FROM teachers t JOIN teacher_subjects ts USING(teacher_id) WHERE t.user_id=(SELECT user_id FROM users WHERE login='teacher01') LIMIT 1")[0]
own_st = dbq("SELECT student_id FROM students WHERE group_id=%s AND NOT is_archived LIMIT 1", (tch['group_id'],))[0]['student_id']
other = dbq("SELECT s.student_id, ts.subject_id FROM students s JOIN teacher_subjects ts ON ts.group_id=s.group_id WHERE ts.teacher_id<>%s AND NOT EXISTS (SELECT 1 FROM teacher_subjects x WHERE x.teacher_id=%s AND x.group_id=s.group_id) LIMIT 1", (tch['teacher_id'], tch['teacher_id']))[0]
n0 = dbq("SELECT count(*) n FROM grades")[0]['n']
r = post(t1, '/grades/add', student_id=own_st, subject_id=tch['subject_id'], grade_type='current', score='88'); rec('C01', 'Преподаватель ставит оценку в своей дисциплине/группе', 'Оценка добавлена', sees(r, 'Оценка сохранена') and dbq("SELECT count(*) n FROM grades")[0]['n'] == n0 + 1)
r = post(t1, '/grades/add', student_id=other['student_id'], subject_id=other['subject_id'], grade_type='current', score='99'); rec('C02', 'Преподаватель ставит оценку чужому студенту/дисциплине', 'Отказ (RLS), запись не создана', dbq("SELECT count(*) n FROM grades")[0]['n'] == n0 + 1, flashes(r).strip()[-110:])
gid = dbq("SELECT max(grade_id) m FROM grades")[0]['m']; post(t1, '/grades/%d/edit' % gid, score='91', comment='пересдача')
hist = dbq("SELECT h.*, u.login FROM grade_history h LEFT JOIN users u ON u.user_id=h.changed_by WHERE grade_id=%s ORDER BY history_id", (gid,))
rec('C03', 'История изменения оценки: кто, когда, что', '2 записи (INSERT 88, UPDATE 88→91), автор teacher01', len(hist) == 2 and hist[1]['old_score'] == 88 and hist[1]['new_score'] == 91 and hist[1]['login'] == 'teacher01', str([(x['action'], x['old_score'], x['new_score'], x['login']) for x in hist]))
foreign_gid = dbq("SELECT g.grade_id FROM grades g JOIN students s USING(student_id) WHERE (g.subject_id, s.group_id) NOT IN (SELECT subject_id, group_id FROM teacher_subjects WHERE teacher_id=%s) LIMIT 1", (tch['teacher_id'],))[0]['grade_id']
before = dbq("SELECT score FROM grades WHERE grade_id=%s", (foreign_gid,))[0]['score']; post(t1, '/grades/%d/edit' % foreign_gid, score='1')
rec('C04', 'Преподаватель правит чужую оценку', 'Строка не изменена (RLS)', dbq("SELECT score FROM grades WHERE grade_id=%s", (foreign_gid,))[0]['score'] == before)
# запись на дисциплину
st_x = dbq("SELECT s.student_id, (SELECT subject_id FROM subjects WHERE subject_id NOT IN (SELECT subject_id FROM enrollments e WHERE e.student_id=s.student_id) LIMIT 1) sub FROM students s LIMIT 1")[0]
try: dbq("INSERT INTO grades(student_id, subject_id, score) VALUES (%s,%s,70)", (st_x['student_id'], st_x['sub'])); ok, m = False, ''
except psycopg2.Error as e: ok, m = 'не записан' in e.diag.message_primary, e.diag.message_primary
rec('C05', 'Оценка студенту, не записанному на дисциплину (даже админом)', 'Триггер запрещает', ok, m)
for who, role in (('teacher', 'su_teacher'),):
    try: dbq("DELETE FROM students WHERE student_id=1", role=role); ok, m = False, ''
    except psycopg2.Error as e: ok, m = 'permission denied' in e.diag.message_primary, e.diag.message_primary
    rec('C06', 'Роль СУБД su_teacher: DELETE FROM students', 'permission denied', ok, m)
try: dbq("UPDATE students SET full_name='X' WHERE student_id=1", role='su_teacher'); ok, m = False, ''
except psycopg2.Error as e: ok, m = 'permission denied' in e.diag.message_primary, e.diag.message_primary
rec('C07', 'Роль su_teacher: UPDATE students', 'permission denied', ok, m)
try: dbq("SELECT password_hash FROM users", role='su_reader'); ok, m = False, ''
except psycopg2.Error as e: ok, m = 'permission denied' in e.diag.message_primary, e.diag.message_primary
rec('C08', 'Роль su_reader читает users (хеши паролей)', 'permission denied', ok, m)
try: dbq("INSERT INTO faculties(name) VALUES ('Z')", role='su_reader'); ok, m = False, ''
except psycopg2.Error as e: ok, m = 'permission denied' in e.diag.message_primary, e.diag.message_primary
rec('C09', 'Роль su_reader: INSERT', 'permission denied', ok, m)
rec('C10', 'Роль su_reader: SELECT по данным', 'Данные читаются', dbq("SELECT count(*) n FROM students", role='su_reader')[0]['n'] > 0)
# низкий балл -> уведомление
sv = dbq("SELECT s.student_id, s.user_id, ts.subject_id, ts.teacher_id FROM students s JOIN teacher_subjects ts USING(group_id) WHERE s.user_id IS NOT NULL AND s.student_id NOT IN (SELECT student_id FROM notifications n JOIN students x USING(user_id) WHERE kind='low_gpa') LIMIT 1")[0]
dbq("DELETE FROM notifications WHERE kind='low_gpa'"); dbq("INSERT INTO grades(student_id, subject_id, score, grade_type) SELECT %s, %s, 0, 'current' FROM generate_series(1,40)", (sv['student_id'], sv['subject_id']))
rec('C11', 'Автоуведомление студенту при среднем балле ниже порога', 'Уведомление kind=low_gpa создано', dbq("SELECT count(*) n FROM notifications WHERE user_id=%s AND kind='low_gpa'", (sv['user_id'],))[0]['n'] == 1)
rr = dbq("SELECT * FROM v_rating WHERE student_id=%s", (sv['student_id'],))[0]; rec('C12', 'Рейтинг пересчитывается автоматически триггером', 'avg_score студента упал ниже 50', rr['avg_score'] < 50, 'avg=%s место=%s' % (rr['avg_score'], rr['place']))

# ---------------- Расписание
les = dbq("SELECT * FROM schedule WHERE lesson_date > current_date LIMIT 1")[0]
other_g = dbq("SELECT group_id FROM study_groups WHERE group_id<>%s LIMIT 1", (les['group_id'],))[0]['group_id']
other_t = dbq("SELECT teacher_id FROM teachers WHERE teacher_id<>%s LIMIT 1", (les['teacher_id'],))[0]['teacher_id']
other_r = dbq("SELECT room_id FROM classrooms WHERE room_id<>%s LIMIT 1", (les['room_id'],))[0]['room_id']
def add_lesson(g_, t_, r_): return post(admin, '/schedule/new', group_id=g_, subject_id=les['subject_id'], teacher_id=t_, room_id=r_, lesson_date=str(les['lesson_date']), start_time=str(les['start_time']), end_time=str(les['end_time']), lesson_type='lecture')
free_g = dbq("SELECT group_id FROM study_groups g WHERE NOT EXISTS (SELECT 1 FROM schedule l WHERE l.group_id=g.group_id AND l.lesson_date=%s AND l.start_time < %s AND %s < l.end_time) LIMIT 1", (les['lesson_date'], les['end_time'], les['start_time']))
r = add_lesson(free_g[0]['group_id'] if free_g else other_g, les['teacher_id'], 0 + dbq("SELECT room_id FROM classrooms c WHERE NOT EXISTS (SELECT 1 FROM schedule l WHERE l.room_id=c.room_id AND l.lesson_date=%s AND l.start_time < %s AND %s < l.end_time) LIMIT 1", (les['lesson_date'], les['end_time'], les['start_time']))[0]['room_id'])
rec('D01', 'Назначение преподавателя на два занятия одновременно', 'Отказ: преподаватель занят', sees(r, 'преподаватель уже занят'), flashes(r).strip()[-90:])
r = add_lesson(free_g[0]['group_id'] if free_g else other_g, other_t, les['room_id']); rec('D02', 'Бронирование занятой аудитории', 'Отказ: аудитория занята', sees(r, 'аудитория уже занята') or sees(r, 'преподаватель уже занят'), flashes(r).strip()[-90:])
r = add_lesson(les['group_id'], other_t, other_r); rec('D03', 'Два занятия у одной группы одновременно', 'Отказ: у группы уже есть занятие', sees(r, 'у группы уже есть') or sees(r, 'занят'), flashes(r).strip()[-90:])
ok_t = dbq("SELECT t.teacher_id FROM teachers t WHERE NOT EXISTS (SELECT 1 FROM schedule l WHERE l.teacher_id=t.teacher_id AND l.lesson_date=%s AND l.start_time < %s AND %s < l.end_time) LIMIT 1", (les['lesson_date'], dt.time(23, 59), dt.time(23, 0)))[0]['teacher_id']
r = post(admin, '/schedule/new', group_id=les['group_id'], subject_id=les['subject_id'], teacher_id=ok_t, room_id=les['room_id'], lesson_date=str(les['lesson_date']), start_time='23:00', end_time='23:59', lesson_type='lecture')
rec('D04', 'Занятие без пересечений', 'Добавлено', sees(r, 'Занятие добавлено'))
# посещаемость
lid = dbq("SELECT lesson_id FROM schedule WHERE teacher_id=%s AND lesson_date<=current_date LIMIT 1", (tch['teacher_id'],))[0]['lesson_id']
sts = dbq("SELECT s.student_id FROM students s JOIN schedule l ON l.group_id=s.group_id WHERE l.lesson_id=%s AND NOT s.is_archived", (lid,))
post(t1, '/attendance/%d' % lid, **{'st%d' % sts[0]['student_id']: 'absent', 'c%d' % sts[0]['student_id']: 'болел'})
rec('D05', 'Преподаватель отмечает посещаемость своего занятия', 'Статус absent сохранен', dbq("SELECT status FROM attendance WHERE lesson_id=%s AND student_id=%s", (lid, sts[0]['student_id']))[0]['status'] == 'absent')
foreign_l = dbq("SELECT lesson_id FROM schedule WHERE teacher_id<>%s LIMIT 1", (tch['teacher_id'],))[0]['lesson_id']
rec('D06', 'Посещаемость на чужом занятии', 'HTTP 403', t1.get('/attendance/%d' % foreign_l).status_code == 403)

# ---------------- Экзамены
dbq("UPDATE exams SET start_time=now()-interval '1 day', available_until=now()+interval '30 days'")
ex_ = dbq("SELECT e.exam_id, e.group_id FROM exams e WHERE exam_id=1")[0]
stu = dbq("SELECT s.student_id, u.login FROM students s JOIN users u USING(user_id) WHERE s.group_id=%s ORDER BY 1 LIMIT 3", (ex_['group_id'],))
sc = client(stu[0]['login'], 'Student#2026'); r = post(sc, '/exams/1/start'); m = re.search(r'/attempt/(\d+)', r.request.path); aid = int(m.group(1)) if m else None
rec('E01', 'Студент начинает экзамен своей группы', 'Создана попытка in_progress', aid is not None and dbq("SELECT status FROM exam_attempts WHERE attempt_id=%s", (aid,))[0]['status'] == 'in_progress')
qs = dbq("SELECT q.question_id, array_agg(a.answer_id) FILTER (WHERE a.is_correct) good FROM questions q JOIN answers a USING(question_id) WHERE exam_id=1 GROUP BY q.question_id ORDER BY 1")
form_ = {'q%d' % q_['question_id']: q_['good'] for q_ in qs}; form_['finish'] = '1'
form_['q%d' % qs[0]['question_id']] = [dbq("SELECT answer_id FROM answers WHERE question_id=%s AND NOT is_correct LIMIT 1", (qs[0]['question_id'],))[0]['answer_id']]   # 1 ошибка
form_['_csrf'] = 'tok'; sc.post('/attempt/%d' % aid, data=form_, follow_redirects=True)
res = dbq("SELECT * FROM exam_results WHERE attempt_id=%s", (aid,))[0]
rec('E02', 'Автопроверка теста (4 из 5 верно, в т.ч. вопрос с 2 правильными ответами)', '80%, экзамен сдан', float(res['percent']) == 80.0 and res['passed'], 'percent=%s' % res['percent'])
r = sc.get('/attempt/%d' % aid, follow_redirects=True); rec('E03', 'Просмотр завершенной попытки', 'Показан результат, форма ответов закрыта', sees(r, 'Экзамен сдан'))
try: dbq("INSERT INTO attempt_answers VALUES (%s,%s,%s)", (aid, qs[0]['question_id'], qs[0]['good'][0])); ok, m = False, ''
except psycopg2.Error as e: ok, m = 'запрещено' in e.diag.message_primary, e.diag.message_primary
rec('E04', 'Изменение ответов в завершенной попытке (прямой SQL)', 'Триггер запрещает', ok, m)
r = post(sc, '/exams/1/start'); a2 = int(re.search(r'/attempt/(\d+)', r.request.path).group(1)); dbq('SELECT fn_finish_attempt(%s)', (a2,)); r = post(sc, '/exams/1/start')
rec('E05', 'Лимит попыток (max_attempts=2)', 'Третья попытка отклонена', sees(r, 'Лимит попыток') or sees(r, 'исчерпан'), flashes(r).strip()[-80:])
# таймаут
sc2 = client(stu[1]['login'], 'Student#2026'); r = post(sc2, '/exams/1/start'); aid2 = int(re.search(r'/attempt/(\d+)', r.request.path).group(1))
sc2.post('/attempt/%d' % aid2, data={'_csrf': 'tok', 'q%d' % qs[0]['question_id']: qs[0]['good'], 'save': '1'})
dbq("UPDATE exam_attempts SET started_at=now()-interval '40 minutes', deadline=now()-interval '20 minutes' WHERE attempt_id=%s", (aid2,))
r = sc2.post('/attempt/%d' % aid2, data={'_csrf': 'tok', 'q%d' % qs[1]['question_id']: qs[1]['good'], 'finish': '1'}, follow_redirects=True)
rr = dbq("SELECT a.status, (SELECT count(*) FROM attempt_answers x WHERE x.attempt_id=a.attempt_id) n FROM exam_attempts a WHERE attempt_id=%s", (aid2,))[0]
rec('E06', 'Ответ после окончания времени экзамена', 'Попытка закрыта (expired), новый ответ не сохранен (в БД 2 выбора: только до дедлайна)', rr['status'] == 'expired' and rr['n'] == len(qs[0]['good']), str(dict(rr)))
dbq("UPDATE exam_attempts SET status='in_progress', deadline=now()-interval '1 minute' WHERE attempt_id=%s", (aid2,)); dbq("DELETE FROM exam_results WHERE attempt_id=%s", (aid2,))
sc2.get('/exams'); rec('E07', 'Автозакрытие просроченных попыток при обращении к модулю', 'Статус expired + результат записан', dbq("SELECT status FROM exam_attempts WHERE attempt_id=%s", (aid2,))[0]['status'] == 'expired' and dbq("SELECT count(*) n FROM exam_results WHERE attempt_id=%s", (aid2,))[0]['n'] == 1)
try: dbq("SELECT is_correct FROM answers", role='su_student'); ok, m = False, ''
except psycopg2.Error as e: ok, m = 'permission denied' in e.diag.message_primary, e.diag.message_primary
rec('E08', 'Студент читает правильные ответы (answers.is_correct)', 'permission denied', ok, m)
other_group_stud = dbq("SELECT u.login FROM students s JOIN users u USING(user_id) WHERE s.group_id<>%s LIMIT 1", (ex_['group_id'],))[0]['login']
r = post(client(other_group_stud, 'Student#2026'), '/exams/1/start'); rec('E09', 'Студент другой группы начинает чужой экзамен', 'Отказ', sees(r, 'не назначен'), flashes(r).strip()[-80:])
# создание экзамена преподавателем
sg = dbq("SELECT subject_id, group_id FROM teacher_subjects WHERE teacher_id=%s LIMIT 1", (tch['teacher_id'],))[0]
r = post(t1, '/exams/new', title='Тест автотеста', sg='%s-%s' % (sg['subject_id'], sg['group_id']), start_time='2026-12-14T09:00', available_until='2026-12-30T09:00', duration_min=15, max_attempts=1, pass_percent=60)
nid = dbq("SELECT max(exam_id) m FROM exams")[0]['m']; post(t1, '/exams/%d' % nid, text='2+2?', points='1', a1='4', c1='on', a2='5', a3='3', a4='22')
rec('E10', 'Преподаватель создает экзамен и вопрос с вариантами', 'Экзамен + 1 вопрос + 4 варианта (1 верный)', dbq("SELECT count(*) n FROM answers a JOIN questions q USING(question_id) WHERE q.exam_id=%s", (nid,))[0]['n'] == 4)

# ---------------- Студенты: CRUD, архив, удаление/восстановление
grp = dbq("SELECT group_id FROM study_groups LIMIT 1")[0]['group_id']
r = post(admin, '/students/new', full_name='Тестов Тест Тестович', birth_date='2004-05-05', phone='+77011112233', email='t@t.kz', student_card_no='SU99TEST', group_id=grp, admission_year=2024, status='active')
newid = dbq("SELECT student_id FROM students WHERE student_card_no='SU99TEST'")[0]['student_id']
rec('F01', 'Добавление студента + автозапись на дисциплины учебного плана', '5 записей enrollments', dbq("SELECT count(*) n FROM enrollments WHERE student_id=%s", (newid,))[0]['n'] == 5)
r = post(admin, '/students/new', full_name='Дубликат Билета', birth_date='2004-05-05', student_card_no='SU99TEST', group_id=grp, admission_year=2024, status='active')
rec('F02', 'Дублирование номера студенческого билета (UNIQUE)', 'Отказ', dbq("SELECT count(*) n FROM students WHERE student_card_no='SU99TEST'")[0]['n'] == 1)
r = post(admin, '/students/new', full_name='Будущий Студент', birth_date='2030-01-01', student_card_no='SU99BAD', group_id=grp, admission_year=2024, status='active')
rec('F03', 'Дата рождения в будущем (CHECK)', 'Отказ', dbq("SELECT count(*) n FROM students WHERE student_card_no='SU99BAD'")[0]['n'] == 0)
r = admin.get('/students?q=SU99TEST'); rec('F04', 'Поиск по номеру студенческого билета', 'Найден 1 студент', sees(r, 'Тестов Тест'))
r = admin.get('/students?q=тестов'); rec('F05', 'Поиск по ФИО (без учета регистра)', 'Найден', sees(r, 'Тестов Тест'))
post(admin, '/students/%d/archive' % newid); rec('F06', 'Архивирование студента', 'is_archived=true, не виден в основном списке', dbq("SELECT is_archived FROM students WHERE student_id=%s", (newid,))[0]['is_archived'] and not sees(admin.get('/students?q=SU99TEST'), 'Тестов Тест'))
post(admin, '/students/%d/archive' % newid); rec('F07', 'Разархивирование', 'is_archived=false', not dbq("SELECT is_archived FROM students WHERE student_id=%s", (newid,))[0]['is_archived'])
post(admin, '/students/%d/delete' % newid)
rec('F08', 'Удаление студента: копия попадает в архив удаленных', 'Студента нет в students, есть в deleted_archive', dbq("SELECT count(*) n FROM students WHERE student_id=%s", (newid,))[0]['n'] == 0 and dbq("SELECT count(*) n FROM deleted_archive WHERE record_id=%s", (str(newid),))[0]['n'] == 1)
aid_ = dbq("SELECT archive_id FROM deleted_archive WHERE record_id=%s", (str(newid),))[0]['archive_id']; post(admin, '/admin/deleted/%d/restore' % aid_)
rec('F09', 'Восстановление удаленного студента из архива', 'Студент снова в students', dbq("SELECT count(*) n FROM students WHERE student_id=%s AND student_card_no='SU99TEST'", (newid,))[0]['n'] == 1)
r = post(admin, '/students/1/delete'); rec('F10', 'Удаление студента, у которого есть оценки (FK RESTRICT)', 'Отказ, студент остался', dbq("SELECT count(*) n FROM students WHERE student_id=1")[0]['n'] == 1, flashes(r).strip()[-100:])
aud = dbq("SELECT operation, count(*) n FROM audit_logs WHERE table_name='students' GROUP BY 1"); ops = {x['operation'] for x in aud}
rec('G01', 'Аудит INSERT/UPDATE/DELETE таблицы students', 'В audit_logs есть все 3 операции', ops == {'INSERT', 'UPDATE', 'DELETE'}, str(ops))
rec('G02', 'В аудите пароли не сохраняются', 'password_hash отсутствует в old/new_data', dbq("SELECT count(*) n FROM audit_logs WHERE table_name='users' AND (new_data ? 'password_hash' OR old_data ? 'password_hash')")[0]['n'] == 0)
rec('G03', 'Аудит содержит автора действия (user_id веб-пользователя)', 'user_id заполнен', dbq("SELECT count(*) n FROM audit_logs WHERE table_name='students' AND user_id IS NOT NULL")[0]['n'] > 0)
# отчеты
r = admin.get('/reports/top?export=xlsx'); rec('H01', 'Экспорт отчета в Excel', 'HTTP 200, файл .xlsx (zip)', r.status_code == 200 and r.data[:2] == b'PK')
top = dbq("SELECT * FROM fn_top_students(10)"); rec('H02', 'Топ-10 студентов университета', '10 строк по убыванию рейтинга', len(top) == 10 and all(top[i]['rating'] >= top[i + 1]['rating'] for i in range(9)))
n = dbq("SELECT fn_refresh_debts() n")[0]['n']; rec('H03', 'Формирование академических задолженностей по правилам', 'Список сформирован (>0)', n > 0, 'долгов: %d' % n)
post(admin, '/admin/settings', low_gpa_threshold='60', debt_min_score='60', debt_min_attendance='60'); n2 = dbq("SELECT count(*) n FROM academic_debts")[0]['n']
rec('H04', 'Смена правил успеваемости пересчитывает задолженности', 'Число долгов выросло при повышении порога', n2 > n, '%d → %d' % (n, n2))
# транзакции
try:
    cn = psycopg2.connect(host=HOST, dbname='su_test', user='su_admin'); cu = cn.cursor(); cu.execute("INSERT INTO faculties(name) VALUES ('Временный')"); cu.execute("SELECT count(*) FROM faculties WHERE name='Временный'"); inside = cu.fetchone()[0]; cn.rollback()
    cu.execute("SELECT count(*) FROM faculties WHERE name='Временный'"); after = cu.fetchone()[0]; cn.close()
except Exception as e: inside, after = -1, -1
rec('I01', 'Транзакция: ROLLBACK отменяет вставку', 'Внутри 1, после отката 0', (inside, after) == (1, 0))
try:
    dbq("CALL sp_transfer_student(1, 9999)"); ok = False
except psycopg2.Error as e: ok = 'не существует' in e.diag.message_primary
g_before = dbq("SELECT group_id FROM students WHERE student_id=1")[0]['group_id']
rec('I02', 'Процедура перевода: неверная группа → ошибка, данные не изменены', 'Исключение, группа студента прежняя', ok and dbq("SELECT group_id FROM students WHERE student_id=1")[0]['group_id'] == g_before)

p = sum(1 for x in RES if x[3] == 'PASS'); print('\nИТОГО: %d/%d' % (p, len(RES)))
import json; json.dump(RES, open(os.path.join(HERE, 'results.json'), 'w'), ensure_ascii=False, indent=1)
adm.close()
sys.exit(0 if p == len(RES) else 1)
