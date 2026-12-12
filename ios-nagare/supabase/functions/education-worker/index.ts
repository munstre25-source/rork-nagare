import { isAdminOrCron } from "../_shared/admin.ts";
import { corsPreflight, errorResponse, jsonResponse } from "../_shared/http.ts";
import { geminiGenerateJson } from "../_shared/gemini.ts";
import { geminiModelAnalyze } from "../_shared/env.ts";
import { serviceClient } from "../_shared/supabase.ts";
import { EDUCATION_SYSTEM_PROMPT } from "../_shared/education-prompt.ts";

const QUEUE = "jojo_education";
const MAX_ATTEMPTS = 5;
const RESERVE_USD = 0.10;
type Token = { surface?: string; start?: number; end?: number; lemma?: string; base?: string; reading?: string; jlpt?: string };
type Line = { start?: number; end?: number; translation?: string; text?: string; timing?: string; tokens?: Token[] };
type SegmentProposal = { lineIndexes?: unknown; jlpt?: unknown; objective?: unknown; practiceTypes?: unknown; register?: unknown; confidence?: unknown; evidence?: unknown; activities?: unknown; targetVocabulary?: unknown; targetGrammar?: unknown };


function parseObject(text: string): Record<string, unknown> {
  const clean = text.trim().replace(/^```(?:json)?\s*/i, "").replace(/```\s*$/, "");
  const parsed = JSON.parse(clean);
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) throw new Error("invalid_model_json");
  return parsed as Record<string, unknown>;
}
function cleanString(v: unknown, max = 500): string { return typeof v === "string" ? v.trim().slice(0, max) : ""; }
function list(v: unknown): unknown[] { return Array.isArray(v) ? v : []; }
function validLevel(v: unknown): boolean { return v === null || ["N5", "N4", "N3", "N2", "N1"].includes(String(v)); }
function lineJapanese(line: Line): string { return cleanString(line.text, 1000) || (line.tokens ?? []).map((t) => cleanString(t.surface, 100)).join(""); }
function deterministicActivityCheck(kind: string, payload: unknown, sourceText: string): string | null {
  if (!payload || typeof payload !== "object" || Array.isArray(payload)) return "activity_not_object";
  const p = payload as Record<string, unknown>;
  if (!cleanString(p.prompt, 600) && !cleanString(p.objective, 600)) return "missing_prompt";
  if (kind === "listening") {
    const options = list(p.options).filter((x) => x && typeof x === "object") as Array<Record<string, unknown>>;
    const answer = cleanString(p.correctOptionId, 80);
    if (options.length < 2 || options.length > 5 || !answer || options.filter((o) => o.id === answer).length !== 1) return "listening_answer_not_unique";
    const evidence = cleanString(p.evidence, 400);
    if (!evidence || !sourceText.includes(evidence)) return "listening_evidence_not_in_source";
  }
  if (kind === "speaking") { const phrase = cleanString(p.japanese, 500); if (!phrase || !sourceText.includes(phrase)) return "speaking_phrase_not_in_source"; }
  if (kind === "grammar") {
    const pattern = cleanString(p.pattern, 120), evidence = cleanString(p.evidence, 300);
    if (!pattern || !sourceText.includes(pattern) || !evidence || !sourceText.includes(evidence)) return "grammar_not_evidenced";
  }
  if (kind === "vocabulary") { const surface = cleanString(p.surface, 120); if (!surface || !sourceText.includes(surface)) return "vocabulary_not_in_source"; }
  if (kind === "conversation" && list(p.turns).length < 2) return "conversation_needs_multiple_turns";
  return null;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return corsPreflight();
  if (req.method !== "POST") return errorResponse(405, "Method not allowed");
  if (!isAdminOrCron(req)) return errorResponse(401, "Unauthorized");
  const sb = serviceClient();
  const worker = `edu-${crypto.randomUUID().slice(0, 8)}`;
  const { data: settings, error: settingError } = await sb.from("education_pipeline_settings").select("*").eq("id", true).maybeSingle();
  if (settingError) return errorResponse(500, "Education settings unavailable");
  if (!settings || settings.paused) return jsonResponse({ worker, claimed: 0, paused: true });
  if (!settings.pilot_mode) {
    const { error: scheduleError } = await sb.rpc("education_enqueue_next");
    if (scheduleError) return errorResponse(500, "Education scheduler unavailable");
  }

  const { data: messages, error: readError } = await sb.rpc("education_queue_read", { p_queue: QUEUE, p_visibility: 900 });
  if (readError) return errorResponse(500, "Education queue unavailable");
  const message = (messages ?? [])[0] as { msg_id: number; message: { job_id?: string } } | undefined;
  if (!message?.message?.job_id) return jsonResponse({ worker, claimed: 0 });
  const jobId = message.message.job_id;
  const defer = async (seconds: number) => {
    const { error: sendError } = await sb.rpc("education_queue_send", { p_queue: QUEUE, p_message: { job_id: jobId }, p_delay: seconds });
    if (sendError) return false;
    const { error: archiveError } = await sb.rpc("education_queue_archive", { p_queue: QUEUE, p_msg_id: message.msg_id });
    return !archiveError;
  };
  if (settings.provider_mode === "local") {
    const { data: queuedJob } = await sb.from("education_content_jobs").select("checkpoint,status").eq("id", jobId).maybeSingle();
    const hasLocalResult = !!(queuedJob?.checkpoint as Record<string, unknown> | undefined)?.localResult;
    if (!hasLocalResult) {
      await defer(360);
      return jsonResponse({ worker, claimed: 0, provider: "local", deferred: true });
    }
  }
  const { data: claimed, error: claimError } = await sb.rpc("education_claim_due_job", { p_job_id: jobId, p_worker: worker });
  if (claimError) return errorResponse(500, "Education job claim failed");
  const job = (claimed ?? [])[0] as { id: string; clip_id: string; transcript_hash: string; pipeline_version: string; attempt_count: number; max_attempts: number; checkpoint?: Record<string, unknown> } | undefined;
  if (!job) {
    const { data: current } = await sb.from("education_content_jobs").select("status,locked_at").eq("id", jobId).maybeSingle();
    if (current && ["pending", "analyzing"].includes(current.status)) await defer(current.status === "analyzing" ? 1200 : 360);
    else await sb.rpc("education_queue_archive", { p_queue: QUEUE, p_msg_id: message.msg_id });
    return jsonResponse({ worker, claimed: 0, deferred: true });
  }
  const localResult = job.checkpoint?.localResult as { result?: unknown; model?: string; inputTokens?: number; outputTokens?: number } | undefined;
  const isLocalResult = !!localResult && settings.provider_mode === "local";
  const reserveAmount = isLocalResult ? 0 : Number(settings.per_job_reserve_usd || RESERVE_USD);
  const { data: reservation, error: reserveError } = await sb.rpc("education_reserve_spend", { p_job_id: job.id, p_stage: "classify_segment_generate", p_amount: reserveAmount });
  if (reserveError) return errorResponse(500, "Education budget unavailable");
  if (!reservation) {
    await sb.from("education_content_jobs").update({ status: "pending", stage: "queued", locked_at: null, locked_by: null, error_code: "budget_or_daily_limit", updated_at: new Date().toISOString() }).eq("id", job.id);
    await defer(3600);
    return jsonResponse({ worker, claimed: 1, deferred: "budget_or_daily_limit" });
  }

  try {
    const { data: clip, error: clipError } = await sb.from("clips").select("id,video_id,title,channel_name,category,difficulty,duration_sec,source_start_sec,lines,published").eq("id", job.clip_id).maybeSingle();
    if (clipError || !clip || !clip.published) {
      await sb.from("education_content_jobs").update({ status: "unavailable", stage: "complete", error_code: "source_unavailable", finished_at: new Date().toISOString(), locked_at: null, locked_by: null }).eq("id", job.id);
      await sb.rpc("education_settle_spend", { p_reservation: reservation, p_provider: "none", p_model: "none", p_input: 0, p_output: 0, p_actual: 0 });
      await sb.rpc("education_queue_archive", { p_queue: QUEUE, p_msg_id: message.msg_id });
      return jsonResponse({ worker, claimed: 1, status: "unavailable" });
    }
    const { data: currentHash, error: hashError } = await sb.rpc("education_current_transcript_hash", { p_clip_id: clip.id });
    if (hashError) throw new Error("transcript_version_check_failed");
    if (currentHash !== job.transcript_hash) {
      await sb.rpc("education_enqueue_clip", { p_clip_id: clip.id });
      await sb.from("education_content_jobs").update({ status: "rejected", stage: "complete", error_code: "transcript_superseded", error_detail: "A newer transcript version was queued", finished_at: new Date().toISOString(), locked_at: null, locked_by: null }).eq("id", job.id);
      await sb.rpc("education_settle_spend", { p_reservation: reservation, p_provider: "none", p_model: "none", p_input: 0, p_output: 0, p_actual: 0 });
      await sb.rpc("education_queue_archive", { p_queue: QUEUE, p_msg_id: message.msg_id });
      return jsonResponse({ worker, claimed: 1, status: "superseded" });
    }
    const lines = list(clip.lines) as Line[];
    const duration = Number(clip.duration_sec), sourceStart = Number(clip.source_start_sec ?? 0);
    if (!lines.length || !Number.isFinite(duration) || duration <= 0 || !Number.isFinite(sourceStart) || sourceStart < 0) throw new Error("invalid_source_metadata");
    if (lines.some((line) => !Number.isFinite(line.start) || !Number.isFinite(line.end) || (line.end ?? 0) <= (line.start ?? 0) || (line.start ?? -1) < 0 || (line.end ?? Infinity) > duration + 0.25)) throw new Error("timing_unavailable_or_out_of_bounds");
    const transcript = lines.map((line, i) => ({ i, japanese: lineJapanese(line), english: cleanString(line.translation, 600), start: line.start, end: line.end,
      timing: line.timing ?? (line.tokens?.length ? "word" : "line"), tokens: (line.tokens ?? []).map((t) => ({ surface: t.surface, lemma: t.lemma ?? t.base, reading: t.reading, jlpt: t.jlpt })) }));
    const hosted = isLocalResult ? null : await geminiGenerateJson({ model: geminiModelAnalyze(), system: EDUCATION_SYSTEM_PROMPT,
      user: JSON.stringify({ clip: { title: clip.title, channel: clip.channel_name, genreHint: clip.category, legacyDifficulty: clip.difficulty }, transcript }),
      timeoutMs: 90000, maxOutputTokens: 8000 });
    const result = isLocalResult ? localResult!.result as Record<string, unknown> : parseObject(hosted!.text);
    if (!result || typeof result !== "object" || Array.isArray(result)) throw new Error("invalid_model_json");
    const generated = hosted ?? { text: JSON.stringify(result), model: localResult?.model || "local-ollama", provider: "local" as const,
      inputTokens: localResult?.inputTokens ?? 0, outputTokens: localResult?.outputTokens ?? 0, actualCostUsd: 0 };
    const rawAssessment = result.assessment;
    if (!rawAssessment || typeof rawAssessment !== "object" || Array.isArray(rawAssessment)) throw new Error("assessment_missing");
    const assessment = rawAssessment as Record<string, unknown>;
    const jlpt = assessment.jlpt && typeof assessment.jlpt === "object" ? assessment.jlpt as Record<string, unknown> : {};
    if (!validLevel(jlpt.level)) throw new Error("assessment_level_invalid");
    const evidence = list(jlpt.evidence).filter((e) => e && typeof e === "object") as Array<Record<string, unknown>>;
    for (const item of evidence) if (!cleanString(item.quote, 300) || !lines.some((line) => lineJapanese(line).includes(cleanString(item.quote, 300)))) throw new Error("assessment_evidence_not_in_source");
    const { error: assessmentError } = await sb.from("education_clip_assessments").upsert({ job_id: job.id, clip_id: clip.id, transcript_hash: job.transcript_hash,
      pipeline_version: job.pipeline_version, assessment: { ...assessment, jlpt: { ...jlpt, evidence } }, model_provider: generated.provider ?? "unknown", model_name: generated.model,
      confidence: Number.isFinite(Number(jlpt.confidence)) ? Math.max(0, Math.min(1, Number(jlpt.confidence))) : null, needs_human_review: true }, { onConflict: "job_id" });
    if (assessmentError) throw new Error("assessment_persist_failed");

    let segmentCount = 0;
    for (const proposal of list(result.segments).slice(0, 80) as SegmentProposal[]) {
      const indexes = list(proposal.lineIndexes).map(Number);
      if (!indexes.length || indexes.some((i) => !Number.isInteger(i) || i < 0 || i >= lines.length) || indexes.some((v, i) => i > 0 && v !== indexes[i - 1] + 1)) continue;
      const selected = indexes.map((i) => lines[i]), start = Number(selected[0].start), end = Number(selected.at(-1)?.end);
      if (!Number.isFinite(start) || !Number.isFinite(end) || start < 0 || end <= start || end > duration + 0.25 || !validLevel(proposal.jlpt)) continue;
      const japanese = selected.map(lineJapanese).join("");
      const sourceQuote = cleanString((proposal.evidence as Record<string, unknown> | undefined)?.quote, 400);
      if (!japanese.trim() || !sourceQuote || !japanese.includes(sourceQuote)) continue;
      const activityTypes = [...new Set(list(proposal.practiceTypes).map(String).filter((x) => ["speaking","listening","conversation","grammar","vocabulary"].includes(x)))];
      const durationSec = end - start;
      const exception = cleanString((proposal.evidence as Record<string, unknown> | undefined)?.durationException, 300);
      const minDuration: Record<string, number> = { speaking: 2, listening: 10, conversation: 15, grammar: 5, vocabulary: 3 };
      const maxDuration: Record<string, number> = { speaking: 12, listening: 45, conversation: 90, grammar: 25, vocabulary: 15 };
      const practiceTypes = activityTypes.filter((kind) => !!exception || (durationSec >= minDuration[kind] && durationSec <= maxDuration[kind]));
      if (!practiceTypes.length) continue;
      const targetVocabulary = list(proposal.targetVocabulary).filter((x) => x && typeof x === "object") as Array<Record<string, unknown>>;
      const targetGrammar = list(proposal.targetGrammar).filter((x) => x && typeof x === "object") as Array<Record<string, unknown>>;
      if (targetVocabulary.some((x) => !cleanString(x.surface, 100) || !japanese.includes(cleanString(x.surface, 100)))) continue;
      if (targetGrammar.some((x) => !cleanString(x.evidence, 300) || !japanese.includes(cleanString(x.evidence, 300)))) continue;
      const { data: duplicate } = await sb.from("education_segments").select("id").eq("clip_id", clip.id).eq("transcript_hash", job.transcript_hash)
        .eq("clip_start_ms", Math.round(start * 1000)).eq("clip_end_ms", Math.round(end * 1000)).neq("job_id", job.id).limit(1).maybeSingle();
      if (duplicate) continue;
      const { data: segment, error: segmentError } = await sb.from("education_segments").upsert({ job_id: job.id, clip_id: clip.id, source_video_id: clip.video_id,
        source_start_ms: Math.round((sourceStart + start) * 1000), source_end_ms: Math.round((sourceStart + end) * 1000), clip_start_ms: Math.round(start * 1000), clip_end_ms: Math.round(end * 1000),
        line_indexes: indexes, transcript_hash: job.transcript_hash, japanese_text: japanese, english_translation: selected.map((line) => cleanString(line.translation, 600)).filter(Boolean).join(" ") || null,
        target_vocabulary: targetVocabulary, target_grammar: targetGrammar, jlpt_level: proposal.jlpt, learning_objective: cleanString(proposal.objective, 300), practice_types: practiceTypes, speech_register: cleanString(proposal.register, 60) || "unknown",
        evidence: proposal.evidence, confidence: Number.isFinite(Number(proposal.confidence)) ? Math.max(0, Math.min(1, Number(proposal.confidence))) : null, status: "needs_review" },
        { onConflict: "job_id,clip_start_ms,clip_end_ms" }).select("id").single();
      if (segmentError || !segment) throw new Error("segment_persist_failed");
      segmentCount++;
      const activities = proposal.activities && typeof proposal.activities === "object" ? proposal.activities as Record<string, unknown> : {};
      for (const kind of practiceTypes) {
        const payload = activities[kind];
        const rejection = deterministicActivityCheck(kind, payload, japanese);
        const { error } = await sb.from("education_activities").upsert({ segment_id: segment.id, kind, payload: payload && typeof payload === "object" ? payload : {},
          validation: { deterministic: rejection ? "failed" : "passed", semantic: "pending_human_review" }, status: rejection ? "rejected" : "needs_review",
          rejection_reasons: rejection ? [rejection] : [] }, { onConflict: "segment_id,kind" });
        if (error) throw new Error("activity_persist_failed");
      }
    }
    const { error: finishError } = await sb.from("education_content_jobs").update({ status: segmentCount ? "needs_review" : "rejected", stage: "review",
      checkpoint: { assessment: true, segments: segmentCount, provider: generated.provider ?? "unknown" }, error_code: segmentCount ? null : "no_valid_timed_segments",
      error_detail: segmentCount ? null : "No proposal passed source and timing checks", finished_at: new Date().toISOString(), locked_at: null, locked_by: null, updated_at: new Date().toISOString() }).eq("id", job.id);
    if (finishError) throw new Error("job_finish_persist_failed");
    await sb.rpc("education_settle_spend", { p_reservation: reservation, p_provider: generated.provider ?? "unknown", p_model: generated.model,
      p_input: generated.inputTokens ?? 0, p_output: generated.outputTokens ?? 0, p_actual: generated.actualCostUsd ?? null, p_candidates: segmentCount, p_approved: 0 });
    const { error: archiveError } = await sb.rpc("education_queue_archive", { p_queue: QUEUE, p_msg_id: message.msg_id });
    if (archiveError) return errorResponse(500, "Education result saved; queue acknowledgement will retry");
    return jsonResponse({ worker, claimed: 1, jobId: job.id, status: segmentCount ? "needs_review" : "rejected", segments: segmentCount });
  } catch (err) {
    const code = err instanceof Error ? err.message.slice(0, 100) : "worker_error";
    if (["timing_unavailable_or_out_of_bounds", "invalid_source_metadata"].includes(code)) {
      await sb.from("education_content_jobs").update({ status: "needs_review", stage: "review", error_code: code, error_detail: "This source needs reliable timing or metadata before it can be segmented", locked_at: null, locked_by: null, finished_at: new Date().toISOString(), updated_at: new Date().toISOString() }).eq("id", job.id);
      await sb.rpc("education_settle_spend", { p_reservation: reservation, p_provider: "none", p_model: "none", p_input: 0, p_output: 0, p_actual: 0 });
      await sb.rpc("education_queue_archive", { p_queue: QUEUE, p_msg_id: message.msg_id });
      return jsonResponse({ worker, claimed: 1, jobId: job.id, status: "needs_review", error: code });
    }
    const dead = job.attempt_count >= Math.min(job.max_attempts, MAX_ATTEMPTS);
    const delay = Math.min(3600, 30 * 2 ** Math.max(0, job.attempt_count - 1));
    await sb.from("education_content_jobs").update({ status: dead ? "dead_letter" : "pending", stage: "queued", next_attempt_at: new Date(Date.now() + delay * 1000).toISOString(), error_code: code,
      error_detail: code, locked_at: null, locked_by: null, finished_at: dead ? new Date().toISOString() : null, updated_at: new Date().toISOString() }).eq("id", job.id);
    if (dead) await sb.rpc("education_queue_send", { p_queue: "jojo_education_dlq", p_message: { job_id: job.id, code } });
    else await sb.rpc("education_queue_send", { p_queue: QUEUE, p_message: { job_id: job.id }, p_delay: delay });
    await sb.rpc("education_settle_spend", { p_reservation: reservation, p_provider: "unknown", p_model: "unknown", p_input: 0, p_output: 0, p_actual: reserveAmount });
    const { error: archiveError } = await sb.rpc("education_queue_archive", { p_queue: QUEUE, p_msg_id: message.msg_id });
    if (archiveError) return errorResponse(500, "Education retry state saved; queue acknowledgement failed");
    return jsonResponse({ worker, claimed: 1, jobId: job.id, status: dead ? "dead_letter" : "retry", error: code });
  }
});
