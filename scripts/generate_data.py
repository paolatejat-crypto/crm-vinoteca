"""
Genera los tres CSV de datos INVENTADOS de la vinoteca, con errores puestos a propósito,
y un fichero de "verdad" (ground truth) que dice qué persona real hay detrás de cada fila
y cuántos defectos de cada tipo se han inyectado.

Todo es ficticio: nombres combinados al azar, emails en dominios reservados para ejemplos
(example.com / example.net / example.org, RFC 2606) y teléfonos aleatorios.

Uso:  python3 scripts/generate_data.py
Salida: data/online_orders.csv, data/store_tickets.csv, data/tasting_signups.csv,
        data/ground_truth.json
"""

import csv
import json
import random
import unicodedata
from datetime import date, timedelta
from pathlib import Path

SEED = 2027
rng = random.Random(SEED)
OUT = Path(__file__).resolve().parent.parent / "data"
OUT.mkdir(exist_ok=True)

TODAY = date(2026, 12, 10)          # fecha de referencia de los datos
START = date(2024, 1, 8)

FIRST = ["María", "Lucía", "Carmen", "Sofía", "Paula", "Elena", "Marta", "Laura", "Ana", "Julia",
         "Irene", "Nuria", "Alba", "Claudia", "Inés", "Rocío", "Begoña", "Ainhoa", "Noelia", "Raquel",
         "José", "Javier", "Daniel", "Pablo", "Álvaro", "Sergio", "Adrián", "Jorge", "Rubén", "Iván",
         "Íñigo", "Óscar", "Víctor", "Andrés", "Tomás", "Hugo", "Mario", "Diego", "Martín", "Ramón"]
LAST = ["García", "López", "Martínez", "Sánchez", "Pérez", "Gómez", "Fernández", "Ruiz", "Díaz",
        "Moreno", "Muñoz", "Álvarez", "Romero", "Navarro", "Torres", "Domínguez", "Vázquez", "Ramos",
        "Gil", "Serrano", "Blanco", "Molina", "Castro", "Ortiz", "Rubio", "Marín", "Sanz", "Iglesias",
        "Núñez", "Medina", "Garrido", "Cortés", "Castillo", "Santos", "Lozano", "Guerrero", "Cano",
        "Prieto", "Méndez", "Calvo"]
CITIES = ["Madrid", "Alcobendas", "Pozuelo", "Getafe", "Las Rozas", "Majadahonda", "Leganés", "Tres Cantos"]
DOMAINS = ["example.com", "example.net", "example.org", "correo.example.com", "mail.example.net"]

WINES = {
    "tinto":    [("Ribera crianza", 16), ("Rioja reserva", 22), ("Priorat joven", 19), ("Toro roble", 13), ("Bierzo mencía", 15)],
    "blanco":   [("Albariño", 14), ("Verdejo Rueda", 9), ("Godello", 17), ("Txakoli", 12)],
    "espumoso": [("Cava brut nature", 11), ("Corpinnat reserva", 24), ("Champagne brut", 39)],
    "rosado":   [("Rosado de Navarra", 9), ("Rosado Cigales", 10)],
    "generoso": [("Fino de Jerez", 10), ("Amontillado", 21), ("Pedro Ximénez", 18)],
}
STYLES = list(WINES)
TASTINGS = ["Cata de Riberas", "Cata de blancos atlánticos", "Burbujas para Navidad",
            "Jerez para principiantes", "Maridaje con quesos", "Vinos naturales"]


def strip_accents(s):
    return "".join(c for c in unicodedata.normalize("NFD", s) if unicodedata.category(c) != "Mn")


def slug(s):
    return strip_accents(s).lower().replace(" ", "")


def rand_date(a, b):
    return a + timedelta(days=rng.randint(0, (b - a).days))


def make_phone():
    return "6" + "".join(str(rng.randint(0, 9)) for _ in range(8))


def messy_phone(p):
    """Mismo número, escrito de formas distintas."""
    f = rng.choice(["plain", "spaced", "plus", "dashes", "0034", "brackets"])
    if f == "plain":
        return p
    if f == "spaced":
        return f"{p[:3]} {p[3:5]} {p[5:7]} {p[7:]}"
    if f == "plus":
        return f"+34 {p[:3]} {p[3:6]} {p[6:]}"
    if f == "dashes":
        return f"{p[:3]}-{p[3:6]}-{p[6:]}"
    if f == "0034":
        return "0034" + p
    return f"({p[:3]}) {p[3:6]} {p[6:]}"


def messy_email(e):
    f = rng.choice(["plain", "plain", "upper", "title", "spaces"])
    if f == "upper":
        return e.upper()
    if f == "title":
        return e[0].upper() + e[1:]
    if f == "spaces":
        return "  " + e + " "
    return e


def messy_name(n):
    f = rng.choice(["plain", "plain", "upper", "noaccent", "lower", "double"])
    if f == "upper":
        return n.upper()
    if f == "noaccent":
        return strip_accents(n)
    if f == "lower":
        return n.lower()
    if f == "double":
        return n.replace(" ", "  ", 1)
    return n


def to_dmy(d):
    return d.strftime("%d/%m/%Y")


# ---------------------------------------------------------------- personas reales (ocultas)
N_PEOPLE = 330
used_emails = set()
people = []
for pid in range(1, N_PEOPLE + 1):
    first = rng.choice(FIRST)
    last = f"{rng.choice(LAST)} {rng.choice(LAST)}"
    base = f"{slug(first)}.{slug(last.split()[0])}"
    email = f"{base}@{rng.choice(DOMAINS)}"
    k = 2
    while email in used_emails:
        email = f"{base}{k}@{rng.choice(DOMAINS)}"
        k += 1
    used_emails.add(email)
    profile = rng.choices(
        ["online", "store", "online+store", "taster", "taster+online", "taster+store", "all"],
        weights=[30, 18, 16, 10, 12, 6, 8])[0]
    rhythm = rng.choices(["new", "active", "lapsed", "vip"], weights=[12, 50, 28, 10])[0]
    people.append(dict(
        pid=pid, first=first, last=last, name=f"{first} {last}", email=email, phone=make_phone(),
        city=rng.choice(CITIES), profile=profile, rhythm=rhythm,
        style=rng.choice(STYLES), optin=rng.random() < 0.62, whatsapp=rng.random() < 0.55,
    ))

truth = {"seed": SEED, "people_total": N_PEOPLE, "defects": {}, "rows": {}}
defects = truth["defects"]

# Defecto: 12 personas con DOS emails para el mismo teléfono
two_email_people = rng.sample([p for p in people if "online" in p["profile"] or p["profile"] == "all"], 12)
for p in two_email_people:
    alt = f"{slug(p['first'])}{rng.randint(70, 99)}@{rng.choice(DOMAINS)}"
    used_emails.add(alt)
    p["alt_email"] = alt
defects["people_with_two_emails_same_phone"] = 12

# Defecto: 3 parejas que comparten el email familiar (personas distintas, mismo email)
shared_pairs = []
pool = [p for p in people if p["profile"] in ("online", "online+store") and "alt_email" not in p]
for a, b in zip(*[iter(rng.sample(pool, 6))] * 2):
    b["email"] = a["email"]
    b["city"] = a["city"]
    shared_pairs.append([a["pid"], b["pid"]])
defects["couples_sharing_one_email"] = len(shared_pairs)


def purchase_dates(p, n_min, n_max):
    n = rng.randint(n_min, n_max)
    r = p["rhythm"]
    if r == "new":
        n = 1
        return [TODAY - timedelta(days=rng.randint(25, 75))]
    if r == "lapsed":
        end = TODAY - timedelta(days=rng.randint(290, 560))
        return sorted(rand_date(START, end) for _ in range(n))
    if r == "vip":
        n = n + rng.randint(3, 6)
    return sorted(rand_date(START, TODAY - timedelta(days=3)) for _ in range(n))


def pick_wine(p):
    style = p["style"] if rng.random() < 0.65 else rng.choice(STYLES)
    name, price = rng.choice(WINES[style])
    return style, name, price


# ---------------------------------------------------------------- fuente 1: pedidos online
online = []
oid = 10001
for p in people:
    if not ("online" in p["profile"] or p["profile"] == "all"):
        continue
    for d in purchase_dates(p, 1, 4):
        style, name, price = pick_wine(p)
        bottles = rng.choice([1, 2, 3, 3, 6, 6, 12]) if p["rhythm"] == "vip" else rng.choice([1, 2, 3, 6])
        email = p["email"]
        if "alt_email" in p and rng.random() < 0.5:
            email = p["alt_email"]
        online.append(dict(
            order_id=f"WEB-{oid}", customer_name=messy_name(p["name"]), email=messy_email(email),
            phone=messy_phone(p["phone"]), ordered_at=d.isoformat(),
            product=f"{name} x{bottles}", wine_style=style, amount_eur=f"{price * bottles + 4.9:.2f}",
            shipping_city=p["city"], newsletter_optin="si" if p["optin"] else "no", _pid=p["pid"]))
        oid += 1
# asegurar que cada persona con dos emails usa los dos al menos una vez
for p in two_email_people:
    rows = [r for r in online if r["_pid"] == p["pid"]]
    emails = {r["email"].strip().lower() for r in rows}
    if len(emails) < 2:
        r = dict(rows[0])
        r["order_id"] = f"WEB-{oid}"; oid += 1
        r["email"] = p["alt_email"] if p["email"] in emails else p["email"]
        r["ordered_at"] = rand_date(START, TODAY - timedelta(days=5)).isoformat() if p["rhythm"] != "new" else r["ordered_at"]
        online.append(r)

# Defecto: 10 pedidos de invitado sin email (sí con teléfono)
guest = rng.sample([r for r in online if r["_pid"] not in {x["pid"] for x in two_email_people}], 10)
for r in guest:
    r["email"] = ""
defects["online_orders_without_email"] = 10

# Defecto: 4 emails mal escritos (sin dominio válido)
bad = rng.sample([r for r in online if r["email"]], 4)
for r in bad:
    r["email"] = r["email"].strip().split("@")[0] + "@"
defects["online_orders_invalid_email"] = 4

# ---------------------------------------------------------------- fuente 2: tickets de tienda
store = []
tid = 50001
for p in people:
    if not ("store" in p["profile"] or p["profile"] == "all"):
        continue
    for d in purchase_dates(p, 1, 4):
        style, name, price = pick_wine(p)
        bottles = rng.choice([1, 1, 2, 3])
        # Sólo ~55% pide el ticket por email; el resto compra "anónimo"
        email = messy_email(p["email"]) if rng.random() < 0.55 else ""
        store.append(dict(ticket_id=f"T-{tid}", sold_at=to_dmy(d), customer_email=email,
                          product=f"{name} x{bottles}", wine_style=style,
                          amount_eur=f"{price * bottles:.2f}", _pid=p["pid"]))
        tid += 1
# compras de paso, de gente que no vuelve y no deja email
for _ in range(40):
    style = rng.choice(STYLES); name, price = rng.choice(WINES[style])
    store.append(dict(ticket_id=f"T-{tid}", sold_at=to_dmy(rand_date(START, TODAY)), customer_email="",
                      product=f"{name} x1", wine_style=style, amount_eur=f"{price:.2f}", _pid=None))
    tid += 1

# ---------------------------------------------------------------- fuente 3: inscripciones a catas
tastings = []
sid = 1
for p in people:
    if "taster" not in p["profile"] and p["profile"] != "all":
        continue
    for _ in range(rng.choice([1, 1, 1, 2, 2, 3])):
        d = rand_date(START, TODAY - timedelta(days=2)) if p["rhythm"] != "lapsed" else rand_date(START, TODAY - timedelta(days=300))
        tastings.append(dict(signup_id=f"C-{sid:04d}", full_name=messy_name(p["name"]),
                             mobile=messy_phone(p["phone"]), city=p["city"], tasting=rng.choice(TASTINGS),
                             signed_up_on=to_dmy(d), whatsapp_ok="S" if p["whatsapp"] else "N", _pid=p["pid"]))
        sid += 1

# Defecto: 8 filas con el teléfono escrito en el campo nombre (y el móvil vacío)
phone_in_name = rng.sample(tastings, 8)
for r in phone_in_name:
    r["full_name"] = r["mobile"]
    r["mobile"] = ""
defects["tasting_rows_phone_typed_in_name"] = 8

# Defecto: 6 filas sin móvil (sólo nombre y ciudad) -> deberían ir a revisión, no fusionarse solas
no_mobile = rng.sample([r for r in tastings if r not in phone_in_name], 6)
for r in no_mobile:
    r["mobile"] = ""
defects["tasting_rows_without_mobile"] = 6

# ---------------------------------------------------------------- duplicados exactos
dups_online = rng.sample(online, 8)
dups_store = rng.sample([r for r in store if r["customer_email"]], 4) + rng.sample([r for r in store if not r["customer_email"]], 3)
online += [dict(r) for r in dups_online]
store += [dict(r) for r in dups_store]
defects["exact_duplicate_rows"] = {"online_orders": 8, "store_tickets": 7}

defects["date_formats"] = "online_orders: yyyy-mm-dd · store_tickets y tasting_signups: dd/mm/yyyy"
defects["phone_formats"] = "612345678, 612 34 56 78, +34 612 345 678, 612-345-678, 0034612345678, (612) 345 678"
defects["email_formats"] = "mayúsculas, primera letra en mayúscula y espacios delante/detrás"
defects["name_formats"] = "MAYÚSCULAS, sin tildes, minúsculas y dobles espacios"

rng.shuffle(online); rng.shuffle(store); rng.shuffle(tastings)


def write(name, rows, cols):
    with open(OUT / name, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=cols, extrasaction="ignore")
        w.writeheader()
        w.writerows(rows)


write("online_orders.csv", online, ["order_id", "customer_name", "email", "phone", "ordered_at", "product",
                                    "wine_style", "amount_eur", "shipping_city", "newsletter_optin"])
write("store_tickets.csv", store, ["ticket_id", "sold_at", "customer_email", "product", "wine_style", "amount_eur"])
write("tasting_signups.csv", tastings, ["signup_id", "full_name", "mobile", "city", "tasting", "signed_up_on", "whatsapp_ok"])

# ---------------------------------------------------------------- la verdad
appearing = {r["_pid"] for r in online + store + tastings if r["_pid"]}
identifiable = set()
for r in online:
    identifiable.add(r["_pid"])
for r in store:
    if r["customer_email"]:
        identifiable.add(r["_pid"])
phone_in_name_ids = {id(r) for r in phone_in_name}
for r in tastings:
    if id(r) not in phone_in_name_ids:
        identifiable.add(r["_pid"])
multi = 0
for pid in appearing:
    srcs = set()
    if any(r["_pid"] == pid for r in online): srcs.add("online")
    if any(r["_pid"] == pid and r["customer_email"] for r in store): srcs.add("store")
    if any(r["_pid"] == pid for r in tastings): srcs.add("tasting")
    multi += len(srcs) > 1

truth["rows"] = {"online_orders": len(online), "store_tickets": len(store), "tasting_signups": len(tastings),
                 "total": len(online) + len(store) + len(tastings)}
truth["people_appearing_in_data"] = len(appearing)
truth["people_identifiable_from_some_row"] = len(identifiable)
truth["people_in_more_than_one_source"] = multi
truth["anonymous_store_tickets"] = sum(1 for r in store if not r["customer_email"])
truth["couples_sharing_email_pids"] = shared_pairs
truth["two_email_pids"] = [p["pid"] for p in two_email_people]
truth["note"] = ("Las personas que comparten email (parejas) se fusionarán por error en la pasada 1: "
                 "es la limitación conocida de usar el email como clave de coincidencia.")
# mapa fila -> persona real, para comprobar la resolución
truth["row_to_person"] = {
    "online_orders": [[r["order_id"], r["_pid"]] for r in online],
    "store_tickets": [[r["ticket_id"], r["_pid"]] for r in store],
    "tasting_signups": [[r["signup_id"], r["_pid"]] for r in tastings],
}
(OUT / "ground_truth.json").write_text(json.dumps(truth, ensure_ascii=False, indent=1), encoding="utf-8")
print(json.dumps({k: v for k, v in truth.items() if k != "row_to_person"}, ensure_ascii=False, indent=1))
