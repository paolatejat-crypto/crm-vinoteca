const LOCALE = "en-GB";

export const eur = (n: number | string | null | undefined) =>
  n == null ? "—" : Number(n).toLocaleString(LOCALE, { style: "currency", currency: "EUR" });

export const num = (n: number | null | undefined) => (n == null ? "—" : n.toLocaleString(LOCALE));

export const pct = (part: number, total: number) =>
  total === 0 ? "—" : `${((part / total) * 100).toLocaleString(LOCALE, { maximumFractionDigits: 1 })}%`;

export const day = (d: string | null | undefined) =>
  d ? new Date(d + (d.length === 10 ? "T00:00:00" : "")).toLocaleDateString(LOCALE, { day: "2-digit", month: "short", year: "numeric" }) : "—";

export const STAGE_LABEL: Record<string, string> = {
  prospect: "Prospect",
  customer: "Customer",
  repeat: "Repeat",
  lapsed: "Lapsed",
};

export const STAGE_HELP: Record<string, string> = {
  prospect: "Came to a tasting but has never bought",
  customer: "One purchase, within the last 9 months",
  repeat: "Two or more purchases, the latest within the last 9 months",
  lapsed: "No purchase in more than 9 months",
};

export const SOURCE_LABEL: Record<string, string> = {
  online_orders: "Online shop",
  store_tickets: "Physical store",
  tasting_signups: "Tastings",
};

export const METHOD_LABEL: Record<string, string> = {
  new_contact: "New person",
  email_exact: "Exact email",
  phone_exact: "Exact mobile",
  phone_diff_email: "Same mobile, different email",
  review_queue: "Name + city (review)",
  duplicate_row: "Duplicate row",
  unresolved: "Unresolved",
};

export const TYPE_LABEL: Record<string, string> = {
  online_order: "Online order",
  store_purchase: "In-store purchase",
  tasting_signup: "Tasting signup",
};

// Wine styles are stored as they arrive from the sources (Spanish); shown in English.
export const STYLE_LABEL: Record<string, string> = {
  tinto: "red",
  blanco: "white",
  espumoso: "sparkling",
  rosado: "rosé",
  generoso: "fortified",
};
export const style = (s: string | null | undefined) => (s ? STYLE_LABEL[s] ?? s : "—");
