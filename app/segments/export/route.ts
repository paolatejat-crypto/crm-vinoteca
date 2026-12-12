import { style } from "@/lib/format";
import { cleanDefinition, type SegmentDefinition } from "@/lib/segments";
import { db, must } from "@/lib/supabase";
import type { Profile } from "@/lib/queries";

export const dynamic = "force-dynamic";

// Export ONLY what a campaign needs: who to write to, what to call them and what they like.
// No amounts, history, city or the other channel: what is not exported cannot leak.
export async function GET(req: Request) {
  const url = new URL(req.url);
  let def: SegmentDefinition;
  let name = "segment";
  const id = url.searchParams.get("id");
  if (id) {
    const seg = must(await db().from("segment").select("name, definition").eq("segment_id", Number(id)).maybeSingle()) as { name: string; definition: SegmentDefinition } | null;
    if (!seg) return new Response("Segment not found", { status: 404 });
    def = seg.definition;
    name = seg.name;
  } else {
    try { def = cleanDefinition(JSON.parse(url.searchParams.get("def") ?? "{}")); } catch { return new Response("Invalid definition", { status: 400 }); }
  }

  const rows = must(await db().rpc("segment_members", { def }).limit(100000)) as Profile[];
  const ch = def.channel ?? "email";
  const esc = (v: unknown) => `"${String(v ?? "").replace(/"/g, '""')}"`;
  const header = ["contact_id", "first_name", ch === "whatsapp" ? "mobile" : "email", "preferred_style"];
  const lines = rows.map((r) => [r.contact_id, (r.display_name ?? "").split(" ")[0], ch === "whatsapp" ? r.phone_norm : r.email_norm, r.preferred_style ? style(r.preferred_style) : ""].map(esc).join(","));
  const csv = [header.join(","), ...lines].join("\n") + "\n";
  const file = name.toLowerCase().normalize("NFD").replace(/[̀-ͯ]/g, "").replace(/[^a-z0-9]+/g, "-").replace(/(^-|-$)/g, "") || "segment";

  return new Response(csv, {
    headers: { "content-type": "text/csv; charset=utf-8", "content-disposition": `attachment; filename="${file}.csv"` },
  });
}
