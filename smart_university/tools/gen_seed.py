"""Генератор тестовых данных SMART UNIVERSITY -> sql/06_seed_data.sql (детерминированный, seed=2026)."""
import random, datetime as dt, sys, os
from werkzeug.security import generate_password_hash
random.seed(2026)
OUT = os.path.join(os.path.dirname(__file__), '..', 'sql', '06_seed_data.sql')
lines = []
def q(v):
    if v is None: return 'NULL'
    if isinstance(v, bool): return 'true' if v else 'false'
    if isinstance(v, (int, float)): return str(v)
    if isinstance(v, (dt.date, dt.time, dt.datetime)): return "'%s'" % v
    return "'" + str(v).replace("'", "''") + "'"
def ins(table, cols, rows, override=False):
    if not rows: return
    o = ' OVERRIDING SYSTEM VALUE' if override else ''
    lines.append('INSERT INTO %s(%s)%s VALUES' % (table, ','.join(cols), o))
    lines.append(',\n'.join('  (' + ','.join(q(x) for x in r) + ')' for r in rows) + ';')

PW = {'admin': 'Admin#2026', 'teacher': 'Teacher#2026', 'student': 'Student#2026'}
H = {k: generate_password_hash(v) for k, v in PW.items()}

faculties = [(1,'Факультет информационных технологий','Ахметов Б.К.'),(2,'Экономический факультет','Серикова А.Н.'),
 (3,'Юридический факультет','Нурланов Е.Т.'),(4,'Инженерный факультет','Иванов С.П.'),
 (5,'Факультет иностранных языков','Кузнецова Л.В.'),(6,'Педагогический факультет','Омарова Г.Ж.')]
spec_names = [(1,'6B06101','Информационные системы'),(1,'6B06102','Программная инженерия'),
 (2,'6B04101','Экономика'),(2,'6B04102','Финансы и учёт'),(3,'6B04201','Юриспруденция'),(3,'6B04202','Международное право'),
 (4,'6B07101','Строительство'),(4,'6B07102','Автоматизация и управление'),(5,'6B02301','Переводческое дело'),
 (5,'6B02302','Иностранная филология'),(6,'6B01101','Педагогика и психология'),(6,'6B01102','Начальное образование')]
specialties = [(i+1, f, c, n, 4) for i,(f,c,n) in enumerate(spec_names)]
groups = [(i+1, s[0], '%s-%02d' % (''.join(w[0] for w in s[3].split())[:2].upper() or 'XX', 22), 2022 + (i % 3)) for i, s in enumerate(specialties)]
# уникальные имена групп
groups = [(g[0], g[1], 'ГР-%s-%d' % (str(g[0]).zfill(2), g[3] % 100), g[3]) for g in groups]
subject_names = ['Базы данных','Математика','Английский язык','Программирование','Информатика','Экономическая теория',
 'Право','История Казахстана','Физика','Статистика','Менеджмент','Психология','Философия','Теория перевода']
subjects = [(i+1, 'DISC-%03d' % (i+1), n, random.choice([3,4,5,6]), 0) for i, n in enumerate(subject_names)]
subjects = [(s[0], s[1], s[2], s[3], s[3]*15) for s in subjects]
classrooms = [(i+1, str(100 + i*3 + 1), 'Главный корпус' if i < 6 else 'Корпус Б', random.choice([20,25,30,40,60])) for i in range(10)]

# учебный план: 2 общих + 3 по специальности
curriculum = {}
for s in specialties:
    pool = list(range(3, 15)); random.Random(s[0]).shuffle(pool)
    curriculum[s[0]] = [1, 2] + pool[:3]
curr_rows = [(sid, sub, 1 + i % 2) for sid, subs in curriculum.items() for i, sub in enumerate(subs)]

# преподаватели
first_m = ['Алмас','Данияр','Ерлан','Руслан','Тимур','Аскар','Марат','Нурлан','Сергей','Андрей','Игорь','Бауыржан','Олжас','Динмухамед']
first_f = ['Айгерим','Мадина','Динара','Алия','Елена','Ольга','Наталья','Гульнара','Асель','Камила','Дана','Жанар','Светлана','Мария']
last_m = ['Ахметов','Сейтқалиев','Иванов','Петров','Смагулов','Касымов','Нурпеисов','Ким','Волков','Соколов','Жумабаев','Оспанов','Тулегенов','Беков','Попов','Исаев']
mid_m = ['Серикович','Ерланович','Асхатович','Иванович','Петрович','Маратович']
teachers = []
for i in range(14):
    fem = i % 2 == 1
    ln = random.choice(last_m) + ('а' if fem else ''); fn = random.choice(first_f if fem else first_m)
    mn = random.choice(mid_m)[:-2] + ('на' if fem else 'ич')
    teachers.append((i+1, 2+i, '%s %s %s' % (ln, fn, mn), 1 + i % 6,
                     random.choice(['Преподаватель','Старший преподаватель','Доцент','Профессор']),
                     '+7701%07d' % random.randint(1000000, 9999999), 'teacher%02d@smart.edu' % (i+1)))
# назначения: предмет s ведёт teacher s-1 и (s-1+5)%14
cands = {s[0]: sorted({s[0], (s[0] - 1 + 5) % 14 + 1}) for s in subjects}
assign = {}   # (subject, group) -> teacher
for g in groups:
    spec = g[1]
    for sub in curriculum[spec]:
        assign[(sub, g[0])] = random.choice(cands[sub])
ts_rows = [(i+1, t, s, g) for i, ((s, g), t) in enumerate(sorted(assign.items(), key=lambda x: (x[0][1], x[0][0])))]

# студенты
students = []; users = []
users.append((1, 'admin', H['admin'], 'admin@smart.edu', 1, True))
for t in teachers: users.append((t[1], 'teacher%02d' % t[0], H['teacher'], t[6], 2, True))
uid = 2 + len(teachers)
sid = 0
ability = {}
for g in groups:
    for k in range(6):
        sid += 1; fem = random.random() < 0.5
        ln = random.choice(last_m) + ('а' if fem else ''); fn = random.choice(first_f if fem else first_m)
        mn = random.choice(mid_m)[:-2] + ('на' if fem else 'ич')
        birth = dt.date(g[3] - 18 - random.randint(0, 2), random.randint(1, 12), random.randint(1, 28))
        login = 'student%03d' % sid
        users.append((uid, login, H['student'], login + '@smart.edu', 3, True))
        students.append((sid, uid, '%s %s %s' % (ln, fn, mn), birth, '+7747%07d' % random.randint(1000000, 9999999),
                         login + '@smart.edu', 'SU%d%04d' % (g[3] % 100, sid), g[0], g[3], 'active'))
        ability[sid] = random.choice([random.gauss(74, 12)] * 5 + [random.gauss(42, 6)])
        uid += 1
students[3] = students[3][:9] + ('academic_leave',)
users.append((uid, 'newuser', H['student'], 'newuser@smart.edu', 3, False))      # ожидает активации
users.append((uid+1, 'blocked_demo', H['student'], 'blocked@smart.edu', 3, True))  # заблокируем ниже

# расписание: недельный шаблон без конфликтов
slots = [(d, t) for d in range(5) for t in range(4)]
times = [('08:30','10:00'),('10:10','11:40'),('12:30','14:00'),('14:10','15:40')]
busy_t, busy_r, busy_g = set(), set(), set()
template = []
for g in groups:
    for sub in curriculum[g[1]]:
        for rep in range(2):
            random.shuffle(slots)
            for (d, t) in slots:
                tch = assign[(sub, g[0])]
                if (tch, d, t) in busy_t or (g[0], d, t) in busy_g: continue
                # у группы не более одной пары одной дисциплины в день
                if any(x[0] == g[0] and x[1] == sub and x[3] == d for x in template): continue
                room = next((r[0] for r in classrooms if (r[0], d, t) not in busy_r), None)
                if room is None: continue
                busy_t.add((tch, d, t)); busy_g.add((g[0], d, t)); busy_r.add((room, d, t))
                template.append((g[0], sub, tch, d, t, room, ['lecture','practice'][rep])); break
mondays = [dt.date(2026, 11, 16) + dt.timedelta(weeks=w) for w in range(6)]
lessons = []
for m in mondays:
    for (g, sub, tch, d, t, room, lt) in template:
        lessons.append((len(lessons)+1, g, sub, tch, room, m + dt.timedelta(days=d), times[t][0], times[t][1], lt))

# SQL
lines.append('-- Тестовые данные SMART UNIVERSITY (сгенерировано tools/gen_seed.py, seed=2026)')
lines.append('-- Демо-пароли: admin / Admin#2026; teacherNN / Teacher#2026; studentNNN / Student#2026')
lines.append('SET client_min_messages = warning;')
ins('faculties', ['faculty_id','name','dean'], faculties, True)
ins('specialties', ['specialty_id','faculty_id','code','name','years'], specialties, True)
ins('study_groups', ['group_id','specialty_id','name','admission_year'], groups, True)
ins('subjects', ['subject_id','code','name','credits','hours'], subjects, True)
ins('classrooms', ['room_id','number','building','capacity'], classrooms, True)
ins('curriculum', ['specialty_id','subject_id','semester'], curr_rows)
ins('users', ['user_id','login','password_hash','email','role_id','is_approved'], users, True)
ins('teachers', ['teacher_id','user_id','full_name','faculty_id','position','phone','email'], teachers, True)
ins('teacher_subjects', ['assignment_id','teacher_id','subject_id','group_id'], ts_rows, True)
# студенты: автозапись на дисциплины делает триггер students_autoenroll
ins('students', ['student_id','user_id','full_name','birth_date','phone','email','student_card_no','group_id','admission_year','status'], students, True)
ins('schedule', ['lesson_id','group_id','subject_id','teacher_id','room_id','lesson_date','start_time','end_time','lesson_type'], lessons, True)

# оценки и посещаемость
grades = []; att = []
today = dt.date(2026, 12, 14)
by_group = {}
for s in students: by_group.setdefault(s[7], []).append(s[0])
for g in groups:
    for sub in curriculum[g[1]]:
        tch = assign[(sub, g[0])]
        for st in by_group[g[0]]:
            for k in range(random.randint(3, 5)):
                sc = max(5, min(100, round(random.gauss(ability[st], 11), 1)))
                grades.append((st, sub, tch, ['current','current','midterm','current','final'][k], sc,
                               dt.date(2026, 11, 16) + dt.timedelta(days=random.randint(0, 25)),
                               None))
for l in lessons:
    if l[5] < today:
        for st in by_group[l[1]]:
            p = 0.93 if ability[st] > 60 else 0.55
            r = random.random()
            status = 'present' if r < p else random.choice(['absent','absent','late','excused'])
            att.append((l[0], st, status))
ins('grades', ['student_id','subject_id','teacher_id','grade_type','score','grade_date','comment'], grades)
ins('attendance', ['lesson_id','student_id','status'], att)

# экзамены
db_q = [('Какая нормальная форма устраняет транзитивные зависимости неключевых атрибутов?', [('Третья нормальная форма (3НФ)',1),('Первая нормальная форма (1НФ)',0),('Вторая нормальная форма (2НФ)',0),('Нормальная форма Бойса-Кодда',0)]),
 ('Какие команды управляют транзакциями в SQL?', [('COMMIT',1),('ROLLBACK',1),('SELECT',0),('TRUNCATE',0)]),
 ('Какое ограничение гарантирует уникальность значений и допускает NULL (в PostgreSQL)?', [('UNIQUE',1),('PRIMARY KEY',0),('CHECK',0),('FOREIGN KEY',0)]),
 ('Какой оператор показывает план выполнения запроса в PostgreSQL?', [('EXPLAIN',1),('DESCRIBE',0),('SHOW PLAN',0),('TRACE',0)]),
 ('Что ускоряют индексы?', [('Выборку и поиск строк',1),('Любые операции INSERT',0),('Резервное копирование',0),('Создание ролей',0)])]
math_q = [('Чему равна производная функции sin(x)?', [('cos(x)',1),('-cos(x)',0),('-sin(x)',0),('tg(x)',0)]),
 ('Чему равен определённый интеграл от 0 до 1 функции 2x?', [('1',1),('2',0),('0',0),('1/2',0)]),
 ('Какие из чисел простые?', [('2',1),('17',1),('9',0),('21',0)]),
 ('Сколько корней имеет уравнение x^2 - 4 = 0?', [('2',1),('0',0),('1',0),('4',0)]),
 ('Чему равен определитель единичной матрицы 3x3?', [('1',1),('0',0),('3',0),('-1',0)])]
exams_def = [(1, 1, 1, 'Рубежный контроль: Базы данных', db_q), (2, 1, 2, 'Рубежный контроль: Базы данных', db_q), (3, 2, 1, 'Тест: Математика', math_q)]
rows_e = []; rows_q = []; rows_a = []; qid = 0; aid = 0
for (eid, sub, grp, title, qs) in exams_def:
    rows_e.append((eid, sub, grp, assign[(sub, grp)], title, "now() - interval '1 day'", "now() + interval '60 days'", 20, 2, 50))
    for text, opts in qs:
        qid += 1; rows_q.append((qid, eid, text, 1))
        for (t, c) in opts:
            aid += 1; rows_a.append((aid, qid, t, bool(c)))
lines.append('INSERT INTO exams(exam_id,subject_id,group_id,created_by,title,start_time,available_until,duration_min,max_attempts,pass_percent) OVERRIDING SYSTEM VALUE VALUES')
lines.append(',\n'.join("  (%d,%d,%d,%d,%s,%s,%s,%d,%d,%d)" % (r[0], r[1], r[2], r[3], q(r[4]), r[5], r[6], r[7], r[8], r[9]) for r in rows_e) + ';')
ins('questions', ['question_id','exam_id','text','points'], rows_q, True)
ins('answers', ['answer_id','question_id','text','is_correct'], rows_a, True)

# уведомление от администрации, блокировка, настройки
lines.append("INSERT INTO notifications(user_id,sender_id,kind,title,body) SELECT user_id,1,'info','Добро пожаловать в SMART UNIVERSITY','Расписание и оценки доступны в личном кабинете.' FROM users WHERE role_id=3 AND user_id<=%d;" % (uid-1))
lines.append("UPDATE users SET is_blocked = true WHERE login = 'blocked_demo';")
# сброс идентификаторов
for t, pk in [('faculties','faculty_id'),('specialties','specialty_id'),('study_groups','group_id'),('subjects','subject_id'),('classrooms','room_id'),
              ('users','user_id'),('teachers','teacher_id'),('teacher_subjects','assignment_id'),('students','student_id'),('schedule','lesson_id'),
              ('exams','exam_id'),('questions','question_id'),('answers','answer_id')]:
    lines.append("SELECT setval(pg_get_serial_sequence('%s','%s'), (SELECT max(%s) FROM %s));" % (t, pk, pk, t))
lines.append("SELECT fn_recalc_all_ratings();")
lines.append("SELECT fn_refresh_debts();")
# чистый журнал: служебные записи начальной загрузки не нужны
lines.append("TRUNCATE audit_logs, grade_history;")
open(OUT, 'w', encoding='utf-8').write('\n'.join(lines) + '\n')
print('students', len(students), 'grades', len(grades), 'lessons', len(lessons), 'attendance', len(att), 'template', len(template), 'expected', len(groups)*10)
