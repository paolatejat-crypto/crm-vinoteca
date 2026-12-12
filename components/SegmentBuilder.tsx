"use client";

import { useEffect, useState, useTransition } from "react";
import { countSegment, saveSegment } from "@/app/segments/actions";
import { STYLE_LABEL } from "@/lib/format";
import { describe, STYLES, type SegmentDefinition } from "@/lib/segments";

const STAGES = [["prospect", "Prospect"], ["customer", "Customer"], ["repeat", "Repeat"], ["lapsed", "Lapsed"]];
const SOURCES = [["online_orders", "Online shop"], ["store_tickets", "Physical store"], ["tasting_signups", "Tastings"]];
const NUMS: [keyof SegmentDefinition, string][] = [
  ["min_purchases", "Min. purchases"],
  ["max_purchases", "Max. purchases"],
  ["min_total_value", "Min. total spend (€)"],
  ["min_recency_days", "Days since last purchase ≥"],
  ["max_recency_days", "Days since last purchase ≤"],
  ["min_days_since_first", "Days since first purchase ≥"],
  ["max_days_since_first", "Days since first purchase ≤"],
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
          <span className="font-medium">Channel</span>
          {(["email", "whatsapp"] as const).map((c) => (
            <label key={c} className="flex items-center gap-1">
              <input type="radio" name="channel" checked={(def.channel ?? "email") === c} onChange={() => set("channel", c)} />
              {c === "email" ? "Email" : "WhatsApp"}
            </label>
          ))}
          <span className="text-xs text-stone-500">Consent for the channel is always applied and cannot be switched off.</span>
        </div>

        <div className="flex flex-wrap items-center gap-3">
          <span className="font-medium">Stage</span>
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
            <span className="text-stone-600">Preferred style</span>
            <select value={(def.preferred_style as string) ?? ""} onChange={(e) => set("preferred_style", e.target.value)} className="rounded border border-stone-300 px-2 py-1">
              <option value="">Any</option>
              {STYLES.map((s) => <option key={s} value={s}>{STYLE_LABEL[s]}</option>)}
            </select>
          </label>
          <label className="flex flex-col gap-1">
            <span className="text-stone-600">Appears in</span>
            <select value={(def.has_source as string) ?? ""} onChange={(e) => set("has_source", e.target.value)} className="rounded border border-stone-300 px-2 py-1">
              <option value="">Any source</option>
              {SOURCES.map(([k, l]) => <option key={k} value={k}>{l}</option>)}
            </select>
          </label>
          <label className="flex flex-col gap-1">
            <span className="text-stone-600">Does not appear in</span>
            <select value={(def.lacks_source as string) ?? ""} onChange={(e) => set("lacks_source", e.target.value)} className="rounded border border-stone-300 px-2 py-1">
              <option value="">—</option>
              {SOURCES.map(([k, l]) => <option key={k} value={k}>{l}</option>)}
            </select>
          </label>
        </div>
        <label className="flex items-center gap-2">
          <input type="checkbox" checked={def.top_value_decile === true} onChange={(e) => set("top_value_decile", e.target.checked)} />
          Only the top 10% of customers by spend
        </label>
      </div>

      <aside className="space-y-3">
        <div className="rounded-lg border border-wine bg-wine-light p-4">
          <div className="text-xs uppercase tracking-wide text-wine">People in the segment now</div>
          <div className="text-4xl font-semibold tabular-nums text-wine">{count == null ? "…" : count.toLocaleString("en-GB")}</div>
          <ul className="mt-2 list-disc pl-4 text-xs text-stone-700">
            {describe(def as SegmentDefinition).map((s) => <li key={s}>{s}</li>)}
          </ul>
          <a href={exportHref} className="mt-3 inline-block text-sm text-wine underline">Download CSV</a>
        </div>
        <div className="space-y-2 rounded-lg border border-stone-200 bg-white p-4 text-sm">
          <div className="font-medium">Save as a segment</div>
          <input value={name} onChange={(e) => setName(e.target.value)} placeholder="Name" className="w-full rounded border border-stone-300 px-2 py-1" />
          <textarea value={description} onChange={(e) => setDescription(e.target.value)} placeholder="What it is for (optional)" className="w-full rounded border border-stone-300 px-2 py-1" rows={2} />
          <button disabled={pending || !name.trim()} onClick={() => start(() => saveSegment(name, description, def).catch((e) => setError(String(e.message ?? e))))}
            className="rounded bg-wine px-3 py-1.5 text-white disabled:opacity-50">
            {pending ? "Saving…" : "Save the rule"}
          </button>
          <p className="text-xs text-stone-500">The rule is saved, not the list: reopening it runs it again, and the number may have changed.</p>
          {error && <p className="text-xs text-red-700">{error}</p>}
        </div>
      </aside>
    </div>
  );
}
