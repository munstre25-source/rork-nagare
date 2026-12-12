"use client";

import { useCallback, useEffect, useState } from "react";

type Job = { id: string; clip_id: string; status: string; stage: string; attempt_count: number; error_code?: string | null; error_detail?: string | null; updated_at: string };
type Stats = {
  settings?: { paused: boolean; pause_reason?: string | null; pilot_mode: boolean; provider_mode: "local" | "hosted"; interval_seconds: number; daily_clip_limit: number; daily_spend_limit_usd: number; auto_publish: boolean; last_worker_at?: string | null; last_job_started_at?: string | null };
  clips_total: number; assessed_clips: number; jobs_by_status: Record<string, number>; segments_by_status: Record<string, number>; activities_by_status: Record<string, number>; activities_by_kind: Record<string, number>;
  pending_review: number; segments_pending_review: number; daily_published: number; average_processing_seconds: number; total_cost_usd: number; reported_total_cost_usd: number;
  today_costs?: { actual: number; reserved: number; clips_started: number } | null; reported_today_cost_usd: number; last_worker_at?: string | null; next_run_at?: string | null; recent_jobs: Job[];
};

const panel = "rounded-2xl border border-white/10 bg-[#171a21] p-5";
const button = "rounded-full border border-white/10 px-4 py-2 text-sm font-semibold disabled:opacity-40";
const usd = (value?: number) => value == null ? "—" : new Intl.NumberFormat(undefined, { style: "currency", currency: "USD", maximumFractionDigits: 3 }).format(value);
const when = (value?: string | null) => value ? new Date(value).toLocaleString() : "—";
const total = (values?: Record<string, number>) => Object.values(values ?? {}).reduce((sum, value) => sum + Number(value || 0), 0);
const friendly = (value: string) => value.replaceAll("_", " ");

export function EducationFactory({ refreshKey }: { refreshKey: number }) {
  const [stats, setStats] = useState<Stats | null>(null);
  const [error, setError] = useState("");
  const [loading, setLoading] = useState(false);
  const [busy, setBusy] = useState(false);

  const load = useCallback(async () => {
    setLoading(true); setError("");
    try {
      const response = await fetch("/hq/jojo-insights/api?education=1", { cache: "no-store" });
      const payload = await response.json();
      if (!response.ok) throw new Error(payload.error || `HTTP ${response.status}`);
      setStats(payload as Stats);
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Lesson worker status unavailable");
    } finally { setLoading(false); }
  }, []);

  useEffect(() => { void load(); }, [load, refreshKey]);
  useEffect(() => {
    const timer = window.setInterval(() => { if (document.visibilityState === "visible") void load(); }, 30000);
    return () => clearInterval(timer);
  }, [load]);

  async function act(action: string, extra: Record<string, unknown> = {}) {
    setBusy(true); setError("");
    try {
      const response = await fetch("/hq/jojo-insights/api?education=1", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ action, ...extra }) });
      const payload = await response.json();
      if (!response.ok) throw new Error(payload.error || `HTTP ${response.status}`);
      await load();
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Couldn’t update lesson workers");
    } finally { setBusy(false); }
  }

  const settings = stats?.settings;
  const jobs = stats?.jobs_by_status;
  const cards = [
    ["Clips assessed", stats?.assessed_clips, `of ${stats?.clips_total ?? "—"} catalog clips`],
    ["Jobs in progress", jobs?.analyzing ?? 0, `${jobs?.pending ?? 0} queued`],
    ["Lessons awaiting review", stats?.pending_review, `${stats?.segments_pending_review ?? 0} segments also need review`],
    ["Published lessons", jobs ? (stats?.daily_published ?? 0) : undefined, "today · review-gated"],
    ["AI spend today", stats?.reported_today_cost_usd, `reserved ${usd(stats?.today_costs?.reserved)}`],
  ] as const;

  return <div className="space-y-4">
    <section className={panel}>
      <div className="flex flex-wrap items-start justify-between gap-4">
        <div><h2 className="text-lg font-semibold">Lesson Content Factory</h2><p className="mt-1 text-xs text-white/50">Bounded clip analysis → evidence-based segments → validated drafts → human review. Drafts stay unpublished until approved.</p></div>
        <div className="flex flex-wrap gap-2">
          <button type="button" disabled={!settings || busy || loading} onClick={() => void act(settings?.paused ? "resume" : "pause")} className={`${button} ${settings?.paused ? "text-emerald-300" : "text-amber-200"}`}>{settings?.paused ? "Resume" : "Pause"}</button>
          <button type="button" disabled={!settings || busy || loading} onClick={() => void act("start_pilot")} className="rounded-full bg-[#ff6b00] px-4 py-2 text-sm font-bold text-black disabled:opacity-40">Start 30-clip pilot</button>
          <button type="button" disabled={loading} onClick={() => void load()} className={button}>{loading ? "Refreshing…" : "Refresh"}</button>
        </div>
      </div>
      {error ? <p role="alert" className="mt-4 rounded-xl border border-red-500/30 bg-red-500/10 px-3 py-2 text-sm text-red-200">Lesson worker data or action unavailable: {error}. Displayed counts are not estimated.</p> : null}
      {!stats && !error ? <p className="mt-4 text-sm text-white/45">Loading worker status…</p> : null}
      {settings ? <div className="mt-4 flex flex-wrap items-center gap-x-6 gap-y-2 border-t border-white/10 pt-4 text-sm">
        <p>Worker <b className={settings.paused ? "text-amber-200" : "text-emerald-300"}>{settings.paused ? "Paused" : "Running"}</b>{settings.pause_reason ? <span className="text-white/45"> · {friendly(settings.pause_reason)}</span> : null}</p>
        <p>Provider <b>{settings.provider_mode === "local" ? "Local GPU" : "Hosted AI"}</b></p>
        <p>Pilot <b>{settings.pilot_mode ? "30-clip limit" : "controlled schedule"}</b></p>
        <p>Budget cap <b>{usd(settings.daily_spend_limit_usd)}/day</b></p>
        <p>Auto-publish <b>Off</b></p>
      </div> : null}
      {settings ? <div className="mt-4 flex flex-wrap items-center gap-2">
        <span className="mr-1 text-xs text-white/45">Inference mode</span>
        <button type="button" disabled={busy || loading || settings.provider_mode === "local"} onClick={() => void act("settings", { providerMode: "local" })} className={`${button} ${settings.provider_mode === "local" ? "border-[#ff6b00] text-[#ff6b00]" : "text-white/60"}`}>Local GPU</button>
        <button type="button" disabled={busy || loading || settings.provider_mode === "hosted"} onClick={() => void act("settings", { providerMode: "hosted" })} className={`${button} ${settings.provider_mode === "hosted" ? "border-[#ff6b00] text-[#ff6b00]" : "text-white/60"}`}>Hosted AI</button>
        <span className="text-xs text-white/40">Local mode needs Ollama and the Jojo worker service running on your PC.</span>
      </div> : null}
      {settings ? <div className="mt-3 flex flex-wrap gap-x-6 gap-y-2 text-xs text-white/50"><span>Last worker run: {when(stats?.last_worker_at)}</span><span>Last clip started: {when(settings.last_job_started_at)}</span><span>Next scheduled run: {settings.paused ? "Paused" : when(stats?.next_run_at)}</span><span>Avg. job time: {stats?.average_processing_seconds ?? "—"} sec</span></div> : null}
    </section>

    <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-5">
      {cards.map(([label, value, note]) => <section key={label} className={panel}><p className="text-xs text-white/55">{label}</p><p className="mt-2 text-3xl font-semibold tabular-nums">{value == null ? "—" : label === "AI spend today" ? usd(value) : Number(value).toLocaleString()}</p><p className="mt-1 text-xs text-white/45">{note}</p></section>)}
    </div>

    <div className="grid gap-4 lg:grid-cols-2">
      <section className={panel}><h3 className="font-semibold">Job status</h3><dl className="mt-3 grid grid-cols-2 gap-y-2 text-sm">{Object.entries(jobs ?? {}).sort(([a], [b]) => a.localeCompare(b)).map(([status, count]) => <div key={status} className="contents"><dt className="text-white/55">{friendly(status)}</dt><dd className="text-right tabular-nums">{count}</dd></div>)}{!jobs || !Object.keys(jobs).length ? <p className="col-span-2 mt-2 text-sm text-white/45">No worker jobs recorded yet.</p> : null}</dl><p className="mt-4 border-t border-white/10 pt-3 text-xs text-white/45">Total segments: {total(stats?.segments_by_status)} · total activities: {total(stats?.activities_by_status)} · drafts are not counted as published.</p></section>
      <section className={panel}><div className="flex items-center justify-between gap-3"><h3 className="font-semibold">Recent jobs</h3><span className="text-xs text-white/45">Latest status per job</span></div><div className="mt-3 overflow-x-auto"><table className="w-full min-w-[480px] text-left text-xs"><thead className="border-b border-white/10 text-white/45"><tr>{["Clip", "Status", "Stage", "Attempts", "Issue"].map(item => <th key={item} className="px-2 py-2 font-medium">{item}</th>)}</tr></thead><tbody>{(stats?.recent_jobs ?? []).slice(0, 8).map(job => <tr key={job.id} className="border-b border-white/5"><td className="max-w-[120px] truncate px-2 py-2 font-mono" title={job.clip_id}>{job.clip_id}</td><td className="px-2 py-2">{friendly(job.status)}</td><td className="px-2 py-2">{friendly(job.stage)}</td><td className="px-2 py-2 text-right tabular-nums">{job.attempt_count}</td><td className="max-w-[150px] truncate px-2 py-2 text-red-200/80" title={job.error_detail || job.error_code || ""}>{job.error_code || job.error_detail || "—"}</td></tr>)}</tbody></table>{stats && !stats.recent_jobs?.length ? <p className="py-6 text-center text-sm text-white/45">No lesson jobs have run.</p> : null}</div></section>
    </div>
  </div>;
}
