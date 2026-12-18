import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { buildTokenizePrompt } from "@/lib/dialogue/tokenize-prompt";
import {
  agentExpected,
  buildAgentPacket,
  compareTags,
  parseAgentJson,
  parseTokenizeLinesAnswer,
  scoreFeed,
  scoreLevel,
  scoreTag,
  scoreTokenizeLine,
  scoreTranslate,
  tokenAgreement,
} from "./agent-eval";
import type { ClipDraft } from "./types";

const draft = {
  id: "short-test",
  videoId: "abc",
  startSec: 0,
  endSec: 4,
  durationSec: 4,
  shiftSec: 0,
  video: { title: "Test #vlog", channelName: "Chan" },
  sentences: [
    {
      text: "今日は暑い",
      en: "It's hot today.",
      tokens: [
        { text: "今日", reading: "きょう", startSec: 0, endSec: 0.5 },
        { text: "は", reading: "わ", startSec: 0.5, endSec: 0.7 },
        { text: "暑い", reading: "あつい", startSec: 0.7, endSec: 1.2 },
      ],
    },
    { text: "OK", en: "OK.", tokens: [{ text: "OK", startSec: 1.5, endSec: 2 }] },
  ],
  difficulty: { jlptLevel: 5, source: "manual", at: "2026-12-01T00:00:00Z" },
  tags: { manual: { format: "vlog", topics: ["food"], register: "casual", speakers: "monologue", dialect: "standard", at: "x" } },
  feed: { auto: { eligible: true, model: "gemini", at: "x" } },
  createdAt: "x",
  updatedAt: "x",
} as unknown as ClipDraft;

describe("buildAgentPacket / agentExpected", () => {
  it("builds production prompts and skips lines with no Japanese for tokenize", () => {
    const packet = buildAgentPacket(draft, { tokenize: true });
    assert.deepEqual(packet.tokenizeLines.map((l) => l.line), [0]);
    assert.equal(packet.tokenizeLines[0]!.prompt, buildTokenizePrompt("今日は暑い", false));
    assert.ok(packet.tokenizeBatchPrompt?.includes("[0] 今日は暑い"));
    assert.ok(packet.translatePrompt.includes("[1] OK"));
    assert.ok(packet.levelPrompt.includes("Pace:"));
    // The tag vocabulary only reaches Gemini through its response schema.
    assert.ok(packet.tagPrompt.includes('"daily-life"'));
    // 4 s is under the feed's minimum length, so no verdict is asked for.
    assert.equal(packet.feedPrompt, null);
    assert.equal(buildAgentPacket(draft, { tokenize: false }).tokenizeLines.length, 0);
  });

  it("keeps what is scored against out of the packet", () => {
    const text = JSON.stringify(buildAgentPacket(draft, { tokenize: true }));
    // Stored readings, level source and tags; the prompts' own examples use きょう.
    for (const leak of ["あつい", "manual", "\"jlptLevel\": 5", "gemini"]) {
      assert.ok(!text.includes(leak), leak);
    }
  });

  it("records the clip's current answers and who gave them", () => {
    const expected = agentExpected(draft);
    assert.deepEqual(expected.level, { jlptLevel: 5, source: "manual" });
    assert.equal(expected.tags.manual?.format, "vlog");
    assert.equal(expected.tags.auto, null);
    assert.deepEqual(expected.feed, { rulesPass: false, auto: { eligible: true, model: "gemini" }, manual: null });
    assert.deepEqual(expected.lines[0]!.tokens?.[1], { text: "は", reading: "わ" });
  });
});

describe("parsing answers", () => {
  it("strips a json fence", () => {
    assert.deepEqual(parseAgentJson('```json\n{"a":1}\n```'), { a: 1 });
  });
  it("reads tokenize answers by line, first answer wins", () => {
    const byLine = parseTokenizeLinesAnswer({
      lines: [
        { line: 0, tokens: [{ text: "今日", reading: "きょう" }, { bad: true }] },
        { line: 0, tokens: [] },
        { line: "1", tokens: [] },
      ],
    });
    assert.deepEqual([...byLine], [[0, [{ text: "今日", reading: "きょう" }]]]);
  });
});

describe("scoring", () => {
  const ref = [
    { text: "今日", reading: "きょう" },
    { text: "は", reading: "わ" },
    { text: "暑い", reading: "あつい" },
  ];

  it("agreement: exact, split-only and boundary overlap", () => {
    assert.deepEqual(tokenAgreement(ref, ref, "今日は暑い"), {
      exact: true, sameSplit: true, boundaryHit: 2, boundaryCand: 2, boundaryRef: 2, readingSame: 3, readingCompared: 3,
    });
    const merged = [{ text: "今日は", reading: "きょうわ" }, { text: "暑い", reading: "アツイ" }];
    assert.deepEqual(tokenAgreement(merged, ref, "今日は暑い"), {
      exact: false, sameSplit: false, boundaryHit: 1, boundaryCand: 1, boundaryRef: 2, readingSame: 1, readingCompared: 1,
    });
  });

  it("tokenize line: production's validity check decides ok vs invalid", () => {
    assert.deepEqual(scoreTokenizeLine(undefined, "今日は暑い", ref), { status: "missing" });
    assert.equal(scoreTokenizeLine([{ text: "kyou", reading: "きょう" }], "今日は暑い", ref).status, "invalid");
    const ok = scoreTokenizeLine(ref, "今日は暑い", ref);
    assert.equal(ok.status, "ok");
    assert.equal(ok.status === "ok" && ok.agreement?.exact, true);
  });

  it("translate: missing and out-of-range lines", () => {
    const r = scoreTranslate({ translations: [{ line: 0, en: "Hi" }, { line: 5, en: "x" }, { line: 1, en: " " }] }, 2);
    assert.deepEqual(r?.missing, [1]);
    assert.deepEqual(r?.extra, [5]);
    assert.equal(scoreTranslate({ nope: true }, 2), null);
  });

  it("level applies the pace floor; tag and feed parse with production's checks", () => {
    assert.deepEqual(scoreLevel({ jlptLevel: 5, reason: "easy" }, 10), {
      jlptLevel: 3,
      reason: "easy Raised to N3 for its pace (10.0 characters/s).",
    });
    assert.equal(scoreLevel({ jlptLevel: 7, reason: "x" }, null), null);
    assert.equal(scoreTag({ format: "nope" }), null);
    assert.deepEqual(scoreFeed({ suitable: false, reason: " r " }), { suitable: false, reason: "r" });
  });

  it("compares tags facet by facet", () => {
    const a = { format: "vlog", topics: ["food", "travel"], register: "casual", speakers: "monologue", dialect: "standard" };
    const b = { ...a, topics: ["food"], register: "polite" };
    assert.deepEqual(compareTags(a, b), { format: true, register: false, speakers: true, dialect: true, topics: 0.5 });
  });
});
