"use server";

import { revalidatePath } from "next/cache";
import { db, must } from "@/lib/supabase";

// Vuelve a pasar la resolución. Es idempotente: si no hay filas nuevas no cambia nada.
export async function rerunResolution() {
  must(await db().rpc("run_resolution"));
  revalidatePath("/", "layout");
}
