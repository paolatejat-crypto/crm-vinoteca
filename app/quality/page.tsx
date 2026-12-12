import Link from "next/link";
import { Card, Stat } from "@/components/ui";
import { day, METHOD_LABEL, num, pct } from "@/lib/format";
import { getPassCounts, getQuality } from "@/lib/queries";
import { db, must } from "@/lib/supabase";
import { rerunResolution } from "./actions";

export const dynamic = "force-dynamic";

export default async function Quality() {
  const [q, passes, reviews, shared] = await Promise.all([
    getQuality(),
    getPassCounts(),
    db().from("identity_review").select("*").order("review_id"),
    db().from("v_suspect_shared_email").select("*"),
  ]);
  const revs = must(reviews) as { review_id: number; new_contact_id: number; candidate_contact_id: number; reason: string; status: string; source_name: string }[];
  const sh = must(shared) as { contact_id: number; email_norm: string; first_names: string[] }[];
  const T = q.contacts_total;

  return (
    <div className="space-y-6">
      <div>
        <h1 className="text-2xl font-semibold">Calidad de datos</h1>
        <p className="mt-1 max-w-3xl text-stone-600">
          Seis números calculados en vivo, cada uno con su denominador. Fecha de referencia: {day(q.as_of)} (último día con actividad en los datos).
          Las consultas están en <code className="text-xs">supabase/schema.sql</code>, función <code className="text-xs">data_quality()</code>.
        </p>
      </div>

      <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
        <Stat label="1 · Con email utilizable" value={num(q.usable_email)} sub={`${pct(q.usable_email, T)} de ${num(T)} contactos`}
          help="Es el techo de cualquier campaña de email." />
        <Stat label="2 · Con consentimiento" value={num(q.with_consent)} sub={`${pct(q.with_consent, T)} de ${num(T)} contactos`}
          help={`Email: ${num(q.with_email_consent)} · WhatsApp: ${num(q.with_whatsapp_consent)}. Este es el techo legal de verdad.`} />
        <Stat label="3 · Duplicados encontrados y unidos" value={num(q.source_rows_joined)} sub={`${pct(q.source_rows_joined, q.source_rows_total)} de ${num(q.source_rows_total)} filas de origen`}
          help={`Filas que se unieron a una persona ya existente. Además: ${num(q.contacts_merged)} contactos fusionados (mismo móvil, otro email) y ${num(q.duplicate_rows)} filas repetidas idénticas.`} />
        <Stat label="4 · Filas de origen sin resolver" value={num(q.unresolved_rows)} sub={`${pct(q.unresolved_rows, q.source_rows_total)} de ${num(q.source_rows_total)} filas de origen`}
          help="Tickets de tienda sin email y filas sin ningún dato de contacto. Ventas que no sabemos de quién son." />
        <Stat label="5 · Sin actividad en 24 meses" value={num(q.stale_24m)} sub={`${pct(q.stale_24m, T)} de ${num(T)} contactos`}
          help="La base dormida." />
        <Stat label="6 · Sin ningún canal disponible" value={num(q.unreachable)} sub={`${pct(q.unreachable, T)} de ${num(T)} contactos`}
          help="Ni email con permiso ni WhatsApp con permiso: los guardamos pero no podemos hablarles." />
      </div>

      <Card title="Resolución de identidad: qué hizo cada pasada">
        <table className="max-w-2xl text-sm">
          <thead><tr><th>Pasada</th><th>Regla</th><th className="num">Filas</th><th className="num">%</th></tr></thead>
          <tbody>
            {passes.map((p) => (
              <tr key={p.match_method}><td>{p.match_pass}</td><td>{METHOD_LABEL[p.match_method]}</td><td className="num">{num(p.source_rows)}</td><td className="num">{pct(p.source_rows, q.source_rows_total)}</td></tr>
            ))}
            <tr className="font-semibold"><td></td><td>Total filas de origen</td><td className="num">{num(q.source_rows_total)}</td><td className="num">100 %</td></tr>
          </tbody>
        </table>
        <form action={rerunResolution} className="mt-3">
          <button className="rounded border border-wine px-3 py-1 text-sm text-wine hover:bg-wine-light">Volver a ejecutar la resolución</button>
          <span className="ml-2 text-xs text-stone-500">Es idempotente: sólo procesa filas nuevas, así que estos números no cambian si no llegan datos.</span>
        </form>
      </Card>

      <div className="grid gap-4 md:grid-cols-2">
        <Card title={`Cola de revisión (${revs.length})`}>
          <p className="mb-2 text-sm text-stone-600">Mismo nombre y ciudad, sin email ni móvil en común. Podrían ser la misma persona, pero un nombre no basta: lo decide una persona, no el CRM.</p>
          <table className="text-sm">
            <thead><tr><th>Nuevo</th><th>¿Es el mismo que…?</th><th>Motivo</th></tr></thead>
            <tbody>
              {revs.map((r) => (
                <tr key={r.review_id}>
                  <td><Link className="link" href={`/contacts/${r.new_contact_id}`}>#{r.new_contact_id}</Link></td>
                  <td><Link className="link" href={`/contacts/${r.candidate_contact_id}`}>#{r.candidate_contact_id}</Link></td>
                  <td className="text-xs">{r.reason}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </Card>
        <Card title={`Emails que parecen compartidos (${sh.length})`}>
          <p className="mb-2 text-sm text-stone-600">Un mismo email con nombres de pila distintos: probablemente el email familiar. La pasada 1 los ha unido; es el límite conocido de usar el email para encontrar a alguien.</p>
          <table className="text-sm">
            <thead><tr><th>Contacto</th><th>Email</th><th>Nombres que aparecen</th></tr></thead>
            <tbody>
              {sh.map((s) => (
                <tr key={s.contact_id}><td><Link className="link" href={`/contacts/${s.contact_id}`}>#{s.contact_id}</Link></td><td className="text-xs">{s.email_norm}</td><td className="text-xs">{s.first_names.join(", ")}</td></tr>
              ))}
            </tbody>
          </table>
        </Card>
      </div>
    </div>
  );
}
