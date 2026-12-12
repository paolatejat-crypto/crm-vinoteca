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
    try { initial = cleanDefinition(JSON.parse(sp.from)); } catch { /* definición no válida: empezamos de cero */ }
  }

  return (
    <div className="space-y-8">
      <PageTitle title="Segmentos">
        Un segmento es una regla, no una lista exportada. El número se calcula en el momento con los datos de hoy.
      </PageTitle>

      <section>
        <h2 className="mb-2 font-semibold">Segmentos guardados</h2>
        <div className="overflow-x-auto rounded-lg border border-stone-200 bg-white">
          <table className="text-sm">
            <thead><tr><th>Segmento</th><th>Regla</th><th className="num">Personas ahora</th></tr></thead>
            <tbody>
              {segments.map((s, i) => (
                <tr key={s.segment_id}>
                  <td className="w-64"><Link className="link font-medium" href={`/segments/${s.segment_id}`}>{s.name}</Link><div className="text-xs text-stone-500">{s.description}</div></td>
                  <td className="text-xs text-stone-600">{describe(s.definition).join(" · ")}</td>
                  <td className="num text-lg font-semibold">{counts[i].toLocaleString("es-ES")}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </section>

      <section>
        <h2 className="mb-2 font-semibold">Crear un segmento</h2>
        <SegmentBuilder initial={initial} />
      </section>
    </div>
  );
}
