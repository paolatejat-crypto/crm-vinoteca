"use client";

import { useEffect, useState, useTransition } from "react";
import { countSegment, saveSegment } from "@/app/segments/actions";
import { describe, STYLES, type SegmentDefinition } from "@/lib/segments";

const STAGES = [["prospect", "Prospect"], ["customer", "Cliente"], ["repeat", "Repetidor"], ["lapsed", "Inactivo"]];
const SOURCES = [["online_orders", "Tienda online"], ["store_tickets", "Tienda física"], ["tasting_signups", "Catas"]];
const NUMS: [keyof SegmentDefinition, string][] = [
  ["min_purchases", "Compras mín."],
  ["max_purchases", "Compras máx."],
  ["min_total_value", "Gasto total mín. (€)"],
  ["min_recency_days", "Días desde última compra ≥"],
  ["max_recency_days", "Días desde última compra ≤"],
  ["min_days_since_first", "Días desde primera compra ≥"],
  ["max_days_since_first", "Días desde primera compra ≤"],
];

export default function SegmentBuilder({ initial }: { initial?: SegmentDefinition }) {
  const [def, setDef] = useState<Record<string, unknown>>(initial ?? { channel: "email" });
  const [count, setCount] = useState<number | null>(null);
  const [name, setName] = useState("");
  const [description, setDescription] = useState("");
  const [error, setError] = useState("");
  const [pending, start] = useTransition();

  useEffect(() => {
    const t = setTimeout(() => {
      countSegment(def).then(setCount).catch((e) => setError(String(e.message ?? e)));
    }, 250);
    return () => clearTimeout(t);
  }, [def]);

  const set = (k: string, v: unknown) => setDef((d) => ({ ...d, [k]: v }));
  const lifecycle = (def.lifecycle as string[] | undefined) ?? [];
  const exportHref = `/segments/export?def=${encodeURIComponent(JSON.stringify(def))}`;

  return (
    <div className="grid gap-5 lg:grid-cols-[1fr_320px]">
      <div className="space-y-4 rounded-lg border border-stone-200 bg-white p-4 text-sm">
        <div className="flex flex-wrap items-center gap-3">
          <span className="font-medium">Canal</span>
          {(["email", "whatsapp"] as const).map((c) => (
            <label key={c} className="flex items-center gap-1">
              <input type="radio" name="channel" checked={(def.channel ?? "email") === c} onChange={() => set("channel", c)} />
              {c === "email" ? "Email" : "WhatsApp"}
            </label>
          ))}
          <span className="text-xs text-stone-500">El consentimiento del canal se aplica siempre y no se puede quitar.</span>
        </div>

        <div className="flex flex-wrap items-center gap-3">
          <span className="font-medium">Etapa</span>
          {STAGES.map(([k, l]) => (
            <label key={k} className="flex items-center gap-1">
              <input type="checkbox" checked={lifecycle.includes(k)}
                onChange={(e) => set("lifecycle", e.target.checked ? [...lifecycle, k] : lifecycle.filter((x) => x !== k))} />
              {l}
            </label>
          ))}
        </div>

        <div className="grid gap-3 sm:grid-cols-2 md:grid-cols-3">
          {NUMS.map(([k, l]) => (
            <label key={k} className="flex flex-col gap-1">
              <span className="text-stone-600">{l}</span>
              <input type="number" min={0} value={(def[k] as string | number | undefined) ?? ""} onChange={(e) => set(k, e.target.value)}
                className="rounded border border-stone-300 px-2 py-1" />
            </label>
          ))}
          <label className="flex flex-col gap-1">
            <span className="text-stone-600">Estilo preferido</span>
            <select value={(def.preferred_style as string) ?? ""} onChange={(e) => set("preferred_style", e.target.value)} className="rounded border border-stone-300 px-2 py-1">
              <option value="">Cualquiera</option>
              {STYLES.map((s) => <option key={s} value={s}>{s}</option>)}
            </select>
          </label>
          <label className="flex flex-col gap-1">
            <span className="text-stone-600">Aparece en</span>
            <select value={(def.has_source as string) ?? ""} onChange={(e) => set("has_source", e.target.value)} className="rounded border border-stone-300 px-2 py-1">
              <option value="">Cualquier fuente</option>
              {SOURCES.map(([k, l]) => <option key={k} value={k}>{l}</option>)}
            </select>
          </label>
          <label className="flex flex-col gap-1">
            <span className="text-stone-600">No aparece en</span>
            <select value={(def.lacks_source as string) ?? ""} onChange={(e) => set("lacks_source", e.target.value)} className="rounded border border-stone-300 px-2 py-1">
              <option value="">—</option>
              {SOURCES.map(([k, l]) => <option key={k} value={k}>{l}</option>)}
            </select>
          </label>
        </div>
        <label className="flex items-center gap-2">
          <input type="checkbox" checked={def.top_value_decile === true} onChange={(e) => set("top_value_decile", e.target.checked)} />
          Sólo el 10 % de clientes que más gasta
        </label>
      </div>

      <aside className="space-y-3">
        <div className="rounded-lg border border-wine bg-wine-light p-4">
          <div className="text-xs uppercase tracking-wide text-wine">Personas en el segmento ahora</div>
          <div className="text-4xl font-semibold tabular-nums text-wine">{count == null ? "…" : count.toLocaleString("es-ES")}</div>
          <ul className="mt-2 list-disc pl-4 text-xs text-stone-700">
            {describe(def as SegmentDefinition).map((s) => <li key={s}>{s}</li>)}
          </ul>
          <a href={exportHref} className="mt-3 inline-block text-sm text-wine underline">Descargar CSV</a>
        </div>
        <div className="space-y-2 rounded-lg border border-stone-200 bg-white p-4 text-sm">
          <div className="font-medium">Guardar como segmento</div>
          <input value={name} onChange={(e) => setName(e.target.value)} placeholder="Nombre" className="w-full rounded border border-stone-300 px-2 py-1" />
          <textarea value={description} onChange={(e) => setDescription(e.target.value)} placeholder="Para qué sirve (opcional)" className="w-full rounded border border-stone-300 px-2 py-1" rows={2} />
          <button disabled={pending || !name.trim()} onClick={() => start(() => saveSegment(name, description, def).catch((e) => setError(String(e.message ?? e))))}
            className="rounded bg-wine px-3 py-1.5 text-white disabled:opacity-50">
            {pending ? "Guardando…" : "Guardar la regla"}
          </button>
          <p className="text-xs text-stone-500">Se guarda la regla, no la lista: al reabrirlo se vuelve a calcular y el número puede haber cambiado.</p>
          {error && <p className="text-xs text-red-700">{error}</p>}
        </div>
      </aside>
    </div>
  );
}
