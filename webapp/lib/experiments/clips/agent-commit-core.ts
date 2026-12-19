// The commit loop for an agent's answer, with storage passed in so it can be
// tested (agent-commit.ts wires in R2 and the clip store). Read the draft and
// its ETag, check and apply the answer, then save only if nobody saved the
// draft since; if someone did, check again against their version.
import { clipMissingSteps } from "@/lib/experiments/clips/checks";
import {
  agentModelLabel,
  agentStepsAvailable,
  agentSubmitSchema,
  applyAgentStep,
  type AgentStep,
} from "@/lib/experiments/clips/agent-steps";
import type { ClipDraft } from "@/lib/experiments/clips/types";

export const AGENT_WRITE_ATTEMPTS = 3;

export type AgentCommitResponse = { status: number; body: Record<string, unknown> };

export type AgentCommitIO = {
  /** Steps whose answers are saved to the clip; the rest are shadowed. */
  writeSteps: Set<AgentStep>;
  read: (id: string) => Promise<{ draft: ClipDraft; etag: string } | null>;
  /** Conditional save; null when the draft changed since `etag`. */
  write: (draft: ClipDraft, etag: string) => Promise<ClipDraft | null>;
  shadow: (key: string, value: unknown) => Promise<void>;
  withUsage: (draft: ClipDraft, run: { step: AgentStep; model: string; startedAt: number; lines: number }) => ClipDraft;
  now?: () => Date;
};

export async function runAgentCommit(id: string, rawBody: unknown, io: AgentCommitIO): Promise<AgentCommitResponse> {
  const parsed = agentSubmitSchema.safeParse(rawBody);
  if (!parsed.success) {
    return {
      status: 400,
      body: { error: parsed.error.issues.map((i) => `${i.path.join(".") || "body"}: ${i.message}`).join("; ") },
    };
  }
  const submit = parsed.data;
  const write = io.writeSteps.has(submit.step);
  const model = agentModelLabel(submit.agent, submit.agentModel);
  const now = io.now ?? (() => new Date());
  const startedAt = now().getTime();

  for (let attempt = 1; attempt <= AGENT_WRITE_ATTEMPTS; attempt++) {
    const loaded = await io.read(id);
    if (!loaded) return { status: 404, body: { error: "Not found" } };
    const at = now().toISOString();
    const result = applyAgentStep(loaded.draft, submit, at);
    if (result.kind === "conflict") return { status: 409, body: { reason: result.reason, error: result.message } };
    if (result.kind === "invalid") {
      return { status: 422, body: { errors: result.errors, ...(result.tokenize?.length ? { retry: result.tokenize } : {}) } };
    }
    const extras = {
      ...(result.retry?.length ? { retry: result.retry } : {}),
      ...(result.skipped?.length ? { skipped: result.skipped } : {}),
      ...(result.errors?.length ? { errors: result.errors } : {}),
    };
    if (!write) {
      await io.shadow(`${id}/${submit.step}-${at.replace(/[:.]/g, "-")}.json`, {
        clipId: id,
        step: submit.step,
        model,
        at,
        changes: result.changes,
      });
      return { status: 200, body: { ok: true, mode: "shadow", step: submit.step, model, ...extras } };
    }
    const saved = await io.write(
      io.withUsage(result.draft, { step: submit.step, model, startedAt, lines: result.lines }),
      loaded.etag
    );
    if (!saved) continue; // someone saved meanwhile: check again against their version
    return {
      status: 200,
      body: {
        ok: true,
        mode: "written",
        step: submit.step,
        model,
        ...extras,
        missingSteps: clipMissingSteps(saved),
        agentSteps: agentStepsAvailable(saved),
      },
    };
  }
  return { status: 409, body: { reason: "conflict", error: "The clip kept changing while saving; try again." } };
}
