"use server";

import { redirect } from "next/navigation";
import { cleanDefinition } from "@/lib/segments";
import { db, must } from "@/lib/supabase";

// Recuento en vivo: se ejecuta la regla en la base de datos cada vez que cambia un criterio.
export async function countSegment(input: Record<string, unknown>): Promise<number> {
  const def = cleanDefinition(input);
  return Number(must(await db().rpc("segment_count", { def })));
}

// Guardar un segmento guarda la DEFINICIÓN (JSON), no la lista de personas.
export async function saveSegment(name: string, description: string, input: Record<string, unknown>) {
  const def = cleanDefinition(input);
  const clean = name.trim().slice(0, 120);
  if (!clean) throw new Error("El segmento necesita un nombre");
  const row = must(
    await db().from("segment").insert({ name: clean, description: description.trim().slice(0, 500) || null, definition: def }).select("segment_id").single(),
  ) as { segment_id: number };
  redirect(`/segments/${row.segment_id}`);
}
