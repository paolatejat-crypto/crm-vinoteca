import { Card, PageTitle } from "@/components/ui";

export const dynamic = "force-static";

const TABLES: [string, string, string][] = [
  ["contact", "One real person, customer or prospect", "contact_id (minted by the CRM), email_norm, phone_norm, display_name, name_norm, city, consent_email (+date, source), consent_whatsapp (+date, source), merged_into"],
  ["interaction", "Something a person did, with a date", "interaction_id, contact_id, occurred_at, type, is_purchase, amount_eur, channel, detail, wine_style, source_name, source_row_id"],
  ["source_online_orders", "One web order, exactly as it arrived", "raw_id, order_id, customer_name, email, phone, ordered_at, product, wine_style, amount_eur, shipping_city, newsletter_optin"],
  ["source_store_tickets", "One till receipt, exactly as it arrived", "raw_id, ticket_id, sold_at, customer_email (sometimes), product, wine_style, amount_eur"],
  ["source_tasting_signups", "One tasting signup, exactly as it arrived", "raw_id, signup_id, full_name, mobile, city, tasting, signed_up_on, whatsapp_ok  (no email)"],
  ["contact_source_link", "Which source row is which person, and why", "link_id, contact_id, source_name, source_row_id, match_method, match_pass, match_score, flagged, original_contact_id"],
  ["identity_review", "A possible match that a human decides", "review_id, source_row, new_contact_id, candidate_contact_id, reason, status"],
  ["segment", "An audience saved as a rule", "segment_id, name, description, definition (JSON)"],
];

export default function Model() {
  return (
    <div className="space-y-6">
      <PageTitle title="Data model and identity rule">
        What the wine shop needs to remember, what each thing is, and how they connect.
      </PageTitle>

      <Card title="The tables">
        <div className="overflow-x-auto">
          <table className="text-sm">
            <thead><tr><th>Table</th><th>One row is…</th><th>Important fields</th></tr></thead>
            <tbody>{TABLES.map(([t, r, f]) => <tr key={t}><td className="font-mono text-xs">{t}</td><td>{r}</td><td className="text-xs text-stone-600">{f}</td></tr>)}</tbody>
          </table>
        </div>
      </Card>

      <Card title="How they connect">
        <pre className="overflow-x-auto rounded bg-stone-100 p-3 text-xs leading-relaxed">{`source_online_orders ─┐
source_store_tickets ─┼──<  contact_source_link  >──  contact  ──<  interaction
source_tasting_signups┘      (one source row            │  ▲
                              → at most 1 person)        │  └── merged_into (a dead number points to the survivor)
                                                         └──<  identity_review (possible matches, not merged)
segment: stores a rule (JSON) that runs against contact + interaction`}</pre>
        <ul className="mt-3 list-disc space-y-1 pl-5 text-sm text-stone-700">
          <li>One person has many interactions. Each interaction belongs to exactly one person.</li>
          <li>One person has many source links. Each source row resolves to at most one person.</li>
          <li>Source tables never point at a person directly, only through the link table, because joining is a decision and decisions get recorded.</li>
          <li>Email, mobile or name are how we <em>find</em> someone; the customer number is what we <em>call</em> them. None of them is the key.</li>
        </ul>
      </Card>

      <Card title="The identity rule (in order, strongest signal first)">
        <table className="text-sm">
          <thead><tr><th>Pass</th><th>Rule</th><th>Confidence</th><th>What it does</th></tr></thead>
          <tbody>
            <tr><td>0</td><td>Row identical to an earlier row from the same source</td><td>—</td><td>Linked to the same person but not counted twice</td></tr>
            <tr><td>1</td><td>Same normalised email (trimmed, lowercase)</td><td>High</td><td>Merged automatically</td></tr>
            <tr><td>2</td><td>No email, same normalised mobile (+34XXXXXXXXX)</td><td>High</td><td>Merged automatically</td></tr>
            <tr><td>3</td><td>Same mobile, different emails</td><td>Medium</td><td>Merged and flagged ⚑; the oldest number survives</td></tr>
            <tr><td>4</td><td>Same normalised name + same city, nothing else in common</td><td>Low</td><td><strong>Not merged.</strong> New person + review queue</td></tr>
            <tr><td>5</td><td>Nothing matches</td><td>—</td><td>New person with their own number</td></tr>
          </tbody>
        </table>
        <ul className="mt-3 list-disc space-y-1 pl-5 text-sm text-stone-700">
          <li>A row resolved in one pass is never reconsidered in a later one.</li>
          <li>Every decision writes a row in <code>contact_source_link</code> with its rule and confidence: no link row, no merge.</li>
          <li>Gmail dots and &quot;+tags&quot; are not stripped: that would be guessing.</li>
          <li>A value that cannot be read (email without a domain, incomplete mobile, a phone typed into the name field) is left empty; it is never corrected by guesswork.</li>
          <li>Why is a name not enough? A city has more than one &quot;María García&quot;. Merging on names destroys the data of two different people, so a human decides.</li>
          <li>Known limit: two people sharing the family email are merged in pass 1. The CRM detects them (same email, different first names) and shows them under Data quality.</li>
        </ul>
      </Card>
    </div>
  );
}
