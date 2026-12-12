"use client";
import { useCallback, useEffect, useRef, useState } from "react";

type Row = { id: string; video_id: string; title: string; channel_name: string; status: string; stage: string; reason?: string; detail?: string; at: string };
type Summary = { live: number; queued_videos: number; processing: number; current_failed: number; current_held: number; stalled: number };
type Payload = { generated_at: string; summary: Summary; items: Row[]; total: number; page: number; page_size: number };
const panel = "rounded-2xl border border-white/10 bg-[#171a21] p-5";
const control = "rounded-xl border border-white/10 bg-[#0c0e13] px-3 py-2 text-sm";
const time = (value?: string) => value ? new Date(value).toLocaleString() : "—";
const currentStatuses = ["queued", "processing", "stalled", "published", "held", "failed"];

export function CatalogPipeline({ refreshKey }: { from: string; to: string; refreshKey: number }) {
  const [data, setData] = useState<Payload | null>(null);
  const [status, setStatus] = useState("");
  const [search, setSearch] = useState("");
  const [query, setQuery] = useState("");
  const [page, setPage] = useState(0);
  const [error, setError] = useState("");
  const [loading, setLoading] = useState(false);
  const sequence = useRef(0);
  const pending = useRef<AbortController | null>(null);

  useEffect(() => { const timer = window.setTimeout(() => { setQuery(search.trim()); setPage(0); }, 250); return () => clearTimeout(timer); }, [search]);
  const load = useCallback(async () => {
    const requestId = ++sequence.current;
    pending.current?.abort();
    const controller = new AbortController(); pending.current = controller;
    setLoading(true); setError("");
    try {
      const params = new URLSearchParams({ pipeline: "1", view: "current", status, search: query, page: String(page) });
      const response = await fetch(`/hq/jojo-insights/api?${params}`, { cache: "no-store", signal: controller.signal });
      const payload = await response.json();
      if (!response.ok) throw new Error(payload.error || `HTTP ${response.status}`);
      if (requestId === sequence.current) setData(payload);
    } catch (cause) {
      if (requestId === sequence.current && !controller.signal.aborted) setError(cause instanceof Error ? cause.message : "Pipeline data unavailable");
    } finally { if (requestId === sequence.current) setLoading(false); }
  }, [status, query, page]);
  useEffect(() => { void load(); return () => pending.current?.abort(); }, [load, refreshKey]);
  useEffect(() => {
    const timer = window.setInterval(() => { if (document.visibilityState === "visible") void load(); }, 30000);
    return () => clearInterval(timer);
  }, [load]);

  const summary = data?.summary;
  const metrics = [
    ["Live clips", summary?.live], ["Queued videos", summary?.queued_videos], ["Processing", summary?.processing],
    ["Failed", summary?.current_failed], ["Held", summary?.current_held],
  ] as const;

  return <div className="space-y-4">
    <section className={panel}>
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div><h2 className="text-lg font-semibold">Catalog pipeline</h2><p className="mt-1 text-xs text-white/50">Clip discovery and publication · lessons are monitored in the Lessons tab.</p></div>
        <div className="flex items-center gap-3 text-xs text-white/50"><span>Updated {time(data?.generated_at)}</span><button type="button" disabled={loading} onClick={() => void load()} className={control}>{loading ? "Refreshing…" : "Refresh"}</button></div>
      </div>
      {error ? <p role="alert" className="mt-3 text-sm text-red-200">Couldn’t load current pipeline: {error}. {data ? "Showing the last successful snapshot." : "Counts are unavailable."}</p> : null}
    </section>

    <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-5">
      {metrics.map(([label, value]) => <section key={label} className={panel}><p className="text-xs text-white/55">{label}</p><p className="mt-2 text-3xl font-semibold tabular-nums">{value ?? "—"}</p>{label === "Processing" ? <p className="mt-1 text-xs text-white/45">{summary?.stalled ?? "—"} stalled over 10 minutes</p> : null}</section>)}
    </div>

    <section className={panel}>
      <div className="flex flex-wrap gap-2">
        <input aria-label="Search current pipeline" placeholder="Search clip, channel, or reason" value={search} onChange={event => setSearch(event.target.value)} className={`${control} min-w-0 flex-1`} />
        <select aria-label="Filter by current status" value={status} onChange={event => { setStatus(event.target.value); setPage(0); }} className={control}>
          <option value="">All current states</option>{currentStatuses.map(value => <option key={value} value={value}>{value}</option>)}
        </select>
      </div>
      <div className="mt-4 overflow-x-auto"><table className="w-full min-w-[700px] text-left text-sm">
        <thead className="border-b border-white/10 text-xs text-white/45"><tr>{["Clip", "Status", "Step", "Reason", "Updated"].map(label => <th key={label} className="px-2 py-3 font-medium">{label}</th>)}</tr></thead>
        <tbody>{(data?.items ?? []).map(row => <tr key={row.id} className="border-b border-white/5">
          <td className="max-w-xs px-2 py-3"><a href={`https://www.youtube.com/watch?v=${row.video_id}`} target="_blank" rel="noreferrer" className="font-medium text-[#ff6b00] hover:underline">{row.title || row.video_id}</a><p className="mt-1 text-xs text-white/45">{row.channel_name}</p></td>
          <td className="px-2 py-3"><span className={`rounded-full px-2 py-1 text-xs ${row.status === "published" ? "bg-emerald-500/10 text-emerald-300" : row.status === "failed" ? "bg-red-500/10 text-red-300" : "bg-amber-500/10 text-amber-200"}`}>{row.status.replaceAll("_", " ")}</span></td>
          <td className="px-2 py-3 text-xs text-white/60">{row.stage === "awaiting_retry" && !row.reason ? "Ready to retry" : row.stage.replaceAll("_", " ")}</td>
          <td className="max-w-sm px-2 py-3 text-xs text-white/55">{row.reason?.replaceAll("_", " ") || row.detail || "—"}</td>
          <td className="whitespace-nowrap px-2 py-3 text-xs text-white/45">{time(row.at)}</td>
        </tr>)}</tbody>
      </table>{data && data.items.length === 0 ? <p className="py-8 text-center text-sm text-white/45">No matching current items.</p> : null}</div>
      <div className="mt-4 flex items-center justify-between gap-3 text-xs text-white/50"><span>{data ? `${data.total} current records · page ${data.page + 1} of ${Math.max(1, Math.ceil(data.total / data.page_size))}` : "Loading current records…"}</span><div className="flex gap-2"><button type="button" disabled={page === 0 || loading} onClick={() => setPage(value => Math.max(0, value - 1))} className={control}>Previous</button><button type="button" disabled={!data || (page + 1) * data.page_size >= data.total || loading} onClick={() => setPage(value => value + 1)} className={control}>Next</button></div></div>
    </section>
  </div>;
}
