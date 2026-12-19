import "server-only";
// Storage side of agent-done clip steps (agent-steps.ts holds the checks and
// field writes). Answers are saved with a conditional write, so an agent's
// commit and a Studio edit can't silently overwrite each other; steps not
// switched on in CLIP_AGENT_WRITE_STEPS go to a shadow file instead.
import { putObject } from "@/lib/storage/r2";
import {
  AGENT_PROMPT_VERSIONS,
  AGENT_STEPS,
  buildStepPacket,
  stepBlocked,
  type AgentStep,
  type StepPacket,
} from "@/lib/experiments/clips/agent-steps";
import { runAgentCommit, type AgentCommitResponse } from "@/lib/experiments/clips/agent-commit-core";
import {
  ClipDraftConflictError,
  listClipSummaries,
  readClipDraft,
  readClipDraftWithEtag,
  writeClipDraft,
} from "@/lib/experiments/clips/store";
import type { ClipDraft, ClipSummary } from "@/lib/experiments/clips/types";
import { withUsageRun } from "@/lib/experiments/clips/usage";

const SHADOW_ROOT = "experiments/clip-agent-shadow/";

/**
 * Steps whose agent answers are saved to clips. The rest are checked as
 * usual but written to a shadow file under experiments/clip-agent-shadow/.
 * CLIP_AGENT_WRITE_STEPS="translate,level,tag,feed" (or "all").
 */
export function agentWriteSteps(): Set<AgentStep> {
  const raw = process.env.CLIP_AGENT_WRITE_STEPS?.trim() ?? "";
  if (raw === "all") return new Set(AGENT_STEPS);
  return new Set(
    raw.split(",").map((s) => s.trim()).filter((s): s is AgentStep => (AGENT_STEPS as readonly string[]).includes(s))
  );
}

/** Checks an agent's answer against the clip as saved now and commits it (or shadows it). */
export function commitAgentStep(id: string, rawBody: unknown): Promise<AgentCommitResponse> {
  return runAgentCommit(id, rawBody, {
    writeSteps: agentWriteSteps(),
    read: readClipDraftWithEtag,
    write: async (draft, etag) => {
      try {
        return await writeClipDraft(draft, { ifMatch: etag });
      } catch (error) {
        if (error instanceof ClipDraftConflictError) return null;
        throw error;
      }
    },
    shadow: (key, value) =>
      putObject(`${SHADOW_ROOT}${key}`, Buffer.from(JSON.stringify(value, null, 2)), "application/json"),
    withUsage: (draft, run) => withUsageRun(draft, { ...run, calls: 0 }),
  });
}

export type ClipAgentPacket = {
  clipId: string;
  title: string | null;
  steps: StepPacket[];
  /** Steps to run with the existing server route instead (feed on a clip that fails the measured rules). */
  serverSteps: AgentStep[];
};

function packetFor(draft: ClipDraft, steps: AgentStep[]): ClipAgentPacket {
  const packets = steps.map((s) => buildStepPacket(draft, s)).filter((p): p is StepPacket => p !== null);
  const serverSteps = steps.filter(
    (s) => s === "feed" && !draft.feed?.auto && !draft.feed?.manual && stepBlocked(draft, s)?.reason === "server-step"
  );
  return { clipId: draft.id, title: draft.video?.title ?? null, steps: packets, serverSteps };
}

/** Might this clip have agent work? Cheap check on the list index before reading the draft. */
function mayNeedAgent(c: ClipSummary): boolean {
  if (c.deprecated || c.sentenceCount === 0) return false;
  if (!c.tokenized || !c.translated) return true;
  return c.aligned && (c.jlptLevel === null || c.tags === null || c.feed === "unchecked");
}

/**
 * Up to `count` clips with agent work in `steps`, each with its packets. With
 * `clipId`, just that clip. No lease is taken: two agents on the same clip
 * are caught when the second one submits.
 */
export async function findAgentPackets(options: {
  count: number;
  steps: AgentStep[];
  clipId?: string;
}): Promise<{ promptVersions: Record<AgentStep, string>; writeSteps: AgentStep[]; clips: ClipAgentPacket[] }> {
  const meta = { promptVersions: AGENT_PROMPT_VERSIONS, writeSteps: [...agentWriteSteps()] };
  if (options.clipId) {
    const draft = await readClipDraft(options.clipId);
    return { ...meta, clips: draft ? [packetFor(draft, options.steps)] : [] };
  }
  const candidates = (await listClipSummaries()).filter(mayNeedAgent);
  const clips: ClipAgentPacket[] = [];
  const maxReads = options.count * 5;
  for (let i = 0; i < candidates.length && i < maxReads && clips.length < options.count; i += 10) {
    const drafts = await Promise.all(candidates.slice(i, i + 10).map((c) => readClipDraft(c.id)));
    for (const draft of drafts) {
      if (!draft || clips.length >= options.count) continue;
      const packet = packetFor(draft, options.steps);
      if (packet.steps.length > 0 || packet.serverSteps.length > 0) clips.push(packet);
    }
  }
  return { ...meta, clips };
}
