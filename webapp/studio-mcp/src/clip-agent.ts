// Clip steps done by the calling agent itself instead of Gemini: tokenize,
// translate, level, tag and feed. Wraps GET /api/experiments/clip-agent/packets
// and POST /api/experiments/clips/<id>/agent-step
// (docs/clip-agent-processing-plan.md, Phase 3).
//
// The packets are kept here between calls, so the agent only answers the
// prompt: this module adds the prompt version, the input hash and, for
// tokenize, the clip line number and text hash of each batch input.
import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { z } from "zod";
import { StudioApiError, studioFetch } from "./client.ts";

const STEPS = ["tokenize", "translate", "level", "tag", "feed"] as const;
type Step = (typeof STEPS)[number];
const CLIP_ID = /^[a-z0-9-]+$/;

type TokenizePacket = {
  step: "tokenize";
  promptVersion: string;
  prompt: string;
  lines: Array<{ input: number; line: number; text: string; textHash: string }>;
};
type WholeClipPacket = { step: Exclude<Step, "tokenize">; promptVersion: string; inputHash: string; prompt: string };
type Packet = TokenizePacket | WholeClipPacket;
type PacketsResponse = {
  promptVersions: Record<Step, string>;
  writeSteps: Step[];
  clips: Array<{ clipId: string; title: string | null; steps: Packet[]; serverSteps: Step[] }>;
};

/** Packets handed out in this MCP process, by `<clipId>/<step>`. */
const packets = new Map<string, Packet>();
const key = (clipId: string, step: Step) => `${clipId}/${step}`;

const rawToken = z.object({ text: z.string(), reading: z.string().optional() }).passthrough();
const lineAnswerSchema = z.object({
  line: z.number().int().min(0).describe("The clip line number from the retry (not a batch input number)."),
  tokens: z.array(rawToken).optional().describe("Answer to the line's retryPrompt."),
  chunks: z
    .array(z.object({ tokens: z.array(rawToken) }))
    .optional()
    .describe("Answers to the line's chunk prompts, in order."),
  giveUp: z.boolean().optional().describe("Stop: the server gives the line a plain word split."),
});
type LineAnswer = z.infer<typeof lineAnswerSchema>;

function slugify(value: string | undefined, fallback: string): string {
  const s = (value ?? "").trim().toLowerCase().replace(/[^a-z0-9._-]+/g, "-").replace(/^[^a-z0-9]+/, "").slice(0, 48);
  return s || fallback;
}

/**
 * Turns the agent's answers into the server's tokenize output: batch answers
 * `{lines:[{line:<input number>, tokens}]}` are mapped to clip lines, and
 * per-line retry answers are passed through; both get the line's text hash.
 */
export function tokenizeOutput(
  packet: TokenizePacket,
  answer: unknown,
  lineAnswers: LineAnswer[] | undefined
): { lines: Array<Record<string, unknown>> } {
  const byLine = new Map(packet.lines.map((l) => [l.line, l]));
  const byInput = new Map(packet.lines.map((l) => [l.input, l]));
  const out = new Map<number, Record<string, unknown>>();
  if (answer !== undefined) {
    const items = (answer as { lines?: unknown })?.lines;
    if (!Array.isArray(items)) throw new Error('The tokenize answer must be {"lines": [{"line": <input number>, "tokens": [...]}]}.');
    for (const item of items as Array<{ line?: unknown; tokens?: unknown }>) {
      const meta = typeof item?.line === "number" ? byInput.get(item.line) : undefined;
      if (!meta) throw new Error(`Batch answer has input ${String(item?.line)}, which the prompt didn't ask for.`);
      out.set(meta.line, { line: meta.line, textHash: meta.textHash, tokens: item.tokens });
    }
  }
  for (const a of lineAnswers ?? []) {
    const meta = byLine.get(a.line);
    if (!meta) throw new Error(`Line ${a.line} wasn't in this clip's tokenize packet.`);
    out.set(a.line, { ...a, textHash: meta.textHash });
  }
  if (out.size === 0) throw new Error("Give answer (the batch answer) or lineAnswers (answers to retries).");
  return { lines: [...out.values()] };
}

function hint(step: Step, status: number, body: Record<string, unknown>): string {
  if (status === 409) {
    return body.reason === "done"
      ? "Already done: move on (pass overwrite only if asked to redo it)."
      : "Skip this step for this clip and move on; don't edit the clip to get around it.";
  }
  if (status === 422) {
    return step === "tokenize"
      ? "Answer each retry's retryPrompt (or, if it gives chunks, each chunk prompt) and call submit_clip_step again with lineAnswers; giveUp: true if a line keeps failing."
      : step === "translate"
        ? "Answer the retryPrompt, then resubmit the WHOLE answer with those lines added."
        : "Fix the answer to match the prompt's JSON shape and resubmit.";
  }
  const parts: string[] = [];
  if (body.mode === "shadow") parts.push("Shadow mode: checked and kept aside; the clip itself is unchanged.");
  if (Array.isArray(body.retry) && body.retry.length) {
    parts.push("Some lines were not saved: answer their retry prompts and resubmit with lineAnswers (giveUp: true if one keeps failing).");
    return parts.join(" ");
  }
  const missing = Array.isArray(body.missingSteps) ? (body.missingSteps as string[]) : [];
  if (missing.includes("align")) {
    parts.push('Next: run_clip_steps with mode "steps", steps ["align"] (server-side, no model), then get_clip_packets for this clip.');
  } else if (Array.isArray(body.agentSteps) && body.agentSteps.length) {
    parts.push(`Next for this clip: ${(body.agentSteps as string[]).join(", ")} (get_clip_packets).`);
  }
  return parts.join(" ") || "Done.";
}

function text(data: unknown, isError = false) {
  return { ...(isError ? { isError: true } : {}), content: [{ type: "text" as const, text: JSON.stringify(data, null, 2) }] };
}

export function registerClipAgentTools(server: McpServer) {
  server.registerTool(
    "get_clip_packets",
    {
      title: "Get clip work for you to do",
      description: [
        "Clip pipeline steps YOU do instead of Gemini: tokenize, translate, level, tag, feed. Returns clips with one prompt per step. Answer each prompt yourself with JSON only, exactly in the shape the prompt ends with, and send it with submit_clip_step. Never change a prompt or guess at missing context.",
        "Order on a clip: tokenize and translate, then align (server, via run_clip_steps mode \"steps\" steps [\"align\"]), then level and tag, then feed. A clip only offers the steps it's ready for. serverSteps: [\"feed\"] means run run_clip_steps steps [\"feed\"] instead (no model call; the clip fails the measured rules).",
        "Don't use run_clip_steps mode \"missing\" for these clips: it would do the agent steps with Gemini.",
        "writeSteps lists the steps saved to clips; the rest run in shadow mode (checked, kept aside, clip unchanged, so the same clip is offered again).",
      ].join("\n"),
      inputSchema: {
        count: z.number().int().min(1).max(20).default(3).describe("How many clips."),
        steps: z.array(z.enum(STEPS)).optional().describe("Only these steps (default: all)."),
        clipId: z.string().regex(CLIP_ID).optional().describe("Just this clip."),
      },
    },
    async ({ count, steps, clipId }) => {
      try {
        const params = new URLSearchParams({ count: String(count) });
        if (steps?.length) params.set("steps", steps.join(","));
        if (clipId) params.set("clip", clipId);
        const res = await studioFetch<PacketsResponse>(`/api/experiments/clip-agent/packets?${params}`, {
          timeoutMs: 60_000,
        });
        for (const clip of res.clips) for (const p of clip.steps) packets.set(key(clip.clipId, p.step), p);
        return text({
          writeSteps: res.writeSteps,
          clips: res.clips.map((c) => ({
            clipId: c.clipId,
            title: c.title,
            serverSteps: c.serverSteps,
            steps: c.steps.map((p) => ({ step: p.step, prompt: p.prompt })),
          })),
        });
      } catch (error) {
        return text({ error: error instanceof Error ? error.message : String(error) }, true);
      }
    }
  );

  server.registerTool(
    "submit_clip_step",
    {
      title: "Send your answer for a clip step",
      description: [
        "Send your answer to a prompt from get_clip_packets (call that first, in this session). The server checks it against the clip as it is now and saves it, or keeps it aside in shadow mode.",
        "answer: the JSON the prompt asked for, as an object. For tokenize that's the batch answer {\"lines\": [{\"line\": <input number>, \"tokens\": [...]}]}.",
        "lineAnswers (tokenize only): answers to retries a previous call returned, by clip line: {line, tokens} for a retryPrompt, {line, chunks: [{tokens}, ...]} for chunk prompts, or {line, giveUp: true}.",
        "Read `next` in the result: 409 means skip and move on; 422 means fix only what it lists and resubmit.",
      ].join("\n"),
      inputSchema: {
        clipId: z.string().regex(CLIP_ID),
        step: z.enum(STEPS),
        answer: z.unknown().optional().describe("Your JSON answer to the step's prompt."),
        lineAnswers: z.array(lineAnswerSchema).optional(),
        model: z.string().optional().describe("Your model name, e.g. claude-opus-5-5 (recorded as the source)."),
        overwrite: z.boolean().optional().describe("Redo a step already done. Only when asked."),
      },
    },
    async ({ clipId, step, answer, lineAnswers, model, overwrite }) => {
      const packet = packets.get(key(clipId, step));
      if (!packet) {
        return text({ error: `No ${step} packet for ${clipId} in this session: call get_clip_packets with clipId first.` }, true);
      }
      try {
        const parsedAnswer = typeof answer === "string" ? JSON.parse(answer) : answer;
        const output =
          packet.step === "tokenize" ? tokenizeOutput(packet, parsedAnswer, lineAnswers) : parsedAnswer;
        if (packet.step !== "tokenize" && output === undefined) throw new Error("Give answer.");
        const client = server.server.getClientVersion()?.name;
        const body = {
          step,
          agent: slugify(process.env.CLIP_AGENT_NAME ?? client, "mcp-agent"),
          agentModel: slugify(model ?? process.env.CLIP_AGENT_MODEL, "unknown"),
          promptVersion: packet.promptVersion,
          ...(packet.step === "tokenize" ? {} : { inputHash: packet.inputHash }),
          ...(overwrite ? { overwrite: true } : {}),
          output,
        };
        const res = await studioFetch<Record<string, unknown>>(
          `/api/experiments/clips/${encodeURIComponent(clipId)}/agent-step`,
          { method: "POST", body: JSON.stringify(body), timeoutMs: 60_000 }
        );
        // A saved whole-clip answer changes the clip, so its packet is spent;
        // tokenize keeps its packet while lines still need retries.
        const retrying = Array.isArray(res.retry) && res.retry.length > 0;
        if (res.mode === "written" && !retrying) packets.delete(key(clipId, step));
        return text({ status: 200, ...res, next: hint(step, 200, res) });
      } catch (error) {
        if (error instanceof StudioApiError && (error.status === 409 || error.status === 422)) {
          const body = (error.body && typeof error.body === "object" ? error.body : {}) as Record<string, unknown>;
          if (error.status === 409) packets.delete(key(clipId, step));
          return text({ status: error.status, ...body, next: hint(step, error.status, body) }, true);
        }
        return text({ error: error instanceof Error ? error.message : String(error) }, true);
      }
    }
  );
}
