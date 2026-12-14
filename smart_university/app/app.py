"""SMART UNIVERSITY - веб-интерфейс (Flask) поверх PostgreSQL.
Вся бизнес-логика целостности - в БД (ограничения, триггеры, RLS, функции).
Приложение подключается как su_admin и на время запроса выполняет SET LOCAL ROLE
su_teacher / su_student, поэтому права БД применяются и к веб-пользователям."""
import os, io, secrets, datetime as dt
import psycopg2, psycopg2.extras
from flask import (Flask, g, request, session, redirect, url_for, render_template, flash, abort, send_file)
from markupsafe import Markup, escape
from werkzeug.security import generate_password_hash, check_password_hash
from functools import wraps

app = Flask(__name__)
app.secret_key = os.environ.get('SU_SECRET', 'dev-secret-change-me')
app.config.update(SESSION_COOKIE_HTTPONLY=True, SESSION_COOKIE_SAMESITE='Lax',
                  SESSION_COOKIE_SECURE=os.environ.get('SESSION_COOKIE_SECURE') == '1')
DSN = dict(host=os.environ.get('PGHOST', 'localhost'), port=os.environ.get('PGPORT', 5432),
           dbname=os.environ.get('SU_DB', 'smart_university'), user=os.environ.get('SU_DB_USER', 'su_admin'),
           password=os.environ.get('SU_DB_PASSWORD', 'admin_demo_pwd'))
DB_ROLE = {'teacher': 'su_teacher', 'student': 'su_student'}
STATUS_RU = {'active': 'Обучается', 'academic_leave': 'Академ. отпуск', 'expelled': 'Отчислен', 'graduated': 'Выпускник',
             'present': 'Присутствовал', 'absent': 'Отсутствовал', 'late': 'Опоздал', 'excused': 'Уважительная'}

# ------------------------------------------------------------------ БД
def conn():
    if 'conn' not in g:
        c = psycopg2.connect(cursor_factory=psycopg2.extras.RealDictCursor, **DSN)
        cur = c.cursor()
        u = g.get('user')
        if u:
            if u['role'] in DB_ROLE:
                cur.execute('SET LOCAL ROLE ' + DB_ROLE[u['role']])
            cur.execute("SELECT set_config('app.user_id', %s, true), set_config('app.teacher_id', %s, true), "
                        "set_config('app.student_id', %s, true)",
                        (str(u['user_id']), str(u.get('teacher_id') or ''), str(u.get('student_id') or '')))
        g.conn = c
    return g.conn

def q(sql, p=None):
    cur = conn().cursor(); cur.execute(sql, p); return cur.fetchall()
def q1(sql, p=None):
    r = q(sql, p); return r[0] if r else None
def ex(sql, p=None):
    cur = conn().cursor(); cur.execute(sql, p); return cur

@app.teardown_request
def _close(exc):
    c = g.pop('conn', None)
    if c is not None:
        try:
            (c.rollback if (exc or g.get('failed')) else c.commit)()
        finally:
            c.close()

@app.errorhandler(psycopg2.Error)
def db_error(e):
    g.failed = True
    msg = getattr(getattr(e, 'diag', None), 'message_primary', None) or str(e)
    if 'row-level security' in msg:
        msg = 'Доступ запрещен политикой безопасности БД (нет прав на эти данные).'
    elif 'permission denied' in msg:
        msg = 'Недостаточно прав на уровне СУБД: ' + msg
    flash(msg, 'danger')
    return redirect(request.referrer or url_for('index'))

# ------------------------------------------------------------------ Аутентификация
@app.before_request
def load_user():
    g.user = None
    if request.method == 'POST':
        if not secrets.compare_digest(request.form.get('_csrf', ''), session.get('csrf', 'x')):
            abort(400, 'Неверный CSRF-токен')
    uid = session.get('uid')
    if uid:
        c = psycopg2.connect(cursor_factory=psycopg2.extras.RealDictCursor, **DSN)
        cur = c.cursor()
        cur.execute("""SELECT u.user_id, u.login, r.name AS role, u.is_blocked, u.is_approved,
                       (SELECT teacher_id FROM teachers WHERE user_id = u.user_id) AS teacher_id,
                       (SELECT student_id FROM students WHERE user_id = u.user_id) AS student_id
                       FROM users u JOIN roles r USING (role_id) WHERE u.user_id = %s""", (uid,))
        row = cur.fetchone(); c.close()
        if row and row['is_approved'] and not row['is_blocked']:
            g.user = row
        else:
            session.clear()

@app.context_processor
def inject():
    unread = 0
    if g.get('user') and g.user['role'] == 'student':
        r = q1("SELECT count(*) AS n FROM notifications WHERE user_id = %s AND NOT is_read", (g.user['user_id'],))
        unread = r['n']
    return dict(me=g.get('user'), csrf=lambda: Markup('<input type="hidden" name="_csrf" value="%s">' % csrf_value()),
                unread=unread, STATUS_RU=STATUS_RU, now=dt.datetime.now())

def csrf_value():
    if 'csrf' not in session: session['csrf'] = secrets.token_hex(16)
    return session['csrf']

def login_required(*roles):
    def deco(f):
        @wraps(f)
        def w(*a, **k):
            if not g.user: return redirect(url_for('login', next=request.path))
            if roles and g.user['role'] not in roles: abort(403)
            return f(*a, **k)
        return w
    return deco

def link(text, href, cls=''):
    return Markup('<a class="%s" href="%s">%s</a>') % (cls, href, text)
def post_btn(action, label, cls='btn-outline-secondary', confirm=None, **hidden):
    h = ''.join('<input type="hidden" name="%s" value="%s">' % (escape(k), escape(v)) for k, v in hidden.items())
    c = ' onsubmit="return confirm(\'%s\')"' % escape(confirm) if confirm else ''
    return Markup('<form method="post" action="%s" class="d-inline"%s><input type="hidden" name="_csrf" value="%s">%s'
                  '<button class="btn btn-sm %s">%s</button></form>') % (action, Markup(c), csrf_value(), Markup(h), cls, label)

def table(title, cols, rows, **kw):
    return render_template('table.html', title=title, cols=cols, rows=rows, **kw)
def form(title, fields, submit='Сохранить', back=None, extra=None):
    return render_template('form.html', title=title, fields=fields, submit=submit, back=back, extra=extra)
def auth(title, fields, submit, eyebrow, h1, gold, lead, sub, section='Защищенный раздел', links=(), demo=False):
    return render_template('auth_form.html', title=title, fields=fields, submit=submit, eyebrow=eyebrow, h1=h1, gold=gold, lead=lead,
                           sub=sub, section=section, links=links, demo=demo)
def F(name, label, type='text', options=None, value='', required=True, **kw):
    return dict(name=name, label=label, type=type, options=options, value=value if value is not None else '', required=required, **kw)
def val(name, cast=None):
    v = request.form.get(name, '').strip()
    if v == '': return None
    return cast(v) if cast else v

@app.route('/login', methods=['GET', 'POST'])
def login():
    if request.method == 'POST':
        name, pw, ip = request.form['login'].strip(), request.form['password'], request.remote_addr
        c = psycopg2.connect(cursor_factory=psycopg2.extras.RealDictCursor, **DSN); cur = c.cursor()
        cur.execute("SELECT * FROM users WHERE login = %s", (name,)); u = cur.fetchone(); ok = False; err = 'Неверный логин или пароль'
        if u:
            if u['is_blocked']: err = 'Учетная запись заблокирована администратором'
            elif not u['is_approved']: err = 'Учетная запись еще не активирована администратором'
            elif check_password_hash(u['password_hash'], pw): ok = True
            else:
                cur.execute("UPDATE users SET failed_logins = failed_logins + 1, is_blocked = (failed_logins + 1 >= 5) WHERE user_id = %s", (u['user_id'],))
        cur.execute("INSERT INTO login_history(user_id, login_name, success, ip_address) VALUES (%s,%s,%s,%s)",
                    (u['user_id'] if u else None, name, ok, ip))
        if ok:
            cur.execute("UPDATE users SET failed_logins = 0, last_login_at = now() WHERE user_id = %s", (u['user_id'],))
        c.commit(); c.close()
        if ok:
            session.clear(); session['uid'] = u['user_id']; csrf_value()
            return redirect(request.args.get('next') or url_for('index'))
        flash(err, 'danger')
    return auth('Вход в систему', [F('login', 'Логин', placeholder='Ваш логин', autofocus=True), F('password', 'Пароль', 'password', placeholder='Ваш пароль')], 'Войти',
                'Личный кабинет', 'Добро пожаловать в', 'SmartUniversity', 'Расписание, оценки, экзамены и отчеты университета доступны после входа.',
                'Введите логин и пароль, выданные администратором.', links=[('/register', 'Нет аккаунта? Регистрация'), ('/forgot', 'Забыли пароль?'), ('/', '← На главную')], demo=True)

@app.route('/logout')
def logout():
    session.clear(); return redirect(url_for('login'))

@app.route('/register', methods=['GET', 'POST'])
def register():
    if request.method == 'POST':
        f = request.form
        if len(f['password']) < 8: flash('Пароль - не короче 8 символов', 'danger')
        elif f['password'] != f.get('password2', f['password']): flash('Пароли не совпадают', 'danger')
        elif f['role'] not in ('student', 'teacher'): abort(400)
        else:
            c = psycopg2.connect(cursor_factory=psycopg2.extras.RealDictCursor, **DSN); cur = c.cursor()
            try:
                cur.execute("INSERT INTO users(login,password_hash,email,role_id,is_approved) VALUES (%s,%s,%s,(SELECT role_id FROM roles WHERE name=%s),false)",
                            (f['login'].strip(), generate_password_hash(f['password']), f['email'].strip(), f['role']))
                c.commit(); flash('Заявка отправлена. Дождитесь активации администратором.', 'success'); return redirect(url_for('login'))
            except psycopg2.Error as e:
                c.rollback(); flash('Не удалось зарегистрироваться: ' + (e.diag.message_primary or 'ошибка') + ' (логин/почта заняты или некорректны)', 'danger')
            finally: c.close()
    return auth('Регистрация', [F('login', 'Логин (латиница и цифры)', placeholder='например, ivanov23', autofocus=True), F('email', 'Email', 'email', placeholder='name@example.com'),
                F('password', 'Пароль (не короче 8 символов)', 'password', placeholder='Придумайте пароль'), F('password2', 'Повторите пароль', 'password', placeholder='Повторите пароль'),
                F('role', 'Роль', 'select', [('student', 'Студент'), ('teacher', 'Преподаватель')])], 'Отправить заявку',
                'Новый пользователь', 'Присоединяйтесь к', 'SmartUniversity', 'После отправки заявки администратор проверит данные и активирует вашу учетную запись.',
                'Создайте учетную запись и дождитесь активации администратором.', 'Регистрация', links=[('/login', 'Уже есть аккаунт? Войти'), ('/', '← На главную')])

@app.route('/forgot', methods=['GET', 'POST'])
def forgot():
    if request.method == 'POST':
        c = psycopg2.connect(cursor_factory=psycopg2.extras.RealDictCursor, **DSN); cur = c.cursor()
        tok = secrets.token_urlsafe(24)
        cur.execute("UPDATE users SET reset_token=%s, reset_expires=now()+interval '30 minutes' WHERE email=%s RETURNING user_id", (tok, request.form['email'].strip()))
        found = cur.fetchone(); c.commit(); c.close()
        # В production ссылка отправляется письмом. Для демонстрации выводим ее на экран.
        if found: flash(Markup('Ссылка для сброса (демо-режим, вместо e-mail): <a href="%s">%s</a>') % (url_for('reset', token=tok), url_for('reset', token=tok)), 'info')
        else: flash('Если такой e-mail существует, ссылка будет отправлена.', 'info')
    return auth('Восстановление пароля', [F('email', 'Email', 'email', placeholder='name@example.com', autofocus=True)], 'Получить ссылку', 'Доступ к аккаунту', 'Восстановим', 'доступ',
                'Укажите e-mail учетной записи, и мы подготовим ссылку для создания нового пароля.', 'Ссылка действует 30 минут.', 'Восстановление', links=[('/login', '← Вернуться ко входу')])

@app.route('/reset/<token>', methods=['GET', 'POST'])
def reset(token):
    c = psycopg2.connect(cursor_factory=psycopg2.extras.RealDictCursor, **DSN); cur = c.cursor()
    cur.execute("SELECT user_id FROM users WHERE reset_token=%s AND reset_expires > now()", (token,)); u = cur.fetchone()
    if not u: c.close(); flash('Ссылка недействительна или устарела', 'danger'); return redirect(url_for('login'))
    if request.method == 'POST':
        if len(request.form['password']) < 8: flash('Пароль - не короче 8 символов', 'danger')
        else:
            cur.execute("UPDATE users SET password_hash=%s, reset_token=NULL, reset_expires=NULL, failed_logins=0 WHERE user_id=%s",
                        (generate_password_hash(request.form['password']), u['user_id'])); c.commit(); c.close()
            flash('Пароль изменен', 'success'); return redirect(url_for('login'))
    c.close()
    return auth('Новый пароль', [F('password', 'Новый пароль', 'password', placeholder='Не короче 8 символов')], 'Сменить пароль', 'Доступ к аккаунту', 'Создайте новый', 'пароль',
                'Придумайте надежный пароль, который вы нигде больше не используете.', 'Пароль хранится только в виде хеша.', 'Новый пароль', links=[('/login', '← Вернуться ко входу')])

@app.route('/password', methods=['GET', 'POST'])
@login_required()
def change_password():
    if request.method == 'POST':
        row = q1("SELECT password_hash FROM users WHERE user_id=%s", (g.user['user_id'],)) if g.user['role'] == 'admin' else None
        c = psycopg2.connect(cursor_factory=psycopg2.extras.RealDictCursor, **DSN); cur = c.cursor()
        cur.execute("SELECT password_hash FROM users WHERE user_id=%s", (g.user['user_id'],)); h = cur.fetchone()['password_hash']
        if not check_password_hash(h, request.form['old']): flash('Текущий пароль неверен', 'danger')
        elif len(request.form['new']) < 8: flash('Новый пароль - не короче 8 символов', 'danger')
        else:
            cur.execute("UPDATE users SET password_hash=%s WHERE user_id=%s", (generate_password_hash(request.form['new']), g.user['user_id']))
            c.commit(); flash('Пароль изменен', 'success')
        c.close()
    return form('Смена пароля', [F('old', 'Текущий пароль', 'password'), F('new', 'Новый пароль', 'password')], 'Сменить')

# ------------------------------------------------------------------ Главная
@app.route('/features')
def pub_features(): return render_template('features.html', title='Возможности')
@app.route('/roles')
def pub_roles(): return render_template('roles.html', title='Роли')
@app.route('/about')
def pub_about(): return render_template('about.html', title='О системе')
@app.route('/contacts')
def pub_contacts(): return render_template('contacts.html', title='Контакты')

@app.route('/')
def index():
    if not g.user: return render_template('landing.html')
    r = g.user['role']
    if r == 'student': return student_home()
    if r == 'teacher': return teacher_home()
    st = q1("""SELECT (SELECT count(*) FROM students WHERE NOT is_archived) students, (SELECT count(*) FROM teachers) teachers,
               (SELECT count(*) FROM study_groups) groups, (SELECT count(*) FROM subjects) subjects,
               (SELECT count(*) FROM users WHERE NOT is_approved) pending, (SELECT count(*) FROM academic_debts) debts,
               (SELECT round(avg(score),1) FROM grades) avg_score""")
    return render_template('admin_home.html', st=st)

def student_home():
    sid = g.user['student_id']
    me = q1("SELECT * FROM v_student_overview WHERE student_id=%s", (sid,))
    if not me: return render_template('empty.html', msg='Профиль студента не привязан к учетной записи.')
    rating = q1("SELECT fn_student_place(%s) AS place", (sid,))
    perf = q("SELECT p.*, fn_attendance_pct(p.student_id, p.subject_id) AS att FROM v_student_subject_perf p WHERE student_id=%s ORDER BY subject", (sid,))
    debts = q("SELECT sub.name subject, d.reason, d.value FROM academic_debts d JOIN subjects sub USING(subject_id) WHERE student_id=%s", (sid,))
    notes = q("SELECT * FROM notifications WHERE user_id=%s ORDER BY created_at DESC LIMIT 5", (g.user['user_id'],))
    nxt = q("SELECT * FROM v_schedule_full WHERE group_id=%s AND lesson_date >= current_date ORDER BY lesson_date, start_time LIMIT 6", (me['group_id'],))
    return render_template('student_home.html', st=me, rating=rating, perf=perf, debts=debts, notes=notes, nxt=nxt,
                           avg=q1("SELECT fn_student_avg(%s) a, fn_attendance_pct(%s) p", (sid, sid)))

def teacher_home():
    tid = g.user['teacher_id']
    t = q1("SELECT * FROM v_teacher_workload WHERE teacher_id=%s", (tid,))
    asg = q("""SELECT ts.subject_id, ts.group_id, sub.name subject, gr.name grp, (SELECT count(*) FROM students s WHERE s.group_id=gr.group_id AND NOT s.is_archived) n
              FROM teacher_subjects ts JOIN subjects sub USING(subject_id) JOIN study_groups gr USING(group_id) WHERE ts.teacher_id=%s ORDER BY gr.name, sub.name""", (tid,))
    today = q("SELECT * FROM v_schedule_full WHERE teacher_id=%s AND lesson_date >= current_date ORDER BY lesson_date, start_time LIMIT 8", (tid,))
    return render_template('teacher_home.html', t=t, asg=asg, today=today)

# ------------------------------------------------------------------ Администрирование пользователей
@app.route('/admin/users')
@login_required('admin')
def admin_users():
    rows = q("SELECT u.*, r.name role FROM users u JOIN roles r USING(role_id) ORDER BY is_approved, user_id")
    out = []
    for u in rows:
        acts = []
        if not u['is_approved']: acts.append(post_btn(url_for('user_action', uid=u['user_id'], act='approve'), 'Активировать', 'btn-success'))
        if u['is_blocked']: acts.append(post_btn(url_for('user_action', uid=u['user_id'], act='unblock'), 'Разблокировать', 'btn-warning'))
        elif u['user_id'] != g.user['user_id']: acts.append(post_btn(url_for('user_action', uid=u['user_id'], act='block'), 'Блок', 'btn-outline-danger', 'Заблокировать?'))
        acts.append(post_btn(url_for('user_action', uid=u['user_id'], act='resetpw'), 'Сброс пароля', 'btn-outline-secondary', 'Сбросить пароль на Temp#12345?'))
        out.append(dict(id=u['user_id'], login=u['login'], email=u['email'], role=u['role'],
                        status=('заблокирован' if u['is_blocked'] else 'активен' if u['is_approved'] else 'ожидает активации'),
                        last=u['last_login_at'], acts=Markup(' ').join(acts)))
    return table('Пользователи', [('id', '№'), ('login', 'Логин'), ('email', 'Email'), ('role', 'Роль'), ('status', 'Статус'), ('last', 'Последний вход'), ('acts', 'Действия')], out)

@app.route('/admin/users/<int:uid>/<act>', methods=['POST'])
@login_required('admin')
def user_action(uid, act):
    if act == 'approve': ex("UPDATE users SET is_approved=true WHERE user_id=%s", (uid,))
    elif act == 'block': ex("UPDATE users SET is_blocked=true WHERE user_id=%s", (uid,))
    elif act == 'unblock': ex("UPDATE users SET is_blocked=false, failed_logins=0 WHERE user_id=%s", (uid,))
    elif act == 'resetpw': ex("UPDATE users SET password_hash=%s WHERE user_id=%s", (generate_password_hash('Temp#12345'), uid))
    else: abort(400)
    flash('Готово', 'success'); return redirect(url_for('admin_users'))

@app.route('/admin/logins')
@login_required('admin')
def admin_logins():
    return table('История входов (последние 200)', [('created_at', 'Время'), ('login_name', 'Логин'), ('success', 'Успешно'), ('ip_address', 'IP')],
                 q("SELECT created_at, login_name, CASE WHEN success THEN 'да' ELSE 'НЕТ' END success, ip_address FROM login_history ORDER BY login_id DESC LIMIT 200"))

@app.route('/admin/audit')
@login_required('admin')
def admin_audit():
    t = request.args.get('table', '')
    rows = q("""SELECT a.created_at, coalesce(u.login,'-') usr, a.db_user, a.table_name, a.operation, a.record_id,
                left(coalesce(a.new_data, a.old_data)::text, 120) data
                FROM audit_logs a LEFT JOIN users u USING(user_id)
                WHERE (%s = '' OR a.table_name = %s) ORDER BY audit_id DESC LIMIT 200""", (t, t))
    tabs = [r['table_name'] for r in q("SELECT DISTINCT table_name FROM audit_logs ORDER BY 1")]
    return table('Журнал действий (аудит)', [('created_at', 'Время'), ('usr', 'Пользователь'), ('db_user', 'Роль БД'), ('table_name', 'Таблица'),
                 ('operation', 'Операция'), ('record_id', 'Запись'), ('data', 'Данные')], rows,
                 filters=[('table', 'Таблица', [('', 'Все')] + [(x, x) for x in tabs], t)])

@app.route('/admin/settings', methods=['GET', 'POST'])
@login_required('admin')
def admin_settings():
    if request.method == 'POST':
        for k in ('low_gpa_threshold', 'debt_min_score', 'debt_min_attendance'):
            ex("UPDATE app_settings SET value=%s WHERE key=%s", (str(float(request.form[k])), k))
        n = q1("SELECT fn_refresh_debts() n")['n']; flash('Настройки сохранены; задолженностей: %d' % n, 'success')
        return redirect(url_for('admin_settings'))
    s = {r['key']: r['value'] for r in q("SELECT * FROM app_settings")}
    return form('Правила успеваемости', [F('low_gpa_threshold', 'Порог среднего балла (уведомление)', 'number', value=s['low_gpa_threshold']),
        F('debt_min_score', 'Мин. средний балл по дисциплине', 'number', value=s['debt_min_score']),
        F('debt_min_attendance', 'Мин. посещаемость, %', 'number', value=s['debt_min_attendance'])], 'Сохранить и пересчитать долги')

@app.route('/admin/deleted')
@login_required('admin')
def admin_deleted():
    rows = [dict(id=r['archive_id'], rec=r['record_id'], name=r['data'].get('full_name'), at=r['deleted_at'],
                 st='восстановлен' if r['restored_at'] else 'удален',
                 act='' if r['restored_at'] else post_btn(url_for('restore_deleted', aid=r['archive_id']), 'Восстановить', 'btn-success'))
            for r in q("SELECT * FROM deleted_archive WHERE table_name='students' ORDER BY archive_id DESC")]
    return table('Архив удаленных студентов', [('id', '№'), ('rec', 'ID студента'), ('name', 'ФИО'), ('at', 'Удален'), ('st', 'Статус'), ('act', '')], rows)

@app.route('/admin/deleted/<int:aid>/restore', methods=['POST'])
@login_required('admin')
def restore_deleted(aid):
    ex("CALL sp_restore_deleted_student(%s)", (aid,)); flash('Студент восстановлен', 'success'); return redirect(url_for('admin_deleted'))

# ------------------------------------------------------------------ Студенты
def student_fields(s=None):
    s = s or {}
    groups = [(r['group_id'], r['name']) for r in q("SELECT group_id, name FROM study_groups ORDER BY name")]
    return [F('full_name', 'ФИО', value=s.get('full_name')), F('birth_date', 'Дата рождения', 'date', value=s.get('birth_date')),
            F('phone', 'Телефон', required=False, value=s.get('phone')), F('email', 'Email', 'email', required=False, value=s.get('email')),
            F('student_card_no', 'Номер студенческого билета', value=s.get('student_card_no')),
            F('group_id', 'Группа', 'select', groups, value=s.get('group_id')), F('admission_year', 'Год поступления', 'number', value=s.get('admission_year') or dt.date.today().year),
            F('status', 'Статус', 'select', [(k, STATUS_RU[k]) for k in ('active', 'academic_leave', 'expelled', 'graduated')], value=s.get('status') or 'active')]

@app.route('/students')
@login_required('admin', 'teacher')
def students():
    a = request.args; s, fac, spec, grp, st = (a.get(k, '') for k in ('q', 'faculty', 'specialty', 'group', 'status'))
    arch = a.get('archived', '0')
    rows = q("""SELECT v.* FROM v_student_overview v
                WHERE (%s='' OR lower(v.full_name) LIKE lower(%s) OR v.student_card_no ILIKE %s)
                  AND (nullif(%s,'')::int IS NULL OR v.faculty_id=nullif(%s,'')::int) AND (nullif(%s,'')::int IS NULL OR v.specialty_id=nullif(%s,'')::int) AND (nullif(%s,'')::int IS NULL OR v.group_id=nullif(%s,'')::int)
                  AND (%s='' OR v.status=%s) AND v.is_archived = (%s='1') ORDER BY v.full_name LIMIT 300""",
             (s, '%' + s + '%', s + '%', fac, fac, spec, spec, grp, grp, st, st, arch))
    out = []
    for r in rows:
        acts = [link('Карточка', url_for('student_card', sid=r['student_id']), 'btn btn-sm btn-outline-primary')]
        if g.user['role'] == 'admin':
            acts.append(link('Изменить', url_for('student_edit', sid=r['student_id']), 'btn btn-sm btn-outline-secondary'))
            acts.append(post_btn(url_for('student_archive', sid=r['student_id']), 'Из архива' if r['is_archived'] else 'В архив', 'btn-outline-warning'))
        out.append(dict(r, name=link(r['full_name'], url_for('student_card', sid=r['student_id'])), st=STATUS_RU[r['status']], acts=Markup(' ').join(acts)))
    flt = [('q', 'ФИО / билет', 'text', s),
           ('faculty', 'Факультет', [('', 'Все')] + [(x['faculty_id'], x['name']) for x in q("SELECT * FROM faculties ORDER BY name")], fac),
           ('specialty', 'Специальность', [('', 'Все')] + [(x['specialty_id'], x['name']) for x in q("SELECT * FROM specialties ORDER BY name")], spec),
           ('group', 'Группа', [('', 'Все')] + [(x['group_id'], x['name']) for x in q("SELECT * FROM study_groups ORDER BY name")], grp),
           ('status', 'Статус', [('', 'Любой')] + [(k, STATUS_RU[k]) for k in ('active', 'academic_leave', 'expelled', 'graduated')], st),
           ('archived', 'Архив', [('0', 'Активные'), ('1', 'Архивные')], arch)]
    top = link('+ Добавить студента', url_for('student_new'), 'btn btn-primary btn-sm') if g.user['role'] == 'admin' else None
    return table('Студенты (%d)' % len(out), [('name', 'ФИО'), ('student_card_no', 'Билет'), ('group_name', 'Группа'), ('specialty', 'Специальность'),
                 ('faculty', 'Факультет'), ('st', 'Статус'), ('acts', '')], out, filters=flt, top=top)

@app.route('/students/new', methods=['GET', 'POST'])
@login_required('admin')
def student_new():
    if request.method == 'POST':
        f = ['full_name', 'birth_date', 'phone', 'email', 'student_card_no', 'group_id', 'admission_year', 'status']
        sid = ex("INSERT INTO students(%s) VALUES (%s) RETURNING student_id" % (','.join(f), ','.join(['%s'] * len(f))), [val(k) for k in f]).fetchone()['student_id']
        flash('Студент добавлен и записан на дисциплины учебного плана', 'success'); return redirect(url_for('student_card', sid=sid))
    return form('Новый студент', student_fields(), 'Добавить', url_for('students'))

@app.route('/students/<int:sid>/edit', methods=['GET', 'POST'])
@login_required('admin')
def student_edit(sid):
    s = q1("SELECT * FROM students WHERE student_id=%s", (sid,)) or abort(404)
    if request.method == 'POST':
        f = ['full_name', 'birth_date', 'phone', 'email', 'student_card_no', 'group_id', 'admission_year', 'status']
        ex("UPDATE students SET %s WHERE student_id=%%s" % ','.join(k + '=%s' for k in f), [val(k) for k in f] + [sid])
        flash('Сохранено', 'success'); return redirect(url_for('student_card', sid=sid))
    return form('Редактирование студента', student_fields(s), 'Сохранить', url_for('student_card', sid=sid))

@app.route('/students/<int:sid>/archive', methods=['POST'])
@login_required('admin')
def student_archive(sid):
    s = q1("SELECT is_archived FROM students WHERE student_id=%s", (sid,)) or abort(404)
    ex("CALL sp_unarchive_student(%s)" % sid if s['is_archived'] else "CALL sp_archive_student(%s)" % sid)
    flash('Статус архива изменен', 'success'); return redirect(request.referrer or url_for('students'))

@app.route('/students/<int:sid>/delete', methods=['POST'])
@login_required('admin')
def student_delete(sid):
    ex("DELETE FROM students WHERE student_id=%s", (sid,))
    flash('Студент удален (копия сохранена в архиве удаленных)', 'success'); return redirect(url_for('students'))

@app.route('/students/<int:sid>')
@login_required('admin', 'teacher')
def student_card(sid):
    s = q1("SELECT * FROM v_student_overview WHERE student_id=%s", (sid,)) or abort(404)
    perf = q("SELECT p.*, fn_attendance_pct(p.student_id, p.subject_id) AS att FROM v_student_subject_perf p WHERE student_id=%s ORDER BY subject", (sid,))
    hist = q("""SELECT gr.grade_date, sub.name subject, gr.grade_type, gr.score FROM grades gr JOIN subjects sub USING(subject_id)
                WHERE student_id=%s ORDER BY grade_date DESC, grade_id DESC LIMIT 30""", (sid,))
    exams = q("SELECT title, percent, passed, finished_at FROM v_exam_results WHERE student_id=%s ORDER BY finished_at DESC", (sid,))
    summ = q1("SELECT fn_student_avg(%s) a, fn_attendance_pct(%s) p", (sid, sid))
    dele = post_btn(url_for('student_delete', sid=sid), 'Удалить навсегда', 'btn-danger', 'Удалить студента? Копия попадет в архив удаленных.') if g.user['role'] == 'admin' else ''
    return render_template('student_card.html', s=s, perf=perf, hist=hist, exams=exams, summ=summ, dele=dele)

# ------------------------------------------------------------------ Преподаватели
@app.route('/teachers')
@login_required('admin', 'teacher')
def teachers():
    rows = [dict(r, name=link(r['full_name'], url_for('teacher_card', tid=r['teacher_id']))) for r in q("SELECT * FROM v_teacher_workload ORDER BY full_name")]
    top = link('+ Добавить преподавателя', url_for('teacher_new'), 'btn btn-primary btn-sm') if g.user['role'] == 'admin' else None
    return table('Преподаватели', [('name', 'ФИО'), ('faculty', 'Факультет'), ('assignments', 'Назначений'), ('subjects', 'Дисциплин'), ('groups', 'Групп'), ('total_hours', 'Часов'), ('students', 'Студентов')], rows, top=top)

def teacher_fields(t=None):
    t = t or {}
    return [F('full_name', 'ФИО', value=t.get('full_name')), F('faculty_id', 'Факультет', 'select', [(r['faculty_id'], r['name']) for r in q("SELECT * FROM faculties ORDER BY name")], value=t.get('faculty_id')),
            F('position', 'Должность', value=t.get('position') or 'Преподаватель'), F('phone', 'Телефон', required=False, value=t.get('phone')), F('email', 'Email', 'email', required=False, value=t.get('email'))]

@app.route('/teachers/new', methods=['GET', 'POST'])
@login_required('admin')
def teacher_new():
    if request.method == 'POST':
        f = ['full_name', 'faculty_id', 'position', 'phone', 'email']
        tid = ex("INSERT INTO teachers(%s) VALUES (%s) RETURNING teacher_id" % (','.join(f), ','.join(['%s'] * 5)), [val(k) for k in f]).fetchone()['teacher_id']
        flash('Преподаватель добавлен', 'success'); return redirect(url_for('teacher_card', tid=tid))
    return form('Новый преподаватель', teacher_fields(), 'Добавить', url_for('teachers'))

@app.route('/teachers/<int:tid>/edit', methods=['GET', 'POST'])
@login_required('admin')
def teacher_edit(tid):
    t = q1("SELECT * FROM teachers WHERE teacher_id=%s", (tid,)) or abort(404)
    if request.method == 'POST':
        f = ['full_name', 'faculty_id', 'position', 'phone', 'email']
        ex("UPDATE teachers SET %s WHERE teacher_id=%%s" % ','.join(k + '=%s' for k in f), [val(k) for k in f] + [tid]); flash('Сохранено', 'success')
        return redirect(url_for('teacher_card', tid=tid))
    return form('Редактирование преподавателя', teacher_fields(t), 'Сохранить', url_for('teacher_card', tid=tid))

@app.route('/teachers/<int:tid>')
@login_required('admin', 'teacher')
def teacher_card(tid):
    t = q1("SELECT * FROM v_teacher_workload WHERE teacher_id=%s", (tid,)) or abort(404)
    asg = q("""SELECT ts.assignment_id, sub.name subject, sub.hours, gr.name grp, gr.group_id FROM teacher_subjects ts
               JOIN subjects sub USING(subject_id) JOIN study_groups gr USING(group_id) WHERE teacher_id=%s ORDER BY gr.name""", (tid,))
    stud = q("""SELECT s.student_id, s.full_name, g.name grp FROM students s JOIN study_groups g USING(group_id)
                WHERE s.group_id IN (SELECT group_id FROM teacher_subjects WHERE teacher_id=%s) AND NOT s.is_archived ORDER BY g.name, s.full_name""", (tid,))
    lessons = q("SELECT * FROM v_schedule_full WHERE teacher_id=%s AND lesson_date >= current_date ORDER BY lesson_date, start_time LIMIT 10", (tid,))
    opts = dict(subjects=q("SELECT subject_id, name FROM subjects ORDER BY name"), groups=q("SELECT group_id, name FROM study_groups ORDER BY name")) if g.user['role'] == 'admin' else None
    return render_template('teacher_card.html', t=t, asg=asg, stud=stud, lessons=lessons, opts=opts)

@app.route('/teachers/<int:tid>/assign', methods=['POST'])
@login_required('admin')
def teacher_assign(tid):
    ex("INSERT INTO teacher_subjects(teacher_id, subject_id, group_id) VALUES (%s,%s,%s)", (tid, request.form['subject_id'], request.form['group_id']))
    flash('Назначение добавлено', 'success'); return redirect(url_for('teacher_card', tid=tid))

@app.route('/assignments/<int:aid>/delete', methods=['POST'])
@login_required('admin')
def assignment_delete(aid):
    tid = ex("DELETE FROM teacher_subjects WHERE assignment_id=%s RETURNING teacher_id", (aid,)).fetchone()['teacher_id']
    flash('Назначение удалено', 'success'); return redirect(url_for('teacher_card', tid=tid))

# ------------------------------------------------------------------ Справочники (структура вуза)
REF = {
 'faculties': dict(title='Факультеты', table='faculties', pk='faculty_id', fields=[('name', 'Название', 'text'), ('dean', 'Декан', 'text?')],
                   sql="SELECT * FROM faculties ORDER BY name", cols=[('name', 'Название'), ('dean', 'Декан')]),
 'specialties': dict(title='Специальности', table='specialties', pk='specialty_id', fields=[('faculty_id', 'Факультет', 'fk:faculties:faculty_id:name'), ('code', 'Код', 'text'), ('name', 'Название', 'text'), ('years', 'Лет обучения', 'int')],
                   sql="SELECT s.*, f.name faculty FROM specialties s JOIN faculties f USING(faculty_id) ORDER BY f.name, s.name", cols=[('code', 'Код'), ('name', 'Название'), ('faculty', 'Факультет'), ('years', 'Лет')]),
 'groups': dict(title='Учебные группы', table='study_groups', pk='group_id', fields=[('specialty_id', 'Специальность', 'fk:specialties:specialty_id:name'), ('name', 'Название', 'text'), ('admission_year', 'Год набора', 'int')],
                   sql="SELECT g.*, sp.name specialty, (SELECT count(*) FROM students s WHERE s.group_id=g.group_id AND NOT s.is_archived) n FROM study_groups g JOIN specialties sp USING(specialty_id) ORDER BY g.name", cols=[('name', 'Группа'), ('specialty', 'Специальность'), ('admission_year', 'Год набора'), ('n', 'Студентов')]),
 'subjects': dict(title='Дисциплины', table='subjects', pk='subject_id', fields=[('code', 'Код', 'text'), ('name', 'Название', 'text'), ('credits', 'Кредиты', 'int'), ('hours', 'Часы', 'int')],
                   sql="SELECT * FROM subjects ORDER BY name", cols=[('code', 'Код'), ('name', 'Название'), ('credits', 'Кредиты'), ('hours', 'Часы')]),
 'classrooms': dict(title='Аудитории', table='classrooms', pk='room_id', fields=[('number', 'Номер', 'text'), ('building', 'Корпус', 'text'), ('capacity', 'Вместимость', 'int')],
                   sql="SELECT * FROM classrooms ORDER BY building, number", cols=[('number', 'Номер'), ('building', 'Корпус'), ('capacity', 'Вместимость')]),
}

@app.route('/ref/<kind>')
@login_required('admin', 'teacher')
def ref_list(kind):
    c = REF.get(kind) or abort(404)
    rows = []
    for r in q(c['sql']):
        r = dict(r)
        r['_act'] = post_btn(url_for('ref_delete', kind=kind, rid=r[c['pk']]), 'Удалить', 'btn-outline-danger', 'Удалить запись?') if g.user['role'] == 'admin' else ''
        rows.append(r)
    top = link('+ Добавить', url_for('ref_new', kind=kind), 'btn btn-primary btn-sm') if g.user['role'] == 'admin' else None
    return table(c['title'], c['cols'] + [('_act', '')], rows, top=top)

@app.route('/ref/<kind>/new', methods=['GET', 'POST'])
@login_required('admin')
def ref_new(kind):
    c = REF.get(kind) or abort(404)
    if request.method == 'POST':
        names = [f[0] for f in c['fields']]
        ex("INSERT INTO %s(%s) VALUES (%s)" % (c['table'], ','.join(names), ','.join(['%s'] * len(names))), [val(n) for n in names])
        flash('Добавлено', 'success'); return redirect(url_for('ref_list', kind=kind))
    fields = []
    for n, label, t in c['fields']:
        if t.startswith('fk:'):
            _, tb, pk, lb = t.split(':'); fields.append(F(n, label, 'select', [(r[pk], r[lb]) for r in q("SELECT %s, %s FROM %s ORDER BY 2" % (pk, lb, tb))]))
        else: fields.append(F(n, label, 'number' if t.startswith('int') else 'text', required=not t.endswith('?')))
    return form('Добавить: ' + c['title'], fields, 'Добавить', url_for('ref_list', kind=kind))

@app.route('/ref/<kind>/<int:rid>/delete', methods=['POST'])
@login_required('admin')
def ref_delete(kind, rid):
    c = REF.get(kind) or abort(404)
    ex("DELETE FROM %s WHERE %s=%%s" % (c['table'], c['pk']), (rid,)); flash('Удалено', 'success'); return redirect(url_for('ref_list', kind=kind))

@app.route('/curriculum')
@login_required('admin', 'teacher')
def curriculum():
    rows = q("""SELECT sp.name specialty, sub.name subject, c.semester, sub.credits, sub.hours FROM curriculum c
                JOIN specialties sp USING(specialty_id) JOIN subjects sub USING(subject_id) ORDER BY sp.name, c.semester, sub.name""")
    return table('Учебные планы', [('specialty', 'Специальность'), ('subject', 'Дисциплина'), ('semester', 'Семестр'), ('credits', 'Кредиты'), ('hours', 'Часы')], rows)

# ------------------------------------------------------------------ Электронный журнал
@app.route('/journal/<int:subject_id>/<int:group_id>')
@login_required('teacher', 'admin')
def journal(subject_id, group_id):
    sub = q1("SELECT * FROM subjects WHERE subject_id=%s", (subject_id,)) or abort(404)
    grp = q1("SELECT * FROM study_groups WHERE group_id=%s", (group_id,)) or abort(404)
    if g.user['role'] == 'teacher' and not q1("SELECT 1 x FROM teacher_subjects WHERE teacher_id=%s AND subject_id=%s AND group_id=%s", (g.user['teacher_id'], subject_id, group_id)):
        abort(403)
    studs = q("""SELECT s.student_id, s.full_name, fn_student_avg(s.student_id, %s) avg, fn_attendance_pct(s.student_id, %s) att
                 FROM students s WHERE s.group_id=%s AND NOT s.is_archived ORDER BY s.full_name""", (subject_id, subject_id, group_id))
    grades = q("SELECT * FROM grades WHERE subject_id=%s AND student_id IN (SELECT student_id FROM students WHERE group_id=%s) ORDER BY grade_date, grade_id", (subject_id, group_id))
    by = {}
    for gr in grades: by.setdefault(gr['student_id'], []).append(gr)
    lessons = q("SELECT lesson_id, lesson_date, start_time, lesson_type FROM schedule WHERE subject_id=%s AND group_id=%s ORDER BY lesson_date, start_time", (subject_id, group_id))
    enrolled = {r['student_id'] for r in q("SELECT student_id FROM enrollments WHERE subject_id=%s AND status='active'", (subject_id,))}
    return render_template('journal.html', sub=sub, grp=grp, studs=studs, by=by, lessons=lessons, enrolled=enrolled)

@app.route('/grades/add', methods=['POST'])
@login_required('teacher', 'admin')
def grade_add():
    f = request.form
    ex("INSERT INTO grades(student_id, subject_id, grade_type, score, grade_date, comment) VALUES (%s,%s,%s,%s,%s,%s)",
       (f['student_id'], f['subject_id'], f['grade_type'], f['score'], f.get('grade_date') or dt.date.today(), f.get('comment') or None))
    flash('Оценка сохранена', 'success'); return redirect(request.referrer or url_for('index'))

@app.route('/grades/<int:gid>/edit', methods=['POST'])
@login_required('teacher', 'admin')
def grade_edit(gid):
    c = ex("UPDATE grades SET score=%s, comment=%s WHERE grade_id=%s", (request.form['score'], request.form.get('comment') or None, gid))
    flash('Оценка изменена (запись в истории)' if c.rowcount else 'Нет прав на изменение этой оценки', 'success' if c.rowcount else 'danger')
    return redirect(request.referrer or url_for('index'))

@app.route('/grades/<int:gid>/history')
@login_required('teacher', 'admin')
def grade_history(gid):
    rows = q("""SELECT h.changed_at, h.action, h.old_score, h.new_score, coalesce(u.login, h.db_user::text) who FROM grade_history h
                LEFT JOIN users u ON u.user_id=h.changed_by WHERE h.grade_id=%s ORDER BY history_id""", (gid,))
    return table('История изменений оценки №%d' % gid, [('changed_at', 'Когда'), ('who', 'Кто'), ('action', 'Действие'), ('old_score', 'Было'), ('new_score', 'Стало')], rows)

@app.route('/attendance/<int:lesson_id>', methods=['GET', 'POST'])
@login_required('teacher', 'admin')
def attendance(lesson_id):
    les = q1("SELECT * FROM v_schedule_full WHERE lesson_id=%s", (lesson_id,)) or abort(404)
    if g.user['role'] == 'teacher' and les['teacher_id'] != g.user['teacher_id']: abort(403)
    if request.method == 'POST':
        for st in q("SELECT student_id FROM students WHERE group_id=%s AND NOT is_archived", (les['group_id'],)):
            s = request.form.get('st%d' % st['student_id'])
            if s:
                ex("""INSERT INTO attendance(lesson_id, student_id, status, comment) VALUES (%s,%s,%s,%s)
                      ON CONFLICT (lesson_id, student_id) DO UPDATE SET status=EXCLUDED.status, comment=EXCLUDED.comment""",
                   (lesson_id, st['student_id'], s, request.form.get('c%d' % st['student_id']) or None))
        flash('Посещаемость сохранена', 'success'); return redirect(request.path)
    rows = q("""SELECT s.student_id, s.full_name, a.status, a.comment FROM students s
                LEFT JOIN attendance a ON a.student_id=s.student_id AND a.lesson_id=%s
                WHERE s.group_id=%s AND NOT s.is_archived ORDER BY s.full_name""", (lesson_id, les['group_id']))
    return render_template('attendance.html', les=les, rows=rows)

@app.route('/my/lessons')
@login_required('teacher')
def my_lessons():
    rows = [dict(r, act=link('Отметить', url_for('attendance', lesson_id=r['lesson_id']), 'btn btn-sm btn-outline-primary'))
            for r in q("SELECT * FROM v_schedule_full WHERE teacher_id=%s AND lesson_date BETWEEN current_date - 14 AND current_date + 14 ORDER BY lesson_date, start_time", (g.user['teacher_id'],))]
    return table('Мои занятия (±2 недели)', [('lesson_date', 'Дата'), ('weekday', 'День'), ('start_time', 'Начало'), ('group_name', 'Группа'), ('subject', 'Дисциплина'), ('room', 'Ауд.'), ('act', '')], rows)

# ------------------------------------------------------------------ Расписание
@app.route('/schedule')
@login_required()
def schedule():
    a = request.args; u = g.user
    grp = a.get('group', ''); tch = a.get('teacher', ''); room = a.get('room', ''); frm = a.get('from') or str(dt.date.today() - dt.timedelta(days=dt.date.today().weekday()))
    if u['role'] == 'student':
        grp = str(q1("SELECT group_id FROM students WHERE student_id=%s", (u['student_id'],))['group_id']); tch = room = ''
    rows = q("""SELECT * FROM v_schedule_full WHERE lesson_date BETWEEN %s::date AND %s::date + 13
                AND (nullif(%s,'')::int IS NULL OR group_id=nullif(%s,'')::int) AND (nullif(%s,'')::int IS NULL OR teacher_id=nullif(%s,'')::int) AND (nullif(%s,'')::int IS NULL OR room_id=nullif(%s,'')::int)
                ORDER BY lesson_date, start_time, group_name LIMIT 500""", (frm, frm, grp, grp, tch, tch, room, room))
    out = []
    for r in rows:
        r = dict(r)
        r['act'] = post_btn(url_for('lesson_delete', lid=r['lesson_id']), 'Удалить', 'btn-outline-danger', 'Удалить занятие?') if u['role'] == 'admin' else ''
        out.append(r)
    flt = [('from', 'С даты (2 недели)', 'date', frm)]
    if u['role'] != 'student':
        flt += [('group', 'Группа', [('', 'Все')] + [(x['group_id'], x['name']) for x in q("SELECT * FROM study_groups ORDER BY name")], grp),
                ('teacher', 'Преподаватель', [('', 'Все')] + [(x['teacher_id'], x['full_name']) for x in q("SELECT * FROM teachers ORDER BY full_name")], tch),
                ('room', 'Аудитория', [('', 'Все')] + [(x['room_id'], x['number'] + ' / ' + x['building']) for x in q("SELECT * FROM classrooms ORDER BY 2,1")], room)]
    top = link('+ Добавить занятие', url_for('lesson_new'), 'btn btn-primary btn-sm') if u['role'] == 'admin' else None
    return table('Расписание', [('lesson_date', 'Дата'), ('weekday', 'День'), ('start_time', 'Начало'), ('end_time', 'Конец'), ('group_name', 'Группа'), ('subject', 'Дисциплина'),
                 ('teacher', 'Преподаватель'), ('room', 'Ауд.'), ('act', '')], out, filters=flt, top=top)

@app.route('/schedule/new', methods=['GET', 'POST'])
@login_required('admin')
def lesson_new():
    if request.method == 'POST':
        f = request.form
        ex("INSERT INTO schedule(group_id,subject_id,teacher_id,room_id,lesson_date,start_time,end_time,lesson_type) VALUES (%s,%s,%s,%s,%s,%s,%s,%s)",
           (f['group_id'], f['subject_id'], f['teacher_id'], f['room_id'], f['lesson_date'], f['start_time'], f['end_time'], f['lesson_type']))
        flash('Занятие добавлено (конфликты проверены триггером БД)', 'success'); return redirect(url_for('schedule', **{'from': f['lesson_date']}))
    return form('Новое занятие', [
        F('group_id', 'Группа', 'select', [(x['group_id'], x['name']) for x in q("SELECT * FROM study_groups ORDER BY name")]),
        F('subject_id', 'Дисциплина', 'select', [(x['subject_id'], x['name']) for x in q("SELECT * FROM subjects ORDER BY name")]),
        F('teacher_id', 'Преподаватель', 'select', [(x['teacher_id'], x['full_name']) for x in q("SELECT * FROM teachers ORDER BY full_name")]),
        F('room_id', 'Аудитория', 'select', [(x['room_id'], '%s (%s)' % (x['number'], x['building'])) for x in q("SELECT * FROM classrooms ORDER BY building, number")]),
        F('lesson_date', 'Дата', 'date'), F('start_time', 'Начало', 'time'), F('end_time', 'Конец', 'time'),
        F('lesson_type', 'Тип', 'select', [('lecture', 'Лекция'), ('practice', 'Практика'), ('lab', 'Лабораторная')])], 'Добавить', url_for('schedule'))

@app.route('/schedule/<int:lid>/delete', methods=['POST'])
@login_required('admin')
def lesson_delete(lid):
    ex("DELETE FROM schedule WHERE lesson_id=%s", (lid,)); flash('Занятие удалено', 'success'); return redirect(request.referrer or url_for('schedule'))

# ------------------------------------------------------------------ Экзамены
@app.route('/exams')
@login_required()
def exams():
    u = g.user
    ex("SELECT fn_close_expired_attempts()") if u['role'] != 'student' else q("SELECT fn_close_expired_attempts()")
    if u['role'] == 'student':
        rows = q("""SELECT e.*, sub.name subject, (SELECT count(*) FROM exam_attempts a WHERE a.exam_id=e.exam_id AND a.student_id=%s) used,
                    (SELECT attempt_id FROM exam_attempts a WHERE a.exam_id=e.exam_id AND a.student_id=%s AND status='in_progress') open_attempt
                    FROM exams e JOIN subjects sub USING(subject_id) WHERE e.group_id=(SELECT group_id FROM students WHERE student_id=%s) ORDER BY e.start_time DESC""",
                 (u['student_id'],) * 3)
        out = []
        for r in rows:
            can = r['start_time'] <= dt.datetime.now(r['start_time'].tzinfo) <= r['available_until']
            if r['open_attempt']: act = link('Продолжить', url_for('attempt', aid=r['open_attempt']), 'btn btn-sm btn-warning')
            elif can and r['used'] < r['max_attempts']: act = post_btn(url_for('exam_start', eid=r['exam_id']), 'Начать', 'btn-success', 'Начать экзамен? Время пойдет сразу (%d мин).' % r['duration_min'])
            else: act = 'недоступен' if not can else 'попытки исчерпаны'
            out.append(dict(r, tries='%d / %d' % (r['used'], r['max_attempts']), act=act))
        return table('Мои экзамены', [('title', 'Экзамен'), ('subject', 'Дисциплина'), ('start_time', 'Открыт с'), ('available_until', 'До'), ('duration_min', 'Минут'), ('tries', 'Попытки'), ('act', '')], out,
                     extra=link('Мои результаты →', url_for('my_exam_results')))
    tid = u.get('teacher_id')
    rows = q("""SELECT e.*, sub.name subject, gr.name grp, (SELECT count(*) FROM questions WHERE exam_id=e.exam_id) nq
                FROM exams e JOIN subjects sub USING(subject_id) JOIN study_groups gr USING(group_id)
                WHERE (%s::int IS NULL OR e.created_by=%s) ORDER BY e.start_time DESC""", (tid, tid))
    out = [dict(r, act=Markup(' ').join([link('Вопросы', url_for('exam_detail', eid=r['exam_id']), 'btn btn-sm btn-outline-primary'),
                                          link('Результаты', url_for('exam_results', eid=r['exam_id']), 'btn btn-sm btn-outline-secondary')])) for r in rows]
    return table('Экзамены', [('title', 'Экзамен'), ('subject', 'Дисциплина'), ('grp', 'Группа'), ('start_time', 'Открыт с'), ('duration_min', 'Минут'), ('max_attempts', 'Попыток'), ('nq', 'Вопросов'), ('act', '')], out,
                 top=link('+ Создать экзамен', url_for('exam_new'), 'btn btn-primary btn-sm'))

@app.route('/exams/new', methods=['GET', 'POST'])
@login_required('teacher', 'admin')
def exam_new():
    u = g.user
    if request.method == 'POST':
        f = request.form
        sub, grp = f['sg'].split('-')
        eid = ex("""INSERT INTO exams(subject_id, group_id, created_by, title, start_time, available_until, duration_min, max_attempts, pass_percent)
                    VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s) RETURNING exam_id""",
                 (sub, grp, u.get('teacher_id') or q1("SELECT teacher_id FROM teacher_subjects WHERE subject_id=%s AND group_id=%s", (sub, grp))['teacher_id'],
                  f['title'], f['start_time'], f['available_until'], f['duration_min'], f['max_attempts'], f['pass_percent'])).fetchone()['exam_id']
        flash('Экзамен создан. Добавьте вопросы.', 'success'); return redirect(url_for('exam_detail', eid=eid))
    opts = q("""SELECT ts.subject_id, ts.group_id, sub.name||' - '||gr.name label FROM teacher_subjects ts JOIN subjects sub USING(subject_id) JOIN study_groups gr USING(group_id)
                WHERE (%s::int IS NULL OR ts.teacher_id=%s) ORDER BY 3""", (u.get('teacher_id'),) * 2)
    now = dt.datetime.now().replace(second=0, microsecond=0)
    return form('Новый экзамен', [F('title', 'Название'), F('sg', 'Дисциплина - группа', 'select', [('%s-%s' % (o['subject_id'], o['group_id']), o['label']) for o in opts]),
        F('start_time', 'Открыт с', 'datetime-local', value=now.isoformat(timespec='minutes')), F('available_until', 'Начать можно до', 'datetime-local', value=(now + dt.timedelta(days=7)).isoformat(timespec='minutes')),
        F('duration_min', 'Длительность попытки, мин', 'number', value=30), F('max_attempts', 'Макс. попыток', 'number', value=1), F('pass_percent', 'Проходной балл, %', 'number', value=50)], 'Создать', url_for('exams'))

@app.route('/exams/<int:eid>', methods=['GET', 'POST'])
@login_required('teacher', 'admin')
def exam_detail(eid):
    e = q1("SELECT e.*, sub.name subject, gr.name grp FROM exams e JOIN subjects sub USING(subject_id) JOIN study_groups gr USING(group_id) WHERE exam_id=%s", (eid,)) or abort(404)
    if request.method == 'POST':
        f = request.form
        qid = ex("INSERT INTO questions(exam_id, text, points) VALUES (%s,%s,%s) RETURNING question_id", (eid, f['text'], f.get('points') or 1)).fetchone()['question_id']
        n = 0
        for i in range(1, 7):
            if f.get('a%d' % i, '').strip():
                ex("INSERT INTO answers(question_id, text, is_correct) VALUES (%s,%s,%s)", (qid, f['a%d' % i].strip(), ('c%d' % i) in f)); n += 1
        flash('Вопрос добавлен (вариантов: %d)' % n, 'success'); return redirect(request.path)
    qs = q("SELECT * FROM questions WHERE exam_id=%s ORDER BY question_id", (eid,))
    for x in qs: x['answers'] = q("SELECT * FROM answers WHERE question_id=%s ORDER BY answer_id", (x['question_id'],))
    return render_template('exam_detail.html', e=e, qs=qs)

@app.route('/questions/<int:qid>/delete', methods=['POST'])
@login_required('teacher', 'admin')
def question_delete(qid):
    ex("DELETE FROM questions WHERE question_id=%s", (qid,)); flash('Вопрос удален', 'success'); return redirect(request.referrer or url_for('exams'))

@app.route('/exams/<int:eid>/results')
@login_required('teacher', 'admin')
def exam_results(eid):
    rows = q("SELECT * FROM v_exam_results WHERE exam_id=%s ORDER BY full_name, started_at", (eid,))
    for r in rows: r['res'] = 'сдан' if r['passed'] else 'не сдан'; r['st'] = 'время вышло' if r['status'] == 'expired' else 'завершен'
    return table('Результаты экзамена', [('full_name', 'Студент'), ('group_name', 'Группа'), ('points', 'Баллы'), ('max_points', 'Макс.'), ('percent', '%'), ('res', 'Итог'), ('st', 'Завершение'), ('started_at', 'Начало')], rows)

@app.route('/exams/<int:eid>/start', methods=['POST'])
@login_required('student')
def exam_start(eid):
    aid = q1("SELECT fn_start_attempt(%s, %s) a", (eid, g.user['student_id']))['a']
    return redirect(url_for('attempt', aid=aid))

@app.route('/attempt/<int:aid>', methods=['GET', 'POST'])
@login_required('student')
def attempt(aid):
    q("SELECT fn_close_expired_attempts()")
    a = q1("SELECT a.*, e.title, e.duration_min, greatest(0, extract(epoch FROM a.deadline - now()))::int AS left_sec FROM exam_attempts a JOIN exams e USING(exam_id) WHERE attempt_id=%s", (aid,)) or abort(404)
    if request.method == 'POST':
        if a['status'] != 'in_progress':
            flash('Время экзамена вышло - ответы больше не принимаются', 'warning'); return redirect(url_for('attempt_result', aid=aid))
        alive = True
        for qq in q("SELECT question_id FROM questions WHERE exam_id=%s", (a['exam_id'],)):
            ids = [int(x) for x in request.form.getlist('q%d' % qq['question_id'])]
            alive = q1("SELECT fn_save_answer(%s,%s,%s) ok", (aid, qq['question_id'], ids))['ok']
            if not alive: break
        if not alive: flash('Время вышло: попытка закрыта, сохранены ответы, данные до окончания времени', 'warning'); return redirect(url_for('attempt_result', aid=aid))
        if request.form.get('finish'): q("SELECT fn_finish_attempt(%s)", (aid,)); return redirect(url_for('attempt_result', aid=aid))
        flash('Ответы сохранены', 'success'); return redirect(request.path)
    if a['status'] != 'in_progress': return redirect(url_for('attempt_result', aid=aid))
    qs = q("SELECT question_id, text, points FROM questions WHERE exam_id=%s ORDER BY question_id", (a['exam_id'],))
    chosen = {(r['question_id'], r['answer_id']) for r in q("SELECT * FROM attempt_answers WHERE attempt_id=%s", (aid,))}
    for x in qs: x['answers'] = q("SELECT answer_id, text FROM answers WHERE question_id=%s ORDER BY answer_id", (x['question_id'],))
    return render_template('attempt.html', a=a, qs=qs, chosen=chosen)

@app.route('/attempt/<int:aid>/result')
@login_required('student')
def attempt_result(aid):
    r = q1("SELECT * FROM v_exam_results WHERE attempt_id=%s", (aid,))
    if not r: return redirect(url_for('attempt', aid=aid))
    return render_template('attempt_result.html', r=r)

@app.route('/my/exams')
@login_required('student')
def my_exam_results():
    rows = q("SELECT * FROM v_exam_results WHERE student_id=%s ORDER BY started_at DESC", (g.user['student_id'],))
    for r in rows: r['res'] = 'сдан' if r['passed'] else 'не сдан'; r['st'] = 'время вышло' if r['status'] == 'expired' else 'завершен'
    return table('История попыток', [('title', 'Экзамен'), ('subject', 'Дисциплина'), ('started_at', 'Начало'), ('percent', '%'), ('res', 'Итог'), ('st', 'Завершение')], rows)

# ------------------------------------------------------------------ Кабинет студента
@app.route('/my/grades')
@login_required('student')
def my_grades():
    rows = q("""SELECT gr.grade_date, sub.name subject, gr.grade_type, gr.score, gr.comment FROM grades gr JOIN subjects sub USING(subject_id)
                WHERE student_id=%s ORDER BY grade_date DESC, grade_id DESC""", (g.user['student_id'],))
    return table('Мои оценки', [('grade_date', 'Дата'), ('subject', 'Дисциплина'), ('grade_type', 'Тип'), ('score', 'Балл'), ('comment', 'Комментарий')], rows)

@app.route('/my/attendance')
@login_required('student')
def my_attendance():
    rows = q("""SELECT l.lesson_date, sub.name subject, a.status, a.comment FROM attendance a JOIN schedule l USING(lesson_id) JOIN subjects sub USING(subject_id)
                WHERE a.student_id=%s ORDER BY l.lesson_date DESC LIMIT 200""", (g.user['student_id'],))
    for r in rows: r['status'] = STATUS_RU[r['status']]
    return table('Моя посещаемость', [('lesson_date', 'Дата'), ('subject', 'Дисциплина'), ('status', 'Статус'), ('comment', 'Комментарий')], rows)

@app.route('/notifications')
@login_required()
def notifications():
    if request.args.get('read') and g.user['role'] == 'student': ex("UPDATE notifications SET is_read=true WHERE user_id=%s", (g.user['user_id'],)); return redirect(url_for('notifications'))
    rows = q("""SELECT n.*, coalesce(fn_sender_name(n.sender_id),'Система') sender FROM notifications n
                WHERE n.user_id=%s ORDER BY created_at DESC LIMIT 100""", (g.user['user_id'],))
    for r in rows: r['t'] = Markup('<b>%s</b>') % r['title'] if not r['is_read'] else r['title']
    return table('Уведомления', [('created_at', 'Когда'), ('sender', 'От'), ('t', 'Тема'), ('body', 'Сообщение')], rows,
                 top=link('Отметить все прочитанными', url_for('notifications', read=1), 'btn btn-sm btn-outline-secondary') if g.user['role'] == 'student' else None)

@app.route('/notify', methods=['GET', 'POST'])
@login_required('admin', 'teacher')
def notify():
    u = g.user
    if request.method == 'POST':
        f = request.form
        ex("""INSERT INTO notifications(user_id, sender_id, kind, title, body)
              SELECT s.user_id, %s, 'info', %s, %s FROM students s WHERE s.group_id=%s AND s.user_id IS NOT NULL AND NOT s.is_archived""",
           (u['user_id'], f['title'], f['body'], f['group_id']))
        flash('Уведомление отправлено студентам группы', 'success'); return redirect(url_for('notify'))
    groups = q("SELECT group_id, name FROM study_groups ORDER BY name") if u['role'] == 'admin' else q(
        "SELECT DISTINCT g.group_id, g.name FROM study_groups g JOIN teacher_subjects ts USING(group_id) WHERE ts.teacher_id=%s ORDER BY 2", (u['teacher_id'],))
    return form('Уведомление группе', [F('group_id', 'Группа', 'select', [(x['group_id'], x['name']) for x in groups]), F('title', 'Тема'), F('body', 'Текст', 'textarea')], 'Отправить')

# ------------------------------------------------------------------ Отчеты
REPORTS = {
 'students': ('Список студентов по факультетам/специальностям/группам', "SELECT faculty, specialty, group_name, full_name, student_card_no FROM v_student_overview WHERE NOT is_archived ORDER BY 1,2,3,4",
              ['faculty', 'specialty', 'group_name', 'full_name', 'student_card_no'], ['Факультет', 'Специальность', 'Группа', 'ФИО', 'Билет']),
 'top': ('Рейтинг: топ-10 студентов университета', "SELECT * FROM fn_top_students(10)", ['place', 'full_name', 'group_name', 'avg_score', 'attendance_pct', 'rating'], ['Место', 'ФИО', 'Группа', 'Ср. балл', 'Посещ. %', 'Рейтинг']),
 'rating': ('Полный рейтинг студентов', "SELECT place, full_name, group_name, faculty, avg_score, attendance_pct, rating FROM v_rating ORDER BY place, full_name",
            ['place', 'full_name', 'group_name', 'faculty', 'avg_score', 'attendance_pct', 'rating'], ['Место', 'ФИО', 'Группа', 'Факультет', 'Ср. балл', 'Посещ. %', 'Рейтинг']),
 'low': ('Студенты с низкой успеваемостью', "SELECT * FROM v_low_performers ORDER BY avg_score", ['full_name', 'group_name', 'avg_score', 'attendance_pct'], ['ФИО', 'Группа', 'Ср. балл', 'Посещ. %']),
 'attendance': ('Статистика посещаемости по группам', "SELECT * FROM v_attendance_stats ORDER BY attendance_pct", ['group_name', 'marks', 'present', 'late', 'absent', 'excused', 'attendance_pct'], ['Группа', 'Отметок', 'Присутствовал', 'Опоздал', 'Отсутствовал', 'Уважит.', 'Посещаемость %']),
 'faculty': ('Успеваемость по факультетам', "SELECT * FROM v_faculty_performance ORDER BY avg_score DESC NULLS LAST", ['faculty', 'students', 'avg_score', 'pass_rate'], ['Факультет', 'Студентов', 'Ср. балл', '% оценок ≥ 50']),
 'groupsub': ('Успеваемость по группам и дисциплинам', "SELECT group_name, subject, avg_score, grades_count FROM v_group_subject_performance ORDER BY group_name, subject", ['group_name', 'subject', 'avg_score', 'grades_count'], ['Группа', 'Дисциплина', 'Ср. балл', 'Оценок']),
 'exams': ('Результаты экзаменов', "SELECT title, full_name, group_name, percent, CASE WHEN passed THEN 'сдан' ELSE 'не сдан' END res, started_at FROM v_exam_results ORDER BY title, full_name", ['title', 'full_name', 'group_name', 'percent', 'res', 'started_at'], ['Экзамен', 'Студент', 'Группа', '%', 'Итог', 'Начало']),
 'workload': ('Учебная нагрузка преподавателей', "SELECT * FROM v_teacher_workload ORDER BY total_hours DESC", ['full_name', 'faculty', 'subjects', 'groups', 'total_hours', 'students'], ['Преподаватель', 'Факультет', 'Дисциплин', 'Групп', 'Часов', 'Студентов']),
 'debts': ('Академические задолженности', "SELECT * FROM v_debts ORDER BY full_name, subject", ['full_name', 'group_name', 'subject', 'reason', 'value'], ['Студент', 'Группа', 'Дисциплина', 'Причина', 'Значение']),
}

@app.route('/reports')
@login_required('admin', 'teacher')
def reports():
    return render_template('reports.html', reps=[(k, v[0]) for k, v in REPORTS.items()])

@app.route('/reports/<name>')
@login_required('admin', 'teacher')
def report(name):
    title, sql, keys, heads = REPORTS.get(name) or abort(404)
    if name == 'debts' and request.args.get('refresh') and g.user['role'] == 'admin': q("SELECT fn_refresh_debts()")
    rows = q(sql)
    if request.args.get('export') == 'xlsx':
        import openpyxl
        wb = openpyxl.Workbook(); ws = wb.active; ws.title = name[:30]; ws.append(heads)
        for r in rows: ws.append([(float(r[k]) if hasattr(r[k], 'as_tuple') else (str(r[k]) if isinstance(r[k], (dt.datetime, dt.date)) else r[k])) for k in keys])
        for col in ws.columns: ws.column_dimensions[col[0].column_letter].width = 22
        bio = io.BytesIO(); wb.save(bio); bio.seek(0)
        return send_file(bio, as_attachment=True, download_name='report_%s.xlsx' % name, mimetype='application/vnd.openxmlformats-officedocument.spreadsheetml.sheet')
    extra = Markup(' ').join([link('⬇ Excel', url_for('report', name=name, export='xlsx'), 'btn btn-sm btn-success')] +
                             ([link('Пересчитать долги', url_for('report', name='debts', refresh=1), 'btn btn-sm btn-warning')] if name == 'debts' and g.user['role'] == 'admin' else []))
    return table(title, list(zip(keys, heads)), rows, top=extra)

@app.errorhandler(403)
def e403(e): return render_template('empty.html', msg='Доступ запрещен: у вашей роли нет прав на эту страницу.'), 403

if __name__ == '__main__':
    app.run(host='127.0.0.1', port=5000, debug=False)
