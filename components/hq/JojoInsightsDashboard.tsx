"use client";

import { JojoPublicBoard } from "./JojoPublicBoard";

import { useCallback, useEffect, useRef, useState } from "react";
import { CatalogPipeline } from "./CatalogPipelineCompact";
import { AppStoreReviews } from "./AppStoreReviews";
import { CategoryPerformance } from "./CategoryPerformance";
import { EducationFactory } from "./EducationFactory";

type FeedbackItem = {
  id: number;
  app_user_id: string;
  enjoyed: boolean | null;
  category: string | null;
  message: string;
  source?: string | null;
  can_reply?: boolean;
  status: string;
  created_at: string;
};

type DirectMessage = {
  id: number;
  app_user_id: string;
  sender: string;
  body: string;
  created_at: string;
};

type InsightsPayload = {
  metrics?: {
    active_users: number;
    new_installs: number;
    retention: {
      d1_eligible: number; d1_returned: number; d1_percent: number | null;
      d7_eligible: number; d7_returned: number; d7_percent: number | null;
    };
    conversion: {
      paywall_viewers: number; purchasers: number; view_to_purchase_percent: number | null;
    };
    acquisition: { total: number; by_source: Record<string, number> };
    sessions: { count: number; avg_active_seconds: number };
    learning: {
      clip_views: number; clip_completions: number; completion_percent: number;
      likes: number; vocab_saves: number; reviews_completed: number;
      quiz_completion_percent: number;
    };
    playback: {
      failure_reports: number; affected_videos: number;
      top_videos: { video_id: string; reports: number }[];
    };
    dau_series: { day: string; users: number }[];
    feedback: { total: number; positive: number; negative: number };
    core_funnel: { name: string; users: number }[];
    errors: { name: string; code: string; n: number }[];
  } | null;
  commercial?: {
    configured: boolean;
    available: boolean;
    currency?: string;
    metrics?: Record<string, { name: string; value: number; unit: string }>;
    revenue?: number | null;
    revenueCurrency?: string;
    revenueType?: string;
    paywall?: { label: string; value: string | number }[];
    trials?: { label: string; value: string | number }[];
    trialConversion?: { label: string; value: string | number }[];
  };
  productUsage?: {
    available: boolean;
    truncated?: boolean;
    onboardingFunnel?: { step: string; label: string; users: number }[];
    featureUsage?: { name: string; label: string; actions: number; users: number }[];
    planMix?: { plan: string; purchases: number; users: number }[];
    recentActivity?: { at: string; event: string; detail: string; user: string }[];
  };
  metrics_error?: string;
  acquisition: { total: number; by_source: Record<string, number> };
  feedback: {
    total: number;
    enjoyed_yes: number;
    enjoyed_no: number;
    items: FeedbackItem[];
  };
  messages?: DirectMessage[];
};

type ThreadEntry = { key: string; at: string; from: "user" | "jojo"; text: string };

type Thread = { appUserId: string; entries: ThreadEntry[]; latest: string; canReply: boolean };

const feedbackReasons: Record<string, string> = {
  bug: "Bug",
  content: "Content quality",
  learning: "Learning experience",
  feature: "Missing feature",
  performance: "Performance",
  general: "Other",
  cancel_price: "Too expensive",
  cancel_time: "Not enough time",
  cancel_content: "Content wasn’t a fit",
  cancel_hard: "App felt confusing",
  cancel_curious: "Just exploring the trial",
  cancel_other: "Other reason",
};

function feedbackReason(category: string) {
  return feedbackReasons[category] ?? category.replaceAll("_", " ");
}

type InsightsPage = "overview" | "learning" | "revenue" | "onboarding" | "features" | "categories" | "acquisition" | "playback" | "pipeline" | "lessons" | "messages" | "feedback" | "public-board" | "reviews";
const pages: { id: InsightsPage; label: string; group: string; description: string }[] = [
  { id: "overview", label: "Overview", group: "Understand", description: "The health of Jojo at a glance" },
  { id: "learning", label: "Learning", group: "Understand", description: "Video and study engagement" },
  { id: "revenue", label: "Revenue", group: "Understand", description: "Trials, subscriptions, proceeds, and paywall conversion from RevenueCat" },
  { id: "onboarding", label: "Onboarding", group: "Understand", description: "Where learners start, continue, and finish onboarding" },
  { id: "features", label: "Feature usage", group: "Understand", description: "Which learning features learners actually use" },
  { id: "categories", label: "Categories", group: "Understand", description: "Live clips and watch rates per category, with what to add more or less of" },
  { id: "acquisition", label: "Acquisition", group: "Understand", description: "Where learners found Jojo" },
  { id: "playback", label: "Playback", group: "Understand", description: "Video failures and app errors" },
  { id: "pipeline", label: "Pipeline", group: "Operate", description: "Catalog discovery, quality checks, queue and publication history" },
  { id: "lessons", label: "Lessons", group: "Operate", description: "Lesson worker status, production costs, and review queue" },
  { id: "messages", label: "Messages", group: "Respond", description: "Private learner conversations" },
  { id: "public-board", label: "Public board", group: "Respond", description: "Join the same discussions learners see in Jojo" },
  { id: "feedback", label: "Private feedback", group: "Respond", description: "Review learner surveys and reply privately" },
  { id: "reviews", label: "App Store", group: "Respond", description: "Public reviews and replies" },
];

function pageFromURL(): InsightsPage {
  const view = new URLSearchParams(window.location.search).get("view");
  return pages.find((page) => page.id === view)?.id ?? "overview";
}

function buildThreads(items: FeedbackItem[], messages: DirectMessage[]): Thread[] {
  const ids = new Set<string>();
  for (const item of items) {
    if (item.app_user_id !== "anonymous" && item.enjoyed !== true) ids.add(item.app_user_id);
  }
  for (const message of messages) ids.add(message.app_user_id);
  const copied = new Map<string, Set<string>>();
  for (const message of messages) {
    if (message.sender !== "user") continue;
    const set = copied.get(message.app_user_id) ?? new Set<string>();
    set.add(message.body);
    copied.set(message.app_user_id, set);
  }
  return [...ids]
    .map((appUserId) => {
      const entries: ThreadEntry[] = [];
      for (const item of items) {
        if (item.app_user_id !== appUserId || item.enjoyed === true) continue;
        const text = item.message || (item.category ? "" : "No reason was recorded.");
        const labeled = item.category ? `[${feedbackReason(item.category)}] ${text}`.trim() : text;
        const known = copied.get(appUserId);
        const legacyLabel = item.category ? `[${item.category}] ${text}` : text;
        if (known?.has(text) || known?.has(legacyLabel)) continue;
        entries.push({ key: `f-${item.id}`, at: item.created_at, from: "user", text: labeled });
      }
      for (const message of messages) {
        if (message.app_user_id !== appUserId) continue;
        entries.push({
          key: `m-${message.id}`,
          at: message.created_at,
          from: message.sender === "jojo" ? "jojo" : "user",
          text: message.body,
        });
      }
      entries.sort((a, b) => a.at.localeCompare(b.at));
      const canReply = items.some((item) => item.app_user_id === appUserId && item.can_reply) ||
        ((appUserId.startsWith("u:") || appUserId.startsWith("feedback:")) &&
          messages.some((item) => item.app_user_id === appUserId));
      return { appUserId, entries, canReply, latest: entries.at(-1)?.at ?? "" };
    })
    .filter((thread) => thread.entries.length > 0)
    .sort((a, b) => b.latest.localeCompare(a.latest));
}

export function JojoInsightsDashboard() {
  const [pipelineRefresh, setPipelineRefresh] = useState(0);
  const [page, setPage] = useState<InsightsPage>("overview");
  const [data, setData] = useState<InsightsPayload | null>(null);
  const [status, setStatus] = useState("");
  const [messageQuery, setMessageQuery] = useState("");
  const [messageReplyFilter, setMessageReplyFilter] = useState<"all" | "needs-reply">("all");
  const [feedbackQuery, setFeedbackQuery] = useState("");
  const [feedbackType, setFeedbackType] = useState<"" | "negative" | "cancellation">("");
  const [replyingTo, setReplyingTo] = useState<number | null>(null);
  const [lastRepliedTo, setLastRepliedTo] = useState<number | null>(null);
  const [error, setError] = useState("");
  const [loading, setLoading] = useState(false);
  const [drafts, setDrafts] = useState<Record<string, string>>({});
  const [sendingTo, setSendingTo] = useState("");
  const [range, setRange] = useState({ from: "", to: "", label: "Last 30 days" });
  const [customFrom, setCustomFrom] = useState("");
  const [customTo, setCustomTo] = useState("");
  const [theme, setTheme] = useState<"dark" | "light">("dark");
  const [themeReady, setThemeReady] = useState(false);
  const requestSequence = useRef(0);

  useEffect(() => {
    setPage(pageFromURL());
    const onPopState = () => setPage(pageFromURL());
    window.addEventListener("popstate", onPopState);
    return () => window.removeEventListener("popstate", onPopState);
  }, []);

  function navigate(next: InsightsPage) {
    setPage(next);
    const url = new URL(window.location.href);
    if (next === "overview") url.searchParams.delete("view");
    else url.searchParams.set("view", next);
    window.history.pushState(null, "", url);
    window.scrollTo({ top: 0, behavior: "smooth" });
  }

  useEffect(() => {
    const saved = localStorage.getItem("jojo-insights-theme");
    if (saved === "light") setTheme("light");
    setThemeReady(true);
  }, []);
  useEffect(() => {
    if (!themeReady) return;
    document.documentElement.dataset.insightsTheme = theme;
    localStorage.setItem("jojo-insights-theme", theme);
    return () => { delete document.documentElement.dataset.insightsTheme; };
  }, [theme, themeReady]);

  function choosePreset(days: number, label: string) {
    const end = new Date();
    const start = new Date(end);
    if (days === 1) start.setHours(0, 0, 0, 0);
    else start.setDate(start.getDate() - days);
    setRange({ from: start.toISOString(), to: end.toISOString(), label });
  }

  function applyCustomRange() {
    const start = new Date(customFrom);
    const end = new Date(customTo);
    if (!Number.isFinite(start.getTime()) || !Number.isFinite(end.getTime()) ||
        start.getTime() >= end.getTime() || end.getTime() - start.getTime() > 366 * 86_400_000) {
      setError("Choose a valid start and end, up to 366 days apart.");
      return;
    }
    setRange({ from: start.toISOString(), to: end.toISOString(), label: "Custom range" });
  }

  const load = useCallback(async () => {
    const requestId = ++requestSequence.current;
    setLoading(true);
    setError("");
    try {
      const params = new URLSearchParams();
      if (range.from && range.to) {
        params.set("from", range.from);
        params.set("to", range.to);
      }
      const res = await fetch(`/hq/jojo-insights/api?${params}`, { cache: "no-store" });
      const json = await res.json().catch(() => ({}));
      if (!res.ok) throw new Error(json.error || `HTTP ${res.status}`);
      if (requestId === requestSequence.current) setData(json as InsightsPayload);
    } catch (e) {
      if (requestId === requestSequence.current) {
        setError(e instanceof Error ? e.message : "Failed to load");
        setData(null);
      }
    } finally {
      if (requestId === requestSequence.current) setLoading(false);
    }
  }, [range.from, range.to]);

  useEffect(() => {
    void load();
  }, [load]);

  async function setItemStatus(id: number, next: string) {
    setError("");
    try {
      const res = await fetch("/hq/jojo-insights/api", {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ id, status: next }),
      });
      const json = await res.json().catch(() => ({}));
      if (!res.ok) throw new Error(json.error || `HTTP ${res.status}`);
      await load();
    } catch (e) {
      setError(e instanceof Error ? e.message : "Update failed");
    }
  }

  async function sendReply(draftKey: string, target: { app_user_id: string } | { feedback_id: number }) {
    const message = (drafts[draftKey] ?? "").trim();
    if (!message || sendingTo) return;
    setSendingTo(draftKey);
    setError("");
    try {
      const res = await fetch("/hq/jojo-insights/api", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ ...target, message }),
      });
      const json = await res.json().catch(() => ({}));
      if (!res.ok) throw new Error(json.error || `HTTP ${res.status}`);
      setDrafts((current) => ({ ...current, [draftKey]: "" }));
      if ("feedback_id" in target) {
        setLastRepliedTo(target.feedback_id);
        setReplyingTo(null);
      }
      await load();
    } catch (e) {
      setError(e instanceof Error ? e.message : "Reply failed");
    } finally {
      setSendingTo("");
    }
  }

  const bySource = Object.entries(data?.metrics?.acquisition?.by_source ?? {}).sort((a, b) => b[1] - a[1]);
  const threads = buildThreads(data?.feedback.items ?? [], data?.messages ?? []);
  const visibleThreads = threads.filter((thread) => {
    if (messageReplyFilter === "needs-reply" && (!thread.canReply || thread.entries.at(-1)?.from !== "user")) return false;
    const query = messageQuery.trim().toLocaleLowerCase();
    return !query || thread.appUserId.toLocaleLowerCase().includes(query) ||
      thread.entries.some((entry) => entry.text.toLocaleLowerCase().includes(query));
  });
  const visibleFeedback = (data?.feedback.items ?? []).filter((item) => {
    if (status && item.status !== status) return false;
    if (feedbackType === "negative" && (item.enjoyed !== false || item.source === "cancellation")) return false;
    if (feedbackType === "cancellation" && item.source !== "cancellation") return false;
    const query = feedbackQuery.trim().toLocaleLowerCase();
    return !query || item.app_user_id.toLocaleLowerCase().includes(query) ||
      item.message.toLocaleLowerCase().includes(query) || Boolean(item.category?.toLocaleLowerCase().includes(query));
  });
  const maxSource = Math.max(1, ...bySource.map(([, n]) => n));
  const maxDaily = Math.max(1, ...(data?.metrics?.dau_series ?? []).map((point) => point.users));
  const selectedPage = pages.find((item) => item.id === page)!;
  const showsDateRange = page === "overview" || page === "learning" || page === "revenue" || page === "onboarding" || page === "features" || page === "categories" || page === "acquisition" || page === "playback";
  const revenueMetrics = data?.commercial?.metrics ?? {};
  const revenueMetric = (...ids: string[]) => {
    for (const id of ids) {
      const value = revenueMetrics[id]?.value;
      if (typeof value === "number") return value;
    }
    return "—";
  };
  const chartNumber = (items: { label: string; value: string | number }[] | undefined, ...needles: string[]) => {
    const found = items?.find((item) => needles.some((needle) => item.label.toLowerCase().includes(needle)));
    return found?.value ?? "—";
  };
  const currency = data?.commercial?.revenueCurrency ?? data?.commercial?.currency ?? "USD";
  const formatCurrency = (value: number | null | undefined) => value == null ? "—" : new Intl.NumberFormat(undefined, {
    style: "currency", currency, maximumFractionDigits: 2,
  }).format(value);

  return (
    <div className="grid min-w-0 gap-6 lg:grid-cols-[220px_minmax(0,1fr)]">
      <aside className="min-w-0 lg:sticky lg:top-6 lg:self-start" aria-label="Insights navigation">
        <div className="rounded-2xl border border-white/10 bg-[#171a21] p-3">
          <p className="px-3 py-2 text-xs font-bold uppercase tracking-[0.18em] text-[#ff6b00]">Jojo HQ</p>
          <nav className="flex gap-1 overflow-x-auto lg:block" aria-label="Analytics sections">
            {pages.map((item, index) => (
              <div key={item.id} className="shrink-0 lg:shrink">
                {(index === 0 || pages[index - 1]?.group !== item.group) ? (
                  <p className="hidden px-3 pb-1 pt-4 text-[10px] font-bold uppercase tracking-widest text-white/40 lg:block">{item.group}</p>
                ) : null}
                <button type="button" onClick={() => navigate(item.id)} aria-current={page === item.id ? "page" : undefined}
                  className={`w-full whitespace-nowrap rounded-xl px-3 py-2.5 text-left text-sm font-semibold transition-colors lg:whitespace-normal ${page === item.id ? "bg-[#ff6b00] text-black" : "text-white/60 hover:bg-white/5 hover:text-white"}`}>
                  {item.label}
                </button>
              </div>
            ))}
          </nav>
        </div>
      </aside>
      <main className="min-w-0 space-y-5">
      <div className="flex flex-wrap items-end justify-between gap-3">
        <div>
          <p className="text-xs font-semibold uppercase tracking-[0.18em] text-[#ff6b00]">Production insights · {selectedPage.group}</p>
          <h1 className="mt-2 text-3xl font-semibold tracking-tight text-white">{selectedPage.label}</h1>
          <p className="mt-2 max-w-2xl text-sm text-white/55">{selectedPage.description}</p>
        </div>
        <div className="flex gap-2">
          <button type="button" onClick={() => setTheme(theme === "dark" ? "light" : "dark")}
            className="rounded-full border border-white/10 px-4 py-2.5 text-sm font-semibold">
            {theme === "dark" ? "Light mode" : "Dark mode"}
          </button>
          {page !== "reviews" ? <button
            type="button"
            onClick={() => page === "pipeline" || page === "categories" || page === "lessons" ? setPipelineRefresh(n => n+1) : void load()}
            className="rounded-full bg-[#ff6b00] px-5 py-2.5 text-sm font-bold text-black disabled:opacity-60"
            disabled={loading}
          >
            {loading ? "Loading…" : "Refresh"}
          </button> : null}
        </div>
      </div>

      {showsDateRange ? <section className="rounded-2xl border border-white/10 bg-[#171a21] p-4">
        <p className="text-sm font-semibold">Analytics date and time · {range.label}</p>
        <p className="mt-1 text-xs text-white/50">Presets use your local time. Reports use UTC boundaries; production feedback stays recent.</p>
        <div className="mt-3 flex flex-wrap gap-2">
          {([[1, "Today"], [7, "Last 7 days"], [30, "Last 30 days"], [90, "Last 90 days"]] as const).map(([days, label]) => (
            <button key={days} type="button" onClick={() => choosePreset(days, label)}
              className="rounded-full border border-white/10 bg-white/5 px-3 py-1.5 text-xs font-semibold hover:bg-white/10">
              {label}
            </button>
          ))}
        </div>
        <div className="mt-3 flex flex-wrap items-end gap-2 text-xs">
          <label>From <input type="datetime-local" value={customFrom} onChange={(e) => setCustomFrom(e.target.value)}
            className="mt-1 block rounded-lg border border-white/10 bg-[#0c0e13] p-2" /></label>
          <label>To <input type="datetime-local" value={customTo} onChange={(e) => setCustomTo(e.target.value)}
            className="mt-1 block rounded-lg border border-white/10 bg-[#0c0e13] p-2" /></label>
          <button type="button" onClick={applyCustomRange}
            className="rounded-lg bg-[#ff6b00] px-4 py-2 text-xs font-bold text-black">Apply</button>
        </div>
      </section> : null}

      {error ? (
        <p className="rounded-xl border border-red-500/30 bg-red-500/10 px-4 py-3 text-sm text-red-200">{error}</p>
      ) : null}

      {data?.metrics_error ? (
        <p className="rounded-xl border border-amber-500/30 bg-amber-500/10 px-4 py-3 text-sm text-amber-100">
          Product analytics could not load: {data.metrics_error}
        </p>
      ) : null}

      {page === "pipeline" ? <CatalogPipeline from={range.from} to={range.to} refreshKey={pipelineRefresh} /> : null}
      {page === "lessons" ? <EducationFactory refreshKey={pipelineRefresh} /> : null}
      {page === "categories" ? <CategoryPerformance from={range.from} to={range.to} refreshKey={pipelineRefresh} rangeLabel={range.label} /> : null}

      {page === "overview" ? (
        <OverviewDashboard
          metrics={data?.metrics ?? null}
          commercial={data?.commercial}
          productUsage={data?.productUsage}
          revenueMetric={revenueMetric}
          formatCurrency={formatCurrency}
          trialStarts={chartNumber(data?.commercial?.trials, "new trials", "trials started")}
          trialConversion={chartNumber(data?.commercial?.trialConversion, "conversion rate", "trial conversion rate")}
        />
      ) : null}

      {page === "learning" && data?.metrics ? (
        <section className="rounded-2xl border border-white/10 bg-[#171a21] p-5">
          <h2 className="text-lg font-semibold text-white">Learning activity · {range.label}</h2>
          <p className="mt-2 text-sm text-white/55">
            {data.metrics.sessions.count} sessions · {Math.round(data.metrics.sessions.avg_active_seconds / 60)} average active minutes
          </p>
          <div className="mt-4 grid gap-2 sm:grid-cols-3">
            {data.metrics.core_funnel.map((step) => (
              <div key={step.name} className="rounded-lg bg-white/5 px-3 py-2 text-sm">
                <p className="text-white/50">{step.name.replaceAll("_", " ")}</p>
                <p className="mt-1 font-semibold text-white">{step.users} users</p>
              </div>
            ))}
          </div>
          <div className="mt-5 grid gap-2 sm:grid-cols-2 lg:grid-cols-4">
            <Stat label="Unique clip views" value={data.metrics.learning.clip_views} />
            <Stat label="Unique clip completions" value={data.metrics.learning.clip_completions} />
            <Stat label="Viewed and completed" value={`${data.metrics.learning.completion_percent}%`} />
            <Stat label="Video likes" value={data.metrics.learning.likes} />
            <Stat label="Words saved" value={data.metrics.learning.vocab_saves} />
            <Stat label="Reviews completed" value={data.metrics.learning.reviews_completed} />
            <Stat label="Quick-check completion" value={`${data.metrics.learning.quiz_completion_percent}%`} />
            <Stat label="Playback failures · videos" value={`${data.metrics.playback.failure_reports} · ${data.metrics.playback.affected_videos}`} />
          </div>
          {data.metrics.dau_series.length > 0 ? (
            <div className="mt-5">
              <p className="mb-2 text-xs text-white/50">Daily active users (UTC)</p>
              <div className="flex h-20 items-end gap-1" aria-label="Daily active users chart">
                {data.metrics.dau_series.map((point) => (
                  <div key={point.day} title={`${point.day}: ${point.users} users`}
                    className="min-w-1 flex-1 rounded-t bg-[#ff6b00]"
                    style={{ height: `${Math.max(4, point.users / maxDaily * 100)}%` }} />
                ))}
              </div>
            </div>
          ) : null}
        </section>
      ) : null}

      {page === "revenue" ? (
        <section className="space-y-5 rounded-2xl border border-white/10 bg-[#171a21] p-5">
          <div>
            <h2 className="text-lg font-semibold text-white">RevenueCat commercial metrics · {range.label}</h2>
            <p className="mt-1 text-sm text-white/50">Subscription and proceeds figures come from RevenueCat only. Jojo app events and Meta conversions are not added to these totals.</p>
          </div>
          {!data?.commercial?.configured ? (
            <p className="rounded-xl border border-amber-500/30 bg-amber-500/10 p-4 text-sm text-amber-100">
              RevenueCat metrics are not configured for the dashboard. Add a RevenueCat v2 read key as the server side <code>Jojo_Data</code> secret and select the Jojo project.
            </p>
          ) : !data.commercial.available ? (
            <p className="rounded-xl border border-amber-500/30 bg-amber-500/10 p-4 text-sm text-amber-100">
              RevenueCat is configured, but these metrics could not be loaded. Check the key’s chart and project read permissions and the Jojo project selection.
            </p>
          ) : (
            <>
              <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
                <Stat label="Active trials" value={revenueMetric("active_trials")} />
                <Stat label="Active subscribers" value={revenueMetric("active_subscriptions", "active_paying_subscriptions")} />
                <Stat label="Monthly recurring revenue" value={revenueMetrics.mrr ? formatCurrency(revenueMetrics.mrr.value) : "—"} />
                <Stat label="Net proceeds · selected range" value={formatCurrency(data.commercial.revenue)} />
                <Stat label="New trials · selected range" value={chartNumber(data.commercial.trials, "new trials", "trials started")} />
                <Stat label="Trial conversion" value={chartNumber(data.commercial.trialConversion, "conversion rate", "trial conversion rate")} />
                <Stat label="Paywall viewers · RevenueCat Paywalls" value={chartNumber(data.commercial.paywall, "paywall viewers")} />
                <Stat label="Initial paywall conversion" value={chartNumber(data.commercial.paywall, "initial conversion rate")} />
              </div>
              <p className="text-xs text-white/45">RevenueCat paywall conversion only covers impressions RevenueCat records. Jojo’s native paywall view events are reported separately in onboarding analytics.</p>
            </>
          )}
        </section>
      ) : null}

      {page === "onboarding" ? (
        <section className="rounded-2xl border border-white/10 bg-[#171a21] p-5">
          <h2 className="text-lg font-semibold text-white">Onboarding funnel · {range.label}</h2>
          <p className="mt-1 text-sm text-white/50">Unique installs that viewed each onboarding step. This is first-party Jojo analytics; Meta receives only its separate allowlisted attribution events.</p>
          {!data?.productUsage?.available ? (
            <p className="mt-5 text-sm text-white/50">No onboarding event data is available for this period.</p>
          ) : (
            <div className="mt-5 space-y-3">
              {(data.productUsage.onboardingFunnel ?? []).map((step, index) => {
                const first = data.productUsage?.onboardingFunnel?.[0]?.users ?? 0;
                const percent = first ? Math.round(step.users / first * 100) : 0;
                return (
                  <div key={step.step} className="grid grid-cols-[minmax(115px,180px)_minmax(60px,1fr)_54px_48px] items-center gap-3 text-sm">
                    <span className="text-white/80">{step.label}</span>
                    <div className="h-3 overflow-hidden rounded-full bg-black/40">
                      <div className="h-full rounded-full bg-gradient-to-r from-[#7188ff] to-[#8f76ff]" style={{ width: `${percent}%` }} />
                    </div>
                    <span className="text-right tabular-nums text-white">{step.users.toLocaleString()}</span>
                    <span className="text-right tabular-nums text-white/45">{index === 0 ? "100%" : `${percent}%`}</span>
                  </div>
                );
              })}
            </div>
          )}
          {data?.productUsage?.truncated ? <p className="mt-4 text-xs text-amber-200">The selected period exceeded the 50,000-event report limit; counts may be understated.</p> : null}
        </section>
      ) : null}

      {page === "features" ? (
        <section className="rounded-2xl border border-white/10 bg-[#171a21] p-5">
          <h2 className="text-lg font-semibold text-white">Most used learning features · {range.label}</h2>
          <p className="mt-1 text-sm text-white/50">Action events and unique installs from Jojo’s first-party analytics. Meta attribution events and RevenueCat subscription activity are not included.</p>
          {!data?.productUsage?.available ? (
            <p className="mt-5 text-sm text-white/50">No feature usage data is available for this period.</p>
          ) : (
            <div className="mt-5 space-y-4">
              {(data.productUsage.featureUsage ?? []).map((feature, index, rows) => {
                const max = Math.max(1, ...rows.map((row) => row.actions));
                return (
                  <div key={feature.name} className="grid grid-cols-[130px_minmax(60px,1fr)_70px_105px] items-center gap-3 text-sm">
                    <span className="text-white/80">{feature.label}</span>
                    <div className="h-3 overflow-hidden rounded-full bg-black/40">
                      <div className="h-full rounded-full bg-gradient-to-r from-[#ff8a3d] to-[#ff6b00]" style={{ width: `${feature.actions / max * 100}%` }} />
                    </div>
                    <span className="text-right tabular-nums text-white">{feature.actions.toLocaleString()}</span>
                    <span className="text-right text-xs text-white/45">{feature.users.toLocaleString()} learners</span>
                  </div>
                );
              })}
            </div>
          )}
          {data?.productUsage?.truncated ? <p className="mt-4 text-xs text-amber-200">The selected period exceeded the 50,000-event report limit; counts may be understated.</p> : null}
        </section>
      ) : null}

      {page === "playback" ? (
        <section className="rounded-2xl border border-white/10 bg-[#171a21] p-5">
          <h2 className="text-lg font-semibold text-white">Playback health · {range.label}</h2>
          <p className="mt-1 text-sm text-white/50">Reports from real production sessions in the selected time range.</p>
          <div className="mt-4 grid gap-3 sm:grid-cols-2">
            <Stat label="Failure reports" value={data?.metrics?.playback.failure_reports ?? "—"} />
            <Stat label="Affected videos" value={data?.metrics?.playback.affected_videos ?? "—"} />
          </div>
          <h3 className="mt-6 text-sm font-semibold text-white">Videos with the most reports</h3>
          <div className="mt-2 flex flex-wrap gap-2 text-sm">
            {data?.metrics?.playback.top_videos.length ? data.metrics.playback.top_videos.map((item) => (
              <a key={item.video_id} href={`https://www.youtube.com/watch?v=${encodeURIComponent(item.video_id)}`}
                target="_blank" rel="noopener noreferrer"
                className="rounded-full border border-white/10 bg-white/5 px-3 py-1.5 hover:bg-white/10">
                {item.video_id} · {item.reports} reports
              </a>
            )) : <p className="text-white/50">No video failures reported.</p>}
          </div>
          <h3 className="mt-6 text-sm font-semibold text-white">App errors</h3>
          <div className="mt-2 space-y-2 text-sm">
            {data?.metrics?.errors.length ? data.metrics.errors.map((item) => (
              <div key={`${item.name}:${item.code}`} className="flex justify-between gap-3 rounded-lg bg-white/5 px-3 py-2">
                <span className="break-all text-white/80">{item.name}{item.code ? ` · ${item.code}` : ""}</span>
                <span className="font-semibold text-white">{item.n}</span>
              </div>
            )) : <p className="text-white/50">No app errors reported.</p>}
          </div>
        </section>
      ) : null}

      {page === "acquisition" ? <div className="grid gap-3 sm:grid-cols-2">
        <Stat label={`Acquisition answers · ${range.label}`} value={data?.metrics?.acquisition?.total ?? "—"} />
        <Stat label="Distinct sources" value={bySource.length} />
      </div> : null}

      {page === "acquisition" ? <section className="rounded-2xl border border-white/10 bg-[#171a21] p-5">
        <h2 className="text-lg font-semibold text-white">Where users found Jojo · {range.label}</h2>
        <div className="mt-4 space-y-3">
          {bySource.length === 0 ? (
            <p className="text-sm text-white/45">No acquisition answers yet.</p>
          ) : (
            bySource.map(([source, n]) => (
              <div key={source} className="grid grid-cols-[140px_1fr_40px] items-center gap-3 text-sm">
                <span className="capitalize text-white/80">{source.replaceAll("_", " ")}</span>
                <div className="h-2.5 overflow-hidden rounded-full bg-black/40">
                  <div
                    className="h-full rounded-full bg-gradient-to-r from-[#ff8a3d] to-[#ff6b00]"
                    style={{ width: `${(n / maxSource) * 100}%` }}
                  />
                </div>
                <span className="text-right text-white/50">{n}</span>
              </div>
            ))
          )}
        </div>
      </section> : null}

      {page === "messages" ? <section className="rounded-2xl border border-white/10 bg-[#171a21] p-5">
        <h2 className="text-lg font-semibold text-white">Messages</h2>
        <p className="mt-1 text-sm text-white/50">
          Your private board. A reply shows up only in that learner&apos;s app, under Feedback → Messages with Jojo.
        </p>
        <div className="mt-4 flex flex-wrap gap-2">
          <input aria-label="Search conversations" value={messageQuery} onChange={(event) => setMessageQuery(event.target.value)}
            placeholder="Search conversations" className="min-w-0 flex-1 rounded-lg border border-white/10 bg-[#0c0e13] px-3 py-2 text-sm text-white" />
          <select aria-label="Filter conversations" value={messageReplyFilter}
            onChange={(event) => setMessageReplyFilter(event.target.value as "all" | "needs-reply")}
            className="rounded-lg border border-white/10 bg-[#0c0e13] px-3 py-2 text-sm text-white">
            <option value="all">All conversations</option><option value="needs-reply">Needs reply</option>
          </select>
        </div>
        <div className="mt-4 space-y-4">
          {visibleThreads.length === 0 ? (
            <p className="text-sm text-white/45">No matching conversations.</p>
          ) : (
            visibleThreads.map((thread) => (
              <article key={thread.appUserId} className="rounded-xl border border-white/10 bg-[#12151c] p-4">
                <p className="break-all text-xs text-white/40">
                  {thread.appUserId.startsWith("feedback:")
                    ? `Anonymous · Feedback #${thread.appUserId.slice("feedback:".length)}`
                    : thread.appUserId}
                </p>
                <div className="mt-3 space-y-2">
                  {thread.entries.map((entry) => (
                    <div
                      key={entry.key}
                      className={`max-w-[85%] rounded-2xl px-3 py-2 text-sm ${
                        entry.from === "jojo"
                          ? "ml-auto bg-[#ff6b00] text-black"
                          : "bg-white/10 text-white/90"
                      }`}
                    >
                      <p className="mb-1 text-[10px] font-bold uppercase tracking-wide opacity-70">
                        {entry.from === "jojo" ? "You" : "Learner"}
                      </p>
                      <p className="whitespace-pre-wrap">{entry.text}</p>
                      <p className="mt-1 text-[10px] opacity-60">{new Date(entry.at).toLocaleString()}</p>
                    </div>
                  ))}
                </div>
                {thread.canReply ? <form
                  className="mt-3 flex gap-2"
                  onSubmit={(event) => {
                    event.preventDefault();
                    void sendReply(thread.appUserId, { app_user_id: thread.appUserId });
                  }}
                >
                  <input
                    value={drafts[thread.appUserId] ?? ""}
                    onChange={(event) =>
                      setDrafts((current) => ({ ...current, [thread.appUserId]: event.target.value }))
                    }
                    placeholder="Reply just to this person"
                    className="min-w-0 flex-1 rounded-lg border border-white/10 bg-[#0c0e13] px-3 py-2 text-sm text-white"
                  />
                  <button
                    type="submit"
                    disabled={sendingTo === thread.appUserId || !(drafts[thread.appUserId] ?? "").trim()}
                    className="rounded-full bg-[#ff6b00] px-4 py-2 text-sm font-bold text-black disabled:opacity-50"
                  >
                    {sendingTo === thread.appUserId ? "Sending…" : "Send"}
                  </button>
                </form> : <p className="mt-3 text-xs text-white/45">This older conversation has no verified reply address.</p>}
              </article>
            ))
          )}
        </div>
      </section> : null}

      {page === "public-board" ? <JojoPublicBoard /> : null}

      {page === "feedback" ? <div className="grid gap-3 sm:grid-cols-3">
        <Stat label="Recent feedback" value={data?.feedback.total ?? "—"} />
        <Stat label="Enjoying · Yes" value={data?.feedback.enjoyed_yes ?? "—"} />
        <Stat label="Enjoying · No" value={data?.feedback.enjoyed_no ?? "—"} />
      </div> : null}

      {page === "feedback" ? <section className="rounded-2xl border border-white/10 bg-[#171a21] p-5">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <h2 className="text-lg font-semibold text-white">Feedback</h2>
          <input aria-label="Search feedback" value={feedbackQuery} onChange={(event) => setFeedbackQuery(event.target.value)}
            placeholder="Search feedback" className="min-w-0 rounded-lg border border-white/10 bg-[#0c0e13] px-3 py-2 text-sm text-white" />
          <select aria-label="Filter feedback type" value={feedbackType}
            onChange={(e) => setFeedbackType(e.target.value as typeof feedbackType)}
            className="rounded-lg border border-white/10 bg-[#0c0e13] px-3 py-2 text-sm text-white">
            <option value="">All feedback</option>
            <option value="negative">Negative experience</option>
            <option value="cancellation">Trial feedback</option>
          </select>
          <select
            value={status}
            onChange={(e) => setStatus(e.target.value)}
            className="rounded-lg border border-white/10 bg-[#0c0e13] px-3 py-2 text-sm text-white"
          >
            <option value="">All statuses</option>
            <option value="new">New</option>
            <option value="reviewed">Reviewed</option>
            <option value="done">Done</option>
          </select>
        </div>
        <div className="mt-4 space-y-3">
          {visibleFeedback.length === 0 ? (
            <p className="text-sm text-white/45">No matching feedback.</p>
          ) : (
            visibleFeedback.map((item) => (
              <article key={item.id} className="rounded-xl border border-white/10 bg-[#12151c] p-4">
                <div className="mb-2 flex flex-wrap items-center justify-between gap-2">
                  <div className="flex flex-wrap gap-2">
                    <Pill
                      tone={item.enjoyed === true ? "yes" : item.enjoyed === false ? "no" : "neutral"}
                      label={item.enjoyed === true ? "Yes" : item.enjoyed === false ? "No" : "—"}
                    />
                    {item.app_user_id === "anonymous" || item.app_user_id.startsWith("feedback:")
                      ? <Pill tone="neutral" label="Anonymous" /> : null}
                    {item.source === "cancellation" ? <Pill tone="neutral" label="Trial feedback" /> : null}
                    {item.category ? <Pill tone="neutral" label={feedbackReason(item.category)} /> : null}
                    <Pill tone="neutral" label={item.status} />
                  </div>
                  <span className="text-xs text-white/45">{new Date(item.created_at).toLocaleString()}</span>
                </div>
                <p className="whitespace-pre-wrap text-sm text-white/90">
                  {item.message || (item.category ? "No additional details." : "No reason was recorded.")}
                </p>
                {lastRepliedTo === item.id ? <p role="status" className="mt-2 text-xs text-green-300">Private reply sent.</p> : null}
                {item.can_reply ? (
                  replyingTo === item.id ? <form className="mt-3 space-y-2" onSubmit={(event) => {
                    event.preventDefault();
                    void sendReply(`feedback-${item.id}`, { feedback_id: item.id });
                  }}>
                    <textarea aria-label="Private reply" maxLength={2000} rows={3}
                      value={drafts[`feedback-${item.id}`] ?? ""}
                      onChange={(event) => setDrafts((current) => ({ ...current, [`feedback-${item.id}`]: event.target.value }))}
                      placeholder="What happened, or what would have made Jojo more helpful?"
                      className="w-full rounded-lg border border-white/10 bg-[#0c0e13] px-3 py-2 text-sm text-white" />
                    <button type="submit" disabled={Boolean(sendingTo) || !(drafts[`feedback-${item.id}`] ?? "").trim()}
                      className="rounded-full bg-[#ff6b00] px-4 py-2 text-sm font-bold text-black disabled:opacity-50">
                      {sendingTo === `feedback-${item.id}` ? "Sending…" : "Send private reply"}
                    </button>
                    <button type="button" onClick={() => setReplyingTo(null)} className="ml-3 text-sm text-white/65">Close</button>
                  </form> : <button type="button" onClick={() => setReplyingTo(item.id)}
                    className="mt-3 rounded-full bg-[#ff6b00]/15 px-3 py-1.5 text-xs font-semibold text-[#ffab70]">Reply privately</button>
                ) : item.enjoyed !== true ? (
                  <p className="mt-2 text-xs text-white/45">
                    {item.app_user_id === "anonymous" ? "This older anonymous note has no reply address." : "Earlier feedback has no verified reply address."}
                  </p>
                ) : null}
                <div className="mt-3 flex flex-wrap gap-2">
                  {(["reviewed", "done", "new"] as const).map((s) => (
                    <button
                      key={s}
                      type="button"
                      onClick={() => void setItemStatus(item.id, s)}
                      className="rounded-full border border-white/10 bg-white/5 px-3 py-1.5 text-xs font-semibold text-white/80 hover:bg-white/10"
                    >
                      Mark {s}
                    </button>
                  ))}
                </div>
              </article>
            ))
          )}
        </div>
      </section> : null}
      {page === "reviews" ? <AppStoreReviews /> : null}
      </main>
    </div>
  );
}

function Stat({ label, value }: { label: string; value: string | number }) {
  return (
    <article className="rounded-2xl border border-white/10 bg-[#171a21] p-4">
      <p className="text-xs text-white/45">{label}</p>
      <p className="mt-2 text-3xl font-extrabold text-white">{value}</p>
    </article>
  );
}

type OverviewMetrics = NonNullable<InsightsPayload["metrics"]>;

function OverviewDashboard({
  metrics,
  commercial,
  productUsage,
  revenueMetric,
  formatCurrency,
  trialStarts,
  trialConversion,
}: {
  metrics: OverviewMetrics | null;
  commercial: InsightsPayload["commercial"];
  productUsage: InsightsPayload["productUsage"];
  revenueMetric: (...ids: string[]) => string | number;
  formatCurrency: (value: number | null | undefined) => string;
  trialStarts: string | number;
  trialConversion: string | number;
}) {
  const completed = metrics?.retention.d7_percent;
  const funnel = productUsage?.onboardingFunnel ?? [];
  const keySteps = ["splash", "level", "paywall", "welcome", "completed"]
    .map((key) => funnel.find((step) => step.step === key))
    .filter((step): step is NonNullable<typeof step> => Boolean(step));
  const maxFunnel = Math.max(1, keySteps[0]?.users ?? 0);
  const features = productUsage?.featureUsage ?? [];
  const maxFeature = Math.max(1, ...features.map((feature) => feature.actions));
  const trials = revenueMetric("active_trials");
  const subscribers = revenueMetric("active_subscriptions", "active_paying_subscriptions");
  const trialCount = typeof trials === "number" ? trials : 0;
  const subscriberCount = typeof subscribers === "number" ? subscribers : 0;
  const statusTotal = trialCount + subscriberCount;
  const trialShare = statusTotal ? Math.round(trialCount / statusTotal * 100) : 0;
  const paidPlans = productUsage?.planMix ?? [];
  const planTotal = paidPlans.reduce((total, plan) => total + plan.users, 0);
  const activity = productUsage?.recentActivity ?? [];
  const compactMetrics = [
    ["Paywall viewers", metrics?.conversion.paywall_viewers ?? "—"],
    ["Purchase conversion", metrics?.conversion.view_to_purchase_percent == null ? "—" : `${metrics.conversion.view_to_purchase_percent}%`],
    ["Sessions", metrics?.sessions.count ?? "—"],
    ["Average active minutes", metrics ? (metrics.sessions.avg_active_seconds / 60).toFixed(1) : "—"],
    ["Words saved", metrics?.learning.vocab_saves ?? "—"],
    ["Clip completion", metrics ? `${metrics.learning.completion_percent}%` : "—"],
  ] as const;

  return (
    <div className="space-y-3">
      <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-3 2xl:grid-cols-6">
        <OverviewKpi label="Active users" value={metrics?.active_users ?? "—"} icon="♙" tone="orange" />
        <OverviewKpi label="Trial starts" value={trialStarts} icon="♛" tone="blue" />
        <OverviewKpi label="Trial conversion" value={trialConversion} icon="↻" tone="orange" />
        <OverviewKpi label="Active subscribers" value={subscribers} icon="♙" tone="blue" />
        <OverviewKpi label="Estimated MRR" value={commercial?.metrics?.mrr ? formatCurrency(commercial.metrics.mrr.value) : "—"} icon="◉" tone="orange" />
        <OverviewKpi label="D7 retention" value={completed == null ? "—" : `${completed}%`} icon="⌁" tone="blue" />
      </div>

      <div className="grid gap-3 xl:grid-cols-[0.9fr_1.1fr]">
        <section className="rounded-2xl border border-white/10 bg-[#171a21] p-4 sm:p-5">
          <PanelTitle title="Onboarding funnel" note="Unique learners at each checkpoint" />
          {keySteps.length ? (
            <div className="mt-4 space-y-3">
              {keySteps.map((step, index) => {
                const percent = Math.round(step.users / maxFunnel * 100);
                return (
                  <div key={step.step} className="grid grid-cols-[minmax(90px,145px)_minmax(50px,1fr)_52px_40px] items-center gap-2 text-xs sm:gap-3 sm:text-sm">
                    <span className="truncate text-white/80">{step.label}</span>
                    <div className="h-3 overflow-hidden rounded-full bg-white/10">
                      <div className="h-full rounded-full bg-gradient-to-r from-[#7188ff] to-[#8f76ff]" style={{ width: `${percent}%` }} />
                    </div>
                    <span className="text-right tabular-nums text-white">{step.users.toLocaleString()}</span>
                    <span className="text-right tabular-nums text-white/45">{index ? `${percent}%` : "100%"}</span>
                  </div>
                );
              })}
            </div>
          ) : <EmptyPanel text="No onboarding events in this date range." />}
          {productUsage?.truncated ? <p className="mt-3 text-xs text-amber-200">Counts may be understated because the event report reached its 50,000 row limit.</p> : null}
        </section>

        <section className="rounded-2xl border border-white/10 bg-[#171a21] p-4 sm:p-5">
          <PanelTitle title="Daily active learners" note="UTC · first-party session events" />
          <DailyUsersChart points={metrics?.dau_series ?? []} />
        </section>
      </div>

      <div className="grid grid-cols-2 gap-2 md:grid-cols-3 2xl:grid-cols-6">
        {compactMetrics.map(([label, value]) => (
          <article key={label} className="rounded-2xl border border-white/10 bg-[#171a21] px-3 py-3">
            <p className="text-[11px] leading-4 text-white/50">{label}</p>
            <p className="mt-1 text-xl font-extrabold tabular-nums text-white">{value}</p>
          </article>
        ))}
      </div>

      <div className="grid gap-3 xl:grid-cols-2">
        <section className="rounded-2xl border border-white/10 bg-[#171a21] p-4 sm:p-5">
          <PanelTitle title="Subscription status" note="RevenueCat current snapshot · not date-range totals" />
          {commercial?.available && statusTotal > 0 ? (
            <div className="mt-4 flex flex-wrap items-center justify-center gap-6 sm:justify-start">
              <div className="grid size-32 place-items-center rounded-full" style={{ background: `conic-gradient(#ff7900 ${trialShare}%, #4da9ff 0)` }}>
                <div className="grid size-24 place-content-center rounded-full bg-[#171a21] text-center">
                  <strong className="text-xl">{Math.round(subscriberCount / statusTotal * 100)}%</strong>
                  <span className="text-[10px] text-white/50">subscribers</span>
                </div>
              </div>
              <div className="space-y-2 text-sm">
                <Legend color="bg-[#ff7900]" label="Active trials" value={trialCount.toLocaleString()} />
                <Legend color="bg-[#4da9ff]" label="Active subscribers" value={subscriberCount.toLocaleString()} />
              </div>
            </div>
          ) : <EmptyPanel text="RevenueCat subscription metrics are unavailable." />}
        </section>

        <section className="rounded-2xl border border-white/10 bg-[#171a21] p-4 sm:p-5">
          <PanelTitle title="Purchases by plan" note="Confirmed first-party purchases · selected range" />
          {paidPlans.length ? (
            <div className="mt-4 space-y-3">
              {paidPlans.map((item) => {
                const percent = planTotal ? Math.round(item.users / planTotal * 100) : 0;
                return (
                  <div key={item.plan} className="grid grid-cols-[90px_minmax(50px,1fr)_52px] items-center gap-3 text-sm">
                    <span className="capitalize text-white/75">{item.plan.replaceAll("_", " ")}</span>
                    <div className="h-3 overflow-hidden rounded-full bg-white/10">
                      <div className="h-full rounded-full bg-gradient-to-r from-[#ff9b35] to-[#ff6b00]" style={{ width: `${percent}%` }} />
                    </div>
                    <span className="text-right tabular-nums text-white">{item.users}</span>
                  </div>
                );
              })}
              <p className="pt-1 text-xs text-white/40">Unique learners shown. RevenueCat tracks paid transactions separately.</p>
            </div>
          ) : <EmptyPanel text="No confirmed plan purchases were recorded in this date range." />}
        </section>
      </div>

      <div className="grid gap-3 xl:grid-cols-[0.95fr_1.05fr]">
        <section className="rounded-2xl border border-white/10 bg-[#171a21] p-4 sm:p-5">
          <PanelTitle title="Most used features" note="First-party actions · Meta events excluded" />
          {features.length ? (
            <div className="mt-4 space-y-3">
              {features.slice(0, 7).map((feature) => (
                <div key={feature.name} className="grid grid-cols-[105px_minmax(50px,1fr)_48px] items-center gap-2 text-xs sm:grid-cols-[125px_minmax(50px,1fr)_55px] sm:text-sm">
                  <span className="truncate text-white/75">{feature.label}</span>
                  <div className="h-3 overflow-hidden rounded-full bg-white/10">
                    <div className="h-full rounded-full bg-gradient-to-r from-[#ff9b35] to-[#ff6b00]" style={{ width: `${feature.actions / maxFeature * 100}%` }} />
                  </div>
                  <span className="text-right tabular-nums text-white">{feature.actions.toLocaleString()}</span>
                </div>
              ))}
              <p className="pt-1 text-xs text-white/40">Counts are app actions, with unique learners available on the feature usage page.</p>
            </div>
          ) : <EmptyPanel text="No feature actions were recorded in this date range." />}
        </section>

        <section className="overflow-hidden rounded-2xl border border-white/10 bg-[#171a21] p-4 sm:p-5">
          <PanelTitle title="Recent activity" note="Latest first-party app events · user IDs shortened" />
          {activity.length ? (
            <div className="mt-3 overflow-x-auto">
              <table className="w-full min-w-[500px] border-collapse text-left text-xs">
                <thead><tr className="border-b border-white/10 text-white/45">
                  <th className="py-2 pr-3 font-medium">Time</th><th className="py-2 pr-3 font-medium">Event</th>
                  <th className="py-2 pr-3 font-medium">Details</th><th className="py-2 text-right font-medium">User</th>
                </tr></thead>
                <tbody>{activity.map((item, index) => (
                  <tr key={`${item.at}-${item.user}-${index}`} className="border-b border-white/5 text-white/80 last:border-0">
                    <td className="whitespace-nowrap py-2.5 pr-3 text-white/55">{new Date(item.at).toLocaleString(undefined, { month: "short", day: "numeric", hour: "numeric", minute: "2-digit" })}</td>
                    <td className="py-2.5 pr-3">{item.event}</td><td className="py-2.5 pr-3 text-white/55">{item.detail}</td>
                    <td className="py-2.5 text-right font-mono text-white/45">{item.user}</td>
                  </tr>
                ))}</tbody>
              </table>
            </div>
          ) : <EmptyPanel text="No recent activity in this date range." />}
        </section>
      </div>

      <div className="flex flex-wrap gap-x-4 gap-y-1 px-1 text-[11px] text-white/40">
        <span>D1: {metrics?.retention.d1_percent == null ? "—" : `${metrics.retention.d1_percent}%`} ({metrics?.retention.d1_eligible ?? 0} eligible)</span>
        <span>D7: {metrics?.retention.d7_percent == null ? "—" : `${metrics.retention.d7_percent}%`} ({metrics?.retention.d7_eligible ?? 0} eligible)</span>
        <span>Counts from first-party Jojo analytics and RevenueCat. Meta SDK events are not added to product totals.</span>
      </div>
    </div>
  );
}

function OverviewKpi({ label, value, icon, tone }: { label: string; value: string | number; icon: string; tone: "orange" | "blue" }) {
  return (
    <article className="flex min-h-[112px] items-start gap-3 rounded-2xl border border-white/10 bg-gradient-to-br from-[#1a1c23] to-[#15171d] p-3.5 shadow-[0_12px_32px_rgba(0,0,0,0.16)]">
      <span className={`grid size-10 shrink-0 place-items-center rounded-xl text-xl ${tone === "orange" ? "bg-[#ff7900]/15 text-[#ff982d]" : "bg-[#4da9ff]/15 text-[#63b7ff]"}`}>{icon}</span>
      <span className="min-w-0">
        <span className="block min-h-8 text-xs leading-4 text-white/55">{label}</span>
        <strong className="block truncate text-2xl font-extrabold tabular-nums text-white">{value}</strong>
      </span>
    </article>
  );
}

function PanelTitle({ title, note }: { title: string; note: string }) {
  return <div className="flex flex-wrap items-baseline justify-between gap-x-3 gap-y-1">
    <h2 className="text-base font-bold text-white sm:text-lg">{title}</h2>
    <span className="text-[11px] text-white/40">{note}</span>
  </div>;
}

function EmptyPanel({ text }: { text: string }) {
  return <p className="mt-4 rounded-xl border border-white/5 bg-black/10 px-3 py-4 text-sm text-white/45">{text}</p>;
}

function Legend({ color, label, value }: { color: string; label: string; value: string }) {
  return <div className="flex min-w-48 items-center gap-2"><span className={`size-2.5 rounded-full ${color}`} />
    <span className="flex-1 text-white/70">{label}</span><strong className="tabular-nums text-white">{value}</strong></div>;
}

function DailyUsersChart({ points }: { points: { day: string; users: number }[] }) {
  if (!points.length) return <EmptyPanel text="No session trend is available for this date range." />;
  const width = 640;
  const height = 190;
  const left = 32;
  const right = width - 8;
  const top = 12;
  const bottom = 150;
  const maxValue = Math.max(1, ...points.map((point) => point.users));
  const coordinates = points.map((point, index) => ({
    ...point,
    x: left + (points.length < 2 ? 0 : index * (right - left) / (points.length - 1)),
    y: bottom - point.users / maxValue * (bottom - top),
  }));
  const line = coordinates.map((point, index) => `${index ? "L" : "M"}${point.x},${point.y}`).join(" ");
  const area = `${line} L${right},${bottom} L${left},${bottom} Z`;
  const ticks = [0, Math.round(maxValue / 2), maxValue];
  const dateIndexes = [...new Set([0, Math.floor((points.length - 1) / 3), Math.floor((points.length - 1) * 2 / 3), points.length - 1])];
  return <div className="mt-3">
    <svg viewBox={`0 0 ${width} ${height}`} className="h-48 w-full" role="img" aria-label="Daily active learners chart">
      <defs><linearGradient id="jojoDauFill" x1="0" x2="0" y1="0" y2="1"><stop offset="0%" stopColor="#ff7900" stopOpacity=".42"/><stop offset="100%" stopColor="#ff7900" stopOpacity=".01"/></linearGradient></defs>
      {ticks.map((tick, index) => {
        const y = bottom - tick / maxValue * (bottom - top);
        return <g key={`${tick}-${index}`}><line x1={left} x2={right} y1={y} y2={y} stroke="rgba(255,255,255,.10)" strokeDasharray="3 5" />
          <text x="0" y={y + 4} fill="rgba(255,255,255,.42)" fontSize="11">{tick}</text></g>;
      })}
      <path d={area} fill="url(#jojoDauFill)" />
      <path d={line} fill="none" stroke="#ff7900" strokeWidth="3" strokeLinecap="round" strokeLinejoin="round" />
      {coordinates.map((point) => <circle key={point.day} cx={point.x} cy={point.y} r="3.5" fill="#ff7900" stroke="#ffd2a6" strokeWidth="1.5"><title>{point.day}: {point.users.toLocaleString()} active learners</title></circle>)}
      {dateIndexes.map((index) => { const point = coordinates[index]; return <text key={point.day} x={point.x} y="178" textAnchor={index === 0 ? "start" : index === points.length - 1 ? "end" : "middle"} fill="rgba(255,255,255,.48)" fontSize="10">{new Date(`${point.day}T00:00:00Z`).toLocaleDateString(undefined, { month: "short", day: "numeric", timeZone: "UTC" })}</text>; })}
    </svg>
  </div>;
}

function Pill({ label, tone }: { label: string; tone: "yes" | "no" | "neutral" }) {
  const cls =
    tone === "yes"
      ? "bg-emerald-500/20 text-emerald-200"
      : tone === "no"
        ? "bg-rose-500/20 text-rose-200"
        : "bg-white/10 text-white/60";
  return <span className={`rounded-full px-2.5 py-1 text-[11px] font-bold uppercase ${cls}`}>{label}</span>;
}
