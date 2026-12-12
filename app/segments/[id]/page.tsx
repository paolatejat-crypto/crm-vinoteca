import Link from "next/link";
import { notFound } from "next/navigation";
import { Card, StageBadge } from "@/components/ui";
import { day, eur, style } from "@/lib/format";
import type { Profile } from "@/lib/queries";
import { describe, type SegmentDefinition } from "@/lib/segments";
import { db, must } from "@/lib/supabase";

export const dynamic = "force-dynamic";

export default async function SegmentPage({ params }: PageProps<"/segments/[id]">) {
  const id = Number((await params).id);
  if (!Number.isInteger(id)) notFound();
  const seg = must(await db().from("segment").select("*").eq("segment_id", id).maybeSingle()) as
    { segment_id: number; name: string; description: string | null; definition: SegmentDefinition; created_at: string } | null;
  if (!seg) notFound();

  // Reopening = running the saved rule again
  const count = Number(must(await db().rpc("segment_count", { def: seg.definition })));
  const members = must(await db().rpc("segment_members", { def: seg.definition }).limit(50)) as Profile[];
  const ch = seg.definition.channel ?? "email";

  return (
    <div className="space-y-5">
      <div>
        <Link href="/segments" className="text-sm text-stone-500 hover:underline">← Segments</Link>
        <h1 className="mt-1 text-2xl font-semibold">{seg.name}</h1>
        {seg.description && <p className="mt-1 max-w-3xl text-stone-600">{seg.description}</p>}
      </div>

      <div className="grid gap-4 md:grid-cols-[280px_1fr]">
        <div className="rounded-lg border border-wine bg-wine-light p-4">
          <div className="text-xs uppercase tracking-wide text-wine">People now</div>
          <div className="text-4xl font-semibold tabular-nums text-wine">{count.toLocaleString("en-GB")}</div>
          <p className="mt-2 text-xs text-stone-600">Computed just now from the rule saved on {day(seg.created_at.slice(0, 10))}.</p>
          <a href={`/segments/export?id=${seg.segment_id}`} className="mt-3 inline-block rounded bg-wine px-3 py-1.5 text-sm text-white">Download CSV ({count})</a>
        </div>
        <Card title="The saved rule">
          <ul className="list-disc pl-5 text-sm">{describe(seg.definition).map((s) => <li key={s}>{s}</li>)}</ul>
          <pre className="mt-3 overflow-x-auto rounded bg-stone-100 p-2 text-xs">{JSON.stringify(seg.definition, null, 2)}</pre>
          <Link className="link text-sm" href={`/segments?from=${encodeURIComponent(JSON.stringify(seg.definition))}`}>Use as the base for another segment →</Link>
        </Card>
      </div>

      <Card title={`Who is in it${count > 50 ? " (top 50 by value)" : ""}`}>
        <table className="text-sm">
          <thead><tr><th>No.</th><th>Name</th><th>{ch === "whatsapp" ? "Mobile" : "Email"}</th><th>Stage</th><th className="num">Purchases</th><th className="num">Value</th><th>Last purchase</th><th>Style</th></tr></thead>
          <tbody>
            {members.map((m) => (
              <tr key={m.contact_id}>
                <td className="font-mono text-xs"><Link className="link" href={`/contacts/${m.contact_id}`}>#{m.contact_id}</Link></td>
                <td>{m.display_name ?? "—"}</td>
                <td className="text-xs">{ch === "whatsapp" ? m.phone_norm : m.email_norm}</td>
                <td><StageBadge stage={m.lifecycle_stage} /></td>
                <td className="num">{m.purchases}</td>
                <td className="num">{eur(m.total_value)}</td>
                <td className="text-xs">{day(m.last_purchase_at)}</td>
                <td className="text-xs">{style(m.preferred_style)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </Card>
    </div>
  );
}
