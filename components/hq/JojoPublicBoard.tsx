"use client";

import { useEffect, useState, type FormEvent } from "react";

const categories = ["Bug", "Feature", "General"] as const;
const control = "w-full rounded-xl border border-white/15 bg-[#18151a] px-3 py-2 text-sm text-white focus-visible:outline-2 focus-visible:outline-orange-300";
const primary = "rounded-xl bg-[#ffb870] px-4 py-2 text-sm font-semibold text-[#23150a] hover:bg-[#ffd1a3] disabled:opacity-45";
const secondary = "rounded-xl border border-white/15 px-3 py-2 text-sm hover:bg-white/10 disabled:opacity-45";

type Post = {
  id: number;
  title: string;
  body: string;
  category: string;
  status: string;
  vote_count: number;
  comment_count: number;
  voted: boolean;
  from_jojo?: boolean;
};

type Comment = { id: number; body: string; from_jojo?: boolean };
type BoardPage = { posts: Post[]; has_more: boolean; next_offset: number };

async function board<T>(params?: URLSearchParams, action?: object, signal?: AbortSignal): Promise<T> {
  const path = "/hq/jojo-insights/api/board" + (params ? "?" + params : "");
  const response = await fetch(path, {
    signal,
    cache: "no-store",
    ...(action && {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(action),
    }),
  });
  const data = await response.json();
  if (!response.ok) throw new Error(data.error || "Couldn’t connect to the public board.");
  return data as T;
}

const message = (err: unknown) => err instanceof Error ? err.message : "Something went wrong.";
const status = (value: string) => value.replaceAll("_", " ");
const newPost = { title: "", body: "", category: "feature" };

export function JojoPublicBoard() {
  const [page, setPage] = useState<BoardPage | null>(null);
  const [query, setQuery] = useState("");
  const [sort, setSort] = useState("top");
  const [category, setCategory] = useState("all");
  const [revision, setRevision] = useState(0);
  const [selected, setSelected] = useState<number | null>(null);
  const [compose, setCompose] = useState(false);
  const [draft, setDraft] = useState(newPost);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const [loading, setLoading] = useState(true);
  const [notice, setNotice] = useState("");

  useEffect(() => {
    const controller = new AbortController();
    setLoading(true);
    setError("");
    const timer = setTimeout(() => {
      const params = new URLSearchParams({ q: query.trim(), sort, offset: "0" });
      void board<BoardPage>(params, undefined, controller.signal)
        .then((result) => { if (!controller.signal.aborted) setPage(result); })
        .catch((err) => {
          if (!controller.signal.aborted) {
            setPage(null);
            setError(message(err));
          }
        })
        .finally(() => { if (!controller.signal.aborted) setLoading(false); });
    }, query ? 260 : 0);
    return () => {
      clearTimeout(timer);
      controller.abort();
    };
  }, [query, sort, revision]);

  async function more() {
    if (!page) return;
    setBusy(true);
    setError("");
    try {
      const result = await board<BoardPage>(new URLSearchParams({
        q: query.trim(), sort, offset: String(page.next_offset),
      }));
      const ids = new Set(page.posts.map((post) => post.id));
      setPage({ ...result, posts: [...page.posts, ...result.posts.filter((post) => !ids.has(post.id))] });
    } catch (err) {
      setError(message(err));
    } finally {
      setBusy(false);
    }
  }

  function patchPost(id: number, patch: Partial<Post>) {
    setPage((current) => current && {
      ...current,
      posts: current.posts.map((post) => post.id === id ? { ...post, ...patch } : post),
    });
  }

  async function vote(post: Post) {
    setBusy(true);
    setError("");
    try {
      const counts = await board<Pick<Post, "vote_count" | "voted">>(undefined, { action: "vote", id: post.id });
      patchPost(post.id, counts);
    } catch (err) {
      setError(message(err));
    } finally {
      setBusy(false);
    }
  }

  async function publish(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setBusy(true);
    setError("");
    setNotice("");
    try {
      const { post } = await board<{ post: Post }>(undefined, { action: "create", ...draft });
      setDraft(newPost);
      setCompose(false);
      setQuery("");
      setCategory("all");
      setSort("newest");
      setSelected(post.id);
      setNotice("Published to the Jojo app.");
      setRevision((value) => value + 1);
    } catch (err) {
      setError(message(err));
    } finally {
      setBusy(false);
    }
  }

  const posts = (page?.posts ?? []).filter((post) => category === "all" || post.category === category);
  return (
    <section aria-label="Jojo public feedback board" className="rounded-3xl border border-[#ffb870]/20 bg-[#20191d] p-4 text-white sm:p-6">
      <header className="flex flex-wrap items-start justify-between gap-4 border-b border-[#ffb870]/15 pb-4">
        <div>
          <h2 className="text-xl font-semibold">Jojo Feedback Board</h2>
          <p className="mt-1 text-sm text-orange-50/70">Posts and replies here are visible to learners in the app.</p>
        </div>
        <button className={primary} onClick={() => setCompose(!compose)} aria-expanded={compose} disabled={busy}>
          {compose ? "Close composer" : "New public post"}
        </button>
      </header>
      {notice && <p className="mt-3 text-sm text-orange-200" role="status">{notice}</p>}
      {compose && (
        <form onSubmit={publish} className="mt-4 grid gap-3 rounded-2xl border border-[#ffb870]/20 p-4">
          <h3 className="font-semibold">Post as Jojo</h3>
          <label className="grid gap-1 text-sm">Category
            <select className={control} value={draft.category} onChange={(e) => setDraft({ ...draft, category: e.target.value })}>
              {categories.map((label) => <option key={label} value={label.toLowerCase()}>{label}</option>)}
            </select>
          </label>
          <label className="grid gap-1 text-sm">Title
            <input className={control} required maxLength={80} value={draft.title} onChange={(e) => setDraft({ ...draft, title: e.target.value })} />
          </label>
          <label className="grid gap-1 text-sm">Feedback
            <textarea className={control} required maxLength={1000} rows={4} value={draft.body} onChange={(e) => setDraft({ ...draft, body: e.target.value })} />
          </label>
          <button className={primary + " justify-self-start"} disabled={busy || !draft.title.trim() || !draft.body.trim()}>Publish to the app</button>
        </form>
      )}
      <div className="mt-4 flex flex-wrap items-center gap-2">
        <input className={control + " flex-1 min-w-40"} type="search" aria-label="Search public posts" placeholder="Search public posts" value={query} onChange={(e) => setQuery(e.target.value)} disabled={busy} />
        <select aria-label="Sort public posts" className={control + " max-w-32"} value={sort} onChange={(e) => setSort(e.target.value)} disabled={busy}>
          <option value="top">Top voted</option><option value="newest">Newest</option><option value="trending">Trending</option>
        </select>
        <button className={secondary} onClick={() => setRevision((value) => value + 1)} disabled={busy || loading}>Refresh board</button>
      </div>
      <div className="my-4 flex flex-wrap gap-2" role="group" aria-label="Category">
        {["All", ...categories].map((label) => (
          <button key={label} aria-pressed={category === label.toLowerCase()} onClick={() => setCategory(label.toLowerCase())}
            className={secondary + " aria-pressed:border-orange-300 aria-pressed:text-orange-200"}>{label}</button>
        ))}
      </div>
      {error && <p role="alert" className="mb-3 text-sm text-rose-200">{error}</p>}
      <div className="grid items-start gap-4 xl:grid-cols-2">
        <div className="grid gap-2">
          {loading ? <p role="status" className="text-sm text-white/65">Loading board…</p> : (
            <>
              {page && posts.length === 0 && <p className="py-3 text-sm text-white/65">No matching posts on the loaded pages.</p>}
              {posts.map((post) => (
                <article key={post.id} className="flex gap-3 rounded-2xl border border-white/10 bg-black/15 p-3">
                  <button className={secondary + " min-w-14 self-start aria-pressed:border-orange-300 aria-pressed:text-orange-200"}
                    aria-label={(post.voted ? "Remove upvote for " : "Upvote ") + post.title}
                    aria-pressed={post.voted} disabled={busy} onClick={() => void vote(post)}>
                    <span aria-hidden="true" className="block">↑</span>{post.vote_count}
                  </button>
                  <button className="min-w-0 flex-1 rounded-lg text-left hover:text-orange-100" aria-expanded={selected === post.id}
                    onClick={() => setSelected(selected === post.id ? null : post.id)}>
                    <span className="flex flex-wrap gap-x-2 text-xs capitalize text-orange-200">
                      <span>{post.category}</span><span>{status(post.status)}</span>{post.from_jojo && <strong>Jojo team</strong>}
                    </span>
                    <span className="mt-1 block break-words font-semibold">{post.title}</span>
                    <span className="mt-0.5 line-clamp-2 break-words text-sm text-white/65">{post.body}</span>
                    <span className="mt-1 block text-xs text-white/65">{post.comment_count} {post.comment_count === 1 ? "comment" : "comments"}</span>
                  </button>
                </article>
              ))}
              {page?.has_more && <button className={secondary} onClick={() => void more()} disabled={busy}>Load more posts</button>}
            </>
          )}
        </div>
        {selected !== null && (
          <Discussion key={selected} id={selected} onClose={() => setSelected(null)}
            onComment={(count) => patchPost(selected, { comment_count: count })} />
        )}
      </div>
    </section>
  );
}

function Discussion({ id, onClose, onComment }: { id: number; onClose: () => void; onComment: (count: number) => void }) {
  const [thread, setThread] = useState<{ post: Post; comments: Comment[] } | null>(null);
  const [reply, setReply] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  useEffect(() => {
    const controller = new AbortController();
    void board<{ post: Post; comments: Comment[] }>(
      new URLSearchParams({ id: String(id) }), undefined, controller.signal,
    ).then(setThread).catch((err) => {
      if (!controller.signal.aborted) setError(message(err));
    });
    return () => controller.abort();
  }, [id]);

  async function respond(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setBusy(true);
    setError("");
    try {
      const result = await board<{ comment: Comment; comment_count: number }>(
        undefined, { action: "comment", id, body: reply },
      );
      setThread((current) => current && { ...current, comments: [...current.comments, result.comment] });
      onComment(result.comment_count);
      setReply("");
    } catch (err) {
      setError(message(err));
    } finally {
      setBusy(false);
    }
  }

  return (
    <section aria-label="Public discussion" className="rounded-2xl border border-[#ffb870]/20 bg-[#18151a] p-4">
      <div className="mb-3 flex items-start justify-between gap-3">
        <h3 className="min-w-0 break-words text-lg font-semibold">{thread?.post.title ?? "Discussion"}</h3>
        <button className={secondary} onClick={onClose}>Close</button>
      </div>
      {error && <p role="alert" className="mb-3 text-sm text-rose-200">{error}</p>}
      {!thread && !error && <p role="status" className="text-sm text-white/65">Loading discussion…</p>}
      {thread && (
        <>
          <p className="whitespace-pre-wrap break-words text-sm text-white/80">{thread.post.body}</p>
          <div className="my-4 grid gap-2">
            {thread.comments.length === 0 && <p className="text-sm text-white/60">No comments yet.</p>}
            {thread.comments.map((comment) => (
              <div key={comment.id} className="rounded-xl border border-white/10 p-3">
                <span className="text-xs font-semibold text-orange-200">{comment.from_jojo ? "Jojo team" : "Learner"}</span>
                <p className="mt-1 whitespace-pre-wrap break-words text-sm">{comment.body}</p>
              </div>
            ))}
          </div>
          <form onSubmit={respond} className="grid gap-2">
            <label className="grid gap-1 text-sm">Public reply as Jojo
              <textarea className={control} maxLength={500} rows={3} value={reply} onChange={(e) => setReply(e.target.value)} />
            </label>
            <button className={primary + " justify-self-start"} disabled={busy || !reply.trim()}>Post public reply</button>
          </form>
        </>
      )}
    </section>
  );
}
