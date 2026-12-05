import { corsPreflight, errorResponse, jsonResponse, readJson } from "../_shared/http.ts";
import { requireEnv, utcDayString } from "../_shared/env.ts";
import { serviceClient } from "../_shared/supabase.ts";
import { authedUser } from "../_shared/user.ts";
import { cleanText } from "../_shared/analytics.ts";
import { anonymousFeedbackId, anonymousFeedbackThread } from "../_shared/feedback.ts";

type Body = { body?: string; feedback_id?: number };

type Row = { id: number; sender: string; body: string; created_at: string; app_user_id: string };

function stamp(value: string): string {
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return value;
  return date.toISOString().replace(/\.\d{3}Z$/, "Z");
}

function publicMessage(row: Row) {
  return {
    id: row.id,
    sender: row.sender,
    body: row.body,
    created_at: stamp(row.created_at),
    feedback_id: anonymousFeedbackId(row.app_user_id),
  };
}

export async function handler(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return corsPreflight();

  try {
    requireEnv("SUPABASE_URL");
    const sb = serviceClient();
    const user = await authedUser(req, sb);
    if (!user) return errorResponse(401, "Sign-in session required");
    const appUserId = `u:${user.id}`;
    const environment = req.headers.get("x-jojo-environment") === "production" ? "production" : "test";

    if (req.method === "GET") {
      const { data: feedback, error: feedbackError } = await sb.from("feedback_items")
        .select("id, category, message, created_at, is_anonymous")
        .eq("user_id", user.id)
        .eq("environment", environment)
        .or("enjoyed.is.null,enjoyed.eq.false")
        .order("created_at", { ascending: false })
        .order("id", { ascending: false })
        .limit(200);
      if (feedbackError) return errorResponse(500, "Failed to load feedback conversations");

      // Legacy conversations use the verified account binding. Anonymous conversations
      // are isolated by feedback id and come only from feedback owned by this user.
      const threadIds = [
        appUserId,
        ...(user.boundAppUserId ? [user.boundAppUserId] : []),
        ...(feedback ?? []).filter((item) => item.is_anonymous).map((item) => anonymousFeedbackThread(item.id)),
      ];
      const { data: messages, error: messageError } = await sb.from("direct_messages")
        .select("id, sender, body, created_at, app_user_id")
        .in("app_user_id", threadIds)
        .eq("environment", environment)
        .order("created_at", { ascending: false })
        .order("id", { ascending: false })
        .limit(200);
      if (messageError) return errorResponse(500, "Failed to load messages");
      // Build the conversation from the private feedback row itself. This keeps category-only
      // feedback visible and avoids silently losing the opening message on a second write.
      const entries: Row[] = messages ?? [];
      for (const item of feedback ?? []) {
        const note = item.category ? `[${item.category}] ${item.message}`.trim() : item.message;
        const alreadyCopied = entries.some((message) =>
          !item.is_anonymous && message.sender === "user" && message.body === note &&
          Math.abs(Date.parse(message.created_at) - Date.parse(item.created_at)) < 10_000
        );
        if (!alreadyCopied) {
          entries.push({
            id: -item.id,
            sender: "user",
            body: note,
            created_at: item.created_at,
            app_user_id: item.is_anonymous ? anonymousFeedbackThread(item.id) : appUserId,
          });
        }
      }
      entries.sort((a, b) => Date.parse(b.created_at) - Date.parse(a.created_at) || b.id - a.id);
      return jsonResponse({ messages: entries.slice(0, 200).reverse().map(publicMessage) });
    }

    if (req.method !== "POST") return errorResponse(405, "Method not allowed");

    const body = await readJson<Body>(req);
    const text = cleanText(body.body, 2000);
    if (!text) return errorResponse(400, "Write a message");

    let threadId = appUserId;
    if (body.feedback_id !== undefined) {
      if (!Number.isSafeInteger(body.feedback_id) || body.feedback_id <= 0) {
        return errorResponse(400, "Invalid conversation");
      }
      const { data: feedback, error } = await sb.from("feedback_items").select("id")
        .eq("id", body.feedback_id).eq("user_id", user.id)
        .eq("environment", environment).eq("is_anonymous", true)
        .or("enjoyed.is.null,enjoyed.eq.false").maybeSingle();
      if (error) return errorResponse(500, "Failed to load conversation");
      if (!feedback) return errorResponse(404, "Conversation unavailable");
      threadId = anonymousFeedbackThread(feedback.id);
    }

    const { data: allowed, error: rateErr } = await sb.rpc("increment_insight_rate", {
      p_app_user_id: appUserId,
      p_day_utc: utcDayString(),
      p_kind: "inbox",
      p_limit: 40,
    });
    if (rateErr) return errorResponse(500, "Rate limit check failed");
    if (allowed !== true) return errorResponse(429, "Too many requests");

    const { data, error } = await sb
      .from("direct_messages")
      .insert({ app_user_id: threadId, sender: "user", body: text, environment })
      .select("id, sender, body, created_at, app_user_id")
      .single();
    if (error || !data) return errorResponse(500, "Failed to send");
    return jsonResponse({ message: publicMessage(data as Row) });
  } catch (err) {
    const message = err instanceof Error ? err.message : "Unknown error";
    if (message.startsWith("Missing required env")) return errorResponse(500, "Server misconfigured");
    return errorResponse(400, "Invalid request");
  }
}

if (import.meta.main) Deno.serve(handler);
