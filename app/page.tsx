import Link from "next/link";
import { Card, Stat } from "@/components/ui";
import { METHOD_LABEL, num, pct } from "@/lib/format";
import { getPassCounts, getQuality } from "@/lib/queries";

export const dynamic = "force-dynamic";

export default async function Home() {
  const [q, passes] = await Promise.all([getQuality(), getPassCounts()]);
  const rowsInFiles = q.source_rows_total;

  return (
    <div className="space-y-6">
      <div>
        <h1 className="text-2xl font-semibold">Vinoteca Lumbre: one customer, not three</h1>
        <p className="mt-3 max-w-3xl leading-relaxed text-stone-700">
          Vinoteca Lumbre is a neighbourhood wine shop in Madrid that sells in its store, through its online shop and
          runs a tasting every month. Each channel keeps its customers its own way: the website by email, the till by
          the e-receipt email (when people give one) and the tastings by the mobile number written on a form. Today
          the shop thinks it has <strong>{num(rowsInFiles)}</strong> customer records, but it does not know that the
          person at Thursday&apos;s tasting is the same one who buys Albariño online, or how many of them it may legally
          contact. Without a single source of truth it cannot give its best customers first access, cannot convert
          tasting guests who never bought, and spends discounts on people who would have bought anyway.
        </p>
      </div>

      <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
        <Stat label="Rows across the 3 sources" value={num(rowsInFiles)} sub="what the shop thought it had" />
        <Stat label="Real people (contacts)" value={num(q.contacts_total)} sub="after merging duplicates" />
        <Stat label="Can be contacted" value={num(q.with_consent)} sub={`${pct(q.with_consent, q.contacts_total)} of all contacts`} />
        <Stat label="Rows with no owner" value={num(q.unresolved_rows)} sub="anonymous receipts and unreadable rows" />
      </div>

      <Card title="How the CRM decides two rows are the same person">
        <ol className="list-decimal space-y-1 pl-5 text-stone-700">
          <li><strong>Same email</strong> (normalised): same person. Merged automatically.</li>
          <li><strong>No email, same mobile</strong> (normalised): same person. Merged automatically.</li>
          <li><strong>Same mobile, different emails</strong>: merged and flagged.</li>
          <li><strong>Same name and city</strong>, no email or mobile in common: <em>not merged</em>; sent to a human review queue.</li>
          <li><strong>Nothing matches</strong>: a new person, with their own customer number.</li>
        </ol>
        <table className="mt-4 max-w-xl text-sm">
          <thead><tr><th>Rule</th><th className="num">Rows</th><th className="num">% of total</th></tr></thead>
          <tbody>
            {passes.map((p) => (
              <tr key={p.match_method}>
                <td>{METHOD_LABEL[p.match_method] ?? p.match_method}</td>
                <td className="num">{num(p.source_rows)}</td>
                <td className="num">{pct(p.source_rows, rowsInFiles)}</td>
              </tr>
            ))}
          </tbody>
        </table>
        <p className="mt-3 text-sm"><Link className="link" href="/model">See the data model and the full rule →</Link></p>
      </Card>

      <div className="grid gap-4 md:grid-cols-3">
        <Card title="Contacts"><p className="text-sm text-stone-600">Find anyone and see their purchases, tastings and the source rows behind them.</p><Link className="link text-sm" href="/contacts">Open →</Link></Card>
        <Card title="Segments"><p className="text-sm text-stone-600">Audiences defined as rules, with a live count and export.</p><Link className="link text-sm" href="/segments">Open →</Link></Card>
        <Card title="Data quality"><p className="text-sm text-stone-600">The six numbers that say what this database is worth.</p><Link className="link text-sm" href="/quality">Open →</Link></Card>
      </div>
    </div>
  );
}
