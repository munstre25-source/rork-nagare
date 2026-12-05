import { NextResponse } from "next/server";
import { hasHQAccess, jojoInsightsConfig } from "@/lib/hq-access";

const actions = new Set(["create", "comment", "vote"]);

async function board(req: Request) {
  if (!(await hasHQAccess())) {
    return NextResponse.json({ error: "Unlock HQ to open the board." }, { status: 401 });
  }
  const cfg = jojoInsightsConfig();
  if (!cfg.configured) {
    return NextResponse.json({ error: "Jojo board is unavailable." }, { status: 503 });
  }

  const target = new URL(`${cfg.supabaseUrl}/functions/v1/feedback-board`);
  const incoming = new URL(req.url);
  for (const key of ["id", "sort", "q", "offset"]) {
    const value = incoming.searchParams.get(key);
    if (value !== null) target.searchParams.set(key, value);
  }

  let body: string | undefined;
  if (req.method === "POST") {
    if (req.headers.get("content-type")?.split(";")[0] !== "application/json") {
      return NextResponse.json({ error: "Expected a JSON request." }, { status: 415 });
    }
    const input = await req.json().catch(() => null);
    if (!input || !actions.has(input.action)) {
      return NextResponse.json({ error: "Invalid board action." }, { status: 400 });
    }
    body = JSON.stringify(input);
  }

  try {
    const upstream = await fetch(target, {
      method: req.method,
      body,
      headers: {
        "Content-Type": "application/json",
        apikey: cfg.anonKey,
        Authorization: `Bearer ${cfg.anonKey}`,
        "x-admin-token": cfg.adminToken,
      },
      cache: "no-store",
    });
    return new NextResponse(await upstream.text(), {
      status: upstream.status,
      headers: { "Cache-Control": "no-store", "Content-Type": "application/json" },
    });
  } catch {
    return NextResponse.json({ error: "Could not reach the public board." }, { status: 502 });
  }
}

export const dynamic = "force-dynamic";
export const GET = board;
export const POST = board;
