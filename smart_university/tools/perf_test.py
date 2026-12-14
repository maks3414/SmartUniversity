"""Оптимизация и нагрузочное тестирование (зад. 8-10 и доп. 10).
Запуск: PGHOST=... python tools/perf_test.py [база]  (по умолчанию smart_university_load; нужен суперпользователь postgres)
Для каждого запроса: EXPLAIN (ANALYZE, BUFFERS) без индекса и с индексом; затем pgbench (параллельные клиенты)."""
import psycopg2, re, subprocess, sys, os, json
DB = sys.argv[1] if len(sys.argv) > 1 else 'smart_university_load'
HOST = os.environ.get('PGHOST', 'localhost')
cn = psycopg2.connect(host=HOST, dbname=DB, user='postgres'); cn.autocommit = True; cur = cn.cursor()
Q = [
 ('Q1', 'Оценки студента по дисциплине (журнал)', "SELECT avg(score) FROM grades WHERE student_id = 4321 AND subject_id = 2", 'idx_grades_student_subj', 'grades(student_id, subject_id)'),
 ('Q2', 'Поиск студента по префиксу ФИО', "SELECT student_id, full_name FROM students WHERE lower(full_name) LIKE 'нагрузкин студент №50%'", 'idx_students_name', 'students(lower(full_name) text_pattern_ops)'),
 ('Q3', 'Посещаемость одного студента', "SELECT status, count(*) FROM attendance WHERE student_id = 4321 GROUP BY status", 'idx_attendance_student', 'attendance(student_id)'),
 ('Q4', 'Журнал аудита: последние записи по таблице', "SELECT * FROM audit_logs WHERE table_name = 'grades' ORDER BY created_at DESC LIMIT 50", 'idx_audit_table_time', 'audit_logs(table_name, created_at DESC)'),
 ('Q5', 'Расписание преподавателя на период', "SELECT * FROM schedule WHERE teacher_id = 3 AND lesson_date BETWEEN '2026-12-07' AND '2026-12-20' ORDER BY lesson_date, start_time", 'idx_schedule_teacher_date', 'schedule(teacher_id, lesson_date, start_time)'),
 ('Q6', 'Список студентов группы с рейтингом (страница отчета)', "SELECT s.full_name, r.rating FROM students s JOIN student_rating r USING(student_id) WHERE s.group_id = 5 ORDER BY r.rating DESC LIMIT 20", 'idx_students_group', 'students(group_id)'),
]
def explain(sql):
    cur.execute('EXPLAIN (ANALYZE, BUFFERS) ' + sql); lines = [r[0] for r in cur.fetchall()]
    t = float(re.search(r'Execution Time: ([\d.]+)', '\n'.join(lines)).group(1)); return t, lines
def best(sql, n=5):
    ts = []; last = None
    for _ in range(n): t, last = explain(sql); ts.append(t)
    return min(ts), last
out = []; md = ['| № | Запрос | Без индекса, мс | Метод до | С индексом, мс | Метод после | Ускорение |', '|---|---|---|---|---|---|---|']
full = []
for qid, title, sql, idx, ddl in Q:
    cur.execute('DROP INDEX IF EXISTS %s' % idx); cur.execute('ANALYZE')
    t0, p0 = best(sql)
    cur.execute('CREATE INDEX %s ON %s' % (idx, ddl)); cur.execute('ANALYZE')
    t1, p1 = best(sql)
    node = lambda p: re.sub(r'\s*\(cost.*', '', next((l for l in p if re.search(r'Scan|Index', l)), p[0]).strip().lstrip('->').strip())
    md.append('| %s | %s | %.3f | %s | %.3f | %s | ×%.1f |' % (qid, title, t0, node(p0), t1, node(p1), t0 / max(t1, 0.001)))
    full.append('### %s - %s\n```sql\n%s\n```\nДО (без индекса %s):\n```\n%s\n```\nПОСЛЕ (CREATE INDEX %s ON %s):\n```\n%s\n```\n' % (qid, title, sql, idx, '\n'.join(p0), idx, ddl, '\n'.join(p1)))
print('\n'.join(md))
open(os.path.join(os.path.dirname(__file__), '..', 'docs', 'output', '12_explain_results.md'), 'w').write('\n'.join(md) + '\n\n' + '\n'.join(full))
# pgbench
script = "\\set sid random(1, 6000)\n\\set gid random(1, 12)\nSELECT avg(score) FROM grades WHERE student_id = :sid;\nSELECT status, count(*) FROM attendance WHERE student_id = :sid GROUP BY status;\nSELECT s.full_name, r.rating FROM students s JOIN student_rating r USING(student_id) WHERE s.group_id = :gid ORDER BY r.rating DESC LIMIT 20;\n"
open('/tmp/pgb.sql', 'w').write(script)
def bench(label):
    r = subprocess.run(['pgbench', '-h', HOST, '-U', 'postgres', '-n', '-f', '/tmp/pgb.sql', '-c', '10', '-j', '2', '-T', '10', DB], capture_output=True, text=True)
    tps = re.search(r'tps = ([\d.]+)', r.stdout).group(1); lat = re.search(r'latency average = ([\d.]+) ms', r.stdout).group(1)
    return label, float(tps), float(lat)
for idx in ('idx_grades_student_subj', 'idx_attendance_student', 'idx_students_group'): cur.execute('DROP INDEX IF EXISTS ' + idx)
cur.execute('ANALYZE'); b0 = bench('без индексов')
cur.execute('CREATE INDEX idx_grades_student_subj ON grades(student_id, subject_id)'); cur.execute('CREATE INDEX idx_attendance_student ON attendance(student_id)'); cur.execute('CREATE INDEX idx_students_group ON students(group_id)'); cur.execute('ANALYZE')
b1 = bench('с индексами')
t = '\n| Сценарий (10 клиентов, 10 с, 3 запроса в транзакции) | TPS | Средняя задержка, мс |\n|---|---|---|\n' + '\n'.join('| %s | %.0f | %.2f |' % x for x in (b0, b1)) + '\n'
print(t); open(os.path.join(os.path.dirname(__file__), '..', 'docs', 'output', '13_pgbench.md'), 'w').write(t)
