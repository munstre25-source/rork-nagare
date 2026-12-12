import { corsPreflight, errorResponse, jsonResponse, readJson } from "../_shared/http.ts";
import { requireAdmin } from "../_shared/admin.ts";
import { requireEnv } from "../_shared/env.ts";
import { serviceClient } from "../_shared/supabase.ts";
import { EDUCATION_SYSTEM_PROMPT } from "../_shared/education-prompt.ts";

type Body = { action?: string; clipId?: string; activityId?: string; status?: string; reason?: string; intervalSeconds?: number; dailyClipLimit?: number; dailySpendLimitUsd?: number; autoPublish?: boolean; providerMode?: string; jobId?: string; queueMessageId?: number; claimToken?: string; result?: unknown; model?: string; inputTokens?: number; outputTokens?: number; error?: string };
const bounded = (v: unknown, min: number, max: number): number | null => Number.isInteger(v) && Number(v) >= min && Number(v) <= max ? Number(v) : null;

export async function handler(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return corsPreflight();
  if (!requireAdmin(req, requireEnv("ADMIN_TOKEN"))) return errorResponse(401, "Unauthorized");
  const sb = serviceClient();
  if (req.method === "GET") {
    const { data, error } = await sb.rpc("education_stats");
    if (error) return errorResponse(500, "Education metrics unavailable");
    return jsonResponse(data);
  }
  if (req.method !== "POST") return errorResponse(405, "Method not allowed");
  const body = await readJson<Body>(req);
  switch (body.action) {
    case "claim_local": {
      const { data: settings, error: settingsError } = await sb.from("education_pipeline_settings").select("paused,provider_mode").eq("id", true).maybeSingle();
      if (settingsError) return errorResponse(500, "Local worker settings unavailable");
      if (!settings || settings.paused || settings.provider_mode !== "local") return jsonResponse({ job: null, paused: true });
      const { error: scheduleError } = await sb.rpc("education_enqueue_next");
      if (scheduleError) return errorResponse(500, "Education scheduler unavailable");
      const { data: messages, error: readError } = await sb.rpc("education_queue_read", { p_queue: "jojo_education", p_visibility: 900 });
      if (readError) return errorResponse(500, "Education queue unavailable");
      const message = (messages ?? [])[0] as { msg_id: number; message: { job_id?: string } } | undefined;
      if (!message?.message?.job_id) return jsonResponse({ job: null });
      const jobId = message.message.job_id, claimToken = `local-${crypto.randomUUID()}`;
      const { data: claimed, error: claimError } = await sb.rpc("education_claim_due_job", { p_job_id: jobId, p_worker: claimToken });
      if (claimError) return errorResponse(500, "Local job claim failed");
      const job = (claimed ?? [])[0] as { id: string; clip_id: string; transcript_hash: string } | undefined;
      if (!job) {
        const { data: current } = await sb.from("education_content_jobs").select("status").eq("id", jobId).maybeSingle();
        if (current?.status === "pending" || current?.status === "analyzing") {
          const { error: sendError } = await sb.rpc("education_queue_send", { p_queue: "jojo_education", p_message: { job_id: jobId }, p_delay: current.status === "analyzing" ? 1200 : 360 });
          if (sendError) return errorResponse(500, "Could not defer local job");
        }
        const { error: archiveError } = await sb.rpc("education_queue_archive", { p_queue: "jojo_education", p_msg_id: message.msg_id });
        if (archiveError) return errorResponse(500, "Could not acknowledge local queue message");
        return jsonResponse({ job: null, deferred: true });
      }
      const { data: clip, error: clipError } = await sb.from("clips").select("id,video_id,title,channel_name,category,difficulty,duration_sec,source_start_sec,lines,published").eq("id", job.clip_id).maybeSingle();
      if (clipError || !clip?.published) {
        await sb.from("education_content_jobs").update({ status: "unavailable", stage: "complete", error_code: "source_unavailable", finished_at: new Date().toISOString(), locked_at: null, locked_by: null }).eq("id", job.id);
        await sb.rpc("education_queue_archive", { p_queue: "jojo_education", p_msg_id: message.msg_id });
        return jsonResponse({ job: null, unavailable: true });
      }
      const { data: currentHash, error: hashError } = await sb.rpc("education_current_transcript_hash", { p_clip_id: clip.id });
      if (hashError) return errorResponse(500, "Source version check failed");
      if (currentHash !== job.transcript_hash) {
        await sb.rpc("education_enqueue_clip", { p_clip_id: clip.id });
        await sb.from("education_content_jobs").update({ status: "rejected", stage: "complete", error_code: "transcript_superseded", finished_at: new Date().toISOString(), locked_at: null, locked_by: null }).eq("id", job.id);
        await sb.rpc("education_queue_archive", { p_queue: "jojo_education", p_msg_id: message.msg_id });
        return jsonResponse({ job: null, superseded: true });
      }
      const lines = Array.isArray(clip.lines) ? clip.lines as Array<Record<string, unknown>> : [];
      const transcript = lines.map((line, i) => {
        const tokens = Array.isArray(line.tokens) ? line.tokens as Array<Record<string, unknown>> : [];
        return { i, japanese: typeof line.text === "string" ? line.text : tokens.map((t) => String(t.surface ?? "")).join(""), english: line.translation ?? "", start: line.start, end: line.end,
          timing: line.timing ?? (tokens.length ? "word" : "line"), tokens: tokens.map((t) => ({ surface: t.surface, lemma: t.lemma ?? t.base, reading: t.reading, jlpt: t.jlpt })) };
      });
      return jsonResponse({ job: { id: job.id, clipId: clip.id, transcriptHash: job.transcript_hash, messageId: message.msg_id, claimToken, system: EDUCATION_SYSTEM_PROMPT,
        input: { clip: { title: clip.title, channel: clip.channel_name, genreHint: clip.category, legacyDifficulty: clip.difficulty }, transcript } } });
    }
    case "submit_local_result": {
      if (!body.jobId || !body.claimToken || !Number.isSafeInteger(body.queueMessageId) || !body.result || typeof body.result !== "object" || Array.isArray(body.result)) return errorResponse(400, "Local result is incomplete");
      const { data: settings } = await sb.from("education_pipeline_settings").select("provider_mode,paused").eq("id", true).maybeSingle();
      if (!settings || settings.provider_mode !== "local") return errorResponse(409, "Local inference is not active");
      const { data: job } = await sb.from("education_content_jobs").select("checkpoint,status,locked_by").eq("id", body.jobId).maybeSingle();
      if (!job || job.status !== "analyzing" || job.locked_by !== body.claimToken) return errorResponse(409, "Local job lease expired");
      const checkpoint = { ...(job.checkpoint ?? {}), localResult: { result: body.result, model: String(body.model || "ollama-local").slice(0, 120),
        inputTokens: bounded(body.inputTokens, 0, 1000000) ?? 0, outputTokens: bounded(body.outputTokens, 0, 1000000) ?? 0 } };
      const { error: saveError } = await sb.from("education_content_jobs").update({ checkpoint, status: "pending", stage: "validating", locked_at: null, locked_by: null, next_attempt_at: new Date().toISOString(), updated_at: new Date().toISOString() }).eq("id", body.jobId).eq("locked_by", body.claimToken);
      if (saveError) return errorResponse(500, "Local result could not be saved");
      const { error: sendError } = await sb.rpc("education_queue_send", { p_queue: "jojo_education", p_message: { job_id: body.jobId } });
      if (sendError) return errorResponse(500, "Local result saved; queue dispatch will retry");
      const { error: archiveError } = await sb.rpc("education_queue_archive", { p_queue: "jojo_education", p_msg_id: body.queueMessageId });
      if (archiveError) return errorResponse(500, "Local result queued; acknowledgement will retry");
      return jsonResponse({ saved: true, costUsd: 0, validation: "server_side_required" });
    }
    case "fail_local_job": {
      if (!body.jobId || !body.claimToken || !Number.isSafeInteger(body.queueMessageId)) return errorResponse(400, "Job lease is incomplete");
      const { data: job } = await sb.from("education_content_jobs").select("attempt_count,max_attempts").eq("id", body.jobId).eq("locked_by", body.claimToken).maybeSingle();
      if (!job) return errorResponse(409, "Local job lease expired");
      const dead = job.attempt_count >= job.max_attempts, delay = Math.min(3600, 30 * 2 ** Math.max(0, job.attempt_count - 1));
      await sb.from("education_content_jobs").update({ status: dead ? "dead_letter" : "pending", stage: "queued", next_attempt_at: new Date(Date.now() + delay * 1000).toISOString(), error_code: "local_worker_error", error_detail: String(body.error || "local inference failed").slice(0, 500), locked_at: null, locked_by: null, finished_at: dead ? new Date().toISOString() : null, updated_at: new Date().toISOString() }).eq("id", body.jobId);
      await sb.rpc("education_queue_send", { p_queue: dead ? "jojo_education_dlq" : "jojo_education", p_message: { job_id: body.jobId, code: "local_worker_error" }, p_delay: dead ? 0 : delay });
      await sb.rpc("education_queue_archive", { p_queue: "jojo_education", p_msg_id: body.queueMessageId });
      return jsonResponse({ retried: !dead, deadLetter: dead });
    }
    case "start_pilot": {
      const { data, error } = await sb.rpc("education_enqueue_pilot", { p_limit: 30 });
      if (error) return errorResponse(500, "Pilot queue could not be started");
      return jsonResponse({ enqueued: data, pilot: true, automaticPublication: false });
    }
    case "start_backfill": {
      const { error } = await sb.from("education_pipeline_settings").update({ pilot_mode: false, paused: false, pause_reason: null, auto_publish: false, updated_at: new Date().toISOString() }).eq("id", true);
      if (error) return errorResponse(500, "Controlled backfill could not be started");
      return jsonResponse({ started: true, batchSize: 1, intervalSeconds: 360, automaticPublication: false });
    }
    case "pause":
    case "resume": {
      const paused = body.action === "pause";
      const { error } = await sb.from("education_pipeline_settings").update({ paused, pause_reason: paused ? "operator_pause" : null, updated_at: new Date().toISOString() }).eq("id", true);
      if (error) return errorResponse(500, "Pipeline state could not be changed");
      return jsonResponse({ paused });
    }
    case "settings": {
      const patch: Record<string, unknown> = { updated_at: new Date().toISOString() };
      if (body.intervalSeconds !== undefined) { const n = bounded(body.intervalSeconds, 60, 86400); if (n === null) return errorResponse(400, "intervalSeconds must be 60–86400"); patch.interval_seconds = n; }
      if (body.dailyClipLimit !== undefined) { const n = bounded(body.dailyClipLimit, 1, 500); if (n === null) return errorResponse(400, "dailyClipLimit must be 1–500"); patch.daily_clip_limit = n; }
      if (body.dailySpendLimitUsd !== undefined) { const n = Number(body.dailySpendLimitUsd); if (!Number.isFinite(n) || n < 0 || n > 1000) return errorResponse(400, "dailySpendLimitUsd must be 0–1000"); patch.daily_spend_limit_usd = n; }
      if (body.autoPublish !== undefined) { if (typeof body.autoPublish !== "boolean") return errorResponse(400, "autoPublish must be boolean"); patch.auto_publish = false; }
      if (body.providerMode !== undefined) { if (!["hosted", "local"].includes(body.providerMode)) return errorResponse(400, "providerMode must be hosted or local"); patch.provider_mode = body.providerMode; }
      const { error } = await sb.from("education_pipeline_settings").update(patch).eq("id", true);
      if (error) return errorResponse(500, "Pipeline settings could not be saved");
      return jsonResponse({ saved: true, autoPublish: false });
    }
    case "enqueue_clip": {
      const id = typeof body.clipId === "string" ? body.clipId.trim().slice(0, 150) : "";
      if (!id) return errorResponse(400, "clipId is required");
      const { data, error } = await sb.rpc("education_enqueue_clip", { p_clip_id: id });
      if (error) return errorResponse(500, "Clip could not be queued");
      return jsonResponse({ jobId: data });
    }
    case "reprocess_clip": {
      const id = typeof body.clipId === "string" ? body.clipId.trim().slice(0, 150) : "";
      if (!id) return errorResponse(400, "clipId is required");
      const { data, error } = await sb.rpc("education_reprocess_clip", { p_clip_id: id });
      if (error || !data) return errorResponse(400, "Published clip could not be reprocessed");
      return jsonResponse({ jobId: data, reprocess: true });
    }
    case "retry_failed": {
      const { data: jobs, error } = await sb.from("education_content_jobs").select("id").in("status", ["failed", "dead_letter"]).limit(50);
      if (error) return errorResponse(500, "Failed jobs could not be loaded");
      let queued = 0;
      for (const job of jobs ?? []) {
        const { error: updateError } = await sb.from("education_content_jobs").update({ status: "pending", stage: "queued", attempt_count: 0, next_attempt_at: new Date().toISOString(), error_code: null, error_detail: null, finished_at: null, updated_at: new Date().toISOString() }).eq("id", job.id);
        if (updateError) continue;
        const { error: sendError } = await sb.rpc("education_queue_send", { p_queue: "jojo_education", p_message: { job_id: job.id } });
        if (!sendError) queued++;
      }
      return jsonResponse({ queued });
    }
    case "review_activity": {
      if (typeof body.activityId !== "string" || !["approve", "reject", "needs_review"].includes(String(body.status))) return errorResponse(400, "activityId and valid status are required");
      const { data, error } = await sb.rpc("education_review_activity", { p_activity: body.activityId, p_action: body.status, p_reviewer: "admin", p_reason: body.reason ?? null });
      if (error || !data) return errorResponse(400, "Activity could not be reviewed");
      return jsonResponse({ reviewed: true, status: body.status });
    }
    case "publish_activity": {
      if (typeof body.activityId !== "string") return errorResponse(400, "activityId is required");
      const { data, error } = await sb.rpc("education_publish_activity", { p_activity: body.activityId });
      if (error || !data) return errorResponse(400, "Only an approved activity with a published source clip can be published");
      return jsonResponse({ published: true });
    }
    default: return errorResponse(400, "Unknown education action");
  }
}
if (import.meta.main) Deno.serve(handler);
