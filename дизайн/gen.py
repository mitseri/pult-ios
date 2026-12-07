"""Макеты стилей приложения: список чатов + чат, по PNG на стиль (headless Chrome)."""
import pathlib, subprocess

OUT = pathlib.Path(__file__).parent
CHROME = r"C:\Program Files\Google\Chrome\Application\chrome.exe"

CHATS = [  # заголовок, проект, состояние, время, текст, непрочитано
    ("Сайт студии", "Сайты", "work", "сейчас", "Собираю страницу услуг, осталось проверить вёрстку на телефоне.", True),
    ("Отчёт за ноябрь", "Документы", "wait", "15 мин", "Какой формат удобнее: таблица или PDF?", True),
    ("Бот для заказов", "Боты", "free", "9:07", "Ты: Добавь кнопку «Повторить заказ».", False),
    ("Разбор логов", "Сервер", "err", "вчера", "Не смог подключиться к базе, нужен пароль.", False),
    ("Музыка для ролика", "Видео", "free", "6 дек", "Подобрал три трека, ссылки в папке.", False),
]
LBL = {"work": "работает", "wait": "ждёт ответа", "err": "ошибка", "free": "свободен"}
ICON = {  # простые svg-иконки без эмодзи
    "back": '<svg viewBox="0 0 24 24"><path d="M15 5l-7 7 7 7" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/></svg>',
    "new": '<svg viewBox="0 0 24 24"><path d="M12 5v14M5 12h14" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"/></svg>',
    "photo": '<svg viewBox="0 0 24 24"><rect x="3" y="5" width="18" height="14" rx="3" fill="none" stroke="currentColor" stroke-width="2"/><circle cx="9" cy="10" r="1.8" fill="currentColor"/><path d="M4 17l5-5 4 4 3-3 4 4" fill="none" stroke="currentColor" stroke-width="2"/></svg>',
    "mic": '<svg viewBox="0 0 24 24"><rect x="9" y="3" width="6" height="11" rx="3" fill="currentColor"/><path d="M6 11a6 6 0 0012 0M12 17v4" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></svg>',
    "stop": '<svg viewBox="0 0 24 24"><rect x="6" y="6" width="12" height="12" rx="2.5" fill="currentColor"/></svg>',
}

FEED = """
<div class="m me">Сделай страницу услуг для сайта студии, как в макете.</div>
<div class="tool">Читаю макет · Правлю services.html</div>
<div class="m cl">Готово: <b>страница услуг</b> с тремя блоками и ценами. Проверил на телефоне — всё ровно.</div>
<div class="ask"><div class="q">Что дальше?</div><span class="opt">Добавить отзывы</span><span class="opt">Выложить на сайт</span></div>
<div class="m me">Добавить отзывы</div>
<div class="tool">Ищу отзывы в папке · Правлю reviews.html</div>
<div class="working"><i></i>Claude работает</div>
"""


def row(c):
    t, p, s, tm, txt, un = c
    return f"""<div class="row s-{s}{' un' if un else ''}"><div class="bar"></div><div class="body">
<div class="top"><span class="dot"></span><span class="t">{t}</span><span class="tm">{tm}</span></div>
<div class="meta"><span class="st">{LBL[s]}</span><span class="pr">{p}</span></div>
<div class="tx">{txt}</div></div></div>"""


def list_html(group):
    if group:
        parts = []
        for name, keys in (("Сейчас", ("work", "wait", "err")), ("Остальные", ("free",))):
            rows = "".join(row(c) for c in CHATS if c[2] in keys)
            parts.append(f'<div class="grp"><div class="gh">{name}</div><div class="gb">{rows}</div></div>')
        return "".join(parts)
    return '<div class="gb">' + "".join(row(c) for c in CHATS) + "</div>"


def page(css, group=False, summary=False):
    summ = '<div class="sum"><span><b>1</b> работает</span><span><b>1</b> ждёт</span><span><b>1</b> ошибка</span></div>' if summary else ""
    return f"""<!doctype html><html><head><meta charset="utf-8"><style>
*{{box-sizing:border-box;margin:0;padding:0}}
body{{width:860px;height:900px;display:flex;gap:40px;padding:28px 20px;background:#d9dde4;font-family:-apple-system,'Segoe UI',Inter,sans-serif}}
.ph{{width:390px;height:844px;border-radius:44px;overflow:hidden;position:relative;display:flex;flex-direction:column;box-shadow:0 0 0 8px #111,0 20px 40px rgba(0,0,0,.25)}}
.sb{{height:44px;flex:none}}
svg{{width:22px;height:22px;display:block}}
.nav{{display:flex;align-items:center;gap:10px;padding:6px 18px 10px}}
.nav .ttl{{flex:1}}
.scroll{{flex:1;overflow:hidden}}
.row{{display:flex}} .row .body{{flex:1;min-width:0}}
.top{{display:flex;align-items:center;gap:6px}} .top .t{{flex:1;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}}
.meta{{display:flex;gap:8px;align-items:center}}
.tx{{overflow:hidden;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical}}
.s-free .st{{display:none}}
.feed{{flex:1;display:flex;flex-direction:column;gap:10px;padding:10px 14px;overflow:hidden}}
.m{{max-width:84%}} .me{{align-self:flex-end}} .cl{{align-self:flex-start}}
.ask{{display:flex;flex-wrap:wrap;gap:6px}} .ask .q{{width:100%}}
.working{{display:flex;align-items:center;gap:8px}} .working i{{width:8px;height:8px;border-radius:50%;background:currentColor}}
.inp{{display:flex;align-items:center;gap:10px;padding:10px 14px 30px}} .inp .f{{flex:1}}
{css}
</style></head><body>
<div class="ph L"><div class="sb"></div><div class="nav"><div class="ttl">Чаты</div><span class="ic">{ICON['new']}</span></div>{summ}
<div class="scroll">{list_html(group)}</div></div>
<div class="ph C"><div class="sb"></div><div class="nav"><span class="ic">{ICON['back']}</span><div class="ttl">Сайт студии<div class="sub">работает · Сайты</div></div></div>
<div class="feed">{FEED}</div>
<div class="inp"><span class="ic">{ICON['photo']}</span><div class="f">Сообщение</div><span class="ic stp">{ICON['stop']}</span></div></div>
</body></html>"""


STYLES = {
    # 1. Бумага: тёплый, редакционный, засечки в заголовках, тонкие линии
    "paper": (dict(), """
.ph{background:#f6f1e7;color:#2b2418}
.nav .ttl{font:600 30px Georgia,serif} .C .nav .ttl{font-size:19px} .sub{font:13px -apple-system,sans-serif;color:#8a7d66}
.ic{color:#2b2418}
.row{padding:14px 20px;border-bottom:1px solid #e2d8c5} .bar{display:none}
.t{font:600 17px Georgia,serif} .tm{font-size:12px;color:#8a7d66}
.dot{width:7px;height:7px;border-radius:50%;background:transparent} .un .dot{background:#b5532a}
.meta{margin:3px 0 4px;font-size:12px;color:#8a7d66;text-transform:uppercase;letter-spacing:.06em}
.s-work .st{color:#2f6b4f} .s-wait .st{color:#b5532a} .s-err .st{color:#a3261f}
.tx{font-size:14px;color:#5a4e3a;line-height:1.35}
.m{font-size:15px;line-height:1.4;padding:10px 13px;border-radius:4px}
.me{background:#e9dfcc} .cl{background:#fffdf8;border:1px solid #e2d8c5}
.tool{font:italic 12px Georgia,serif;color:#9b8e75}
.q{font:600 13px Georgia,serif;color:#5a4e3a} .opt{border:1px solid #2b2418;padding:6px 12px;font-size:14px;border-radius:2px}
.working{font-size:13px;color:#2f6b4f}
.inp{border-top:1px solid #e2d8c5} .f{border-bottom:1px solid #2b2418;padding:8px 2px;color:#a89a80;font-size:15px} .stp{color:#a3261f}
"""),
    # 2. Пульт управления: графит, индикаторы, моно-цифры
    "console": (dict(summary=True), """
.ph{background:#15171b;color:#e6e8ec}
.nav .ttl{font:700 24px 'SF Mono',Consolas,monospace;letter-spacing:-.02em} .C .nav .ttl{font-size:16px} .sub{font:12px Consolas,monospace;color:#7d8594}
.ic{color:#9aa3b2}
.sum{display:flex;gap:8px;padding:0 16px 12px} .sum span{flex:1;background:#1f2228;border:1px solid #2a2e36;border-radius:8px;padding:8px;font:12px Consolas,monospace;color:#7d8594}
.sum b{display:block;font-size:20px;color:#e6e8ec}
.row{padding:11px 16px;border-top:1px solid #23262d} .bar{display:none}
.dot{width:9px;height:9px;border-radius:50%;background:#3a3f49;box-shadow:none}
.s-work .dot{background:#3ddc84;box-shadow:0 0 0 3px rgba(61,220,132,.15)} .s-wait .dot{background:#ffb020} .s-err .dot{background:#ff5a4f}
.t{font-size:15px;font-weight:600} .un .t{color:#fff} .tm{font:11px Consolas,monospace;color:#7d8594}
.meta{font:11px Consolas,monospace;color:#7d8594;margin:3px 0 3px 15px;text-transform:uppercase}
.s-work .st{color:#3ddc84} .s-wait .st{color:#ffb020} .s-err .st{color:#ff5a4f}
.tx{font-size:13px;color:#9aa3b2;margin-left:15px}
.m{font-size:14px;line-height:1.45;padding:9px 12px;border-radius:8px}
.me{background:#2a3242} .cl{background:#1f2228;border:1px solid #2a2e36}
.tool{font:11px Consolas,monospace;color:#6b7383}
.q{font:12px Consolas,monospace;color:#7d8594} .opt{background:#22272f;border:1px solid #3a4150;padding:7px 12px;font-size:13px;border-radius:6px}
.working{font:12px Consolas,monospace;color:#3ddc84}
.inp{border-top:1px solid #23262d} .f{background:#1f2228;border:1px solid #2a2e36;border-radius:8px;padding:10px;color:#6b7383;font-size:14px} .stp{color:#ff5a4f}
"""),
    # 3. Плитки: сетка 2 колонки, цвет плитки = состояние
    "tiles": (dict(), """
.ph{background:#eef0f3;color:#141821}
.nav .ttl{font:800 30px -apple-system,sans-serif} .C .nav .ttl{font-size:18px} .sub{font-size:12px;color:#6a7282;font-weight:500}
.ic{color:#141821}
.gb{display:grid;grid-template-columns:1fr 1fr;gap:10px;padding:4px 14px}
.row{background:#fff;border-radius:18px;padding:13px;min-height:150px} .bar{display:none}
.s-work{background:#dcfce7} .s-wait{background:#fff1c2} .s-err{background:#ffe0dc}
.top{flex-direction:column;align-items:flex-start;gap:2px} .t{font-size:15px;font-weight:700;white-space:normal} .tm{font-size:11px;color:#6a7282;order:-1}
.dot{display:none}
.meta{margin:4px 0;font-size:11px;font-weight:700;text-transform:uppercase;color:#4b5563}
.s-work .st{color:#15803d} .s-wait .st{color:#a16207} .s-err .st{color:#b91c1c}
.tx{font-size:12.5px;color:#4b5563;-webkit-line-clamp:3}
.pr{display:none}
.m{font-size:15px;line-height:1.4;padding:10px 14px;border-radius:20px}
.me{background:#141821;color:#fff} .cl{background:#fff}
.tool{font-size:12px;color:#8b93a1}
.q{font-size:13px;font-weight:700;color:#4b5563} .opt{background:#fff;padding:8px 14px;font-size:14px;border-radius:20px;font-weight:600}
.working{font-size:13px;color:#15803d;font-weight:600}
.f{background:#fff;border-radius:22px;padding:11px 14px;color:#9aa1ad;font-size:15px} .stp{color:#b91c1c}
"""),
    # 4. Группы по делу: «Сейчас» сверху, спокойный iOS-вид
    "grouped": (dict(group=True), """
.ph{background:#f2f2f7;color:#1c1c1e}
.nav .ttl{font:700 32px -apple-system,sans-serif} .C .nav .ttl{font-size:17px;text-align:center} .sub{font-size:12px;color:#8e8e93;font-weight:400}
.ic{color:#0a84ff}
.grp{padding:0 16px 14px} .gh{font-size:13px;color:#8e8e93;text-transform:uppercase;padding:4px 4px 6px}
.gb{background:#fff;border-radius:12px;overflow:hidden}
.row{padding:11px 14px;border-bottom:.5px solid #e5e5ea} .row:last-child{border:none} .bar{display:none}
.dot{width:8px;height:8px;border-radius:50%;background:transparent} .un .dot{background:#0a84ff}
.t{font-size:16px;font-weight:600} .tm{font-size:13px;color:#8e8e93}
.meta{font-size:13px;margin:1px 0 2px} .pr{color:#8e8e93}
.s-work .st{color:#0a84ff} .s-wait .st{color:#ff9500} .s-err .st{color:#ff3b30}
.tx{font-size:14px;color:#6c6c70;-webkit-line-clamp:1}
.m{font-size:16px;line-height:1.35;padding:8px 13px;border-radius:18px}
.me{background:#0a84ff;color:#fff} .cl{background:#fff}
.tool{font-size:12px;color:#8e8e93;text-align:center}
.q{font-size:13px;color:#8e8e93} .opt{background:#fff;color:#0a84ff;padding:8px 14px;font-size:15px;border-radius:18px}
.working{font-size:13px;color:#8e8e93}
.inp{background:#f9f9f9;border-top:.5px solid #d1d1d6} .ic{color:#0a84ff} .f{background:#fff;border:.5px solid #d1d1d6;border-radius:18px;padding:8px 12px;color:#c7c7cc;font-size:16px} .stp{color:#ff3b30}
"""),
    # 5. Контраст: чёрно-белый, жирный, один яркий акцент
    "contrast": (dict(), """
.ph{background:#fff;color:#000}
.nav .ttl{font:900 38px -apple-system,sans-serif;letter-spacing:-.03em} .C .nav .ttl{font-size:20px} .sub{font-size:12px;font-weight:700;text-transform:uppercase}
.ic{color:#000}
.row{padding:14px 18px;border-top:2px solid #000} .bar{display:none}
.dot{display:none}
.t{font-size:18px;font-weight:800} .tm{font-size:12px;font-weight:700}
.meta{margin:4px 0;font-size:11px;font-weight:800;text-transform:uppercase;letter-spacing:.05em}
.st{background:#000;color:#fff;padding:2px 6px} .s-work .st{background:#d4ff3a;color:#000} .s-err .st{background:#ff3b1f;color:#fff}
.un .t:after{content:"";display:inline-block;width:9px;height:9px;background:#ff3b1f;margin-left:7px}
.tx{font-size:14px;color:#333}
.m{font-size:15px;line-height:1.4;padding:10px 13px;border:2px solid #000}
.me{background:#000;color:#fff} .cl{background:#fff}
.tool{font-size:11px;font-weight:700;text-transform:uppercase;color:#777}
.q{font-size:12px;font-weight:800;text-transform:uppercase} .opt{background:#d4ff3a;padding:8px 13px;font-size:14px;font-weight:800;border:2px solid #000}
.working{font-size:12px;font-weight:800;text-transform:uppercase}
.inp{border-top:2px solid #000} .f{border:2px solid #000;padding:10px;color:#999;font-size:15px} .stp{color:#ff3b1f}
"""),
    # 6. Тёплый Claude-стиль: бежевый, терракотовый акцент, мягкие карточки
    "warm": (dict(), """
.ph{background:#f5f2ea;color:#2d2a24}
.nav .ttl{font:600 28px Georgia,serif} .C .nav .ttl{font-size:18px} .sub{font:12px -apple-system,sans-serif;color:#87806f}
.ic{color:#c4643f}
.gb{padding:2px 14px;display:flex;flex-direction:column;gap:8px}
.row{background:#fffdf8;border:1px solid #e8e1d2;border-radius:14px;padding:12px 14px} .bar{display:none}
.dot{width:7px;height:7px;border-radius:50%;background:transparent} .un .dot{background:#c4643f}
.t{font-size:16px;font-weight:600} .tm{font-size:12px;color:#87806f}
.meta{margin:3px 0;font-size:12px;color:#87806f}
.st{padding:1px 8px;border-radius:10px} .s-work .st{background:#e6efe3;color:#3f6b3a} .s-wait .st{background:#f7e6d6;color:#a8542c} .s-err .st{background:#f6dcd8;color:#a3322a}
.tx{font-size:14px;color:#5f594c}
.m{font-size:15px;line-height:1.45;padding:10px 14px;border-radius:14px}
.me{background:#ece5d6} .cl{background:transparent;padding-left:2px;max-width:95%}
.tool{font-size:12px;color:#a39b89}
.q{font-size:13px;color:#87806f} .opt{background:#fffdf8;border:1px solid #d9cfbb;padding:7px 13px;font-size:14px;border-radius:10px}
.working{font-size:13px;color:#c4643f}
.f{background:#fffdf8;border:1px solid #e0d8c8;border-radius:16px;padding:11px 14px;color:#a39b89;font-size:15px} .stp{color:#c4643f}
"""),
    # 7. Полосы состояния: список с цветной полосой слева, компактно
    "strips": (dict(summary=True), """
.ph{background:#ffffff;color:#101828}
.nav .ttl{font:700 26px -apple-system,sans-serif} .C .nav .ttl{font-size:17px} .sub{font-size:12px;color:#667085;font-weight:500}
.ic{color:#101828}
.sum{display:flex;gap:6px;padding:0 16px 10px} .sum span{font-size:12px;color:#475467;background:#f2f4f7;border-radius:6px;padding:5px 9px} .sum b{color:#101828}
.row{padding:0;border-bottom:1px solid #eaecf0} .bar{width:4px;background:#eaecf0;flex:none}
.s-work .bar{background:#2563eb} .s-wait .bar{background:#f79009} .s-err .bar{background:#d92d20}
.body{padding:11px 16px}
.dot{width:7px;height:7px;border-radius:50%;background:transparent} .un .dot{background:#2563eb}
.t{font-size:15.5px;font-weight:600} .tm{font-size:12px;color:#667085}
.meta{font-size:12px;margin:2px 0;color:#667085}
.s-work .st{color:#2563eb;font-weight:600} .s-wait .st{color:#b54708;font-weight:600} .s-err .st{color:#d92d20;font-weight:600}
.tx{font-size:13.5px;color:#475467;-webkit-line-clamp:1}
.feed{background:#f9fafb}
.m{font-size:15px;line-height:1.4;padding:9px 12px;border-radius:10px}
.me{background:#2563eb;color:#fff} .cl{background:#fff;border:1px solid #eaecf0}
.tool{font-size:12px;color:#98a2b3;border-left:2px solid #d0d5dd;padding-left:8px}
.q{font-size:12px;color:#667085;font-weight:600} .opt{background:#fff;border:1px solid #d0d5dd;padding:7px 12px;font-size:14px;border-radius:8px;font-weight:500}
.working{font-size:12px;color:#2563eb;font-weight:600}
.inp{border-top:1px solid #eaecf0} .f{background:#f2f4f7;border-radius:10px;padding:10px 12px;color:#98a2b3;font-size:15px} .stp{color:#d92d20}
"""),
}

for name, (opts, css) in STYLES.items():
    h = OUT / f"{name}.html"
    h.write_text(page(css, **opts), encoding="utf-8")
    subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--hide-scrollbars", f"--screenshot={OUT / (name + '.png')}",
                    "--window-size=860,900", h.as_uri()], capture_output=True, timeout=60)
    h.unlink()
    print(name, (OUT / f"{name}.png").exists())
