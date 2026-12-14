"""Рендер PNG логотипа и титульного фона для документов и презентации."""
import os
from playwright.sync_api import sync_playwright
R=os.path.abspath(os.path.join(os.path.dirname(__file__),'..')); S=R+'/app/static'; O=R+'/docs/'
logo=open(R+'/app/templates/_logo.html',encoding='utf-8').read()
css="@font-face{font-family:Inter;font-weight:400 800;src:url('file://%s/fonts/inter-cyrillic-800-normal.woff2')}"%S
with sync_playwright() as p:
    b=p.chromium.launch(); pg=b.new_page(viewport={'width':860,'height':256},device_scale_factor=2)
    pg.goto('file://'+S+'/theme.css'); 
    pg.set_content('<link rel="stylesheet" href="file://%s/theme.css"><body style="background:transparent;margin:0;display:flex;align-items:center;justify-content:center;height:256px">%s</body>'%(S,logo.replace('class="su-logo"','class="su-logo" style="height:240px;width:auto"')))
    pg.wait_for_timeout(500); pg.screenshot(path=O+'logo.png',omit_background=True)
    pg=b.new_page(viewport={'width':1920,'height':1080})
    h=S+'/_title_tmp.html'
    open(h,'w').write('<body style="margin:0;width:1920px;height:1080px;background:#07132a url(hero.svg) 70% center/cover no-repeat"><div style="position:absolute;inset:0;background:linear-gradient(90deg,rgba(7,19,42,.96) 0%,rgba(7,19,42,.8) 45%,rgba(7,19,42,.1) 100%)"></div></body>')
    pg.goto('file://'+h); pg.wait_for_timeout(500); pg.screenshot(path=O+'title_bg.png'); os.remove(h); b.close()
