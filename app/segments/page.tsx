import Link from "next/link";
import SegmentBuilder from "@/components/SegmentBuilder";
import { PageTitle } from "@/components/ui";
import { cleanDefinition, describe, type SegmentDefinition } from "@/lib/segments";
import { db, must } from "@/lib/supabase";

export const dynamic = "force-dynamic";

type Segment = { segment_id: number; name: string; description: string | null; definition: SegmentDefinition; created_at: string };

export default async function Segments({ searchParams }: PageProps<"/segments">) {
  const sp = await searchParams;
  const segments = must(await db().from("segment").select("*").order("segment_id")) as Segment[];
  const counts = await Promise.all(segments.map(async (s) => Number(must(await db().rpc("segment_count", { def: s.definition })))));
  let initial: SegmentDefinition | undefined;
  if (typeof sp.from === "string") {
    try { initial = cleanDefinition(JSON.parse(sp.from)); } catch { /* invalid definition: start from scratch */ }
  }

  return (
    <div className="space-y-8">
      <PageTitle title="Segments">
        A segment is a rule, not an exported list. The number is computed on the spot with today&apos;s data.
      </PageTitle>

      <section>
        <h2 className="mb-2 font-semibold">Saved segments</h2>
        <div className="overflow-x-auto rounded-lg border border-stone-200 bg-white">
          <table className="text-sm">
            <thead><tr><th>Segment</th><th>Rule</th><th className="num">People now</th></tr></thead>
            <tbody>
              {segments.map((s, i) => (
                <tr key={s.segment_id}>
                  <td className="w-64"><Link className="link font-medium" href={`/segments/${s.segment_id}`}>{s.name}</Link><div className="text-xs text-stone-500">{s.description}</div></td>
                  <td className="text-xs text-stone-600">{describe(s.definition).join(" · ")}</td>
                  <td className="num text-lg font-semibold">{counts[i].toLocaleString("en-GB")}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </section>

      <section>
        <h2 className="mb-2 font-semibold">Create a segment</h2>
        <SegmentBuilder initial={initial} />
      </section>
    </div>
  );
}
