"""Генерация ER-диаграммы из живой схемы БД (Graphviz). Результат: docs/ER_diagram.{png,svg,dot}"""
import psycopg2, os, subprocess, html
cn = psycopg2.connect(host=os.environ.get('PGHOST', 'localhost'), dbname='smart_university', user='su_admin', password='admin_demo_pwd'); c = cn.cursor()
c.execute("SELECT table_name FROM information_schema.tables WHERE table_schema='public' AND table_type='BASE TABLE' ORDER BY 1"); tables = [r[0] for r in c.fetchall()]
c.execute("SELECT table_name, column_name, data_type, is_nullable, character_maximum_length FROM information_schema.columns WHERE table_schema='public' ORDER BY table_name, ordinal_position")
cols = {}
for t, n, d, nl, ln in c.fetchall(): cols.setdefault(t, []).append((n, d.replace('character varying', 'varchar').replace('timestamp with time zone', 'timestamptz').replace('integer', 'int'), nl == 'NO'))
c.execute("""SELECT tc.table_name, kcu.column_name, tc.constraint_type FROM information_schema.table_constraints tc
 JOIN information_schema.key_column_usage kcu USING (constraint_name, table_schema) WHERE tc.table_schema='public' AND tc.constraint_type IN ('PRIMARY KEY','UNIQUE')""")
pk = set(); uq = set()
for t, col, ty in c.fetchall(): (pk if ty == 'PRIMARY KEY' else uq).add((t, col))
c.execute("""SELECT conrelid::regclass::text, confrelid::regclass::text, a.attname FROM pg_constraint k JOIN pg_attribute a ON a.attrelid=k.conrelid AND a.attnum = ANY(k.conkey) WHERE contype='f' AND connamespace='public'::regnamespace""")
fks = c.fetchall(); fkcols = {(t, col) for t, _, col in fks}
groups = {'Пользователи и безопасность': ['roles', 'users', 'login_history', 'audit_logs', 'app_settings', 'deleted_archive'],
          'Оргструктура': ['faculties', 'specialties', 'study_groups', 'classrooms'],
          'Люди': ['students', 'teachers'],
          'Учебный процесс': ['subjects', 'curriculum', 'teacher_subjects', 'enrollments', 'schedule'],
          'Журнал': ['grades', 'grade_history', 'attendance', 'student_rating', 'academic_debts', 'notifications'],
          'Экзамены': ['exams', 'questions', 'answers', 'exam_attempts', 'attempt_answers', 'exam_results']}
colors = {'Пользователи и безопасность': '#fde2e2', 'Оргструктура': '#e2f0fd', 'Люди': '#e8f8e0', 'Учебный процесс': '#fff3cd', 'Журнал': '#efe2fd', 'Экзамены': '#ffe8d1'}
dot = ['digraph ER {', 'rankdir=LR; splines=true; nodesep=0.35; ranksep=1.1; fontname="Helvetica"; node [shape=plaintext fontname="Helvetica" fontsize=10]; edge [color="#555566" arrowsize=0.7];']
for gi, (g, ts) in enumerate(groups.items()):
    dot.append('subgraph cluster_%d { label="%s"; style="rounded,filled"; color="#bbbbbb"; fillcolor="#fafafa"; fontsize=14;' % (gi, g))
    for t in ts:
        rows = ''.join('<TR><TD ALIGN="LEFT" PORT="%s"><B>%s</B>%s</TD><TD ALIGN="LEFT"><FONT COLOR="#666666">%s</FONT></TD></TR>' % (
            n, html.escape(('🔑 ' if (t, n) in pk else '🔗 ' if (t, n) in fkcols else '') + n) if False else (('PK ' if (t, n) in pk else 'FK ' if (t, n) in fkcols else '') + n),
            '' if nn else '?', d) for n, d, nn in cols[t])
        dot.append('%s [label=<<TABLE BORDER="1" CELLBORDER="0" CELLSPACING="0" CELLPADDING="3" BGCOLOR="white"><TR><TD COLSPAN="2" BGCOLOR="%s"><B>%s</B></TD></TR>%s</TABLE>>];' % (t, colors[g], t, rows))
    dot.append('}')
for src, dst, col in fks:
    if src != 'public.' + src.split('.')[-1] and False: pass
    dot.append('%s:%s -> %s [arrowhead=crow, arrowtail=tee, dir=both, label=""];' % (src.split('.')[-1], col, dst.split('.')[-1]))
dot.append('}')
base = os.path.join(os.path.dirname(__file__), '..', 'docs', 'ER_diagram')
open(base + '.dot', 'w').write('\n'.join(dot))
for fmt in ('png', 'svg'): subprocess.run(['dot', '-T' + fmt, '-Gdpi=110', base + '.dot', '-o', base + '.' + fmt], check=True)
print(len(tables), 'таблиц,', len(fks), 'внешних ключей')
