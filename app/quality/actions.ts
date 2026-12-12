"use server";

import { revalidatePath } from "next/cache";
import { db, must } from "@/lib/supabase";

// Run identity resolution again. It is idempotent: with no new rows nothing changes.
export async function rerunResolution() {
  must(await db().rpc("run_resolution"));
  revalidatePath("/", "layout");
}
