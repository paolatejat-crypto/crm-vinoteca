import Link from "next/link";
import { ConsentBadge, PageTitle, StageBadge } from "@/components/ui";
import { day, eur, num, SOURCE_LABEL, STAGE_LABEL } from "@/lib/format";
import type { Profile } from "@/lib/queries";
import { db, must } from "@/lib/supabase";

export const dynamic = "force-dynamic";
const PAGE = 25;

export default async function Contacts({ searchParams }: PageProps<"/contacts">) {
  const sp = await searchParams;
  const rawQ = typeof sp.q === "string" ? sp.q : "";
  // sólo letras, números y lo que aparece en emails/teléfonos: evita romper el filtro
  const q = rawQ.replace(/[^\p{L}\p{N}@.+\- ]/gu, "").trim();
  const stage = typeof sp.stage === "string" && sp.stage in STAGE_LABEL ? sp.stage : "";
  const page = Math.max(1, Number(sp.page) || 1);

  let query = db().from("contact_profile").select("*", { count: "exact" });
  if (q) {
    const digits = q.replace(/\D/g, "");
    const ors = [`display_name.ilike.*${q}*`, `email_norm.ilike.*${q.toLowerCase()}*`];
    if (digits.length >= 3) ors.push(`phone_norm.ilike.*${digits}*`);
    if (/^\d+$/.test(q)) ors.push(`contact_id.eq.${q}`);
    query = query.or(ors.join(","));
  }
  if (stage) query = query.eq("lifecycle_stage", stage);
  const res = await query.order("total_value", { ascending: false }).order("contact_id").range((page - 1) * PAGE, page * PAGE - 1);
  const rows = must(res) as Profile[];
  const total = res.count ?? 0;
  const pages = Math.max(1, Math.ceil(total / PAGE));
  const link = (p: number) => `/contacts?${new URLSearchParams({ ...(q && { q }), ...(stage && { stage }), page: String(p) })}`;

  return (
    <div>
      <PageTitle title="Contactos">
        Una fila por persona real, con su número de cliente propio. Ordenados por valor (lo que han gastado).
      </PageTitle>

      <form className="mb-4 flex flex-wrap gap-2" action="/contacts">
        <input name="q" defaultValue={q} placeholder="Nombre, email, móvil o nº de cliente" className="w-72 rounded border border-stone-300 bg-white px-3 py-1.5 text-sm" />
        <select name="stage" defaultValue={stage} className="rounded border border-stone-300 bg-white px-2 py-1.5 text-sm">
          <option value="">Todas las etapas</option>
          {Object.entries(STAGE_LABEL).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
        </select>
        <button className="rounded bg-wine px-4 py-1.5 text-sm text-white">Buscar</button>
        {(q || stage) && <Link href="/contacts" className="self-center text-sm text-stone-500 underline">Limpiar</Link>}
      </form>

      <p className="mb-2 text-sm text-stone-600">{num(total)} contactos</p>
      <div className="overflow-x-auto rounded-lg border border-stone-200 bg-white">
        <table className="text-sm">
          <thead>
            <tr><th>Nº</th><th>Nombre</th><th>Email / móvil</th><th>Etapa</th><th>Consentimiento</th><th>Fuentes</th><th className="num">Compras</th><th className="num">Valor</th><th>Última compra</th></tr>
          </thead>
          <tbody>
            {rows.map((c) => (
              <tr key={c.contact_id} className="hover:bg-stone-50">
                <td className="font-mono text-xs"><Link className="link" href={`/contacts/${c.contact_id}`}>#{c.contact_id}</Link></td>
                <td><Link href={`/contacts/${c.contact_id}`} className="hover:underline">{c.display_name ?? <span className="text-stone-400">(sin nombre)</span>}</Link><div className="text-xs text-stone-500">{c.city}</div></td>
                <td className="text-xs">{c.email_norm ?? <span className="text-stone-400">sin email</span>}<div className="text-stone-500">{c.phone_norm ?? "sin móvil"}</div></td>
                <td><StageBadge stage={c.lifecycle_stage} /></td>
                <td className="space-y-1">
                  <div><ConsentBadge label="Email" ok={c.consent_email} reachable={c.email_reachable} /></div>
                  <div><ConsentBadge label="WhatsApp" ok={c.consent_whatsapp} reachable={c.whatsapp_reachable} /></div>
                </td>
                <td className="text-xs">{c.sources.map((s) => SOURCE_LABEL[s] ?? s).join(", ")}</td>
                <td className="num">{c.purchases}</td>
                <td className="num">{eur(c.total_value)}</td>
                <td className="text-xs">{day(c.last_purchase_at)}</td>
              </tr>
            ))}
            {rows.length === 0 && <tr><td colSpan={9} className="py-6 text-center text-stone-500">Nadie coincide con la búsqueda.</td></tr>}
          </tbody>
        </table>
      </div>

      <div className="mt-3 flex items-center gap-3 text-sm">
        {page > 1 && <Link className="link" href={link(page - 1)}>← Anterior</Link>}
        <span className="text-stone-600">Página {page} de {pages}</span>
        {page < pages && <Link className="link" href={link(page + 1)}>Siguiente →</Link>}
      </div>
    </div>
  );
}
