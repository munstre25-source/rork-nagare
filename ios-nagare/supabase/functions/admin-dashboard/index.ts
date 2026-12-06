import { corsPreflight, errorResponse, jsonResponse, readJson } from "../_shared/http.ts";
import { requireEnv } from "../_shared/env.ts";
import { requireAdmin } from "../_shared/admin.ts";
import { serviceClient } from "../_shared/supabase.ts";
import { POST_STATUSES } from "../_shared/analytics.ts";

/**
 * Developer dashboard API. Every request needs `x-admin-token` (ADMIN_TOKEN secret).
 * GET  → live aggregates from admin_dashboard_metrics + private inbox + moderation queue.
 * POST → moderation: { action: "post_status" | "post_hold" | "item_status", id, status?, held? }.
 * All numbers come from the database at request time; nothing is cached or hardcoded.
 */
type Body = { action?: string; id?: number; status?: string; held?: boolean };
type UsageEvent = {
  install_id: string;
  name: string;
  props: Record<string, unknown> | null;
  occurred_at?: string;
};

const onboardingSteps = [
  ["splash", "Welcome"], ["name", "Name"], ["motivation", "Motivation"], ["level", "JLPT level"],
  ["challenges", "Learning challenges"], ["comparison", "Learning approach"], ["taste", "Clip preferences"],
  ["acquisition", "Discovery source"], ["fluency_goal", "Fluency goal"], ["dailygoal", "Daily goal"],
  ["study_window", "Study time"], ["streak_commit", "Streak goal"], ["building_plan", "Plan generation"],
  ["plan_ready", "Plan ready"], ["look", "Appearance"], ["trial_reminder", "Trial reminder"],
  ["paywall", "Paywall"], ["welcome", "Feed opened"],
] as const;

const productFeatures = [
  ["clip_view", "Watch clip"], ["vocab_saved", "Save word"], ["review_completed", "Review words"],
  ["clip_quiz_done", "Quick check"], ["clip_liked", "Like clip"], ["feedback_board_viewed", "Community board"],
] as const;

async function revenueCatRequest(path: string, apiKey: string): Promise<unknown> {
  const response = await fetch(`https://api.revenuecat.com/v2${path}`, {
    headers: { Authorization: `Bearer ${apiKey}`, Accept: "application/json" },
    signal: AbortSignal.timeout(8_000),
  });
  if (!response.ok) throw new Error("RevenueCat request failed");
  return await response.json();
}

async function revenueCatProjectId(apiKey: string): Promise<string> {
  const configured = Deno.env.get("JOJO_REVENUECAT_PROJECT_ID")?.trim()
    || Deno.env.get("REVENUECAT_PROJECT_ID")?.trim();
  if (configured) return configured;

  const payload = await revenueCatRequest("/projects?limit=100", apiKey) as {
    items?: Array<{ id?: string; name?: string }>;
  };
  const projects = payload.items ?? [];
  const namedJojo = projects.filter((project) => project.name?.trim().toLowerCase() === "jojo");
  if (namedJojo.length === 1 && namedJojo[0]?.id) return namedJojo[0].id;
  if (projects.length === 1 && projects[0]?.id) return projects[0].id;
  throw new Error("RevenueCat project is ambiguous");
}

function chartSummary(payload: unknown): Array<{ label: string; value: string | number }> {
  if (!payload || typeof payload !== "object") return [];
  const source = payload as { summary?: unknown; measures?: Array<{ display_name?: string; unit?: string }> };
  const summary = source.summary;
  if (!summary || typeof summary !== "object" || Array.isArray(summary)) return [];
  const total = (summary as Record<string, unknown>).total;
  const aggregate = total && typeof total === "object" && !Array.isArray(total)
    ? total as Record<string, unknown>
    : summary as Record<string, unknown>;
  const result = new Map<string, { label: string; value: string | number }>();
  for (const [group, item] of Object.entries(aggregate)) {
    const values = item && typeof item === "object" && !Array.isArray(item)
      ? Object.entries(item as Record<string, unknown>)
      : [[group, item] as [string, unknown]];
    for (const [label, value] of values) {
      if (typeof value !== "number" && typeof value !== "string") continue;
      const measure = source.measures?.find((candidate) => candidate.display_name === label);
      result.set(label, { label: `${label}${measure?.unit ? ` (${measure.unit})` : ""}`, value });
    }
  }
  return Array.from(result.values()).slice(0, 16);
}

async function loadCommercial(start: Date, end: Date) {
  const key = Deno.env.get("Jojo_Data")?.trim()
    || Deno.env.get("JOJO_DATA")?.trim()
    || Deno.env.get("REVENUECAT_SECRET_API_KEY")?.trim()
    || "";
  if (!key) return { configured: false, available: false };
  try {
    const projectId = await revenueCatProjectId(key);
    const project = `/projects/${encodeURIComponent(projectId)}`;
    const startDate = start.toISOString().slice(0, 10);
    const endDate = end.toISOString().slice(0, 10);
    const chartQuery = `?start_date=${startDate}&end_date=${endDate}&realtime=true`;
    const [overview, revenue, paywall, trials, trialConversion] = await Promise.all([
      revenueCatRequest(`${project}/metrics/overview?currency=USD`, key),
      revenueCatRequest(`${project}/metrics/revenue?start_date=${startDate}&end_date=${endDate}&revenue_type=proceeds&currency=USD`, key),
      revenueCatRequest(`${project}/charts/paywall_conversion${chartQuery}`, key).catch(() => null),
      revenueCatRequest(`${project}/charts/trials_new${chartQuery}`, key).catch(() => null),
      revenueCatRequest(`${project}/charts/trial_conversion_rate${chartQuery}`, key).catch(() => null),
    ]);
    const metrics = (overview as { metrics?: Array<{ id?: string; name?: string; value?: number; unit?: string }> }).metrics ?? [];
    const byId = Object.fromEntries(metrics.filter((metric) => metric.id && typeof metric.value === "number")
      .map((metric) => [metric.id!, { name: metric.name ?? metric.id!, value: metric.value!, unit: metric.unit ?? "" }]));
    const revenueData = revenue as { value?: unknown; currency?: string };
    return {
      configured: true,
      available: true,
      currency: (overview as { currency?: string }).currency ?? "USD",
      metrics: byId,
      revenue: typeof revenueData.value === "number" ? revenueData.value : null,
      revenueCurrency: revenueData.currency ?? "USD",
      revenueType: "proceeds",
      paywall: chartSummary(paywall),
      trials: chartSummary(trials),
      trialConversion: chartSummary(trialConversion),
    };
  } catch {
    // Keep commercial telemetry isolated from product analytics and never expose provider errors.
    return { configured: true, available: false };
  }
}

async function loadProductUsage(sb: ReturnType<typeof serviceClient>, start: Date, end: Date) {
  const onboardingNames = onboardingSteps.map(([name]) => `onboarding_${name}_view`);
  const featureNames = productFeatures.map(([name]) => name);
  const names = [...new Set([...onboardingNames, "onboarding_completed", "onboarding_payment_success", ...featureNames])];
  const rows: UsageEvent[] = [];
  const pageSize = 1000;
  const rowLimit = 50_000;
  for (let offset = 0; offset < rowLimit; offset += pageSize) {
    const { data, error } = await sb.from("analytics_events")
      .select("install_id,name,props")
      .in("name", names)
      .gte("occurred_at", start.toISOString())
      .lt("occurred_at", end.toISOString())
      .order("occurred_at", { ascending: true })
      .range(offset, offset + pageSize - 1);
    if (error) return { available: false, onboardingFunnel: [], featureUsage: [], truncated: false };
    const page = (data ?? []) as UsageEvent[];
    rows.push(...page);
    if (page.length < pageSize) break;
  }

  const stepSessions = (name: string) => new Set(rows.filter((event) => event.name === name).map((event) => event.install_id)).size;
  const onboardingFunnel: { step: string; label: string; users: number }[] = onboardingSteps.map(([step, label]) => ({
    step,
    label,
    users: stepSessions(`onboarding_${step}_view`),
  }));
  onboardingFunnel.push({ step: "completed", label: "Onboarding completed", users: stepSessions("onboarding_completed") });
  const featureUsage = productFeatures.map(([name, label]) => {
    const matching = rows.filter((event) => event.name === name);
    return { name, label, actions: matching.length, users: new Set(matching.map((event) => event.install_id)).size };
  }).sort((a, b) => b.actions - a.actions);
  const purchaseEvents = rows.filter((event) => event.name === "onboarding_payment_success");
  const plans = new Map<string, { purchases: number; users: Set<string> }>();
  for (const event of purchaseEvents) {
    const plan = typeof event.props?.plan === "string" ? event.props.plan : "unspecified";
    const item = plans.get(plan) ?? { purchases: 0, users: new Set<string>() };
    item.purchases += 1;
    item.users.add(event.install_id);
    plans.set(plan, item);
  }

  const { data: activityRows } = await sb.from("analytics_events")
    .select("install_id,name,props,occurred_at")
    .gte("occurred_at", start.toISOString())
    .lt("occurred_at", end.toISOString())
    .order("occurred_at", { ascending: false })
    .limit(8);
  const eventLabels: Record<string, string> = {
    session_start: "Session started", clip_view: "Clip viewed", clip_completed: "Clip completed",
    vocab_saved: "Word saved", review_completed: "Review completed", clip_quiz_done: "Quick check completed",
    clip_liked: "Clip liked", onboarding_completed: "Onboarding completed",
    onboarding_payment_success: "Subscription purchased", app_error: "App error",
  };
  const recentActivity = ((activityRows ?? []) as UsageEvent[]).map((event) => {
    const props = event.props ?? {};
    const safeDetail = ["plan", "tab", "code"].map((key) => {
      const value = props[key];
      return typeof value === "string" && value.length <= 40 ? value : "";
    }).filter(Boolean).join(" · ");
    return {
      at: event.occurred_at ?? "",
      event: eventLabels[event.name] ?? event.name.replaceAll("_", " "),
      detail: safeDetail || "—",
      user: shortId(event.install_id),
    };
  });

  return {
    available: true,
    onboardingFunnel,
    featureUsage,
    planMix: Array.from(plans.entries()).map(([plan, item]) => ({ plan, purchases: item.purchases, users: item.users.size })),
    recentActivity,
    truncated: rows.length === rowLimit,
  };
}

/** Pseudonymous ids are shortened in the inbox: enough to group notes, not to look anyone up. */
function shortId(value: string | null): string {
  if (!value || value === "anonymous") return "anonymous";
  return value.length > 10 ? `${value.slice(0, 4)}…${value.slice(-4)}` : value;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return corsPreflight();
  try {
    const adminToken = requireEnv("ADMIN_TOKEN");
    if (!requireAdmin(req, adminToken)) return errorResponse(401, "Unauthorized");
    const sb = serviceClient();

    if (req.method === "POST") {
      const body = await readJson<Body>(req);
      const id = Number(body.id);
      if (!Number.isFinite(id) || id <= 0) return errorResponse(400, "Invalid id");
      if (body.action === "post_status") {
        const status = (body.status ?? "").trim();
        if (!POST_STATUSES.has(status)) return errorResponse(400, "Invalid status");
        const { error } = await sb.from("feedback_posts")
          .update({ status, moderated_at: new Date().toISOString(), updated_at: new Date().toISOString() })
          .eq("id", id);
        if (error) return errorResponse(500, "Failed to update");
        return jsonResponse({ ok: true });
      }
      if (body.action === "post_hold") {
        const { error } = await sb.from("feedback_posts")
          .update({ held: body.held === true, moderated_at: new Date().toISOString() })
          .eq("id", id);
        if (error) return errorResponse(500, "Failed to update");
        return jsonResponse({ ok: true });
      }
      if (body.action === "item_status") {
        const status = (body.status ?? "").trim();
        if (!["new", "reviewed", "done"].includes(status)) return errorResponse(400, "Invalid status");
        const { error } = await sb.from("feedback_items").update({ status }).eq("id", id);
        if (error) return errorResponse(500, "Failed to update");
        return jsonResponse({ ok: true });
      }
      return errorResponse(400, "Unknown action");
    }

    if (req.method !== "GET") return errorResponse(405, "Method not allowed");
    const url = new URL(req.url);
    const days = Math.min(Math.max(Number(url.searchParams.get("days") ?? "30") || 30, 1), 365);
    const requestedFrom = url.searchParams.get("from");
    const requestedTo = url.searchParams.get("to");
    if ((requestedFrom === null) !== (requestedTo === null)) {
      return errorResponse(400, "from and to must be supplied together");
    }
    const end = requestedTo === null ? new Date() : new Date(requestedTo);
    const start = requestedFrom === null
      ? new Date(end.getTime() - days * 86_400_000)
      : new Date(requestedFrom);
    if (!Number.isFinite(start.getTime()) || !Number.isFinite(end.getTime()) ||
        start.getTime() >= end.getTime() || end.getTime() - start.getTime() > 366 * 86_400_000) {
      return errorResponse(400, "Invalid analytics date range");
    }

    if (url.searchParams.get("report") === "categories") {
      const { data, error } = await sb.rpc("admin_category_performance", {
        p_start: start.toISOString(),
        p_end: end.toISOString(),
        p_include_test: url.searchParams.get("include_test") === "1",
      });
      if (error) return errorResponse(500, "Failed to load category performance");
      return jsonResponse(data);
    }

    const [metrics, inbox, moderation] = await Promise.all([
      sb.rpc("admin_dashboard_metrics_range", { p_start: start.toISOString(), p_end: end.toISOString() }),
      sb.from("feedback_items")
        .select("id, app_user_id, enjoyed, category, message, status, source, is_anonymous, app_version, os_version, device_class, created_at")
        .eq("environment", "production")
        .order("created_at", { ascending: false })
        .limit(150),
      sb.from("feedback_posts")
        .select("id, title, body, category, status, vote_count, comment_count, report_count, held, created_at")
        .order("held", { ascending: false })
        .order("report_count", { ascending: false })
        .order("created_at", { ascending: false })
        .limit(150),
    ]);
    if (metrics.error) return errorResponse(500, "Failed to load metrics");

    const [commercial, productUsage] = await Promise.all([
      loadCommercial(start, end),
      loadProductUsage(sb, start, end),
    ]);

    return jsonResponse({
      metrics: metrics.data,
      commercial,
      productUsage,
      inbox: (inbox.data ?? []).map((row) => ({ ...row, app_user_id: shortId(row.app_user_id as string) })),
      moderation: moderation.data ?? [],
    });
  } catch (e) {
    const msg = e instanceof Error ? e.message : "Unknown error";
    if (msg.startsWith("Missing required env")) return errorResponse(500, "Server misconfigured");
    return errorResponse(400, "Invalid request");
  }
});
