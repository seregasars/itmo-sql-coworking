#!/usr/bin/env python3
"""Генерирует ER-диаграмму docs/er.svg в нотации crow's foot.

Связь рисуется от строки внешнего ключа (FK) к строке первичного ключа (PK),
поэтому видно, какое поле с каким связано. Описание таблиц — в TABLES и RELATIONS ниже;
после изменения схемы поправить их и запустить:

    python3 scripts/er_diagram.py
"""
from pathlib import Path
from xml.sax.saxutils import escape

OUT = Path(__file__).resolve().parent.parent / "docs" / "er.svg"

# ---------------------------------------------------------------------------
# Модель: (имя, тип, ключи, может_быть_NULL)
# ---------------------------------------------------------------------------
TABLES = {
    "app_user": ("Пользователь", [
        ("user_id", "bigint", "PK", False),
        ("email", "text", "UK", False),
        ("full_name", "text", "", False),
        ("phone", "text", "", True),
        ("role", "text", "", False),
        ("referred_by", "bigint", "FK", True),
        ("created_at", "timestamptz", "", False),
    ], ["рекурсивная: referred_by → user_id"]),
    "location": ("Локация", [
        ("location_id", "bigint", "PK", False),
        ("name", "text", "UK", False),
        ("address", "text", "", False),
    ], []),
    "room": ("Комната", [
        ("room_id", "bigint", "PK", False),
        ("location_id", "bigint", "FK UK", False),
        ("code", "text", "UK", False),
        ("kind", "text", "", False),
        ("capacity", "int", "", False),
        ("price_per_hour", "numeric", "", False),
        ("is_active", "boolean", "", False),
    ], ["UK = (location_id, code)"]),
    "amenity": ("Оснащение", [
        ("amenity_id", "bigint", "PK", False),
        ("name", "text", "UK", False),
    ], []),
    "room_amenity": ("Оснащение комнат", [
        ("room_id", "bigint", "PK FK", False),
        ("amenity_id", "bigint", "PK FK", False),
        ("quantity", "int", "", False),
    ], ["связь M:N room ↔ amenity", "PK = (room_id, amenity_id)"]),
    "booking": ("Бронь", [
        ("booking_id", "bigint", "PK", False),
        ("room_id", "bigint", "FK", False),
        ("user_id", "bigint", "FK", False),
        ("starts_at", "timestamptz", "", False),
        ("ends_at", "timestamptz", "", False),
        ("attendees", "int", "", False),
        ("status", "text", "", False),
        ("total_price", "numeric", "", False),
        ("created_at", "timestamptz", "", False),
        ("cancelled_at", "timestamptz", "", True),
    ], ["EXCLUDE: room_id + [starts_at, ends_at)"]),
    "payment": ("Платёж", [
        ("payment_id", "bigint", "PK", False),
        ("booking_id", "bigint", "FK", False),
        ("amount", "numeric", "", False),
        ("status", "text", "", False),
        ("provider_txn_id", "text", "UK", True),
        ("created_at", "timestamptz", "", False),
        ("paid_at", "timestamptz", "", True),
    ], []),
    "booking_event": ("Событие брони", [
        ("booking_id", "bigint", "PK FK", False),
        ("event_no", "int", "PK", False),
        ("event_type", "text", "", False),
        ("payload", "jsonb", "", False),
        ("created_at", "timestamptz", "", False),
    ], ["слабая сущность", "PK = (booking_id, event_no)"]),
}
WEAK = {"booking_event"}

# ---------------------------------------------------------------------------
# Геометрия
# ---------------------------------------------------------------------------
H, RH, FOOT = 32, 24, 18      # высота заголовка, строки, строки примечания
GAP = 96                      # расстояние между колонками таблиц
NAME_W, TYPE_W, SANS_W = 7.25, 6.65, 6.1   # ширина символа: имя (моно 12px), тип (моно 11px), примечание
BADGES_W = 56                 # место под значки PK/FK/UK

COLUMNS = [["payment", "app_user"], ["booking_event", "booking"],
           ["amenity", "room_amenity", "room", "location"]]


def table_width(name):
    title, cols, notes = TABLES[name]
    rows = max(8 + BADGES_W + len(c) * NAME_W + 16 + (len(t) + n) * TYPE_W + 10 for c, t, _, n in cols)
    head = 12 + len(name) * 8.2 + 8 + len(title) * 6.9 + 12
    foot = max([len(n) * SANS_W + 20 for n in notes] or [0])
    return int(max(rows, head, foot) + 0.5)


def table_height(name):
    _, cols, notes = TABLES[name]
    return H + len(cols) * RH + (len(notes) * FOOT + 8 if notes else 0)


W = {n: table_width(n) for n in TABLES}
COL_W = [max(W[n] for n in col) for col in COLUMNS]
LEFT = 56
COL_X = []
x = LEFT
for cw in COL_W:
    COL_X.append(x)
    x += cw + GAP
X = {n: COL_X[i] for i, col in enumerate(COLUMNS) for n in col}
for i, col in enumerate(COLUMNS):
    for n in col:
        W[n] = COL_W[i]                     # таблицы в одной колонке — одной ширины

# Вертикаль: строки, которые связаны напрямую, выравниваем по одной линии.
Y = {"booking": 0}
Y["room"] = Y["booking"] + RH                       # room.room_id    ↔ booking.room_id
Y["app_user"] = Y["booking"] + 2 * RH               # app_user.user_id ↔ booking.user_id
Y["location"] = Y["room"] + table_height("room") + 34
Y["room_amenity"] = Y["room"] - 34 - table_height("room_amenity")
Y["amenity"] = Y["room_amenity"] - 34 - table_height("amenity")
Y["booking_event"] = Y["booking"] - 34 - table_height("booking_event")
Y["payment"] = Y["app_user"] - 34 - table_height("payment")
TOP = 92
shift = TOP - min(Y.values())
Y = {n: v + shift for n, v in Y.items()}


def row_y(table, col):
    names = [c[0] for c in TABLES[table][1]]
    return Y[table] + H + names.index(col) * RH + RH / 2


def left(t):
    return X[t]


def right(t):
    return X[t] + W[t]


# ---------------------------------------------------------------------------
# SVG-примитивы
# ---------------------------------------------------------------------------
SANS = "-apple-system, 'Segoe UI', Helvetica, Arial, sans-serif"
MONO = "SFMono-Regular, Menlo, Consolas, 'Liberation Mono', monospace"
INK, MUTED, LINE = "#111827", "#6b7280", "#374151"
BADGE = {"PK": ("#fde68a", "#92400e"), "FK": ("#bfdbfe", "#1e3a8a"), "UK": ("#bbf7d0", "#14532d")}
svg = []


def text(x, y, s, size=12, fill=INK, family=SANS, weight="normal", anchor="start", style="normal", extra=""):
    svg.append(f'<text x="{x:.1f}" y="{y:.1f}" font-family="{family}" font-size="{size}" fill="{fill}" '
               f'font-weight="{weight}" font-style="{style}" text-anchor="{anchor}" {extra}>{escape(s)}</text>')


def badge(x, y, key):
    bg, fg = BADGE[key]
    svg.append(f'<rect x="{x}" y="{y - 8:.1f}" width="24" height="16" rx="3" fill="{bg}"/>')
    text(x + 12, y + 4, key, size=10, fill=fg, family=MONO, weight="bold", anchor="middle")


def draw_table(name):
    title, cols, notes = TABLES[name]
    x, y, w, h = X[name], Y[name], W[name], table_height(name)
    svg.append(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="6" fill="#ffffff" stroke="{LINE}" stroke-width="1.2"/>')
    if name in WEAK:  # слабая сущность — двойная рамка
        svg.append(f'<rect x="{x - 4}" y="{y - 4}" width="{w + 8}" height="{h + 8}" rx="8" fill="none" stroke="{LINE}" stroke-width="1.2"/>')
    svg.append(f'<path d="M{x},{y + H} V{y + 6} a6,6 0 0 1 6,-6 H{x + w - 6} a6,6 0 0 1 6,6 V{y + H} Z" fill="#1f2937"/>')
    text(x + 12, y + 21, name, size=13.5, fill="#ffffff", family=MONO, weight="bold")
    text(x + 12 + len(name) * 8.2 + 8, y + 21, title, size=12, fill="#d1d5db")
    for i, (col, typ, keys, nullable) in enumerate(cols):
        ry = y + H + i * RH
        if i % 2:
            svg.append(f'<rect x="{x + 1}" y="{ry}" width="{w - 2}" height="{RH}" fill="#f3f4f6"/>')
        cy = ry + RH / 2
        for j, k in enumerate(keys.split()):
            badge(x + 8 + j * 27, cy, k)
        text(x + 8 + BADGES_W, cy + 4, col, size=12, family=MONO,
             weight="bold" if "PK" in keys else "normal",
             fill=MUTED if nullable else INK, style="italic" if nullable else "normal")
        text(x + w - 10, cy + 4, typ + ("?" if nullable else ""), size=11, family=MONO, fill=MUTED, anchor="end")
    if notes:
        fy = y + H + len(cols) * RH
        svg.append(f'<line x1="{x}" y1="{fy}" x2="{x + w}" y2="{fy}" stroke="#d1d5db"/>')
        for k, n in enumerate(notes):
            text(x + 10, fy + 16 + k * FOOT, n, size=11, fill="#4b5563")


def marker(x, y, d, kind):
    """Значок crow's foot у края таблицы. d = +1 — линия уходит вправо, -1 — влево."""
    s = f'stroke="{LINE}" stroke-width="1.4" fill="none"'
    if "many" in kind:
        svg.append(f'<path d="M{x + d * 13},{y} L{x},{y - 7} M{x + d * 13},{y} L{x},{y} M{x + d * 13},{y} L{x},{y + 7}" {s}/>')
    if kind == "one":
        for off in (7, 13):
            svg.append(f'<line x1="{x + d * off}" y1="{y - 7}" x2="{x + d * off}" y2="{y + 7}" {s}/>')
    if kind == "zero_one":
        svg.append(f'<line x1="{x + d * 7}" y1="{y - 7}" x2="{x + d * 7}" y2="{y + 7}" {s}/>')
    if kind == "one_many":
        svg.append(f'<line x1="{x + d * 17}" y1="{y - 7}" x2="{x + d * 17}" y2="{y + 7}" {s}/>')
    if kind in ("zero_one", "zero_many"):
        cx = x + d * (19 if kind == "zero_many" else 18)
        svg.append(f'<circle cx="{cx}" cy="{y}" r="5" fill="#ffffff" stroke="{LINE}" stroke-width="1.4"/>')


def link(points, identifying):
    dash = "" if identifying else ' stroke-dasharray="6 4"'
    d = " ".join(f"{'M' if i == 0 else 'L'}{px:.1f},{py:.1f}" for i, (px, py) in enumerate(points))
    svg.append(f'<path d="{d}" fill="none" stroke="{LINE}" stroke-width="1.4"{dash}/>')


def label(x, y, s, rotate=0):
    """Подпись связи с центром в (x, y); rotate=-90 — вдоль вертикального участка линии."""
    w = len(s) * 6.6 + 10
    svg.append(f'<g transform="translate({x:.1f} {y:.1f}) rotate({rotate})">'
               f'<rect x="{-w / 2:.1f}" y="-8" width="{w:.1f}" height="16" rx="3" fill="#ffffff"/>')
    text(0, 4, s, size=11, fill="#1d4ed8", anchor="middle", style="italic")
    svg.append("</g>")


# ---------------------------------------------------------------------------
# Связи: дочерняя таблица.FK → родительская таблица.PK
# (точки маршрута, значок у ребёнка, значок у родителя, идентифицирующая?, подпись)
# ---------------------------------------------------------------------------
def straight(child, ccol, parent, pcol, ckind, pkind, ident, text_):
    y = row_y(child, ccol)
    assert abs(y - row_y(parent, pcol)) < 0.1, (child, parent)
    if X[child] > X[parent]:
        x1, x2, dc, dp = left(child), right(parent), -1, +1
    else:
        x1, x2, dc, dp = right(child), left(parent), +1, -1
    link([(x1, y), (x2, y)], ident)
    marker(x1, y, dc, ckind)
    marker(x2, y, dp, pkind)
    label((x1 + x2) / 2, y + 16, text_)


def routed(points, child_end, parent_end, ckind, pkind, ident, lab):
    link(points, ident)
    marker(*child_end, ckind)
    marker(*parent_end, pkind)
    label(*lab)


for t in TABLES:
    draw_table(t)

# booking.user_id → app_user.user_id
straight("booking", "user_id", "app_user", "user_id", "zero_many", "one", False, "делает")
# booking.room_id → room.room_id
straight("booking", "room_id", "room", "room_id", "zero_many", "one", False, "бронируется")

# payment.booking_id → booking.booking_id  (вниз по промежутку слева от booking)
py, by = row_y("payment", "booking_id"), row_y("booking", "booking_id")
vx = left("booking") - 24
routed([(right("payment"), py), (vx, py), (vx, by), (left("booking"), by)],
       (right("payment"), py, +1), (left("booking"), by, -1), "zero_many", "one", False,
       ((right("payment") + 26 + vx) / 2, py - 10, "оплата"))

# booking_event.booking_id → booking.booking_id  (идентифицирующая, справа от booking)
ey = row_y("booking_event", "booking_id")
vx = right("booking") + 24
routed([(right("booking_event"), ey), (vx, ey), (vx, by), (right("booking"), by)],
       (right("booking_event"), ey, +1), (right("booking"), by, +1), "zero_many", "one", True,
       (vx, (ey + by) / 2, "журнал", -90))

# room_amenity.amenity_id → amenity.amenity_id  (идентифицирующая, слева от колонки)
ay, aa = row_y("room_amenity", "amenity_id"), row_y("amenity", "amenity_id")
vx = left("room_amenity") - 24
routed([(left("room_amenity"), ay), (vx, ay), (vx, aa), (left("amenity"), aa)],
       (left("room_amenity"), ay, -1), (left("amenity"), aa, -1), "zero_many", "one", True,
       (vx, (ay + aa) / 2, "стоит в", -90))

# room_amenity.room_id → room.room_id  (идентифицирующая, справа от колонки)
ry, rr = row_y("room_amenity", "room_id"), row_y("room", "room_id")
vx = right("room_amenity") + 22
routed([(right("room_amenity"), ry), (vx, ry), (vx, rr), (right("room"), rr)],
       (right("room_amenity"), ry, +1), (right("room"), rr, +1), "zero_many", "one", True,
       (vx, (ry + rr) / 2, "оснащена", -90))

# room.location_id → location.location_id  (справа, дальше от таблиц)
ly, ll = row_y("room", "location_id"), row_y("location", "location_id")
vx = right("room") + 46
routed([(right("room"), ly), (vx, ly), (vx, ll), (right("location"), ll)],
       (right("room"), ly, +1), (right("location"), ll, +1), "zero_many", "one", False,
       (vx, (ly + ll) / 2, "содержит", -90))

# app_user.referred_by → app_user.user_id  (рекурсивная, петля слева)
fy, uy = row_y("app_user", "referred_by"), row_y("app_user", "user_id")
vx = left("app_user") - 28
routed([(left("app_user"), fy), (vx, fy), (vx, uy), (left("app_user"), uy)],
       (left("app_user"), fy, -1), (left("app_user"), uy, -1), "zero_many", "zero_one", False,
       (vx, (fy + uy) / 2, "пригласил", -90))

# ---------------------------------------------------------------------------
# Заголовок и легенда
# ---------------------------------------------------------------------------
WIDTH = int(COL_X[-1] + COL_W[-1] + 64)
bottom = max(Y[t] + table_height(t) for t in TABLES)
LY = bottom + 46
text(LEFT, 40, "ER-диаграмма: сеть коворкингов", size=20, weight="bold")
text(LEFT, 62, "нотация crow's foot · линия соединяет внешний ключ (FK) с первичным ключом (PK), на который он ссылается",
     size=12, fill=MUTED)

svg.append(f'<line x1="{LEFT}" y1="{LY - 22}" x2="{WIDTH - 56}" y2="{LY - 22}" stroke="#e5e7eb"/>')
text(LEFT, LY, "Обозначения", size=13, weight="bold")
col1, col2, col3 = LEFT, LEFT + 290, LEFT + 590
rows = [LY + 26, LY + 50, LY + 74, LY + 98]
for (kind, s), yy in zip([("one", "ровно один (обязательно)"), ("zero_one", "ноль или один"),
                          ("zero_many", "ноль или много"), (None, "")], rows):
    if kind:
        link([(col1, yy), (col1 + 46, yy)], True)
        marker(col1 + 46, yy, -1, kind)
        text(col1 + 60, yy + 4, s)
for (k, s), yy in zip([("PK", "первичный ключ"), ("FK", "внешний ключ"), ("UK", "альтернативный (уникальный) ключ")], rows):
    badge(col2, yy, k)
    text(col2 + 34, yy + 4, s)
link([(col3, rows[0]), (col3 + 46, rows[0])], True)
text(col3 + 60, rows[0] + 4, "идентифицирующая связь (FK входит в PK)")
link([(col3, rows[1]), (col3 + 46, rows[1])], False)
text(col3 + 60, rows[1] + 4, "неидентифицирующая связь")
text(col3, rows[2] + 4, "phone", size=12, family=MONO, fill=MUTED, style="italic")
text(col3 + 60, rows[2] + 4, "курсив и «?» у типа — поле может быть NULL")
svg.append(f'<rect x="{col3 + 2}" y="{rows[3] - 9}" width="38" height="18" rx="3" fill="none" stroke="{LINE}"/>'
           f'<rect x="{col3 - 2}" y="{rows[3] - 13}" width="46" height="26" rx="4" fill="none" stroke="{LINE}"/>')
text(col3 + 60, rows[3] + 4, "двойная рамка — слабая сущность")
HEIGHT = int(rows[3] + 34)

head = (f'<svg xmlns="http://www.w3.org/2000/svg" width="{WIDTH}" height="{HEIGHT}" '
        f'viewBox="0 0 {WIDTH} {HEIGHT}">\n<rect width="100%" height="100%" fill="#ffffff"/>')
OUT.write_text(head + "\n" + "\n".join(svg) + "\n</svg>\n", encoding="utf-8")
print(f"{OUT} ({WIDTH}x{HEIGHT})")
