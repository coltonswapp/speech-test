import { NextResponse } from "next/server";
import type { NextRequest } from "next/server";
import { findAgentPackets } from "@/lib/experiments/clips/agent-commit";
import { AGENT_STEPS, type AgentStep } from "@/lib/experiments/clips/agent-steps";
import { clipErrorResponse } from "@/lib/experiments/clips/route-helpers";
import { isValidClipId } from "@/lib/experiments/clips/store";

export const maxDuration = 60;

/**
 * Work for a coding agent: clips with agent steps to do, each with the exact
 * prompts and what to send back (docs/clip-agent-processing-plan.md).
 *   ?count=5            how many clips (1–20)
 *   ?steps=tokenize,translate   only these steps (default: all)
 *   ?clip=<id>          just this clip
 * Answers go to POST /api/experiments/clips/<id>/agent-step.
 */
export async function GET(request: NextRequest) {
  try {
    const params = request.nextUrl.searchParams;
    const count = Math.min(20, Math.max(1, Number(params.get("count") ?? 5) || 5));
    const stepsParam = params.get("steps");
    const steps = stepsParam
      ? stepsParam.split(",").map((s) => s.trim()).filter(Boolean)
      : [...AGENT_STEPS];
    const unknown = steps.filter((s) => !(AGENT_STEPS as readonly string[]).includes(s));
    if (unknown.length > 0) {
      return NextResponse.json({ error: `Unknown steps: ${unknown.join(", ")}` }, { status: 400 });
    }
    const clipId = params.get("clip") ?? undefined;
    if (clipId !== undefined && !isValidClipId(clipId)) {
      return NextResponse.json({ error: "Invalid clip id" }, { status: 400 });
    }
    return NextResponse.json(await findAgentPackets({ count, steps: steps as AgentStep[], clipId }));
  } catch (error) {
    return clipErrorResponse(error);
  }
}
