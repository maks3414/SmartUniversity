import sys
from playwright.sync_api import sync_playwright
B='http://localhost:5000'; O='docs/screens/'
def login(pg,u,p):
    pg.goto(B+'/logout'); pg.goto(B+'/login'); pg.fill('[name=login]',u); pg.fill('[name=password]',p); pg.click('button.btn-primary'); pg.wait_for_load_state()
with sync_playwright() as p:
    b=p.chromium.launch(); ctx=b.new_context(viewport={'width':1440,'height':900},device_scale_factor=1); pg=ctx.new_page()
    pg.goto(B+'/logout')
    for n,u in [('landing','/'),('login','/login'),('register','/register'),('forgot','/forgot')]:
        pg.goto(B+u); pg.wait_for_timeout(300); pg.screenshot(path=O+n+'.png',full_page=(n=='landing'))
    login(pg,'admin','Admin#2026')
    for n,u in [('admin_home','/'),('students','/students'),('schedule','/schedule'),('exams','/exams'),('reports','/reports'),('report_top','/reports/top'),('audit','/admin/audit'),('users','/admin/users'),('student_new','/students/new')]:
        pg.goto(B+u); pg.wait_for_timeout(200); pg.screenshot(path=O+n+'.png')
    login(pg,'teacher01','Teacher#2026')
    pg.goto(B+'/'); pg.screenshot(path=O+'teacher_home.png')
    l=pg.locator('a[href^="/journal/"]').first
    if l.count(): l.click(); pg.wait_for_load_state(); pg.screenshot(path=O+'journal.png')
    login(pg,'student001','Student#2026')
    for n,u in [('student_home','/'),('my_grades','/my/grades'),('student_exams','/exams')]:
        pg.goto(B+u); pg.screenshot(path=O+n+'.png')
    b.close()
