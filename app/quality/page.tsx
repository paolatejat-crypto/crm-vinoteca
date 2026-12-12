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
        <h1 className="text-2xl font-semibold">Data quality</h1>
        <p className="mt-1 max-w-3xl text-stone-600">
          Six numbers computed live, each with its denominator. Reference date: {day(q.as_of)} (the last day with activity in the data).
          The queries are in <code className="text-xs">supabase/schema.sql</code>, function <code className="text-xs">data_quality()</code>.
        </p>
      </div>

      <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
        <Stat label="1 · Usable email" value={num(q.usable_email)} sub={`${pct(q.usable_email, T)} of ${num(T)} contacts`}
          help="The ceiling of any email audience." />
        <Stat label="2 · With consent" value={num(q.with_consent)} sub={`${pct(q.with_consent, T)} of ${num(T)} contacts`}
          help={`Email: ${num(q.with_email_consent)} · WhatsApp: ${num(q.with_whatsapp_consent)}. This is the real, legal ceiling.`} />
        <Stat label="3 · Duplicates found and merged" value={num(q.source_rows_joined)} sub={`${pct(q.source_rows_joined, q.source_rows_total)} of ${num(q.source_rows_total)} source rows`}
          help={`Rows joined to a person who already existed. Plus: ${num(q.contacts_merged)} contacts merged (same mobile, different email) and ${num(q.duplicate_rows)} identical repeated rows.`} />
        <Stat label="4 · Source rows left unresolved" value={num(q.unresolved_rows)} sub={`${pct(q.unresolved_rows, q.source_rows_total)} of ${num(q.source_rows_total)} source rows`}
          help="Store receipts without an email and rows with no contact data at all. Sales we cannot attribute to anyone." />
        <Stat label="5 · No interaction in 24 months" value={num(q.stale_24m)} sub={`${pct(q.stale_24m, T)} of ${num(T)} contacts`}
          help="The stale base." />
        <Stat label="6 · Reachable on no channel" value={num(q.unreachable)} sub={`${pct(q.unreachable, T)} of ${num(T)} contacts`}
          help="No email with consent and no WhatsApp with consent: we store them but cannot talk to them." />
      </div>

      <Card title="Identity resolution: what each pass did">
        <table className="max-w-2xl text-sm">
          <thead><tr><th>Pass</th><th>Rule</th><th className="num">Rows</th><th className="num">%</th></tr></thead>
          <tbody>
            {passes.map((p) => (
              <tr key={p.match_method}><td>{p.match_pass}</td><td>{METHOD_LABEL[p.match_method]}</td><td className="num">{num(p.source_rows)}</td><td className="num">{pct(p.source_rows, q.source_rows_total)}</td></tr>
            ))}
            <tr className="font-semibold"><td></td><td>Total source rows</td><td className="num">{num(q.source_rows_total)}</td><td className="num">100%</td></tr>
          </tbody>
        </table>
        <form action={rerunResolution} className="mt-3">
          <button className="rounded border border-wine px-3 py-1 text-sm text-wine hover:bg-wine-light">Run resolution again</button>
          <span className="ml-2 text-xs text-stone-500">It is idempotent: it only processes new rows, so these numbers do not change unless new data arrives.</span>
        </form>
      </Card>

      <div className="grid gap-4 md:grid-cols-2">
        <Card title={`Review queue (${revs.length})`}>
          <p className="mb-2 text-sm text-stone-600">Same name and city, no email or mobile in common. They might be the same person, but a name is not enough: a human decides, not the CRM.</p>
          <table className="text-sm">
            <thead><tr><th>New</th><th>Same as…?</th><th>Reason</th></tr></thead>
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
        <Card title={`Emails that look shared (${sh.length})`}>
          <p className="mb-2 text-sm text-stone-600">One email with different first names: probably the family address. Pass 1 merged them; this is the known limit of using email to find someone.</p>
          <table className="text-sm">
            <thead><tr><th>Contact</th><th>Email</th><th>First names seen</th></tr></thead>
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
