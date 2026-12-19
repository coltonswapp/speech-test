// Clip steps done by coding agents (Phase 3 of docs/clip-agent-processing-plan.md).
// The server hands an agent the exact prompt Gemini would get (a "packet"),
// then checks the agent's answer with the same checks as the Gemini step and
// applies the same field writes. Pure: the routes add storage, usage and
// conditional writes (agent-commit.ts).
import { createHash } from "node:crypto";
import {
  buildTokenizeBatchPrompt,
  buildTokenizePrompt,
  TOKENIZE_BATCH_PROMPT_VERSION,
  TOKENIZE_PROMPT_VERSION,
} from "@/lib/dialogue/tokenize-prompt";
import { tokensWithReadings, type RawToken } from "@/lib/dialogue/token-readings";
import {
  basicWordSplit,
  clauseChunks,
  JAPANESE_CHAR,
  noJapaneseLineMessage,
} from "@/lib/experiments/clips/fallback-tokens";
import { clipFeedRules } from "@/lib/experiments/clips/feed";
import {
  buildFeedPrompt,
  FEED_GEMINI_SCHEMA,
  FEED_PROMPT_VERSION,
  feedAnswerSchema,
} from "@/lib/experiments/clips/prompts/feed";
import {
  applyLevelPaceFloor,
  buildLevelPrompt,
  LEVEL_GEMINI_SCHEMA,
  LEVEL_PROMPT_VERSION,
  levelAnswerSchema,
} from "@/lib/experiments/clips/prompts/level";
import {
  buildTranslatePrompt,
  TRANSLATE_GEMINI_SCHEMA,
  TRANSLATE_PROMPT_VERSION,
  translateAnswerSchema,
  translationsByLine,
} from "@/lib/experiments/clips/prompts/translate";
import {
  buildClipTagPrompt,
  CLIP_TAG_PROMPT_VERSION,
  CLIP_TAGS_GEMINI_SCHEMA,
  clipSpeechPace,
  clipTagInput,
  parseClipTagAnswer,
} from "@/lib/experiments/clips/tags";
import {
  clipIsAligned,
  clipIsTokenized,
  clipIsTranslated,
  type ClipDraft,
  type ClipSentence,
} from "@/lib/experiments/clips/types";
import { z } from "zod";

export const AGENT_STEPS = ["tokenize", "translate", "level", "tag", "feed"] as const;
export type AgentStep = (typeof AGENT_STEPS)[number];

/** Sent with every packet and checked on submit: an answer to an old prompt is refused. */
export const AGENT_PROMPT_VERSIONS: Record<AgentStep, string> = {
  tokenize: `${TOKENIZE_PROMPT_VERSION}.${TOKENIZE_BATCH_PROMPT_VERSION}`,
  translate: String(TRANSLATE_PROMPT_VERSION),
  level: String(LEVEL_PROMPT_VERSION),
  tag: String(CLIP_TAG_PROMPT_VERSION),
  feed: String(FEED_PROMPT_VERSION),
};

/** What an agent's answers are labelled with, wherever a step stores its model. */
export function agentModelLabel(agent: string, agentModel: string): string {
  return `agent:${agent}/${agentModel}`;
}

export function shortHash(value: string): string {
  return createHash("sha256").update(value).digest("hex").slice(0, 16);
}

/**
 * Gemini gets each prompt plus a responseSchema, and some prompts rely on it:
 * the tag prompt never lists its vocabulary, the schema's enums do. An agent
 * gets the same schema as text after the prompt.
 */
export function withAnswerSchema(prompt: string, schema: object): string {
  return `${prompt}

Answer with JSON only, matching this JSON schema. Where it lists "enum" values, those are the only values allowed.
${JSON.stringify(schema, null, 2)}`;
}

const TOKENIZE_ANSWER_SCHEMA = {
  type: "object",
  properties: {
    lines: {
      type: "array",
      items: {
        type: "object",
        properties: {
          line: { type: "integer" },
          tokens: {
            type: "array",
            items: {
              type: "object",
              properties: { text: { type: "string" }, reading: { type: "string" } },
              required: ["text", "reading"],
            },
          },
        },
        required: ["line", "tokens"],
      },
    },
  },
  required: ["lines"],
} as const;

const SINGLE_TOKENIZE_SCHEMA = {
  type: "object",
  properties: { tokens: TOKENIZE_ANSWER_SCHEMA.properties.lines.items.properties.tokens },
  required: ["tokens"],
} as const;

// ── Readiness ───────────────────────────────────────────────────────────

/** Lines (0-based) that still need tokens, in order. */
function linesNeedingTokens(draft: ClipDraft): number[] {
  return draft.sentences.flatMap((s, i) => (s.tokens && s.tokens.length > 0 ? [] : [i]));
}

function stepDone(draft: ClipDraft, step: AgentStep): boolean {
  switch (step) {
    case "tokenize":
      return clipIsTokenized(draft);
    case "translate":
      return clipIsTranslated(draft);
    case "level":
      return Boolean(draft.difficulty);
    case "tag":
      return Boolean(draft.tags?.auto || draft.tags?.manual);
    case "feed":
      return Boolean(draft.feed?.auto || draft.feed?.manual);
  }
}

export type StepBlock = { reason: "not-ready" | "manual" | "server-step"; message: string };

/**
 * Why an agent can't do this step on this clip now (ignoring whether it is
 * already done), or null. Level, tag and feed wait for alignment and English,
 * as in the batch pipeline; feed waits for the level, which sets its threshold.
 */
export function stepBlocked(draft: ClipDraft, step: AgentStep): StepBlock | null {
  if (draft.deprecated) return { reason: "not-ready", message: "The clip is deprecated." };
  if (draft.sentences.length === 0) return { reason: "not-ready", message: "Transcribe the clip first." };
  if (step === "tokenize") {
    const latin = draft.sentences.findIndex((s) => !JAPANESE_CHAR.test(s.text));
    if (latin >= 0) {
      return { reason: "not-ready", message: noJapaneseLineMessage(latin, draft.sentences[latin]!.text) };
    }
    return null;
  }
  if (step === "translate") return null;
  if (!clipIsAligned(draft)) return { reason: "not-ready", message: "Align the clip first." };
  if (!clipIsTranslated(draft)) return { reason: "not-ready", message: "Translate the clip first." };
  if (step === "level") {
    return draft.difficulty?.source === "manual"
      ? { reason: "manual", message: "The level was set by hand." }
      : null;
  }
  if (step === "tag") return null;
  if (!draft.difficulty) return { reason: "not-ready", message: "Level the clip first (the feed rules depend on it)." };
  if (draft.feed?.manual) return { reason: "manual", message: "The feed decision was set by hand." };
  if (clipFeedRules(draft).some((r) => !r.ok)) {
    return {
      reason: "server-step",
      message: "The clip fails the measured feed rules, so no verdict is asked for: run POST /api/experiments/clips/<id>/feed, which records that without calling a model.",
    };
  }
  return null;
}

/** Steps an agent could do on this clip right now. */
export function agentStepsAvailable(draft: ClipDraft): AgentStep[] {
  return AGENT_STEPS.filter((step) => !stepDone(draft, step) && !stepBlocked(draft, step));
}

// ── Packets ─────────────────────────────────────────────────────────────

export type TokenizePacket = {
  step: "tokenize";
  promptVersion: string;
  /** All the lines below in one prompt; its answer numbers them by `input`. */
  prompt: string;
  lines: Array<{ input: number; line: number; text: string; textHash: string }>;
};

export type WholeClipPacket = {
  step: Exclude<AgentStep, "tokenize">;
  promptVersion: string;
  /** Hash of the prompt: an answer is refused if the clip changed since. */
  inputHash: string;
  prompt: string;
};

export type StepPacket = TokenizePacket | WholeClipPacket;

function wholeClipPrompt(draft: ClipDraft, step: Exclude<AgentStep, "tokenize">): string {
  const texts = draft.sentences.map((s) => s.text);
  switch (step) {
    case "translate":
      return withAnswerSchema(buildTranslatePrompt(texts, texts.map((_, i) => i)), TRANSLATE_GEMINI_SCHEMA);
    case "level": {
      const pace = clipIsAligned(draft) ? clipSpeechPace(draft.sentences) : null;
      return withAnswerSchema(buildLevelPrompt(texts, pace), LEVEL_GEMINI_SCHEMA);
    }
    case "tag":
      return withAnswerSchema(buildClipTagPrompt(clipTagInput(draft)), CLIP_TAGS_GEMINI_SCHEMA);
    case "feed":
      return withAnswerSchema(buildFeedPrompt(draft), FEED_GEMINI_SCHEMA);
  }
}

/** The packet for one step, or null if the agent can't do it now (or it is done). */
export function buildStepPacket(draft: ClipDraft, step: AgentStep): StepPacket | null {
  if (stepDone(draft, step) || stepBlocked(draft, step)) return null;
  if (step === "tokenize") {
    const lines = linesNeedingTokens(draft).map((line, input) => {
      const text = draft.sentences[line]!.text;
      return { input, line, text, textHash: shortHash(text) };
    });
    return {
      step,
      promptVersion: AGENT_PROMPT_VERSIONS.tokenize,
      prompt: withAnswerSchema(buildTokenizeBatchPrompt(lines.map((l) => l.text)), TOKENIZE_ANSWER_SCHEMA),
      lines,
    };
  }
  const prompt = wholeClipPrompt(draft, step);
  return { step, promptVersion: AGENT_PROMPT_VERSIONS[step], inputHash: shortHash(prompt), prompt };
}

// ── Submissions ─────────────────────────────────────────────────────────

const slug = z.string().trim().regex(/^[a-z0-9][a-z0-9._-]{0,47}$/i, "letters, digits, . _ - (up to 48)");

const rawTokenSchema = z.object({ text: z.string(), reading: z.string().optional() }).passthrough();

const tokenizeOutputSchema = z.object({
  lines: z
    .array(
      z.object({
        /** The clip's line number (0-based), not the input number in the batch prompt. */
        line: z.number().int().min(0),
        textHash: z.string(),
        tokens: z.array(rawTokenSchema).optional(),
        /** Answers to the chunk prompts a previous 422 gave for this line, in order. */
        chunks: z.array(z.object({ tokens: z.array(rawTokenSchema) })).optional(),
        /** Stop trying: the server gives the line the plain word split. */
        giveUp: z.boolean().optional(),
      })
    )
    .min(1),
});

export const agentSubmitSchema = z.object({
  step: z.enum(AGENT_STEPS),
  agent: slug,
  agentModel: slug,
  promptVersion: z.string(),
  /** Required for every step but tokenize, whose lines carry their own textHash. */
  inputHash: z.string().optional(),
  /** Redo a step that is already done (never one set by hand). */
  overwrite: z.boolean().optional(),
  output: z.unknown(),
});
export type AgentSubmit = z.infer<typeof agentSubmitSchema>;

export type TokenizeLineProblem = {
  line: number;
  message: string;
  /** Answer this as `tokens` for the line… */
  retryPrompt: string;
  /** …or these, in order, as `chunks`; or send `giveUp: true`. */
  chunks: Array<{ text: string; prompt: string }>;
};

export type ApplyResult =
  | { kind: "conflict"; reason: "stale" | "done" | "manual" | "not-ready" | "server-step" | "prompt-version"; message: string }
  | { kind: "invalid"; errors: Array<{ line?: number; message: string; retryPrompt?: string }>; tokenize?: TokenizeLineProblem[] }
  | {
      kind: "ok";
      draft: ClipDraft;
      /** The fields this step wrote, for shadow mode and the response. */
      changes: unknown;
      /** Lines the step covered, for the usage record. */
      lines: number;
      /** Tokenize only: lines still to redo (the rest were saved). */
      retry?: TokenizeLineProblem[];
      /** Tokenize only: lines skipped because they changed or were tokenized meanwhile. */
      skipped?: Array<{ line: number; reason: "stale" | "done" }>;
      /** Tokenize only: lines refused outright (no such line, wrong chunk count). */
      errors?: Array<{ line?: number; message: string }>;
    };

/** Clause chunks a line's retry may answer, as production splits them (punctuation-only chunks dropped). */
function answerableChunks(text: string): string[] {
  return clauseChunks(text).filter((c) => JAPANESE_CHAR.test(c) || /[0-9０-９A-Za-z]/.test(c));
}

function tokenizeProblem(line: number, text: string, message: string): TokenizeLineProblem {
  const chunks = answerableChunks(text);
  return {
    line,
    message,
    retryPrompt: withAnswerSchema(buildTokenizePrompt(text, true), SINGLE_TOKENIZE_SCHEMA),
    chunks:
      chunks.length < 2
        ? []
        : chunks.map((c) => ({ text: c, prompt: withAnswerSchema(buildTokenizePrompt(c, false), SINGLE_TOKENIZE_SCHEMA) })),
  };
}

type Tok = { text: string; reading?: string };
const asTok = (t: { text: string; reading?: string }): Tok => ({ text: t.text, ...(t.reading ? { reading: t.reading } : {}) });
const raw = (tokens: Array<{ text: string; reading?: string }>): RawToken[] =>
  tokens.map((t) => ({ text: t.text, ...(typeof t.reading === "string" ? { reading: t.reading } : {}) }));

/** Production's fallback without a model: the plain word split, by clause when the line has several. */
function plainSplit(text: string): Tok[] {
  const chunks = answerableChunks(text);
  if (chunks.length < 2) return basicWordSplit(text);
  return chunks.flatMap((c) => basicWordSplit(c));
}

// Tokenize keeps no model field on the draft; the usage record names the agent.
function applyTokenize(draft: ClipDraft, submit: AgentSubmit): ApplyResult {
  const parsed = tokenizeOutputSchema.safeParse(submit.output);
  if (!parsed.success) {
    return { kind: "invalid", errors: [{ message: `output: ${parsed.error.issues[0]?.message ?? "invalid"}` }] };
  }
  const blocked = stepBlocked(draft, "tokenize");
  if (blocked) return { kind: "conflict", reason: blocked.reason, message: blocked.message };

  const sentences: ClipSentence[] = [...draft.sentences];
  const errors: Array<{ line?: number; message: string }> = [];
  const retry: TokenizeLineProblem[] = [];
  const skipped: Array<{ line: number; reason: "stale" | "done" }> = [];
  const written: Array<{ line: number; tokens: Tok[]; basicSplit: boolean }> = [];
  const seen = new Set<number>();

  for (const item of parsed.data.lines) {
    const sentence = draft.sentences[item.line];
    if (!sentence || seen.has(item.line)) {
      errors.push({ line: item.line, message: sentence ? "Line answered twice." : "No such line." });
      continue;
    }
    seen.add(item.line);
    const text = sentence.text;
    if (shortHash(text) !== item.textHash) {
      skipped.push({ line: item.line, reason: "stale" });
      continue;
    }
    if (sentence.tokens && sentence.tokens.length > 0 && !submit.overwrite) {
      skipped.push({ line: item.line, reason: "done" });
      continue;
    }
    let tokens: Tok[] | null = null;
    let basicSplit = false;
    if (item.giveUp) {
      tokens = plainSplit(text);
      basicSplit = true;
    } else if (item.chunks) {
      const chunks = answerableChunks(text);
      if (chunks.length < 2 || chunks.length !== item.chunks.length) {
        errors.push({ line: item.line, message: `Expected ${chunks.length} chunk answers, got ${item.chunks.length}.` });
        continue;
      }
      tokens = [];
      chunks.forEach((chunk, i) => {
        const ok = tokensWithReadings(raw(item.chunks![i]!.tokens), chunk);
        if (ok) tokens!.push(...ok.map(asTok));
        else {
          tokens!.push(...basicWordSplit(chunk));
          basicSplit = true;
        }
      });
    } else if (item.tokens) {
      const ok = tokensWithReadings(raw(item.tokens), text);
      if (!ok) {
        retry.push(
          tokenizeProblem(item.line, text, "The tokens don't spell the line exactly, or a reading isn't kana.")
        );
        continue;
      }
      tokens = ok.map(asTok);
    } else {
      errors.push({ line: item.line, message: "Give tokens, chunks or giveUp." });
      continue;
    }
    if (tokens.length === 0) {
      errors.push({ line: item.line, message: `Could not segment “${text.slice(0, 24)}”.` });
      continue;
    }
    written.push({ line: item.line, tokens, basicSplit });
    sentences[item.line] = {
      ...sentence,
      tokens,
      score: undefined,
      flagsCleared: undefined,
      basicSplit: basicSplit ? true : undefined,
    };
  }

  if (written.length === 0) {
    if (retry.length > 0 || errors.length > 0) return { kind: "invalid", errors, tokenize: retry };
    const reason = skipped.some((s) => s.reason === "stale") ? "stale" : "done";
    return {
      kind: "conflict",
      reason,
      message: reason === "stale" ? "The lines changed since the packet; get a new one." : "Those lines are tokenized already.",
    };
  }
  return {
    kind: "ok",
    // Same as the Gemini step: new tokens have no timings, so the clip needs aligning again.
    draft: { ...draft, sentences, alignment: undefined },
    changes: { lines: written },
    lines: written.length,
    ...(retry.length > 0 ? { retry } : {}),
    ...(skipped.length > 0 ? { skipped } : {}),
    ...(errors.length > 0 ? { errors } : {}),
  };
}

function applyWholeClip(draft: ClipDraft, submit: AgentSubmit, model: string, at: string): ApplyResult {
  const step = submit.step as Exclude<AgentStep, "tokenize">;
  const texts = draft.sentences.map((s) => s.text);
  switch (step) {
    case "translate": {
      const parsed = translateAnswerSchema.safeParse(submit.output);
      if (!parsed.success) return { kind: "invalid", errors: [{ message: 'Expected {"translations": [{"line", "en"}]}.' }] };
      const byLine = translationsByLine(parsed.data);
      const missing = texts.map((_, i) => i).filter((i) => !byLine.has(i));
      if (missing.length > 0) {
        return {
          kind: "invalid",
          errors: [
            {
              message: `Missing English for line${missing.length === 1 ? "" : "s"} ${missing.join(", ")}. Answer the retry prompt and resubmit every line.`,
              retryPrompt: withAnswerSchema(buildTranslatePrompt(texts, missing), TRANSLATE_GEMINI_SCHEMA),
            },
          ],
        };
      }
      const en = texts.map((_, i) => byLine.get(i)!);
      return {
        kind: "ok",
        draft: {
          ...draft,
          sentences: draft.sentences.map((s, i) => ({ ...s, en: en[i] })),
          translation: { model, at },
        },
        changes: { en },
        lines: texts.length,
      };
    }
    case "level": {
      const parsed = levelAnswerSchema.safeParse(submit.output);
      if (!parsed.success) return { kind: "invalid", errors: [{ message: 'Expected {"jlptLevel": 1-5, "reason"}.' }] };
      const pace = clipSpeechPace(draft.sentences);
      const { jlptLevel, reason } = applyLevelPaceFloor(parsed.data, pace);
      const difficulty = { jlptLevel, source: "auto" as const, ...(reason ? { reason } : {}), model, at };
      return { kind: "ok", draft: { ...draft, difficulty }, changes: { difficulty }, lines: texts.length };
    }
    case "tag": {
      const parsed = parseClipTagAnswer(submit.output);
      if (!parsed) {
        return { kind: "invalid", errors: [{ message: "The tags don't match the schema's allowed values." }] };
      }
      const auto = {
        ...parsed.pick,
        ...(parsed.reason ? { reason: parsed.reason } : {}),
        ...(parsed.suggested.length ? { suggested: parsed.suggested } : {}),
        model,
        at,
      };
      return { kind: "ok", draft: { ...draft, tags: { ...draft.tags, auto } }, changes: { tags: auto }, lines: texts.length };
    }
    case "feed": {
      const parsed = feedAnswerSchema.safeParse(submit.output);
      if (!parsed.success) return { kind: "invalid", errors: [{ message: 'Expected {"suitable": boolean, "reason"}.' }] };
      const reason = parsed.data.reason.trim();
      const auto = { eligible: parsed.data.suitable, ...(reason ? { reason } : {}), model, at };
      return { kind: "ok", draft: { ...draft, feed: { ...draft.feed, auto } }, changes: { feed: auto }, lines: texts.length };
    }
  }
}

/**
 * Checks an agent's answer against the clip as it is now and, if it holds,
 * returns the draft with that step's fields written exactly as the Gemini
 * step writes them. `at` is the timestamp to record.
 */
export function applyAgentStep(draft: ClipDraft, submit: AgentSubmit, at: string): ApplyResult {
  if (submit.promptVersion !== AGENT_PROMPT_VERSIONS[submit.step]) {
    return {
      kind: "conflict",
      reason: "prompt-version",
      message: `The ${submit.step} prompt is now version ${AGENT_PROMPT_VERSIONS[submit.step]}; get a new packet.`,
    };
  }
  const model = agentModelLabel(submit.agent, submit.agentModel);
  if (submit.step === "tokenize") return applyTokenize(draft, submit);

  const blocked = stepBlocked(draft, submit.step);
  if (blocked) return { kind: "conflict", reason: blocked.reason, message: blocked.message };
  if (stepDone(draft, submit.step) && !submit.overwrite) {
    return { kind: "conflict", reason: "done", message: `${submit.step} is done already; send overwrite: true to redo it.` };
  }
  if (!submit.inputHash || submit.inputHash !== shortHash(wholeClipPrompt(draft, submit.step))) {
    return { kind: "conflict", reason: "stale", message: "The clip changed since the packet; get a new one." };
  }
  return applyWholeClip(draft, submit, model, at);
}
