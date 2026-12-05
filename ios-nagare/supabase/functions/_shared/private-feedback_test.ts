import { handler as insights } from "../admin-insights/index.ts";
import { handler as inbox } from "../direct-messages/index.ts";
import { handler as submit } from "../submit-feedback/index.ts";

const learner = "00000000-0000-4000-8000-000000000001";
const otherLearner = "00000000-0000-4000-8000-000000000002";
const date = "2026-12-05T10:00:00Z";

function assert(value: unknown, message: string): asserts value {
  if (!value) throw new Error(message);
}

function request(method: string, body?: unknown, userId?: string, admin = false): Request {
  const headers = new Headers({
    "content-type": "application/json",
    "x-jojo-environment": "production",
    "x-app-user-id": "legacy-learner",
  });
  if (userId) {
    const claims = btoa(JSON.stringify({ sub: userId, role: "authenticated" }));
    headers.set("Authorization", `Bearer fixture.${claims}.signature`);
  }
  if (admin) headers.set("x-admin-token", "feedback-test-admin");
  return new Request("https://jojo.test/feedback", {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
}

Deno.test("feedback replies preserve anonymous conversations and isolate learners", async () => {
  const settings: Record<string, string> = {
    SUPABASE_URL: "https://supabase.test",
    SUPABASE_SERVICE_ROLE_KEY: "feedback-test-service",
    ADMIN_TOKEN: "feedback-test-admin",
  };
  const previous = Object.keys(settings).map((name) => [name, Deno.env.get(name)] as const);
  const originalFetch = globalThis.fetch;
  const notes: Record<string, unknown>[] = [];
  const messages: Record<string, unknown>[] = [];
  try {
    for (const [key, value] of Object.entries(settings)) Deno.env.set(key, value);
    globalThis.fetch = (async (input, init) => {
      const url = new URL(String(input));
      const headers = new Headers(init?.headers);
      if (url.pathname === "/auth/v1/user") {
        const token = headers.get("authorization")?.split(".")[1];
        const id = token ? JSON.parse(atob(token)).sub : null;
        if (id !== learner && id !== otherLearner) return Response.json({}, { status: 401 });
        return Response.json({
          id,
          app_metadata: id === learner ? { revenuecat_app_user_id: "legacy-learner" } : {},
          is_anonymous: true,
        });
      }
      if (url.pathname === `/auth/v1/admin/users/${learner}`) return Response.json({ user: { id: learner } });
      if (url.pathname === "/rest/v1/rpc/increment_insight_rate") return Response.json(true);
      if (url.pathname === "/rest/v1/acquisition_events" || url.pathname === "/rest/v1/feedback_posts") {
        return Response.json([]);
      }
      if (url.pathname === "/rest/v1/feedback_items") {
        if (init?.method === "POST") {
          notes.push({ ...JSON.parse(String(init.body)), id: notes.length + 1, created_at: date });
          return new Response(null, { status: 201 });
        }
        return Response.json(notes.filter((row) =>
          (!url.searchParams.has("id") || url.searchParams.get("id") === `eq.${row.id}`) &&
          (!url.searchParams.has("user_id") || url.searchParams.get("user_id") === `eq.${row.user_id}`) &&
          (!url.searchParams.has("is_anonymous") || url.searchParams.get("is_anonymous") === `eq.${row.is_anonymous}`)
        ));
      }
      if (url.pathname === "/rest/v1/direct_messages") {
        if (init?.method === "POST") {
          const inserted = { ...JSON.parse(String(init.body)), id: messages.length + 1, created_at: "2026-12-05T10:01:00Z" };
          messages.push(inserted);
          return Response.json(inserted, { status: 201 });
        }
        const ids = url.searchParams.get("app_user_id");
        if (!ids) return Response.json(messages);
        assert(ids.startsWith("in.("), "inbox must query verified conversation keys");
        return Response.json(messages.filter((message) => ids.slice(4, -1).split(",").includes(String(message.app_user_id))));
      }
      throw new Error(`Unexpected upstream path ${url.pathname}`);
    }) as typeof fetch;

    const negative = await submit(request("POST", { enjoyed: false, category: "content", message: "" }, learner));
    assert(negative.ok, "category-only negative feedback should be accepted");
    assert((await negative.json()).can_reply, "verified learner should be replyable");
    assert(notes[0]?.app_user_id === `u:${learner}`, "client header must not choose the reply address");

    const anonymous = await submit(request("POST", {
      enjoyed: false, category: "cancel_price", anonymous: true, allow_reply: true,
    }, learner));
    assert(anonymous.ok && (await anonymous.json()).can_reply, "anonymous feedback should accept a private reply");
    assert(notes[1]?.app_user_id === "anonymous" && notes[1].enjoyed === null, "trial feedback must stay anonymous and separate from sentiment");

    await submit(request("POST", { enjoyed: false, category: "learning", anonymous: true }, learner));
    const blocked = await insights(request("POST", { feedback_id: 3, message: "Could you tell us more?" }, undefined, true));
    assert(blocked.status === 422, "an earlier anonymous note with no delivery address cannot receive a reply");

    const reply = await insights(request("POST", { feedback_id: 1, message: "What sort of lessons did you want?" }, undefined, true));
    assert(reply.ok, "operator should be able to reply from the feedback item");
    const anonymousReply = await insights(request("POST", {
      app_user_id: "feedback:2", message: "What price would have felt reasonable?",
    }, undefined, true));
    assert(anonymousReply.ok, "operator can reply using just the anonymous conversation key");
    assert(messages[1]?.app_user_id === "feedback:2", "anonymous replies must stay outside the regular inbox thread");

    const dashboard = await (await insights(request("GET", undefined, undefined, true))).json();
    const anonymousRow = dashboard.feedback.items.find((item: { id: number }) => item.id === 2);
    assert(anonymousRow.app_user_id === "feedback:2" && !JSON.stringify(anonymousRow).includes(learner),
      "operator must not receive the anonymous learner's address");

    assert((await inbox(request("GET"))).status === 401, "a legacy header alone must not authorize inbox access");
    const other = await (await inbox(request("GET", undefined, otherLearner))).json();
    assert(other.messages.length === 0, "another learner using the same header must see no messages");
    const wrongLearner = await inbox(request("POST", { feedback_id: 2, body: "unrelated message" }, otherLearner));
    assert(wrongLearner.status === 404, "another learner cannot post to the anonymous conversation");
    const followUp = await inbox(request("POST", { feedback_id: 2, body: "A monthly option would help." }, learner));
    assert(followUp.ok && (await followUp.json()).message.feedback_id === 2, "anonymous follow-up should stay in the same conversation");
    const recipient = await (await inbox(request("GET", undefined, learner))).json();
    assert(recipient.messages.length === 5, "the owner should see both notes, both replies, and the follow-up");
    assert(recipient.messages.some((item: { body: string }) => item.body === "[content]"), "category-only feedback should appear in the inbox");
    assert(recipient.messages.filter((item: { feedback_id: number }) => item.feedback_id === 2).length === 3,
      "the anonymous note, reply, and follow-up share one conversation");
  } finally {
    globalThis.fetch = originalFetch;
    for (const [key, value] of previous) {
      if (value === undefined) Deno.env.delete(key);
      else Deno.env.set(key, value);
    }
  }
});
