// Un segmento es una REGLA. Esto es lo que se guarda (como JSON), nunca la lista de personas.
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

// Limpia lo que llega del formulario: sólo claves conocidas, números válidos, sin vacíos.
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

// La regla en palabras, para enseñarla en pantalla.
export function describe(d: SegmentDefinition): string[] {
  const s: string[] = [];
  const stage: Record<string, string> = { prospect: "prospect", customer: "cliente", repeat: "repetidor", lapsed: "inactivo" };
  const src: Record<string, string> = { online_orders: "tienda online", store_tickets: "tienda física", tasting_signups: "catas" };
  if (d.lifecycle?.length) s.push(`Etapa: ${d.lifecycle.map((x) => stage[x]).join(" o ")}`);
  if (d.min_purchases != null) s.push(`Al menos ${d.min_purchases} compras`);
  if (d.max_purchases != null) s.push(`Como mucho ${d.max_purchases} compras`);
  if (d.min_total_value != null) s.push(`Gasto total ≥ ${d.min_total_value} €`);
  if (d.min_recency_days != null) s.push(`Última compra hace ≥ ${d.min_recency_days} días`);
  if (d.max_recency_days != null) s.push(`Última compra hace ≤ ${d.max_recency_days} días`);
  if (d.min_days_since_first != null) s.push(`Primera compra hace ≥ ${d.min_days_since_first} días`);
  if (d.max_days_since_first != null) s.push(`Primera compra hace ≤ ${d.max_days_since_first} días`);
  if (d.top_value_decile) s.push("En el 10 % de clientes que más gasta");
  if (d.preferred_style) s.push(`Estilo preferido: ${d.preferred_style}`);
  if (d.has_source) s.push(`Aparece en: ${src[d.has_source]}`);
  if (d.lacks_source) s.push(`No aparece en: ${src[d.lacks_source]}`);
  s.push(
    d.channel === "whatsapp"
      ? "Siempre: con móvil válido y consentimiento de WhatsApp (regla fija)"
      : "Siempre: con email válido y consentimiento de email (regla fija)",
  );
  return s;
}
