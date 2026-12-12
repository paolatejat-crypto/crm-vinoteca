import "server-only";
import { createClient, type SupabaseClient } from "@supabase/supabase-js";

// The app only talks to the database from the server, with the secret key.
// It is never sent to the browser (it has no NEXT_PUBLIC_ prefix).
let client: SupabaseClient | null = null;

export function db(): SupabaseClient {
  if (client) return client;
  const url = process.env.SUPABASE_URL ?? process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.SUPABASE_SECRET_KEY ?? process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !key) {
    throw new Error(
      "Missing SUPABASE_URL and SUPABASE_SECRET_KEY (in .env.local or in Vercel → Settings → Environment Variables).",
    );
  }
  client = createClient(url, key, { auth: { persistSession: false } });
  return client;
}

// Throw Supabase errors instead of silently returning empty data.
export function must<T>(res: { data: T | null; error: { message: string } | null }): T {
  if (res.error) throw new Error(res.error.message);
  return res.data as T;
}
