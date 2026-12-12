import "server-only";
import { db, must } from "@/lib/supabase";

export type Quality = {
  as_of: string;
  contacts_total: number;
  usable_email: number;
  with_consent: number;
  with_email_consent: number;
  with_whatsapp_consent: number;
  source_rows_total: number;
  source_rows_joined: number;
  contacts_merged: number;
  duplicate_rows: number;
  unresolved_rows: number;
  stale_24m: number;
  unreachable: number;
  review_pending: number;
  suspect_shared_email: number;
};

export async function getQuality(): Promise<Quality> {
  return must(await db().rpc("data_quality")) as Quality;
}

export type PassCount = { match_pass: number; match_method: string; source_rows: number };

export async function getPassCounts(): Promise<PassCount[]> {
  const rows = must(await db().from("v_resolution_counts").select("*")) as PassCount[];
  const order = ["email_exact", "phone_exact", "phone_diff_email", "review_queue", "new_contact", "duplicate_row", "unresolved"];
  return rows.sort((a, b) => order.indexOf(a.match_method) - order.indexOf(b.match_method));
}

export type Profile = {
  contact_id: number;
  display_name: string | null;
  email_norm: string | null;
  phone_norm: string | null;
  city: string | null;
  consent_email: boolean;
  consent_email_date: string | null;
  consent_whatsapp: boolean;
  consent_whatsapp_date: string | null;
  purchases: number;
  total_value: number;
  first_purchase_at: string | null;
  last_purchase_at: string | null;
  purchases_12m: number;
  tastings: number;
  last_interaction_at: string | null;
  preferred_style: string | null;
  sources: string[];
  recency_days: number | null;
  days_since_first_purchase: number | null;
  lifecycle_stage: string;
  value_decile: number | null;
  email_reachable: boolean;
  whatsapp_reachable: boolean;
};
