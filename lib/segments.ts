import { STYLE_LABEL } from "@/lib/format";

// A segment is a RULE. This is what gets saved (as JSON), never the list of people.
export type SegmentDefinition = {
  channel: "email" | "whatsapp";
  lifecycle?: string[];
  min_purchases?: number;
  max_purchases?: number;
  min_total_value?: number;
  min_recency_days?: number;
  max_recency_days?: number;
  min_days_since_first?: number;
  max_days_since_first?: number;
  top_value_decile?: boolean;
  preferred_style?: string;
  has_source?: string;
  lacks_source?: string;
};

export const STYLES = ["tinto", "blanco", "espumoso", "rosado", "generoso"];

// Clean what comes from the form: known keys only, valid numbers, no empty values.
export function cleanDefinition(input: Record<string, unknown>): SegmentDefinition {
  const out: SegmentDefinition = { channel: input.channel === "whatsapp" ? "whatsapp" : "email" };
  const nums = [
    "min_purchases", "max_purchases", "min_total_value", "min_recency_days",
    "max_recency_days", "min_days_since_first", "max_days_since_first",
  ] as const;
  for (const k of nums) {
    const v = input[k];
    if (v === "" || v == null) continue;
    const n = Number(v);
    if (Number.isFinite(n) && n >= 0) out[k] = n;
  }
  if (Array.isArray(input.lifecycle)) {
    const l = input.lifecycle.filter((s) => ["prospect", "customer", "repeat", "lapsed"].includes(String(s))).map(String);
    if (l.length) out.lifecycle = l;
  }
  if (input.top_value_decile === true || input.top_value_decile === "true") out.top_value_decile = true;
  if (typeof input.preferred_style === "string" && STYLES.includes(input.preferred_style)) out.preferred_style = input.preferred_style;
  const sources = ["online_orders", "store_tickets", "tasting_signups"];
  if (typeof input.has_source === "string" && sources.includes(input.has_source)) out.has_source = input.has_source;
  if (typeof input.lacks_source === "string" && sources.includes(input.lacks_source)) out.lacks_source = input.lacks_source;
  return out;
}

// The rule in words, to show on screen.
export function describe(d: SegmentDefinition): string[] {
  const s: string[] = [];
  const stage: Record<string, string> = { prospect: "prospect", customer: "customer", repeat: "repeat", lapsed: "lapsed" };
  const src: Record<string, string> = { online_orders: "online shop", store_tickets: "physical store", tasting_signups: "tastings" };
  if (d.lifecycle?.length) s.push(`Stage: ${d.lifecycle.map((x) => stage[x]).join(" or ")}`);
  if (d.min_purchases != null) s.push(`At least ${d.min_purchases} purchase${d.min_purchases === 1 ? "" : "s"}`);
  if (d.max_purchases != null) s.push(`At most ${d.max_purchases} purchase${d.max_purchases === 1 ? "" : "s"}`);
  if (d.min_total_value != null) s.push(`Total spend ≥ €${d.min_total_value}`);
  if (d.min_recency_days != null) s.push(`Last purchase ≥ ${d.min_recency_days} days ago`);
  if (d.max_recency_days != null) s.push(`Last purchase ≤ ${d.max_recency_days} days ago`);
  if (d.min_days_since_first != null) s.push(`First purchase ≥ ${d.min_days_since_first} days ago`);
  if (d.max_days_since_first != null) s.push(`First purchase ≤ ${d.max_days_since_first} days ago`);
  if (d.top_value_decile) s.push("In the top 10% of customers by spend");
  if (d.preferred_style) s.push(`Preferred style: ${STYLE_LABEL[d.preferred_style] ?? d.preferred_style}`);
  if (d.has_source) s.push(`Appears in: ${src[d.has_source]}`);
  if (d.lacks_source) s.push(`Does not appear in: ${src[d.lacks_source]}`);
  s.push(
    d.channel === "whatsapp"
      ? "Always: valid mobile and WhatsApp consent (fixed rule)"
      : "Always: valid email and email consent (fixed rule)",
  );
  return s;
}
