import "server-only";
import { createClient, type SupabaseClient } from "@supabase/supabase-js";

// La app sólo habla con la base de datos desde el servidor, con la clave secreta.
// Nunca se envía al navegador (no lleva el prefijo NEXT_PUBLIC_).
let client: SupabaseClient | null = null;

export function db(): SupabaseClient {
  if (client) return client;
  const url = process.env.SUPABASE_URL ?? process.env.NEXT_PUBLIC_SUPABASE_URL;
  const key = process.env.SUPABASE_SECRET_KEY ?? process.env.SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !key) {
    throw new Error(
      "Faltan las variables SUPABASE_URL y SUPABASE_SECRET_KEY (en .env.local o en Vercel → Settings → Environment Variables).",
    );
  }
  client = createClient(url, key, { auth: { persistSession: false } });
  return client;
}

// Lanza el error de Supabase en vez de devolver datos vacíos en silencio.
export function must<T>(res: { data: T | null; error: { message: string } | null }): T {
  if (res.error) throw new Error(res.error.message);
  return res.data as T;
}
