// Offline evaluation of coding agents on clip steps (Phase 2 of
// docs/clip-agent-processing-plan.md). Builds the prompts an agent would get
// for an already processed clip, records what the clip holds today, and
// scores an agent's answers against it. Pure: used by the export and score
// scripts and their tests.
import {
  buildTokenizeBatchPrompt,
  buildTokenizePrompt,
  TOKENIZE_BATCH_PROMPT_VERSION,
  TOKENIZE_PROMPT_VERSION,
} from "@/lib/dialogue/tokenize-prompt";
import { tokensWithReadings, type RawToken } from "@/lib/dialogue/token-readings";
import { JAPANESE_CHAR } from "@/lib/experiments/clips/fallback-tokens";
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
  type ClipTagValues,
} from "@/lib/experiments/clips/tags";
import { clipIsAligned, type ClipDraft } from "@/lib/experiments/clips/types";

export const AGENT_EVAL_STEPS = ["tokenize", "translate", "level", "tag", "feed"] as const;
export type AgentEvalStep = (typeof AGENT_EVAL_STEPS)[number];

export const AGENT_EVAL_PROMPT_VERSIONS = {
  tokenize: TOKENIZE_PROMPT_VERSION,
  tokenizeBatch: TOKENIZE_BATCH_PROMPT_VERSION,
  translate: TRANSLATE_PROMPT_VERSION,
  level: LEVEL_PROMPT_VERSION,
  tag: CLIP_TAG_PROMPT_VERSION,
  feed: FEED_PROMPT_VERSION,
};

type Tok = { text: string; reading?: string };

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

/** What the agent is given for one clip. Holds nothing it is scored against. */
export type AgentPacket = {
  clipId: string;
  promptVersions: typeof AGENT_EVAL_PROMPT_VERSIONS;
  /** Characters per second of speech, as the Level step measures it. */
  pace: number | null;
  /** Lines (0-based) that tokenize can be asked about: they hold Japanese. */
  tokenizeLines: Array<{ line: number; text: string; prompt: string }>;
  /** Same lines in one request; `line` in the answer is the index into tokenizeLines. */
  tokenizeBatchPrompt: string | null;
  translatePrompt: string;
  levelPrompt: string;
  tagPrompt: string;
  /** Null when the clip fails the measured feed rules: no verdict is asked for. */
  feedPrompt: string | null;
};

/** What the clip holds today, to score against. Never shown to the agent. */
export type AgentExpected = {
  clipId: string;
  pace: number | null;
  lines: Array<{ text: string; tokens: Tok[] | null; basicSplit: boolean; en: string | null }>;
  level: { jlptLevel: number; source: "auto" | "manual"; model?: string } | null;
  tags: { auto: ClipTagValues | null; autoModel?: string; manual: ClipTagValues | null };
  feed: {
    rulesPass: boolean;
    auto: { eligible: boolean; model?: string } | null;
    manual: { eligible: boolean } | null;
  };
};

function tagValues(t: ClipTagValues | undefined): ClipTagValues | null {
  if (!t) return null;
  return {
    format: t.format,
    topics: [...t.topics],
    register: t.register,
    speakers: t.speakers,
    dialect: t.dialect,
    ...(t.series ? { series: t.series } : {}),
  };
}

/**
 * The prompts for one processed clip, built from what each step reads in
 * production. Tag and feed read the clip's stored English (production runs
 * them after translate), so each step is judged on its own.
 */
export function buildAgentPacket(draft: ClipDraft, options: { tokenize: boolean }): AgentPacket {
  const texts = draft.sentences.map((s) => s.text);
  const pace = clipIsAligned(draft) ? clipSpeechPace(draft.sentences) : null;
  const tokenizeLines = options.tokenize
    ? texts.flatMap((text, line) =>
        JAPANESE_CHAR.test(text) ? [{ line, text, prompt: buildTokenizePrompt(text, false) }] : []
      )
    : [];
  const rulesPass = clipFeedRules(draft).every((r) => r.ok);
  return {
    clipId: draft.id,
    promptVersions: AGENT_EVAL_PROMPT_VERSIONS,
    pace,
    tokenizeLines,
    tokenizeBatchPrompt:
      tokenizeLines.length > 0 ? buildTokenizeBatchPrompt(tokenizeLines.map((l) => l.text)) : null,
    translatePrompt: withAnswerSchema(buildTranslatePrompt(texts, texts.map((_, i) => i)), TRANSLATE_GEMINI_SCHEMA),
    levelPrompt: withAnswerSchema(buildLevelPrompt(texts, pace), LEVEL_GEMINI_SCHEMA),
    tagPrompt: withAnswerSchema(buildClipTagPrompt(clipTagInput(draft)), CLIP_TAGS_GEMINI_SCHEMA),
    feedPrompt: rulesPass ? withAnswerSchema(buildFeedPrompt(draft), FEED_GEMINI_SCHEMA) : null,
  };
}

export function agentExpected(draft: ClipDraft): AgentExpected {
  const pace = clipIsAligned(draft) ? clipSpeechPace(draft.sentences) : null;
  return {
    clipId: draft.id,
    pace,
    lines: draft.sentences.map((s) => ({
      text: s.text,
      tokens: s.tokens?.map((t) => ({ text: t.text, ...(t.reading ? { reading: t.reading } : {}) })) ?? null,
      basicSplit: Boolean(s.basicSplit),
      en: s.en?.trim() || null,
    })),
    level: draft.difficulty
      ? {
          jlptLevel: draft.difficulty.jlptLevel,
          source: draft.difficulty.source,
          ...(draft.difficulty.model ? { model: draft.difficulty.model } : {}),
        }
      : null,
    tags: {
      auto: tagValues(draft.tags?.auto),
      ...(draft.tags?.auto?.model ? { autoModel: draft.tags.auto.model } : {}),
      manual: tagValues(draft.tags?.manual),
    },
    feed: {
      rulesPass: clipFeedRules(draft).every((r) => r.ok),
      auto: draft.feed?.auto
        ? { eligible: draft.feed.auto.eligible, ...(draft.feed.auto.model ? { model: draft.feed.auto.model } : {}) }
        : null,
      manual: draft.feed?.manual ? { eligible: draft.feed.manual.eligible } : null,
    },
  };
}

/** True when an editor set something by hand on the clip (level, tags or feed). */
export function clipHasManualJudgement(draft: ClipDraft): boolean {
  return Boolean(draft.difficulty?.source === "manual" || draft.tags?.manual || draft.feed?.manual);
}

// ── Parsing answers ─────────────────────────────────────────────────────

/** Strips a ```json fence an agent may wrap its answer in, then parses. */
export function parseAgentJson(text: string): unknown {
  return JSON.parse(text.trim().replace(/^```(?:json)?\s*|\s*```$/g, ""));
}

function rawTokens(value: unknown): RawToken[] | null {
  if (!Array.isArray(value)) return null;
  return value
    .filter((t): t is { text: string; reading?: unknown } => typeof t?.text === "string")
    .map((t) => ({ text: t.text, ...(typeof t.reading === "string" ? { reading: t.reading } : {}) }));
}

/**
 * A tokenize answer covering several lines: `{ "lines": [{ "line", "tokens" }] }`.
 * Returns raw tokens by line number (first answer per line wins).
 */
export function parseTokenizeLinesAnswer(raw: unknown): Map<number, RawToken[]> {
  const out = new Map<number, RawToken[]>();
  const lines = (raw as { lines?: unknown })?.lines;
  if (!Array.isArray(lines)) return out;
  for (const item of lines) {
    const line = (item as { line?: unknown })?.line;
    const tokens = rawTokens((item as { tokens?: unknown })?.tokens);
    if (typeof line === "number" && Number.isInteger(line) && tokens && !out.has(line)) {
      out.set(line, tokens);
    }
  }
  return out;
}

// ── Scoring ─────────────────────────────────────────────────────────────

const hira = (s: string) => s.replace(/[ァ-ヶ]/g, (c) => String.fromCharCode(c.charCodeAt(0) - 0x60));

function spans(tokens: Tok[], text: string): Array<{ start: number; end: number; tok: Tok }> {
  const out: Array<{ start: number; end: number; tok: Tok }> = [];
  let from = 0;
  for (const tok of tokens) {
    const start = text.indexOf(tok.text, from);
    if (start < 0) break;
    out.push({ start, end: start + tok.text.length, tok });
    from = start + tok.text.length;
  }
  return out;
}

export type TokenAgreement = {
  exact: boolean;
  sameSplit: boolean;
  /** Token edges inside the line both agree on, and each side's count. */
  boundaryHit: number;
  boundaryCand: number;
  boundaryRef: number;
  /** Readings compared on tokens both split the same way (kana-normalized). */
  readingSame: number;
  readingCompared: number;
};

/** How far a candidate tokenization agrees with a reference for the same line. */
export function tokenAgreement(cand: Tok[], ref: Tok[], text: string): TokenAgreement {
  const sameSplit = cand.length === ref.length && cand.every((t, i) => t.text === ref[i]!.text);
  const exact = sameSplit && cand.every((t, i) => (t.reading ?? "") === (ref[i]!.reading ?? ""));
  const c = spans(cand, text);
  const r = spans(ref, text);
  const edges = (s: typeof c) => new Set(s.slice(1).map((x) => x.start));
  const ce = edges(c);
  const re = edges(r);
  let boundaryHit = 0;
  for (const e of ce) if (re.has(e)) boundaryHit++;
  const refBySpan = new Map(r.map((x) => [`${x.start}:${x.end}`, x.tok]));
  let readingSame = 0;
  let readingCompared = 0;
  for (const x of c) {
    const other = refBySpan.get(`${x.start}:${x.end}`);
    if (!other || x.tok.reading === undefined || other.reading === undefined) continue;
    readingCompared++;
    if (hira(x.tok.reading) === hira(other.reading)) readingSame++;
  }
  return { exact, sameSplit, boundaryHit, boundaryCand: ce.size, boundaryRef: re.size, readingSame, readingCompared };
}

export type TokenizeLineResult =
  | { status: "missing" }
  | { status: "invalid"; raw: RawToken[] }
  | { status: "ok"; tokens: Tok[]; agreement: TokenAgreement | null };

/**
 * Production's check on one line's answer (tokens must spell the line, readings
 * kana), then agreement with the clip's tokens today when it has any.
 */
export function scoreTokenizeLine(raw: RawToken[] | undefined, text: string, ref: Tok[] | null): TokenizeLineResult {
  if (!raw) return { status: "missing" };
  const tokens = tokensWithReadings(raw, text);
  if (!tokens) return { status: "invalid", raw };
  const cand = tokens.map((t) => ({ text: t.text, ...(t.reading ? { reading: t.reading } : {}) }));
  return { status: "ok", tokens: cand, agreement: ref && ref.length > 0 ? tokenAgreement(cand, ref, text) : null };
}

export type TranslateResult = { missing: number[]; extra: number[]; byLine: Map<number, string> };

export function scoreTranslate(raw: unknown, lineCount: number): TranslateResult | null {
  const parsed = translateAnswerSchema.safeParse(raw);
  if (!parsed.success) return null;
  const byLine = translationsByLine(parsed.data);
  const missing = Array.from({ length: lineCount }, (_, i) => i).filter((i) => !byLine.has(i));
  const extra = [...byLine.keys()].filter((i) => i < 0 || i >= lineCount);
  return { missing, extra, byLine };
}

/** The agent's level after the server's pace floor, or null if the answer is unusable. */
export function scoreLevel(raw: unknown, pace: number | null): { jlptLevel: number; reason: string } | null {
  const parsed = levelAnswerSchema.safeParse(raw);
  return parsed.success ? applyLevelPaceFloor(parsed.data, pace) : null;
}

export type TagComparison = {
  format: boolean;
  register: boolean;
  speakers: boolean;
  dialect: boolean;
  /** Jaccard overlap of topics (1 when both are empty). */
  topics: number;
};

export function compareTags(a: ClipTagValues, b: ClipTagValues): TagComparison {
  const ta = new Set(a.topics);
  const tb = new Set(b.topics);
  const union = new Set([...ta, ...tb]);
  let inter = 0;
  for (const t of ta) if (tb.has(t)) inter++;
  return {
    format: a.format === b.format,
    register: a.register === b.register,
    speakers: a.speakers === b.speakers,
    dialect: a.dialect === b.dialect,
    topics: union.size === 0 ? 1 : inter / union.size,
  };
}

export function scoreTag(raw: unknown): ClipTagValues | null {
  const parsed = parseClipTagAnswer(raw);
  if (!parsed) return null;
  const { pick } = parsed;
  return {
    format: pick.format,
    topics: pick.topics,
    register: pick.register,
    speakers: pick.speakers,
    dialect: pick.dialect,
    ...(pick.series ? { series: pick.series } : {}),
  };
}

export function scoreFeed(raw: unknown): { suitable: boolean; reason: string } | null {
  const parsed = feedAnswerSchema.safeParse(raw);
  return parsed.success ? { suitable: parsed.data.suitable, reason: parsed.data.reason.trim() } : null;
}
