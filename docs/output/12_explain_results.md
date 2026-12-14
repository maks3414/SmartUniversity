| № | Запрос | Без индекса, мс | Метод до | С индексом, мс | Метод после | Ускорение |
|---|---|---|---|---|---|---|
| Q1 | Оценки студента по дисциплине (журнал) | 2.086 | Bitmap Heap Scan on grades | 0.019 | Bitmap Heap Scan on grades | ×109.8 |
| Q2 | Поиск студента по префиксу ФИО | 1.879 | Seq Scan on students | 0.059 | Bitmap Heap Scan on students | ×31.8 |
| Q3 | Посещаемость одного студента | 4.133 | Seq Scan on attendance | 0.023 | Bitmap Heap Scan on attendance | ×179.7 |
| Q4 | Журнал аудита: последние записи по таблице | 3.401 | Seq Scan on audit_logs | 0.018 | Index Scan using idx_audit_table_time on audit_logs | ×188.9 |
| Q5 | Расписание преподавателя на период | 0.036 | Seq Scan on schedule | 0.013 | Bitmap Heap Scan on schedule | ×2.8 |
| Q6 | Список студентов группы с рейтингом (страница отчёта) | 1.087 | Seq Scan on student_rating r | 0.902 | Seq Scan on student_rating r | ×1.2 |

### Q1 — Оценки студента по дисциплине (журнал)
```sql
SELECT avg(score) FROM grades WHERE student_id = 4321 AND subject_id = 2
```
ДО (без индекса idx_grades_student_subj):
```
Aggregate  (cost=1627.71..1627.72 rows=1 width=32) (actual time=2.069..2.070 rows=1 loops=1)
  Buffers: shared hit=1031
  ->  Bitmap Heap Scan on grades  (cost=262.10..1627.70 rows=4 width=6) (actual time=0.718..2.058 rows=4 loops=1)
        Recheck Cond: (subject_id = 2)
        Filter: (student_id = 4321)
        Rows Removed by Filter: 24280
        Heap Blocks: exact=1010
        Buffers: shared hit=1031
        ->  Bitmap Index Scan on idx_grades_subject  (cost=0.00..262.10 rows=23707 width=0) (actual time=0.311..0.311 rows=24284 loops=1)
              Index Cond: (subject_id = 2)
              Buffers: shared hit=21
Planning Time: 0.046 ms
Execution Time: 2.086 ms
```
ПОСЛЕ (CREATE INDEX idx_grades_student_subj ON grades(student_id, subject_id)):
```
Aggregate  (cost=19.65..19.66 rows=1 width=32) (actual time=0.010..0.010 rows=1 loops=1)
  Buffers: shared hit=6
  ->  Bitmap Heap Scan on grades  (cost=4.33..19.64 rows=4 width=6) (actual time=0.005..0.006 rows=4 loops=1)
        Recheck Cond: ((student_id = 4321) AND (subject_id = 2))
        Heap Blocks: exact=4
        Buffers: shared hit=6
        ->  Bitmap Index Scan on idx_grades_student_subj  (cost=0.00..4.33 rows=4 width=0) (actual time=0.003..0.003 rows=4 loops=1)
              Index Cond: ((student_id = 4321) AND (subject_id = 2))
              Buffers: shared hit=2
Planning Time: 0.031 ms
Execution Time: 0.019 ms
```

### Q2 — Поиск студента по префиксу ФИО
```sql
SELECT student_id, full_name FROM students WHERE lower(full_name) LIKE 'нагрузкин студент №50%'
```
ДО (без индекса idx_students_name):
```
Seq Scan on students  (cost=0.00..202.08 rows=30 width=45) (actual time=0.041..1.870 rows=111 loops=1)
  Filter: (lower((full_name)::text) ~~ 'нагрузкин студент №50%'::text)
  Rows Removed by Filter: 5961
  Buffers: shared hit=111
Planning Time: 0.024 ms
Execution Time: 1.879 ms
```
ПОСЛЕ (CREATE INDEX idx_students_name ON students(lower(full_name) text_pattern_ops)):
```
Bitmap Heap Scan on students  (cost=9.51..127.16 rows=123 width=45) (actual time=0.008..0.072 rows=111 loops=1)
  Filter: (lower((full_name)::text) ~~ 'нагрузкин студент №50%'::text)
  Heap Blocks: exact=5
  Buffers: shared hit=8
  ->  Bitmap Index Scan on idx_students_name  (cost=0.00..9.48 rows=120 width=0) (actual time=0.005..0.005 rows=111 loops=1)
        Index Cond: ((lower((full_name)::text) ~>=~ 'нагрузкин студент №50'::text) AND (lower((full_name)::text) ~<~ 'нагрузкин студент №51'::text))
        Buffers: shared hit=3
Planning Time: 0.027 ms
Execution Time: 0.079 ms
```

### Q3 — Посещаемость одного студента
```sql
SELECT status, count(*) FROM attendance WHERE student_id = 4321 GROUP BY status
```
ДО (без индекса idx_attendance_student):
```
GroupAggregate  (cost=2537.24..2537.45 rows=4 width=15) (actual time=4.116..4.119 rows=4 loops=1)
  Group Key: status
  Buffers: shared hit=857
  ->  Sort  (cost=2537.24..2537.30 rows=22 width=7) (actual time=4.109..4.111 rows=21 loops=1)
        Sort Key: status
        Sort Method: quicksort  Memory: 25kB
        Buffers: shared hit=857
        ->  Seq Scan on attendance  (cost=0.00..2536.75 rows=22 width=7) (actual time=0.860..4.098 rows=21 loops=1)
              Filter: (student_id = 4321)
              Rows Removed by Filter: 134359
              Buffers: shared hit=857
Planning Time: 0.053 ms
Execution Time: 4.133 ms
```
ПОСЛЕ (CREATE INDEX idx_attendance_student ON attendance(student_id)):
```
GroupAggregate  (cost=82.66..82.86 rows=4 width=15) (actual time=0.015..0.018 rows=4 loops=1)
  Group Key: status
  Buffers: shared hit=23
  ->  Sort  (cost=82.66..82.71 rows=22 width=7) (actual time=0.013..0.014 rows=21 loops=1)
        Sort Key: status
        Sort Method: quicksort  Memory: 25kB
        Buffers: shared hit=23
        ->  Bitmap Heap Scan on attendance  (cost=4.47..82.17 rows=22 width=7) (actual time=0.003..0.010 rows=21 loops=1)
              Recheck Cond: (student_id = 4321)
              Heap Blocks: exact=21
              Buffers: shared hit=23
              ->  Bitmap Index Scan on idx_attendance_student  (cost=0.00..4.46 rows=22 width=0) (actual time=0.002..0.002 rows=21 loops=1)
                    Index Cond: (student_id = 4321)
                    Buffers: shared hit=2
Planning Time: 0.015 ms
Execution Time: 0.023 ms
```

### Q4 — Журнал аудита: последние записи по таблице
```sql
SELECT * FROM audit_logs WHERE table_name = 'grades' ORDER BY created_at DESC LIMIT 50
```
ДО (без индекса idx_audit_table_time):
```
Limit  (cost=2095.92..2096.05 rows=50 width=161) (actual time=3.383..3.389 rows=50 loops=1)
  Buffers: shared hit=1060
  ->  Sort  (cost=2095.92..2126.85 rows=12370 width=161) (actual time=3.382..3.384 rows=50 loops=1)
        Sort Key: created_at DESC
        Sort Method: top-N heapsort  Memory: 37kB
        Buffers: shared hit=1060
        ->  Seq Scan on audit_logs  (cost=0.00..1685.00 rows=12370 width=161) (actual time=0.003..2.549 rows=12500 loops=1)
              Filter: ((table_name)::text = 'grades'::text)
              Rows Removed by Filter: 37500
              Buffers: shared hit=1060
Planning Time: 0.051 ms
Execution Time: 3.401 ms
```
ПОСЛЕ (CREATE INDEX idx_audit_table_time ON audit_logs(table_name, created_at DESC)):
```
Limit  (cost=0.41..18.83 rows=50 width=161) (actual time=0.003..0.013 rows=50 loops=1)
  Buffers: shared hit=9
  ->  Index Scan using idx_audit_table_time on audit_logs  (cost=0.41..4537.74 rows=12318 width=161) (actual time=0.003..0.010 rows=50 loops=1)
        Index Cond: ((table_name)::text = 'grades'::text)
        Buffers: shared hit=9
Planning Time: 0.015 ms
Execution Time: 0.018 ms
```

### Q5 — Расписание преподавателя на период
```sql
SELECT * FROM schedule WHERE teacher_id = 3 AND lesson_date BETWEEN '2026-12-07' AND '2026-12-20' ORDER BY lesson_date, start_time
```
ДО (без индекса idx_schedule_teacher_date):
```
Sort  (cost=20.82..20.85 rows=12 width=48) (actual time=0.033..0.033 rows=12 loops=1)
  Sort Key: lesson_date, start_time
  Sort Method: quicksort  Memory: 25kB
  Buffers: shared hit=8
  ->  Seq Scan on schedule  (cost=0.00..20.60 rows=12 width=48) (actual time=0.015..0.031 rows=12 loops=1)
        Filter: ((lesson_date >= '2026-12-07'::date) AND (lesson_date <= '2026-12-20'::date) AND (teacher_id = 3))
        Rows Removed by Filter: 708
        Buffers: shared hit=8
Planning Time: 0.019 ms
Execution Time: 0.036 ms
```
ПОСЛЕ (CREATE INDEX idx_schedule_teacher_date ON schedule(teacher_id, lesson_date, start_time)):
```
Sort  (cost=13.21..13.24 rows=12 width=48) (actual time=0.008..0.009 rows=12 loops=1)
  Sort Key: lesson_date, start_time
  Sort Method: quicksort  Memory: 25kB
  Buffers: shared hit=5
  ->  Bitmap Heap Scan on schedule  (cost=4.43..12.99 rows=12 width=48) (actual time=0.004..0.005 rows=12 loops=1)
        Recheck Cond: ((teacher_id = 3) AND (lesson_date >= '2026-12-07'::date) AND (lesson_date <= '2026-12-20'::date))
        Heap Blocks: exact=3
        Buffers: shared hit=5
        ->  Bitmap Index Scan on idx_schedule_teacher_date  (cost=0.00..4.43 rows=12 width=0) (actual time=0.002..0.002 rows=12 loops=1)
              Index Cond: ((teacher_id = 3) AND (lesson_date >= '2026-12-07'::date) AND (lesson_date <= '2026-12-20'::date))
              Buffers: shared hit=2
Planning Time: 0.024 ms
Execution Time: 0.045 ms
```

### Q6 — Список студентов группы с рейтингом (страница отчёта)
```sql
SELECT s.full_name, r.rating FROM students s JOIN student_rating r USING(student_id) WHERE s.group_id = 5 ORDER BY r.rating DESC LIMIT 20
```
ДО (без индекса idx_students_group):
```
Limit  (cost=333.36..333.41 rows=20 width=47) (actual time=1.123..1.126 rows=20 loops=1)
  Buffers: shared hit=161
  ->  Sort  (cost=333.36..334.62 rows=506 width=47) (actual time=1.122..1.124 rows=20 loops=1)
        Sort Key: r.rating DESC
        Sort Method: top-N heapsort  Memory: 28kB
        Buffers: shared hit=161
        ->  Hash Join  (cost=193.22..319.90 rows=506 width=47) (actual time=0.336..1.052 rows=506 loops=1)
              Hash Cond: (r.student_id = s.student_id)
              Buffers: shared hit=161
              ->  Seq Scan on student_rating r  (cost=0.00..110.72 rows=6072 width=10) (actual time=0.001..0.268 rows=6072 loops=1)
                    Buffers: shared hit=50
              ->  Hash  (cost=186.90..186.90 rows=506 width=45) (actual time=0.330..0.330 rows=506 loops=1)
                    Buckets: 1024  Batches: 1  Memory Usage: 48kB
                    Buffers: shared hit=111
                    ->  Seq Scan on students s  (cost=0.00..186.90 rows=506 width=45) (actual time=0.002..0.279 rows=506 loops=1)
                          Filter: (group_id = 5)
                          Rows Removed by Filter: 5566
                          Buffers: shared hit=111
Planning:
  Buffers: shared hit=12
Planning Time: 0.108 ms
Execution Time: 1.134 ms
```
ПОСЛЕ (CREATE INDEX idx_students_group ON students(group_id)):
```
Limit  (cost=271.99..272.04 rows=20 width=47) (actual time=1.046..1.048 rows=20 loops=1)
  Buffers: shared hit=164
  ->  Sort  (cost=271.99..273.25 rows=506 width=47) (actual time=1.045..1.047 rows=20 loops=1)
        Sort Key: r.rating DESC
        Sort Method: top-N heapsort  Memory: 28kB
        Buffers: shared hit=164
        ->  Hash Join  (cost=131.85..258.52 rows=506 width=47) (actual time=0.280..0.977 rows=506 loops=1)
              Hash Cond: (r.student_id = s.student_id)
              Buffers: shared hit=164
              ->  Seq Scan on student_rating r  (cost=0.00..110.72 rows=6072 width=10) (actual time=0.001..0.285 rows=6072 loops=1)
                    Buffers: shared hit=50
              ->  Hash  (cost=125.53..125.53 rows=506 width=45) (actual time=0.274..0.274 rows=506 loops=1)
                    Buckets: 1024  Batches: 1  Memory Usage: 48kB
                    Buffers: shared hit=114
                    ->  Bitmap Heap Scan on students s  (cost=8.20..125.53 rows=506 width=45) (actual time=0.015..0.216 rows=506 loops=1)
                          Recheck Cond: (group_id = 5)
                          Heap Blocks: exact=111
                          Buffers: shared hit=114
                          ->  Bitmap Index Scan on idx_students_group  (cost=0.00..8.08 rows=506 width=0) (actual time=0.008..0.008 rows=506 loops=1)
                                Index Cond: (group_id = 5)
                                Buffers: shared hit=3
Planning:
  Buffers: shared hit=12
Planning Time: 0.079 ms
Execution Time: 1.058 ms
```
