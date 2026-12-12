"""
Convierte los tres CSV de /data en supabase/seed.sql (INSERTs del texto tal cual llegó)
y genera supabase/setup_all.sql = schema.sql + seed.sql + ejecución de la resolución.

Así se ve exactamente cómo llegaron los datos a la base de datos: no hay botón de
importación de por medio, sólo este script.

Uso:  python3 scripts/build_seed.py
"""

import csv
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCES = [
    ("online_orders.csv", "source_online_orders"),
    ("store_tickets.csv", "source_store_tickets"),
    ("tasting_signups.csv", "source_tasting_signups"),
]


def lit(v):
    return "'" + v.replace("'", "''") + "'"


def main():
    out = ["-- Generado por scripts/build_seed.py a partir de /data/*.csv. No editar a mano.",
           "-- Carga las filas tal y como llegaron (texto sin limpiar).", ""]
    for fname, table in SOURCES:
        with open(ROOT / "data" / fname, encoding="utf-8", newline="") as f:
            rows = list(csv.DictReader(f))
        cols = list(rows[0].keys())
        out.append(f"truncate {table} restart identity cascade;")
        for i in range(0, len(rows), 200):
            chunk = rows[i:i + 200]
            values = ",\n".join("(" + ", ".join(lit(r[c]) for c in cols) + ")" for r in chunk)
            out.append(f"insert into {table} ({', '.join(cols)}) values\n{values};")
        out.append(f"-- {table}: {len(rows)} filas\n")
    out.append("""-- Segmentos de partida (del menú de activación del brief). Se guarda la regla, no la lista.
truncate segment restart identity;
insert into segment (name, description, definition) values
('Segunda compra (onboarding)',
 'Compraron una vez hace entre 30 y 90 días y no han repetido. La segunda compra es donde empieza la relación.',
 '{"channel":"email","max_purchases":1,"min_days_since_first":30,"max_days_since_first":90}'),
('Reactivación: inactivos con permiso',
 'Más de 9 meses sin comprar y con permiso de email. Secuencia de 2 envíos con parada y supresión de quien no abra.',
 '{"channel":"email","lifecycle":["lapsed"]}'),
('Asistentes a catas que nunca compraron',
 'Prospects con permiso de WhatsApp. La única audiencia donde un descuento está justificado.',
 '{"channel":"whatsapp","lifecycle":["prospect"]}'),
('Top 10 %: acceso anticipado',
 'El 10 % que más gasta. Sin descuento: acceso anticipado a las catas y a los vinos de añada limitada.',
 '{"channel":"email","top_value_decile":true}');
""")
    seed = "\n".join(out)
    (ROOT / "supabase" / "seed.sql").write_text(seed, encoding="utf-8")

    schema = (ROOT / "supabase" / "schema.sql").read_text(encoding="utf-8")
    setup = (schema + "\n\n-- ============================ DATOS ============================\n" + seed +
             "\n\n-- ============================ RESOLUCIÓN ============================\n"
             "select * from run_resolution();\n")
    (ROOT / "supabase" / "setup_all.sql").write_text(setup, encoding="utf-8")
    print("seed.sql y setup_all.sql generados")


if __name__ == "__main__":
    main()
