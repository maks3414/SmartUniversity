"""Презентация проекта -> docs/SMART_UNIVERSITY_презентация.pptx"""
import os, json
from pptx import Presentation
from pptx.util import Inches, Pt, Emu
from pptx.dml.color import RGBColor
from pptx.enum.shapes import MSO_SHAPE
from pptx.enum.text import PP_ALIGN, MSO_ANCHOR
ROOT = os.path.join(os.path.dirname(__file__), '..'); DOCS = os.path.join(ROOT, 'docs')
NAVY, GOLD, INK, GREY, LIGHT = RGBColor(0x14, 0x1E, 0x3C), RGBColor(0xFF, 0xC1, 0x07), RGBColor(0x22, 0x2B, 0x3A), RGBColor(0x66, 0x6F, 0x80), RGBColor(0xF1, 0xF4, 0xF9)
pr = Presentation(); pr.slide_width, pr.slide_height = Inches(13.333), Inches(7.5)
blank = pr.slide_layouts[6]
def tx(sl, x, y, w, h, text, size=18, bold=False, color=INK, align=PP_ALIGN.LEFT, anchor=MSO_ANCHOR.TOP):
    tb = sl.shapes.add_textbox(Inches(x), Inches(y), Inches(w), Inches(h)); tf = tb.text_frame; tf.word_wrap = True; tf.vertical_anchor = anchor
    lines = text if isinstance(text, list) else [text]
    for i, l in enumerate(lines):
        p = tf.paragraphs[0] if i == 0 else tf.add_paragraph(); p.alignment = align
        r = p.add_run(); r.text = l; r.font.size = Pt(size); r.font.bold = bold; r.font.color.rgb = color; r.font.name = 'Calibri'
        p.space_after = Pt(6)
    return tb
def rect(sl, x, y, w, h, fill, line=None):
    s = sl.shapes.add_shape(MSO_SHAPE.RECTANGLE, Inches(x), Inches(y), Inches(w), Inches(h)); s.fill.solid(); s.fill.fore_color.rgb = fill
    if line is None: s.line.fill.background()
    else: s.line.color.rgb = line
    s.shadow.inherit = False; return s
def slide(title, n):
    sl = pr.slides.add_slide(blank); rect(sl, 0, 0, 13.333, 1.05, NAVY); rect(sl, 0, 1.05, 13.333, 0.06, GOLD)
    tx(sl, 0.6, 0.18, 11, 0.75, title, 30, True, RGBColor(255, 255, 255), anchor=MSO_ANCHOR.MIDDLE)
    tx(sl, 12.2, 7.05, 1, 0.3, str(n), 11, False, GREY, PP_ALIGN.RIGHT); return sl
def bullets(sl, x, y, w, items, size=18):
    tb = sl.shapes.add_textbox(Inches(x), Inches(y), Inches(w), Inches(5.5)); tf = tb.text_frame; tf.word_wrap = True
    for i, it in enumerate(items):
        p = tf.paragraphs[0] if i == 0 else tf.add_paragraph(); p.space_after = Pt(10)
        head, _, rest = it.partition('::')
        if rest:
            r = p.add_run(); r.text = '▸ ' + head + ' '; r.font.bold = True; r.font.size = Pt(size); r.font.color.rgb = NAVY
            r2 = p.add_run(); r2.text = rest.strip(); r2.font.size = Pt(size); r2.font.color.rgb = INK
        else:
            r = p.add_run(); r.text = '▸ ' + it; r.font.size = Pt(size); r.font.color.rgb = INK
def stat(sl, x, y, num, label, w=2.9):
    rect(sl, x, y, w, 1.5, LIGHT); tx(sl, x, y + 0.1, w, 0.8, str(num), 40, True, NAVY, PP_ALIGN.CENTER); tx(sl, x, y + 0.9, w, 0.5, label, 14, False, GREY, PP_ALIGN.CENTER)
def pic(sl, path, x, y, w=None, h=None):
    kw = {}
    if w: kw['width'] = Inches(w)
    if h: kw['height'] = Inches(h)
    return sl.shapes.add_picture(path, Inches(x), Inches(y), **kw)
def table(sl, x, y, w, head, rows, colw, size=13):
    t = sl.shapes.add_table(len(rows) + 1, len(head), Inches(x), Inches(y), Inches(w), Inches(0.4 * (len(rows) + 1))).table
    for i, cw in enumerate(colw): t.columns[i].width = Inches(cw)
    for j, h in enumerate(head):
        c = t.cell(0, j); c.text = h; c.fill.solid(); c.fill.fore_color.rgb = NAVY
        for p in c.text_frame.paragraphs:
            for r in p.runs: r.font.size = Pt(size); r.font.bold = True; r.font.color.rgb = RGBColor(255, 255, 255)
    for i, row in enumerate(rows, 1):
        for j, v in enumerate(row):
            c = t.cell(i, j); c.text = str(v); c.fill.solid(); c.fill.fore_color.rgb = LIGHT if i % 2 else RGBColor(255, 255, 255)
            for p in c.text_frame.paragraphs:
                for r in p.runs: r.font.size = Pt(size); r.font.color.rgb = INK

res = json.load(open(os.path.join(ROOT, 'tests', 'results.json'), encoding='utf-8')); npass = sum(1 for r in res if r[3] == 'PASS')
# 1 титул
sl = pr.slides.add_slide(blank); rect(sl, 0, 0, 13.333, 7.5, NAVY); rect(sl, 0.8, 3.55, 2.2, 0.07, GOLD)
tx(sl, 0.8, 1.6, 11, 1.2, 'SMART UNIVERSITY', 60, True, RGBColor(255, 255, 255))
tx(sl, 0.8, 2.75, 11, 0.8, 'Интеллектуальная информационная система управления университетом', 24, False, GOLD)
tx(sl, 0.8, 3.9, 11, 1.5, ['Проектная работа по дисциплине «Системы управления базами данных»', 'Python · Flask · PostgreSQL 16'], 18, False, RGBColor(0xC8, 0xD0, 0xE0))
tx(sl, 0.8, 6.3, 11, 0.5, 'Студент: ____________________   Группа: ________   Преподаватель: ____________________', 14, False, RGBColor(0x9A, 0xA5, 0xBC))
# 2 цель и архитектура
sl = slide('Цель и архитектура', 2)
bullets(sl, 0.6, 1.5, 6.2, ['Задача:: автоматизировать учёт студентов, преподавателей, расписания, оценок, посещаемости и онлайн-экзаменов', 'Главный принцип:: правила целостности и безопасности живут в СУБД, а не только в приложении', 'Роли:: администратор, преподаватель, студент (+ роль СУБД «только чтение»)', 'Приложение работает под ролью БД пользователя:: SET LOCAL ROLE + RLS → права действуют даже при обходе интерфейса'], 17)
for i, (t, s) in enumerate([('Браузер', 'HTML · Bootstrap · JS-таймер экзамена'), ('Flask', 'маршруты · шаблоны · сессии · CSRF'), ('PostgreSQL 16', '29 таблиц · триггеры · RLS · функции')]):
    rect(sl, 7.4, 1.6 + i * 1.7, 5.3, 1.25, LIGHT if i != 2 else NAVY); tx(sl, 7.6, 1.68 + i * 1.7, 5, 0.5, t, 22, True, NAVY if i != 2 else GOLD); tx(sl, 7.6, 2.2 + i * 1.7, 5, 0.5, s, 14, False, INK if i != 2 else RGBColor(255, 255, 255))
    if i < 2: tx(sl, 9.6, 2.78 + i * 1.7, 1, 0.4, '▼', 18, False, GREY, PP_ALIGN.CENTER)
# 3 ER
sl = slide('ER-диаграмма: 29 таблиц, 43 внешних ключа', 3)
pic(sl, os.path.join(DOCS, 'ER_diagram.png'), 3.3, 1.2, h=6.2)
bullets(sl, 0.4, 1.4, 3.0, ['6 модулей:: пользователи, оргструктура, люди, учебный процесс, журнал, экзамены', '3НФ:: без транзитивных зависимостей', 'Кэши:: student_rating, academic_debts — осознанная денормализация', 'Диаграмма строится из живой схемы'], 13)
# 4 объекты БД
sl = slide('Объекты базы данных', 4)
for i, (n, l) in enumerate([(29, 'таблиц'), (11, 'представлений'), (32, 'функций и процедур'), (15, 'триггеров'), (68, 'индексов (22 доп.)'), (27, 'политик RLS')]):
    stat(sl, 0.6 + (i % 3) * 4.1, 1.5 + (i // 3) * 1.8, n, l, 3.8)
bullets(sl, 0.6, 5.2, 12, ['Триггеры:: конфликты расписания · оценка без записи на дисциплину · история оценок · аудит · блокировка ответов после дедлайна · автопересчёт рейтинга · архив удалённых', 'Функции:: средний балл, % посещаемости, рейтинг, топ-N, долги, проверка и завершение экзамена'], 15)
# 5 безопасность
sl = slide('Роли СУБД и разграничение доступа', 5)
table(sl, 0.6, 1.5, 12.1, ['Роль СУБД', 'Может', 'Не может'], [
 ['su_admin', 'Всё в БД (владелец, не суперпользователь)', '—'], ['su_teacher', 'Ставить оценки и отмечать посещаемость в СВОИХ группах/дисциплинах; создавать экзамены', 'DELETE студентов/оценок; читать users; менять чужие данные'],
 ['su_student', 'Читать только свои данные; проходить экзамен через функции', 'Видеть is_correct; писать оценки'], ['su_reader', 'SELECT по данным', 'Любая запись; читать хеши паролей']], [2.2, 5.3, 4.6], 14)
bullets(sl, 0.6, 4.7, 12, ['Тест:: преподаватель пытается поставить оценку чужой группе → отказ (триггер + RLS), UPDATE чужой оценки → 0 строк', 'Веб:: хеш scrypt · автоблокировка после 5 ошибок · активация администратором · CSRF · параметризованные запросы'], 15)
# 6 веб: журнал
sl = slide('Электронный журнал преподавателя', 6)
pic(sl, os.path.join(DOCS, 'screens', 'journal.png'), 0.5, 1.4, w=7.6)
bullets(sl, 8.4, 1.5, 4.5, ['Только свои пары «группа — дисциплина»', 'Средний балл и % посещаемости считает БД', 'Правка оценки → запись в grade_history (кто, когда, было/стало)', 'Оценка студенту, не записанному на дисциплину, невозможна'], 15)
# 7 кабинет студента
sl = slide('Личный кабинет студента', 7)
pic(sl, os.path.join(DOCS, 'screens', 'student_home.png'), 0.5, 1.4, w=7.6)
bullets(sl, 8.4, 1.5, 4.5, ['Оценки, посещаемость, расписание, место в рейтинге', 'Академические задолженности по правилам из настроек', 'Автоуведомление при низком среднем балле (триггер)', 'Студент видит только свои строки — RLS'], 15)
# 8 экзамены
sl = slide('Экзаменационная система', 8)
bullets(sl, 0.6, 1.5, 6.3, ['Окно доступа + длительность + лимит попыток:: проверяет fn_start_attempt', 'Один или несколько верных ответов:: вопрос засчитан, если множество выбранных = множеству правильных', 'Автопроверка:: fn_finish_attempt пишет результат в exam_results', 'Контроль времени:: после дедлайна попытка закрывается, а триггер запрещает менять ответы даже прямым SQL', 'is_correct скрыт от студента:: права на уровне колонки'], 16)
pic(sl, os.path.join(DOCS, 'screens', 'student_exams.png'), 7.2, 1.5, w=5.7)
tx(sl, 7.2, 5.3, 5.7, 1.2, 'Тесты E01–E10: старт, автопроверка 80 %, лимит попыток, ответ после дедлайна, закрытие просроченных, чужой экзамен', 13, False, GREY)
# 9 администрирование
sl = slide('Резервное копирование и восстановление', 9)
bullets(sl, 0.6, 1.5, 6.2, ['Копия:: pg_dump -Fc (+ текстовый SQL), хранится 14 копий, архив проверяется pg_restore --list', 'Восстановление:: tools/restore.sh в новую БД и сверка числа строк', 'Сценарий аварии:: TRUNCATE оценок и посещаемости → восстановление из копии', 'После восстановления:: данные, триггеры, представления и RLS на месте, 64 теста проходят'], 16)
table(sl, 7.2, 1.6, 5.6, ['Шаг', 'grades', 'attendance'], [['До аварии', '1 428', '2 880'], ['После аварии', '0', '0'], ['После восстановления', '1 428', '2 880']], [2.6, 1.5, 1.5], 14)
tx(sl, 7.2, 3.6, 5.6, 1.5, 'Журналирование: audit_logs (INSERT/UPDATE/DELETE, jsonb), grade_history, login_history', 14, False, GREY)
# 10 оптимизация
sl = slide('Оптимизация: EXPLAIN и нагрузочный тест', 10)
tx(sl, 0.6, 1.3, 12, 0.5, 'Нагрузочная копия: 6 072 студента · 121 428 оценок · 134 380 отметок посещаемости · 50 000 записей аудита', 15, False, GREY)
table(sl, 0.6, 1.9, 12.1, ['Запрос', 'Без индекса', 'С индексом', 'Ускорение'], [
 ['Оценки студента по дисциплине', '2.09 мс', '0.02 мс', '×110'], ['Поиск студента по ФИО (префикс)', '1.88 мс · Seq Scan', '0.06 мс · Bitmap', '×32'], ['Посещаемость студента', '4.13 мс · Seq Scan', '0.02 мс · Bitmap', '×180'], ['Журнал аудита (последние записи)', '3.40 мс · Seq Scan', '0.02 мс · Index Scan', '×189']], [5, 2.6, 2.6, 1.9], 15)
stat(sl, 0.6, 4.3, '≈200 → ≈2000', 'транзакций/с (pgbench, 10 клиентов)', 5.9); stat(sl, 6.8, 4.3, '51 → 5 мс', 'средняя задержка', 5.9)
tx(sl, 0.6, 6.0, 12, 0.8, 'Честно: у мелких запросов (расписание, список группы) выигрыш всего ×1–3 — индексы нужны для масштабирования, а не для текущего объёма.', 13, False, GREY)
# 11 тестирование
sl = slide('Тестирование и результаты', 11)
stat(sl, 0.6, 1.5, '%d/%d' % (npass, len(res)), 'автотестов пройдено', 3.9); stat(sl, 4.7, 1.5, 7, 'найденных дефектов исправлено', 3.9); stat(sl, 8.8, 1.5, 10, 'из 10 доп. заданий выполнено', 3.9)
bullets(sl, 0.6, 3.4, 12, ['Покрыто:: авторизация и блокировки, роли, права СУБД, журнал и история оценок, расписание, экзамены с таймаутом, студенты (CRUD, архив, удаление/восстановление), аудит, отчёты, транзакции', 'Примеры найденного:: «permission denied for view» (нужен GRANT на security_invoker-представления) · рейтинг студента всегда 1 из-за RLS (решено SECURITY DEFINER-функцией) · ошибка приведения \'\'::int в фильтрах'], 15)
# 12 итог
sl = slide('Итоги и соответствие требованиям', 12)
table(sl, 0.6, 1.5, 12.1, ['Требование ТЗ', 'Факт'], [['≥ 20 таблиц / ≥ 5 VIEW / ≥ 5 функций / ≥ 5 триггеров', '29 / 11 / 32 / 15'], ['Данные: 50 студентов, 10 преподавателей, 5 факультетов, 5 групп, 10 дисциплин', '72 / 14 / 6 / 12 / 14'], ['Роли и права СУБД, ограничение операций и оценок', 'su_admin / su_teacher / su_student / su_reader + RLS'], ['Backup, restore, EXPLAIN, нагрузка, транзакции', 'Сделаны и задокументированы'], ['Доп. задания 1–10', 'Все 10']], [8, 4.1], 15)
tx(sl, 0.6, 5.2, 12, 1.2, ['Материалы: исходный код, SQL-скрипты, ER-диаграмма, тестовые данные, резервная копия, документация, отчёт о тестировании.', 'Запуск: ./setup_db.sh → python app/app.py'], 15, False, GREY)
pr.save(os.path.join(DOCS, 'SMART_UNIVERSITY_презентация.pptx')); print('saved', len(pr.slides.__iter__.__self__._sldIdLst))
