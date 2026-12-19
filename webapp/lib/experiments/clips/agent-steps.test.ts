import assert from "node:assert/strict";
import { describe, it } from "node:test";
import {
  AGENT_PROMPT_VERSIONS,
  agentStepsAvailable,
  applyAgentStep,
  buildStepPacket,
  shortHash,
  stepBlocked,
  type AgentSubmit,
  type StepPacket,
  type WholeClipPacket,
} from "./agent-steps";
import type { ClipDraft } from "./types";

const AT = "2026-12-19T00:00:00.000Z";

/** Transcribed only: needs tokenize and translate. */
function fresh(): ClipDraft {
  return {
    id: "short-test",
    videoId: "abc",
    startSec: 0,
    endSec: 40,
    durationSec: 40,
    shiftSec: 0,
    video: { title: "Test", channelName: "Chan" },
    sentences: [
      { text: "今日は暑いですね。", tokens: null },
      { text: "本当に今日はとても暑くて汗が止まらないんだけど、外に出たくないし家でゆっくり休みたいと思っている。", tokens: null },
    ],
    createdAt: AT,
    updatedAt: AT,
  } as unknown as ClipDraft;
}

/** Aligned and translated, with plenty said: ready for level, tag and feed. */
function aligned(): ClipDraft {
  const lines = Array.from({ length: 12 }, (_, i) => ({
    text: `今日はとても暑いので外に出たくないです${i}`,
    en: `It's very hot today so I don't want to go out ${i}.`,
    tokens: [
      { text: "今日", reading: "きょう", startSec: i * 3, endSec: i * 3 + 1 },
      { text: "は", reading: "わ", startSec: i * 3 + 1, endSec: i * 3 + 2 },
    ],
  }));
  return { ...fresh(), sentences: lines, alignment: { alignerVersion: "v", at: AT } } as unknown as ClipDraft;
}

function submit(packet: StepPacket, output: unknown, extra: Partial<AgentSubmit> = {}): AgentSubmit {
  return {
    step: packet.step,
    agent: "claude-code",
    agentModel: "opus-5.5",
    promptVersion: packet.promptVersion,
    ...(packet.step === "tokenize" ? {} : { inputHash: (packet as WholeClipPacket).inputHash }),
    output,
    ...extra,
  };
}

describe("which steps an agent can do", () => {
  it("before alignment: tokenize and translate; after: level and tag, then feed once levelled", () => {
    assert.deepEqual(agentStepsAvailable(fresh()), ["tokenize", "translate"]);
    assert.deepEqual(agentStepsAvailable(aligned()), ["level", "tag"]);
    const levelled = { ...aligned(), difficulty: { jlptLevel: 4, source: "auto", at: AT } } as ClipDraft;
    assert.deepEqual(agentStepsAvailable(levelled), ["tag", "feed"]);
  });

  it("blocks a hand-set level and points feed at the server step when the rules fail", () => {
    const manual = { ...aligned(), difficulty: { jlptLevel: 4, source: "manual", at: AT } } as ClipDraft;
    assert.equal(stepBlocked(manual, "level")?.reason, "manual");
    const short = { ...manual, durationSec: 5 } as ClipDraft;
    assert.equal(stepBlocked(short, "feed")?.reason, "server-step");
  });

  it("refuses tokenize while a line has no Japanese", () => {
    const d = fresh();
    d.sentences[1] = { text: "OK let's go", tokens: null };
    assert.equal(stepBlocked(d, "tokenize")?.reason, "not-ready");
    assert.equal(buildStepPacket(d, "tokenize"), null);
  });
});

describe("tokenize", () => {
  const packet = () => buildStepPacket(fresh(), "tokenize")!;
  const good0 = [
    { text: "今日", reading: "きょう" },
    { text: "は", reading: "わ" },
    { text: "暑い", reading: "あつい" },
    { text: "ですね", reading: "ですね" },
  ];

  it("packet: one batch prompt, lines mapped to clip line numbers with text hashes", () => {
    const p = packet();
    assert.equal(p.step, "tokenize");
    if (p.step !== "tokenize") return;
    assert.deepEqual(p.lines.map((l) => [l.input, l.line]), [[0, 0], [1, 1]]);
    assert.equal(p.lines[0]!.textHash, shortHash("今日は暑いですね。"));
    assert.ok(p.prompt.includes("[1] 本当に今日は"));
    assert.ok(p.prompt.includes('"tokens"'));
  });

  it("saves good lines, clears alignment, and returns retry prompts for the rest", () => {
    const d = { ...fresh(), alignment: { alignerVersion: "v", at: AT } } as ClipDraft;
    const p = packet();
    const r = applyAgentStep(d, submit(p, {
      lines: [
        { line: 0, textHash: shortHash(d.sentences[0]!.text), tokens: good0 },
        { line: 1, textHash: shortHash(d.sentences[1]!.text), tokens: [{ text: "hontou", reading: "ほんとう" }] },
      ],
    }), AT);
    assert.equal(r.kind, "ok");
    if (r.kind !== "ok") return;
    assert.deepEqual(r.draft.sentences[0]!.tokens?.map((t) => t.text), ["今日", "は", "暑い", "ですね"]);
    assert.equal(r.draft.sentences[1]!.tokens, null);
    assert.equal(r.draft.alignment, undefined);
    assert.equal(r.retry?.length, 1);
    assert.equal(r.retry![0]!.line, 1);
    assert.ok(r.retry![0]!.retryPrompt.includes("CRITICAL"));
    assert.equal(r.retry![0]!.chunks.length, 2); // split at 、: together they pass 30 characters
  });

  it("chunk answers: a failed chunk gets the plain split and the line is flagged", () => {
    const d = fresh();
    const r = applyAgentStep(d, submit(packet(), {
      lines: [{
        line: 1,
        textHash: shortHash(d.sentences[1]!.text),
        chunks: [
          { tokens: [{ text: "nope", reading: "x" }] },
          {
            tokens: [
              { text: "外", reading: "そと" }, { text: "に", reading: "に" }, { text: "出たくない", reading: "でたくない" },
              { text: "し", reading: "し" }, { text: "家", reading: "いえ" }, { text: "で", reading: "で" },
              { text: "ゆっくり", reading: "ゆっくり" }, { text: "休みたい", reading: "やすみたい" },
              { text: "と", reading: "と" }, { text: "思っている", reading: "おもっている" },
            ],
          },
        ],
      }],
    }), AT);
    assert.equal(r.kind, "ok");
    if (r.kind !== "ok") return;
    const s = r.draft.sentences[1]!;
    assert.equal(s.basicSplit, true);
    assert.ok(s.tokens!.some((t) => t.text === "出たくない" && t.reading === "でたくない"));
    assert.equal(s.tokens!.map((t) => t.text).join(""), s.text.replace(/[、。]/g, ""));
  });

  it("giveUp: the plain split, flagged", () => {
    const d = fresh();
    const r = applyAgentStep(d, submit(packet(), { lines: [{ line: 0, textHash: shortHash(d.sentences[0]!.text), giveUp: true }] }), AT);
    assert.equal(r.kind === "ok" && r.draft.sentences[0]!.basicSplit, true);
  });

  it("skips a line whose text changed, and refuses when nothing is left", () => {
    const d = fresh();
    const r = applyAgentStep(d, submit(packet(), { lines: [{ line: 0, textHash: "stale", tokens: good0 }] }), AT);
    assert.deepEqual(r.kind === "conflict" && r.reason, "stale");
  });

  it("a line already tokenized is skipped unless overwrite", () => {
    const d = fresh();
    d.sentences[0] = { ...d.sentences[0]!, tokens: [{ text: "今日は暑いですね" }] };
    const item = { line: 0, textHash: shortHash(d.sentences[0]!.text), tokens: good0 };
    const p = { ...packet(), promptVersion: AGENT_PROMPT_VERSIONS.tokenize };
    assert.equal(applyAgentStep(d, submit(p, { lines: [item] }), AT).kind, "conflict");
    const r = applyAgentStep(d, submit(p, { lines: [item] }, { overwrite: true }), AT);
    assert.equal(r.kind === "ok" && r.draft.sentences[0]!.tokens!.length, 4);
  });
});

describe("whole-clip steps", () => {
  it("translate writes every line and labels the agent; missing lines get a retry prompt", () => {
    const d = fresh();
    const p = buildStepPacket(d, "translate")!;
    const partial = applyAgentStep(d, submit(p, { translations: [{ line: 0, en: "Hot, huh." }] }), AT);
    assert.equal(partial.kind, "invalid");
    assert.ok(partial.kind === "invalid" && partial.errors[0]!.retryPrompt?.includes("[1]"));
    const r = applyAgentStep(d, submit(p, {
      translations: [{ line: 0, en: "Hot, huh." }, { line: 1, en: "So hot, I don't want to go out." }],
    }), AT);
    assert.equal(r.kind, "ok");
    if (r.kind !== "ok") return;
    assert.equal(r.draft.sentences[1]!.en, "So hot, I don't want to go out.");
    assert.deepEqual(r.draft.translation, { model: "agent:claude-code/opus-5.5", at: AT });
  });

  it("level applies the pace floor and records source auto", () => {
    const d = aligned(); // 20 characters in 2 s per line: fast
    const p = buildStepPacket(d, "level")!;
    const r = applyAgentStep(d, submit(p, { jlptLevel: 5, reason: "Simple words." }), AT);
    assert.equal(r.kind, "ok");
    if (r.kind !== "ok") return;
    assert.equal(r.draft.difficulty?.jlptLevel, 3);
    assert.equal(r.draft.difficulty?.source, "auto");
    assert.match(r.draft.difficulty?.reason ?? "", /Raised to N3/);
  });

  it("tag keeps a hand-set tag beside the new auto one; rejects values off the list", () => {
    const d = { ...aligned(), tags: { manual: { format: "vlog", topics: [], register: "casual", speakers: "monologue", dialect: "standard", at: AT } } } as ClipDraft;
    const p = buildStepPacket({ ...d, tags: undefined } as ClipDraft, "tag")!;
    const answer = { format: "vlog", topics: ["food"], register: "polite", speakers: "monologue", dialect: "standard", reason: "r" };
    const bad = applyAgentStep(d, submit(p, { ...answer, format: "podcast-ish" }, { overwrite: true }), AT);
    assert.equal(bad.kind, "invalid");
    const r = applyAgentStep(d, submit(p, answer, { overwrite: true }), AT);
    assert.equal(r.kind, "ok");
    if (r.kind !== "ok") return;
    assert.equal(r.draft.tags?.manual?.format, "vlog");
    assert.equal(r.draft.tags?.auto?.register, "polite");
  });

  it("feed writes the verdict; a hand decision blocks it", () => {
    const d = { ...aligned(), difficulty: { jlptLevel: 4, source: "auto", at: AT } } as ClipDraft;
    const p = buildStepPacket(d, "feed")!;
    const r = applyAgentStep(d, submit(p, { suitable: true, reason: " Clear story. " }), AT);
    assert.deepEqual(r.kind === "ok" && r.draft.feed?.auto, { eligible: true, reason: "Clear story.", model: "agent:claude-code/opus-5.5", at: AT });
    const manual = { ...d, feed: { manual: { eligible: false, at: AT } } } as ClipDraft;
    const blocked = applyAgentStep(manual, submit(p, { suitable: true, reason: "x" }, { overwrite: true }), AT);
    assert.equal(blocked.kind === "conflict" && blocked.reason, "manual");
  });

  it("refuses stale input, finished steps and old prompt versions", () => {
    const d = fresh();
    const p = buildStepPacket(d, "translate")!;
    const answer = { translations: [{ line: 0, en: "a" }, { line: 1, en: "b" }] };
    const edited = { ...d, sentences: [{ ...d.sentences[0]!, text: "今日は寒いですね。" }, d.sentences[1]!] } as ClipDraft;
    assert.equal((applyAgentStep(edited, submit(p, answer), AT) as { reason: string }).reason, "stale");
    const done = { ...d, sentences: d.sentences.map((s) => ({ ...s, en: "x" })) } as ClipDraft;
    assert.equal((applyAgentStep(done, submit(p, answer), AT) as { reason: string }).reason, "done");
    assert.equal((applyAgentStep(d, submit(p, answer, { promptVersion: "0" }), AT) as { reason: string }).reason, "prompt-version");
  });

  it("packets for done steps are null", () => {
    assert.equal(buildStepPacket(aligned(), "translate"), null);
  });
});
