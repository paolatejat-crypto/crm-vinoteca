import Link from "next/link";
import { notFound, redirect } from "next/navigation";
import { Card, ConsentBadge, StageBadge } from "@/components/ui";
import { day, eur, METHOD_LABEL, SOURCE_LABEL, STAGE_HELP, TYPE_LABEL } from "@/lib/format";
import type { Profile } from "@/lib/queries";
import { db, must } from "@/lib/supabase";

export const dynamic = "force-dynamic";

type Interaction = { interaction_id: number; occurred_at: string; type: string; amount_eur: number | null; channel: string; detail: string | null; wine_style: string | null; source_name: string; source_row_id: number };
type Link_ = { link_id: number; source_name: string; source_row_id: number; source_natural_id: string; match_method: string; match_pass: number; match_score: number | null; flagged: boolean; original_contact_id: number | null };

const RAW_TABLE: Record<string, string> = {
  online_orders: "source_online_orders",
  store_tickets: "source_store_tickets",
  tasting_signups: "source_tasting_signups",
};

export default async function ContactPage({ params, searchParams }: PageProps<"/contacts/[id]">) {
  const { id: idStr } = await params;
  const sp = await searchParams;
  const id = Number(idStr);
  if (!Number.isInteger(id) || id <= 0) notFound();

  const base = must(await db().from("contact").select("contact_id, merged_into, merged_at, consent_email_source, consent_whatsapp_source, created_at").eq("contact_id", id).maybeSingle()) as
    { contact_id: number; merged_into: number | null; merged_at: string | null; consent_email_source: string | null; consent_whatsapp_source: string | null; created_at: string } | null;
  if (!base) notFound();
  // Un número "muerto" por una fusión sigue funcionando: lleva al superviviente.
  if (base.merged_into) redirect(`/contacts/${base.merged_into}?from=${id}`);

  const [profile, interactions, links, reviews, mergedAway] = await Promise.all([
    db().from("contact_profile").select("*").eq("contact_id", id).single(),
    db().from("interaction").select("*").eq("contact_id", id).order("occurred_at", { ascending: false }),
    db().from("contact_source_link").select("*").eq("contact_id", id).order("source_name").order("source_row_id"),
    db().from("identity_review").select("*").or(`new_contact_id.eq.${id},candidate_contact_id.eq.${id}`),
    db().from("contact").select("contact_id, email_norm, merged_at").eq("merged_into", id),
  ]);
  const c = must(profile) as Profile;
  const ints = must(interactions) as Interaction[];
  const lks = must(links) as Link_[];
  const revs = must(reviews) as { review_id: number; new_contact_id: number; candidate_contact_id: number; reason: string; status: string }[];
  const dead = must(mergedAway) as { contact_id: number; email_norm: string | null; merged_at: string }[];

  // Las filas originales, tal y como llegaron, para enseñar qué se unió
  const raw: Record<string, Record<number, Record<string, string>>> = {};
  for (const [src, table] of Object.entries(RAW_TABLE)) {
    const ids = lks.filter((l) => l.source_name === src).map((l) => l.source_row_id);
    if (!ids.length) continue;
    const rows = must(await db().from(table).select("*").in("raw_id", ids)) as Record<string, string>[];
    raw[src] = Object.fromEntries(rows.map((r) => [Number(r.raw_id), r]));
  }
  const rawSummary = (src: string, r?: Record<string, string>) => {
    if (!r) return "";
    if (src === "online_orders") return `${r.customer_name} · ${r.email || "(sin email)"} · ${r.phone} · ${r.ordered_at}`;
    if (src === "store_tickets") return `${r.customer_email || "(sin email)"} · ${r.sold_at} · ${r.product}`;
    return `${r.full_name} · ${r.mobile || "(sin móvil)"} · ${r.city} · ${r.signed_up_on}`;
  };

  return (
    <div className="space-y-5">
      {sp.from && (
        <div className="rounded border border-amber-300 bg-amber-50 p-3 text-sm">
          El cliente #{String(sp.from)} se fusionó con este. Su número sigue existiendo y apunta aquí, así que nada de lo que lo usaba se rompe.
        </div>
      )}
      <div className="flex flex-wrap items-start justify-between gap-4">
        <div>
          <Link href="/contacts" className="text-sm text-stone-500 hover:underline">← Contactos</Link>
          <h1 className="mt-1 text-2xl font-semibold">{c.display_name ?? "(sin nombre)"}</h1>
          <div className="mt-1 flex flex-wrap items-center gap-2 text-sm text-stone-600">
            <span className="font-mono">Cliente #{c.contact_id}</span>
            <StageBadge stage={c.lifecycle_stage} />
            <span className="text-xs">{STAGE_HELP[c.lifecycle_stage]}</span>
          </div>
        </div>
        <div className="flex gap-2">
          <ConsentBadge label="Email" ok={c.consent_email} reachable={c.email_reachable} />
          <ConsentBadge label="WhatsApp" ok={c.consent_whatsapp} reachable={c.whatsapp_reachable} />
        </div>
      </div>

      <div className="grid gap-4 md:grid-cols-3">
        <Card title="Datos de la persona">
          <dl className="grid grid-cols-[auto_1fr] gap-x-3 gap-y-1 text-sm">
            <dt className="text-stone-500">Email</dt><dd>{c.email_norm ?? "—"}</dd>
            <dt className="text-stone-500">Móvil</dt><dd>{c.phone_norm ?? "—"}</dd>
            <dt className="text-stone-500">Ciudad</dt><dd>{c.city ?? "—"}</dd>
            <dt className="text-stone-500">Fuentes</dt><dd>{c.sources.map((s) => SOURCE_LABEL[s]).join(", ")}</dd>
          </dl>
          {dead.length > 0 && (
            <p className="mt-3 text-xs text-stone-600">
              Números fusionados aquí: {dead.map((d) => <Link key={d.contact_id} className="link mr-1" href={`/contacts/${d.contact_id}`}>#{d.contact_id}</Link>)}
              ({dead.map((d) => d.email_norm).filter(Boolean).join(", ")})
            </p>
          )}
        </Card>
        <Card title="Calculado de los datos">
          <dl className="grid grid-cols-[auto_1fr] gap-x-3 gap-y-1 text-sm">
            <dt className="text-stone-500">Compras</dt><dd>{c.purchases} ({c.purchases_12m} en 12 meses)</dd>
            <dt className="text-stone-500">Valor total</dt><dd>{eur(c.total_value)}{c.value_decile === 10 && <span className="ml-2 rounded bg-wine-light px-1.5 text-xs text-wine">top 10 %</span>}</dd>
            <dt className="text-stone-500">Primera compra</dt><dd>{day(c.first_purchase_at)}</dd>
            <dt className="text-stone-500">Última compra</dt><dd>{day(c.last_purchase_at)}{c.recency_days != null && ` (hace ${c.recency_days} días)`}</dd>
            <dt className="text-stone-500">Catas</dt><dd>{c.tastings}</dd>
            <dt className="text-stone-500">Estilo preferido</dt><dd>{c.preferred_style ?? "—"}</dd>
          </dl>
        </Card>
        <Card title="Consentimiento">
          <dl className="grid grid-cols-[auto_1fr] gap-x-3 gap-y-1 text-sm">
            <dt className="text-stone-500">Email</dt><dd>{c.consent_email ? "Sí" : "No"} {c.consent_email_date && `· ${day(c.consent_email_date)}`}</dd>
            <dt className="text-stone-500">Origen</dt><dd className="text-xs">{base.consent_email_source ?? "nunca se le preguntó"}</dd>
            <dt className="text-stone-500">WhatsApp</dt><dd>{c.consent_whatsapp ? "Sí" : "No"} {c.consent_whatsapp_date && `· ${day(c.consent_whatsapp_date)}`}</dd>
            <dt className="text-stone-500">Origen</dt><dd className="text-xs">{base.consent_whatsapp_source ?? "nunca se le preguntó"}</dd>
          </dl>
          <p className="mt-2 text-xs text-stone-500">Manda la última respuesta registrada en cada canal.</p>
        </Card>
      </div>

      <Card title={`Historial (${ints.length}) · las tres fuentes en una sola línea de tiempo`}>
        <table className="text-sm">
          <thead><tr><th>Fecha</th><th>Qué</th><th>Detalle</th><th>Canal</th><th className="num">Importe</th></tr></thead>
          <tbody>
            {ints.map((i) => (
              <tr key={i.interaction_id}>
                <td className="whitespace-nowrap">{day(i.occurred_at)}</td>
                <td>{TYPE_LABEL[i.type]}</td>
                <td>{i.detail}{i.wine_style && <span className="ml-2 text-xs text-stone-500">{i.wine_style}</span>}</td>
                <td className="text-xs">{SOURCE_LABEL[i.source_name]}</td>
                <td className="num">{i.amount_eur != null ? eur(i.amount_eur) : "—"}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </Card>

      <Card title={`Filas de origen unidas en esta persona (${lks.length})`}>
        <p className="mb-2 text-sm text-stone-600">Cada fila tal y como llegó, y la regla que la asignó a este cliente.</p>
        <div className="overflow-x-auto">
          <table className="text-sm">
            <thead><tr><th>Fuente</th><th>Id en la fuente</th><th>Lo que llegó</th><th>Regla</th><th className="num">Confianza</th></tr></thead>
            <tbody>
              {lks.map((l) => (
                <tr key={l.link_id} className={l.flagged ? "bg-amber-50" : ""}>
                  <td className="whitespace-nowrap">{SOURCE_LABEL[l.source_name]}</td>
                  <td className="font-mono text-xs">{l.source_natural_id}</td>
                  <td className="font-mono text-xs">{rawSummary(l.source_name, raw[l.source_name]?.[l.source_row_id])}</td>
                  <td className="whitespace-nowrap">
                    {l.match_pass > 0 && <span className="text-stone-500">Pasada {l.match_pass} · </span>}{METHOD_LABEL[l.match_method]}
                    {l.flagged && <span className="ml-1 text-xs text-amber-800">⚑ marcada</span>}
                    {l.original_contact_id && <div className="text-xs text-stone-500">venía del #{l.original_contact_id}</div>}
                  </td>
                  <td className="num">{l.match_score ?? "—"}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </Card>

      {revs.length > 0 && (
        <Card title="Pendiente de revisión">
          {revs.map((r) => (
            <p key={r.review_id} className="text-sm">
              {r.reason}: <Link className="link" href={`/contacts/${r.new_contact_id}`}>#{r.new_contact_id}</Link> podría ser{" "}
              <Link className="link" href={`/contacts/${r.candidate_contact_id}`}>#{r.candidate_contact_id}</Link>. No se han unido automáticamente.
            </p>
          ))}
        </Card>
      )}
    </div>
  );
}
