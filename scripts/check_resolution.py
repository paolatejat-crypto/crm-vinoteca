"""
Compara la resolución de identidad del CRM con la "verdad" que guardó el generador de datos.
Uso:  DATABASE_URL="postgresql://..." python3 scripts/check_resolution.py data/ground_truth.json
(necesita psql instalado; DATABASE_URL es la cadena de conexión de Supabase → Connect)
"""
import json, os, subprocess, collections, sys
t=json.load(open(sys.argv[1] if len(sys.argv) > 1 else "data/ground_truth.json"))
conn = os.environ.get("DATABASE_URL")
target = [conn] if conn else ["-h","/tmp/pg","-U","postgres","-d","crm"]
q="""select l.source_name, coalesce(o.order_id,s.ticket_id,ts.signup_id), l.contact_id, l.match_method
from contact_source_link l
left join source_online_orders o on l.source_name='online_orders' and o.raw_id=l.source_row_id
left join source_store_tickets s on l.source_name='store_tickets' and s.raw_id=l.source_row_id
left join source_tasting_signups ts on l.source_name='tasting_signups' and ts.raw_id=l.source_row_id"""
out=subprocess.run(["psql",*target,"-At","-F","\t","-c",q],capture_output=True,text=True).stdout
truth={}
for src,rows in t["row_to_person"].items():
    for nid,pid in rows: truth[(src,nid)]=pid
c2p=collections.defaultdict(set); p2c=collections.defaultdict(set); unres=collections.Counter()
for line in out.strip().split("\n"):
    src,nid,cid,m=line.split("\t")
    pid=truth[(src,nid)]
    if cid=="": unres[(src, pid is None)]+=1; continue
    c2p[cid].add(pid); p2c[pid].add(cid)
impure={c:p for c,p in c2p.items() if len(p)>1}
split={p:c for p,c in p2c.items() if len(c)>1}
print("contacts",len(c2p),"people resolved",len(p2c))
print("unresolved (src, truly anonymous)",dict(unres))
print("contacts mixing people (false merges):",impure)
print("people split across contacts (missed merges):",len(split), split)
print("real identifiable people:", t["people_identifiable_from_some_row"], "· contacts created:", len(c2p))
