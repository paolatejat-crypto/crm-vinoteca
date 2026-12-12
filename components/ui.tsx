import { STAGE_HELP, STAGE_LABEL } from "@/lib/format";

export function Card({ title, children, className = "" }: { title?: string; children: React.ReactNode; className?: string }) {
  return (
    <section className={`rounded-lg border border-stone-200 bg-white p-4 ${className}`}>
      {title && <h2 className="mb-3 font-semibold">{title}</h2>}
      {children}
    </section>
  );
}

export function Stat({ label, value, sub, help }: { label: string; value: string; sub?: string; help?: string }) {
  return (
    <div className="rounded-lg border border-stone-200 bg-white p-4">
      <div className="text-xs uppercase tracking-wide text-stone-500">{label}</div>
      <div className="mt-1 text-2xl font-semibold tabular-nums">{value}</div>
      {sub && <div className="text-sm text-stone-600 tabular-nums">{sub}</div>}
      {help && <p className="mt-2 text-xs text-stone-500">{help}</p>}
    </div>
  );
}

const STAGE_COLOR: Record<string, string> = {
  prospect: "bg-sky-50 text-sky-800 ring-sky-200",
  customer: "bg-emerald-50 text-emerald-800 ring-emerald-200",
  repeat: "bg-wine-light text-wine ring-rose-200",
  lapsed: "bg-stone-100 text-stone-600 ring-stone-300",
};

export function StageBadge({ stage }: { stage: string }) {
  return (
    <span title={STAGE_HELP[stage]} className={`inline-block rounded px-2 py-0.5 text-xs ring-1 ${STAGE_COLOR[stage] ?? ""}`}>
      {STAGE_LABEL[stage] ?? stage}
    </span>
  );
}

export function ConsentBadge({ label, ok, reachable }: { label: string; ok: boolean; reachable: boolean }) {
  const cls = reachable
    ? "bg-emerald-50 text-emerald-800 ring-emerald-200"
    : ok
      ? "bg-amber-50 text-amber-800 ring-amber-200"
      : "bg-stone-100 text-stone-500 ring-stone-200";
  const text = reachable ? "sí" : ok ? "sin dato" : "no";
  return (
    <span className={`inline-block rounded px-2 py-0.5 text-xs ring-1 ${cls}`} title={reachable ? "Se le puede escribir" : ok ? "Consintió pero no tenemos un dato válido" : "No consintió: no entra en ninguna audiencia"}>
      {label}: {text}
    </span>
  );
}

export function PageTitle({ title, children }: { title: string; children?: React.ReactNode }) {
  return (
    <div className="mb-5">
      <h1 className="text-2xl font-semibold">{title}</h1>
      {children && <div className="mt-1 max-w-3xl text-stone-600">{children}</div>}
    </div>
  );
}
