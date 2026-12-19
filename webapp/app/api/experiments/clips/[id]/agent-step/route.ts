import { NextResponse } from "next/server";
import type { NextRequest } from "next/server";
import { commitAgentStep } from "@/lib/experiments/clips/agent-commit";
import { clipErrorResponse } from "@/lib/experiments/clips/route-helpers";
import { isValidClipId } from "@/lib/experiments/clips/store";

/**
 * A coding agent's answer to one step's packet (GET /api/experiments/clip-agent/packets).
 * Body: { step, agent, agentModel, promptVersion, inputHash?, overwrite?, output }.
 * 200 saved (or shadowed; tokenize may list lines to `retry`), 422 fix and
 * resubmit (`errors`, `retry`), 409 move on (`reason`: stale, done, manual,
 * not-ready, server-step, prompt-version, conflict).
 */
export async function POST(
  request: NextRequest,
  ctx: RouteContext<"/api/experiments/clips/[id]/agent-step">
) {
  try {
    const { id } = await ctx.params;
    if (!isValidClipId(id)) return NextResponse.json({ error: "Invalid clip id" }, { status: 400 });
    const body = await request.json().catch(() => null);
    const result = await commitAgentStep(id, body);
    return NextResponse.json(result.body, { status: result.status });
  } catch (error) {
    return clipErrorResponse(error);
  }
}
