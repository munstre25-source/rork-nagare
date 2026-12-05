import { corsPreflight, errorResponse, jsonResponse, readJson } from "../_shared/http.ts";
import { requireEnv } from "../_shared/env.ts";
import { requireAdmin } from "../_shared/admin.ts";
import { serviceClient } from "../_shared/supabase.ts";
import { cleanText, isUuid } from "../_shared/analytics.ts";
import { anonymousFeedbackId, anonymousFeedbackThread } from "../_shared/feedback.ts";

type PatchBody = {
  id?: number;
  status?: string;
};

type ReplyBody = {
  feedback_id?: number;
  app_user_id?: string;
  message?: string;
};

export async function handler(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return corsPreflight();

  try {
    const adminToken = requireEnv("ADMIN_TOKEN");
    if (!requireAdmin(req, adminToken)) return errorResponse(401, "Unauthorized");

    const sb = serviceClient();

    if (req.method === "POST") {
      const body = await readJson<ReplyBody>(req);
      const message = cleanText(body.message, 2000);
      if (!message) return errorResponse(400, "Write a reply");

      const threadId = cleanText(body.app_user_id, 128);
      const feedbackId = body.feedback_id ?? anonymousFeedbackId(threadId);
      let appUserId: string;
      let owner: string;
      if (feedbackId !== null) {
        if (!Number.isSafeInteger(feedbackId) || feedbackId <= 0) {
          return errorResponse(400, "Choose a feedback item");
        }
        const { data: item, error } = await sb.from("feedback_items")
          .select("user_id, is_anonymous, enjoyed")
          .eq("id", feedbackId)
          .eq("environment", "production")
          .maybeSingle();
        if (error) return errorResponse(500, "Failed to load feedback");
        if (!item || !isUuid(item.user_id) || item.enjoyed === true ||
            (body.feedback_id === undefined && !item.is_anonymous)) {
          return errorResponse(422, "This feedback has no verified reply address");
        }
        owner = item.user_id;
        appUserId = item.is_anonymous ? anonymousFeedbackThread(feedbackId) : `u:${owner}`;
      } else {
        if (!threadId.startsWith("u:") || !isUuid(threadId.slice(2))) {
          return errorResponse(422, "This conversation has no verified reply address");
        }
        const [feedback, message] = await Promise.all([
          sb.from("feedback_items").select("id").eq("user_id", threadId.slice(2))
            .eq("environment", "production").eq("is_anonymous", false)
            .or("enjoyed.is.null,enjoyed.eq.false").limit(1).maybeSingle(),
          sb.from("direct_messages").select("id").eq("app_user_id", threadId)
            .eq("environment", "production").eq("sender", "user").limit(1).maybeSingle(),
        ]);
        if (feedback.error || message.error) return errorResponse(500, "Failed to load conversation");
        if (!feedback.data && !message.data) return errorResponse(404, "Conversation unavailable");
        appUserId = threadId;
        owner = threadId.slice(2);
      }

      const { data: account, error: accountError } = await sb.auth.admin.getUserById(owner);
      if (accountError || !account.user) return errorResponse(422, "This learner's inbox is unavailable");
      const { data, error } = await sb
        .from("direct_messages")
        .insert({ app_user_id: appUserId, sender: "jojo", body: message, environment: "production" })
        .select("id, app_user_id, sender, body, created_at")
        .single();
      if (error || !data) return errorResponse(500, "Failed to send reply");
      return jsonResponse({ message: data });
    }

    if (req.method === "PATCH") {
      const body = await readJson<PatchBody>(req);
      const id = Number(body.id);
      const status = (body.status ?? "").trim().toLowerCase();
      if (!Number.isFinite(id) || id <= 0) return errorResponse(400, "Invalid id");
      if (!["new", "reviewed", "done"].includes(status)) {
        return errorResponse(400, "Invalid status");
      }
      const { error } = await sb.from("feedback_items").update({ status }).eq("id", id);
      if (error) return errorResponse(500, "Failed to update");
      return jsonResponse({ ok: true });
    }

    if (req.method !== "GET") return errorResponse(405, "Method not allowed");

    const url = new URL(req.url);
    const limit = Math.min(Number(url.searchParams.get("limit") ?? "100") || 100, 300);
    const statusFilter = (url.searchParams.get("status") ?? "").trim().toLowerCase();

    let feedbackQuery = sb
      .from("feedback_items")
      .select("id, app_user_id, user_id, is_anonymous, enjoyed, category, message, status, source, created_at")
      .eq("environment", "production")
      .order("created_at", { ascending: false })
      .limit(limit);
    if (["new", "reviewed", "done"].includes(statusFilter)) {
      feedbackQuery = feedbackQuery.eq("status", statusFilter);
    }

    const [acq, fb, board, notes] = await Promise.all([
      sb.from("acquisition_events").select("source, created_at").eq("environment", "production"),
      feedbackQuery,
      sb.from("feedback_posts")
        .select("id, category, title, body, vote_count, comment_count, status, created_at")
        .order("vote_count", { ascending: false })
        .limit(100),
      sb.from("direct_messages")
        .select("id, app_user_id, sender, body, created_at")
        .eq("environment", "production")
        .order("created_at", { ascending: false })
        .limit(400),
    ]);

    if (acq.error || fb.error) return errorResponse(500, "Failed to load insights");

    const bySource: Record<string, number> = {};
    for (const row of acq.data ?? []) {
      const s = String((row as { source: string }).source);
      bySource[s] = (bySource[s] ?? 0) + 1;
    }

    const feedback = (fb.data ?? []).map(({ user_id, ...row }) => {
      const verified = isUuid(user_id);
      const threadId = row.is_anonymous
        ? verified ? anonymousFeedbackThread(row.id) : "anonymous"
        : verified ? `u:${user_id}` : row.app_user_id;
      const cancellation = row.source === "cancellation" || row.category?.startsWith("cancel_");
      return {
        ...row,
        app_user_id: threadId,
        enjoyed: cancellation ? null : row.enjoyed,
        source: cancellation ? "cancellation" : row.source,
        can_reply: verified && (cancellation || row.enjoyed !== true),
      };
    });
    const enjoyedYes = feedback.filter((r) => (r as { enjoyed: boolean | null }).enjoyed === true).length;
    const enjoyedNo = feedback.filter((r) => (r as { enjoyed: boolean | null }).enjoyed === false).length;

    return jsonResponse({
      acquisition: {
        total: (acq.data ?? []).length,
        by_source: bySource,
      },
      feedback: {
        total: feedback.length,
        enjoyed_yes: enjoyedYes,
        enjoyed_no: enjoyedNo,
        items: feedback,
      },
      board: {
        items: board.error ? [] : (board.data ?? []),
      },
      messages: notes.error ? [] : (notes.data ?? []),
    });
  } catch (e) {
    const msg = e instanceof Error ? e.message : "Unknown error";
    if (msg.startsWith("Missing required env")) return errorResponse(500, "Server misconfigured");
    return errorResponse(400, "Invalid request");
  }
}

if (import.meta.main) Deno.serve(handler);
