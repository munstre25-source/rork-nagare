import { handler } from "./index.ts";

Deno.test("HQ and learners share the board, with server-verified Jojo attribution", async () => {
  const settings = {
    SUPABASE_URL: "https://board.test",
    SUPABASE_SERVICE_ROLE_KEY: "board-test-service",
    ADMIN_TOKEN: "board-test-admin",
  };
  const previous = Object.keys(settings).map((key) => [key, Deno.env.get(key)] as const);
  const originalFetch = globalThis.fetch;
  const posts: Record<string, unknown>[] = [];
  const comments: Record<string, unknown>[] = [];
  const votes = new Set<string>();
  const created_at = "2026-12-05T10:00:00Z";

  const request = (query: string, body?: object, token?: string, viewer = "learner") =>
    handler(new Request("https://edge.test/feedback-board?" + query, {
      method: body ? "POST" : "GET",
      headers: { "x-app-user-id": viewer, ...(token ? { "x-admin-token": token } : {}) },
      body: body ? JSON.stringify(body) : undefined,
    }));
  function assert(condition: unknown, problem: string): asserts condition {
    if (!condition) throw new Error(problem);
  }

  try {
    for (const [key, value] of Object.entries(settings)) Deno.env.set(key, value);
    globalThis.fetch = (async (input, init) => {
      const url = new URL(String(input));
      const payload = init?.body ? JSON.parse(String(init.body)) : {};
      switch (url.pathname.split("/").pop()) {
        case "increment_insight_rate": return Response.json(true);
        case "feedback_blocks": return Response.json([]);
        case "feedback_board_page":
          return Response.json(posts.map((post) => ({ ...post, app_user_id: undefined, voted: votes.has(payload.p_viewer) })));
        case "feedback_posts":
          if (init?.method === "POST") {
            const post = { ...payload, id: posts.length + 1, created_at, vote_count: 0, comment_count: 0 };
            posts.push(post);
            return Response.json(post, { status: 201 });
          }
          if (init?.method === "PATCH") {
            Object.assign(posts[0], payload);
            return new Response(null, { status: 204 });
          }
          return Response.json(posts);
        case "feedback_comments":
          if (init?.method === "HEAD") return new Response(null, { headers: { "content-range": "0-0/1" } });
          if (init?.method === "POST") {
            const comment = { ...payload, id: 1, created_at };
            comments.push(comment);
            return Response.json(comment, { status: 201 });
          }
          return Response.json(comments);
        case "feedback_votes": return Response.json([]);
        case "feedback_toggle_vote": {
          const voted = !votes.has(payload.p_voter);
          if (voted) votes.add(payload.p_voter);
          else votes.delete(payload.p_voter);
          posts[0].vote_count = votes.size;
          return Response.json([{ vote_count: votes.size, voted }]);
        }
        default: throw new Error("Unexpected board query: " + url.pathname);
      }
    }) as typeof fetch;
    const draft = { action: "create", category: "feature", title: "Listening practice", body: "What would make listening practice easier?" };
    assert((await request("", draft, "incorrect")).status === 401, "Reject invalid HQ credentials");
    assert((await request("", draft, undefined, "staff:jojo")).status === 400, "A learner cannot claim the Jojo identity");

    const publish = await request("", draft, settings.ADMIN_TOKEN);
    assert(publish.ok && (await publish.json()).post.from_jojo === true, "HQ can publish as Jojo");

    const list = await (await request("sort=top")).json();
    assert(list.posts[0].title === draft.title && list.posts[0].from_jojo, "The app reads the same post with attribution");
    assert(!("app_user_id" in list.posts[0]), "The public payload must not expose author identifiers");

    const vote = await (await request("", { action: "vote", id: 1 }, settings.ADMIN_TOKEN)).json();
    assert(vote.voted && vote.vote_count === 1, "HQ can vote on the shared post");
    const loader = await (await request("sort=top")).json();
    assert(loader.posts[0].vote_count === 1 && !loader.posts[0].voted, "Votes reach the app without marking the learner's own state");
    const unvote = await (await request("", { action: "vote", id: 1 }, settings.ADMIN_TOKEN)).json();
    assert(!unvote.voted && unvote.vote_count === 0, "HQ can undo its own vote");

    const reply = await request("", { action: "comment", id: 1, body: "Thanks for the ideas!" }, settings.ADMIN_TOKEN);
    assert(reply.ok && (await reply.json()).comment.from_jojo, "HQ can reply to the shared discussion");
    const thread = await (await request("id=1")).json();
    assert(thread.comments[0].from_jojo && thread.comments[0].body === "Thanks for the ideas!", "Learners can read the HQ reply");
    assert(!("app_user_id" in thread.comments[0]), "The reply must not expose author identifiers");
  } finally {
    globalThis.fetch = originalFetch;
    for (const [key, value] of previous) {
      if (value === undefined) Deno.env.delete(key);
      else Deno.env.set(key, value);
    }
  }
});
