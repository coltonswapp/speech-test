// Pins every clip-step prompt that coding agents may be handed, so the text an
// agent gets is exactly what Gemini gets, and a prompt can't change without
// someone noticing. When a change is intended: bump that prompt's
// *_PROMPT_VERSION, then regenerate with
//   UPDATE_PROMPT_SNAPSHOTS=1 npx tsx --test lib/experiments/clips/prompts/prompts.test.ts
// The snapshots were first written by the pre-move private builders in
// translate.ts, level.ts and feed-review.ts.
import assert from "node:assert/strict";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { describe, it } from "node:test";
import {
  buildTokenizeBatchPrompt,
  buildTokenizePrompt,
  TOKENIZE_BATCH_PROMPT_VERSION,
  TOKENIZE_PROMPT_VERSION,
} from "@/lib/dialogue/tokenize-prompt";
import { buildClipTagPrompt, CLIP_TAG_PROMPT_VERSION } from "@/lib/experiments/clips/tags";
import { buildFeedPrompt, FEED_PROMPT_VERSION } from "./feed";
import {
  applyLevelPaceFloor,
  buildLevelPrompt,
  LEVEL_FAST_PACE,
  LEVEL_PROMPT_VERSION,
} from "./level";
import {
  buildTranslatePrompt,
  TRANSLATE_PROMPT_VERSION,
  translateAnswerSchema,
  translationsByLine,
} from "./translate";
import {
  FIXTURE_FEED_DRAFT,
  FIXTURE_FEED_DRAFT_NO_VIDEO,
  FIXTURE_SENTENCES as S,
} from "./fixtures";

const DIR = join(import.meta.dirname, "__snapshots__");
const UPDATE = process.env.UPDATE_PROMPT_SNAPSHOTS === "1";

function matchesSnapshot(name: string, actual: string) {
  const file = join(DIR, `${name}.txt`);
  if (UPDATE || !existsSync(file)) {
    writeFileSync(file, actual);
    return;
  }
  assert.equal(
    actual,
    readFileSync(file, "utf8"),
    `Prompt "${name}" changed. If intended, bump its *_PROMPT_VERSION and regenerate the snapshots (see the top of this file).`
  );
}

// A version bump must come with new snapshots, and new snapshots with a bump.
const VERSIONS = {
  translate: TRANSLATE_PROMPT_VERSION,
  level: LEVEL_PROMPT_VERSION,
  feed: FEED_PROMPT_VERSION,
  tokenize: TOKENIZE_PROMPT_VERSION,
  tokenizeBatch: TOKENIZE_BATCH_PROMPT_VERSION,
  tag: CLIP_TAG_PROMPT_VERSION,
};

describe("clip step prompts", () => {
  it("versions match the snapshot set", () => {
    matchesSnapshot("versions", `${JSON.stringify(VERSIONS, null, 2)}\n`);
  });

  it("translate", () => {
    matchesSnapshot("translate-all", buildTranslatePrompt(S, [0, 1, 2, 3]));
    matchesSnapshot("translate-missing", buildTranslatePrompt(S, [1, 3]));
  });

  it("level", () => {
    matchesSnapshot("level-pace", buildLevelPrompt(S, 9.63));
    matchesSnapshot("level-no-pace", buildLevelPrompt(S, null));
  });

  it("feed", () => {
    matchesSnapshot("feed", buildFeedPrompt(FIXTURE_FEED_DRAFT));
    matchesSnapshot("feed-no-video", buildFeedPrompt(FIXTURE_FEED_DRAFT_NO_VIDEO));
  });

  it("tokenize", () => {
    matchesSnapshot("tokenize", buildTokenizePrompt(S[2]!, false));
    matchesSnapshot("tokenize-retry", buildTokenizePrompt(S[2]!, true));
    matchesSnapshot("tokenize-batch", buildTokenizeBatchPrompt(S));
  });

  it("tag", () => {
    matchesSnapshot(
      "tag",
      buildClipTagPrompt({
        title: "Feeding the deer in Nara #vlog #奈良",
        channelName: "Shun's Walks",
        lines: [{ ja: S[0]!, en: "Um, today I'm in Nara." }, { ja: S[1]! }],
        contextNotes: ["Nara Park is famous for its deer."],
      })
    );
  });
});

describe("level pace floor", () => {
  it("raises an easy answer to N3 at a fast pace", () => {
    assert.deepEqual(applyLevelPaceFloor({ jlptLevel: 5, reason: " Simple words. " }, 9.63), {
      jlptLevel: 3,
      reason: "Simple words. Raised to N3 for its pace (9.6 characters/s).",
    });
  });
  it("leaves N3 and harder, slower clips and unknown pace alone", () => {
    assert.deepEqual(applyLevelPaceFloor({ jlptLevel: 2, reason: "x" }, 12), { jlptLevel: 2, reason: "x" });
    assert.deepEqual(applyLevelPaceFloor({ jlptLevel: 5, reason: "x" }, LEVEL_FAST_PACE - 0.1), {
      jlptLevel: 5,
      reason: "x",
    });
    assert.deepEqual(applyLevelPaceFloor({ jlptLevel: 5, reason: "x" }, null), { jlptLevel: 5, reason: "x" });
  });
  it("applies exactly at the threshold", () => {
    assert.equal(applyLevelPaceFloor({ jlptLevel: 4, reason: "x" }, LEVEL_FAST_PACE).jlptLevel, 3);
  });
});

describe("translationsByLine", () => {
  it("trims, keeps the first answer per line and drops empty ones", () => {
    const answer = translateAnswerSchema.parse({
      translations: [
        { line: 0, en: " Hi. " },
        { line: 0, en: "Hello." },
        { line: 1, en: "   " },
        { line: 2, en: "Wow!" },
      ],
    });
    assert.deepEqual([...translationsByLine(answer)], [
      [0, "Hi."],
      [2, "Wow!"],
    ]);
  });
});
