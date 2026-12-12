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
  // letters, digits and email/phone characters only, so the filter cannot break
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
      <PageTitle title="Contacts">
        One row per real person, with their own customer number. Sorted by value (total spend).
      </PageTitle>

      <form className="mb-4 flex flex-wrap gap-2" action="/contacts">
        <input name="q" defaultValue={q} placeholder="Name, email, mobile or customer no." className="w-72 rounded border border-stone-300 bg-white px-3 py-1.5 text-sm" />
        <select name="stage" defaultValue={stage} className="rounded border border-stone-300 bg-white px-2 py-1.5 text-sm">
          <option value="">All stages</option>
          {Object.entries(STAGE_LABEL).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
        </select>
        <button className="rounded bg-wine px-4 py-1.5 text-sm text-white">Search</button>
        {(q || stage) && <Link href="/contacts" className="self-center text-sm text-stone-500 underline">Clear</Link>}
      </form>

      <p className="mb-2 text-sm text-stone-600">{num(total)} contacts</p>
      <div className="overflow-x-auto rounded-lg border border-stone-200 bg-white">
        <table className="text-sm">
          <thead>
            <tr><th>No.</th><th>Name</th><th>Email / mobile</th><th>Stage</th><th>Consent</th><th>Sources</th><th className="num">Purchases</th><th className="num">Value</th><th>Last purchase</th></tr>
          </thead>
          <tbody>
            {rows.map((c) => (
              <tr key={c.contact_id} className="hover:bg-stone-50">
                <td className="font-mono text-xs"><Link className="link" href={`/contacts/${c.contact_id}`}>#{c.contact_id}</Link></td>
                <td><Link href={`/contacts/${c.contact_id}`} className="hover:underline">{c.display_name ?? <span className="text-stone-400">(no name)</span>}</Link><div className="text-xs text-stone-500">{c.city}</div></td>
                <td className="text-xs">{c.email_norm ?? <span className="text-stone-400">no email</span>}<div className="text-stone-500">{c.phone_norm ?? "no mobile"}</div></td>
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
            {rows.length === 0 && <tr><td colSpan={9} className="py-6 text-center text-stone-500">Nobody matches this search.</td></tr>}
          </tbody>
        </table>
      </div>

      <div className="mt-3 flex items-center gap-3 text-sm">
        {page > 1 && <Link className="link" href={link(page - 1)}>← Previous</Link>}
        <span className="text-stone-600">Page {page} of {pages}</span>
        {page < pages && <Link className="link" href={link(page + 1)}>Next →</Link>}
      </div>
    </div>
  );
}
