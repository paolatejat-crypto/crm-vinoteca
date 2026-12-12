export const eur = (n: number | string | null | undefined) =>
  n == null ? "—" : Number(n).toLocaleString("es-ES", { style: "currency", currency: "EUR" });

export const num = (n: number | null | undefined) => (n == null ? "—" : n.toLocaleString("es-ES"));

export const pct = (part: number, total: number) =>
  total === 0 ? "—" : `${((part / total) * 100).toLocaleString("es-ES", { maximumFractionDigits: 1 })} %`;

export const day = (d: string | null | undefined) =>
  d ? new Date(d + (d.length === 10 ? "T00:00:00" : "")).toLocaleDateString("es-ES", { day: "2-digit", month: "short", year: "numeric" }) : "—";

export const STAGE_LABEL: Record<string, string> = {
  prospect: "Prospect",
  customer: "Cliente",
  repeat: "Repetidor",
  lapsed: "Inactivo",
};

export const STAGE_HELP: Record<string, string> = {
  prospect: "Ha venido a una cata pero nunca ha comprado",
  customer: "Una sola compra, en los últimos 9 meses",
  repeat: "Dos compras o más, la última en los últimos 9 meses",
  lapsed: "Más de 9 meses sin comprar",
};

export const SOURCE_LABEL: Record<string, string> = {
  online_orders: "Tienda online",
  store_tickets: "Tienda física",
  tasting_signups: "Catas",
};

export const METHOD_LABEL: Record<string, string> = {
  new_contact: "Persona nueva",
  email_exact: "Email exacto",
  phone_exact: "Teléfono exacto",
  phone_diff_email: "Mismo teléfono, otro email",
  review_queue: "Nombre + ciudad (revisión)",
  duplicate_row: "Fila duplicada",
  unresolved: "Sin resolver",
};

export const TYPE_LABEL: Record<string, string> = {
  online_order: "Pedido online",
  store_purchase: "Compra en tienda",
  tasting_signup: "Inscripción a cata",
};
