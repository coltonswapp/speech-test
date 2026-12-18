import assert from "node:assert/strict";
import { describe, it } from "node:test";
import {
  buildSiteScene,
  indexDictRows,
  isWebFreeAt,
  lineWindows,
  siteSlug,
  tokenTimes,
  type SceneSource,
} from "./build";
import type { DictRow, Morpheme } from "./glosses";
import type { TokenMorphology } from "./morphology";
import type { PublishedTokenSync } from "@/lib/dialogue/types";

describe("isWebFreeAt", () => {
  const now = new Date("2026-12-17T12:00:00Z");
  const before = new Date("2026-12-01T00:00:00Z");
  const after = new Date("2027-01-01T00:00:00Z");

  it("is off unless flagged", () => {
    assert.equal(isWebFreeAt(now, { webFree: false, webFreeFrom: null, webFreeUntil: null }), false);
  });

  it("treats empty bounds as no limit", () => {
    assert.equal(isWebFreeAt(now, { webFree: true, webFreeFrom: null, webFreeUntil: null }), true);
    assert.equal(isWebFreeAt(now, { webFree: true, webFreeFrom: before, webFreeUntil: null }), true);
    assert.equal(isWebFreeAt(now, { webFree: true, webFreeFrom: null, webFreeUntil: after }), true);
  });

  it("exports inside the window only", () => {
    assert.equal(isWebFreeAt(now, { webFree: true, webFreeFrom: before, webFreeUntil: after }), true);
    assert.equal(isWebFreeAt(now, { webFree: true, webFreeFrom: after, webFreeUntil: null }), false);
    assert.equal(isWebFreeAt(now, { webFree: true, webFreeFrom: null, webFreeUntil: before }), false);
    // Until is exclusive; from is inclusive.
    assert.equal(isWebFreeAt(now, { webFree: true, webFreeFrom: null, webFreeUntil: now }), false);
    assert.equal(isWebFreeAt(now, { webFree: true, webFreeFrom: now, webFreeUntil: null }), true);
  });
});

describe("siteSlug", () => {
  it("keeps the collection so repeated tail slugs stay unique", () => {
    assert.equal(siteSlug("festival-day/takoyaki-booth"), "festival-day-takoyaki-booth");
    assert.notEqual(siteSlug("a/heading-home"), siteSlug("b/heading-home"));
  });
});

const tokenSync: PublishedTokenSync = {
  version: 1,
  variantId: "v1",
  contentHash: "h",
  lines: [
    {
      text: "あ、たこ焼き。",
      tokens: [
        { text: "あ", startSeconds: 0 },
        { text: "たこ焼き", startSeconds: 0.75 },
      ],
    },
    { text: "食べたい。", tokens: [{ text: "食べたい", startSeconds: 2.4 }] },
  ],
};

describe("timing", () => {
  it("uses the take's line-switch marks; last line ends at the audio's duration", () => {
    assert.deepEqual(
      lineWindows({ tokenSync, lineSwitchSeconds: [2.2], durationSeconds: 4 }),
      [{ start: 0, end: 2.2 }, { start: 2.2, end: 4 }]
    );
  });

  it("falls back to each line's first token when marks do not fit", () => {
    assert.deepEqual(
      lineWindows({ tokenSync, lineSwitchSeconds: [], durationSeconds: 4 }),
      [{ start: 0, end: 2.4 }, { start: 2.4, end: 4 }]
    );
  });

  it("ends each token at the next token's start, the last at the line's end", () => {
    assert.deepEqual(tokenTimes([0, 0.75], 2.2), [
      { start: 0, end: 0.75 },
      { start: 0.75, end: 2.2 },
    ]);
  });
});

function morph(surface: string, pos: string, basicForm = surface, reading: string | null = null): Morpheme {
  return { surface, pos, posDetail1: "*", basicForm, reading };
}

const morphology: TokenMorphology[][] = [
  [
    { morphemes: [morph("あ", "感動詞")], reading: "あ" },
    { morphemes: [morph("たこ焼き", "名詞", "たこ焼き", "タコヤキ")], reading: "たこやき" },
  ],
  [{ morphemes: [morph("食べ", "動詞", "食べる", "タベ"), morph("たい", "助動詞", "たい", "タイ")], reading: "たべたい" }],
];

let id = 1;
const dict: DictRow[] = [
  { id: id++, sequence: 1, expression: "たこ焼き", reading: "たこやき", primaryReading: null, glossary: "takoyaki; octopus dumplings", tags: "n", score: 4000 },
  { id: id++, sequence: 2, expression: "食べる", reading: "たべる", primaryReading: null, glossary: "to eat", tags: "v1", score: 6000 },
];

function source(overrides: Partial<SceneSource> = {}): SceneSource {
  return {
    id: "festival-day/takoyaki-booth",
    menuTitle: "Takoyaki booth",
    webPlace: "Festival",
    webSituation: "Kaito buys takoyaki at a festival stall.",
    thumbnailUrl: null,
    collectionThumbnailUrl: "https://cdn.shizenapp.com/thumbs/festival.webp",
    publishedAudioUrl: "https://cdn.shizenapp.com/audio/takoyaki.m4a",
    grammarPointIds: ["tai-form"],
    lines: [
      { type: "stage", text: "SECRET STAGE NOTE", visibility: "cold" },
      { speaker: "Kaito", japanese: "あ、たこ焼き。", english: "Oh, takoyaki.", delivery: "[excited]" },
      { speaker: "Mika", japanese: "食べたい。", english: "I want some." },
    ],
    jlptLevel: 5,
    tokenSync,
    durationSeconds: 4,
    lineSwitchSeconds: [2.2],
    workingTokenSync: null,
    tokenGlosses: { "0:0": { surface: "あ", pos: "interjection", meaning: "oh!" } },
    ...overrides,
  };
}

const deps = { morphology, lookup: indexDictRows(dict) };

describe("buildSiteScene", () => {
  it("builds the contract shape", () => {
    const result = buildSiteScene(source(), deps);
    assert.ok(result.ok, JSON.stringify(result));
    assert.deepEqual(result.scene, {
      slug: "festival-day-takoyaki-booth",
      title: "Takoyaki booth",
      place: "festival",
      level: "N5",
      situation: "Kaito buys takoyaki at a festival stall.",
      art: "https://cdn.shizenapp.com/thumbs/festival.webp",
      audio: "https://cdn.shizenapp.com/audio/takoyaki.m4a",
      grammar: ["tai-form"],
      lines: [
        {
          id: 1, speaker: "Kaito", start: 0, end: 2.2, ja: "あ、たこ焼き。", en: "Oh, takoyaki.",
          tokens: [
            { surface: "あ", reading: "あ", pos: "interjection", meaning: "oh!", start: 0, end: 0.75 },
            { surface: "たこ焼き", reading: "たこやき", pos: "noun", meaning: "takoyaki; octopus dumplings", start: 0.75, end: 2.2 },
          ],
        },
        {
          id: 2, speaker: "Mika", start: 2.2, end: 4, ja: "食べたい。", en: "I want some.",
          tokens: [
            { surface: "食べたい", reading: "たべたい", base: "食べる", pos: "verb", meaning: "to eat", start: 2.4, end: 4 },
          ],
        },
      ],
    });
    assert.deepEqual(result.stats, { tokens: 3, automatic: 2, overridden: 1 });
  });

  it("allowlists fields: no sourceScript, delivery, setting or stage notes", () => {
    const leaky = {
      ...source(),
      sourceScript: "# SECRET BRIEF",
      setting: "Learner plays Kaito (B). Colton Japanese as-is.",
      delivery: "[whisper]",
      quiz: [{ prompt: "SECRET QUIZ" }],
    } as SceneSource;
    const result = buildSiteScene(leaky, deps);
    assert.ok(result.ok);
    const json = JSON.stringify(result.scene);
    for (const secret of ["sourceScript", "SECRET", "delivery", "[excited]", "setting", "Learner plays", "quiz", "variantId"]) {
      assert.ok(!json.includes(secret), `leaked ${secret}`);
    }
    assert.deepEqual(Object.keys(result.scene).sort(), ["art", "audio", "grammar", "level", "lines", "place", "situation", "slug", "title"]);
    assert.deepEqual(Object.keys(result.scene.lines[0]).sort(), ["en", "end", "id", "ja", "speaker", "start", "tokens"]);
  });

  it("prefers the scenario's own thumbnail", () => {
    const result = buildSiteScene(source({ thumbnailUrl: "https://cdn.shizenapp.com/thumbs/own.webp" }), deps);
    assert.ok(result.ok);
    assert.equal(result.scene.art, "https://cdn.shizenapp.com/thumbs/own.webp");
  });

  it("prefers the take's working-copy reading", () => {
    const result = buildSiteScene(
      source({
        workingTokenSync: {
          version: 1,
          contentHash: "h",
          lines: [
            { text: "あ、たこ焼き。", tokens: [{ text: "あ", startSeconds: 0 }, { text: "たこ焼き", startSeconds: 0.75, reading: "タコヤキ" }] },
            { text: "食べたい。", tokens: [{ text: "食べたい", startSeconds: 2.4, reading: "たべたい" }] },
          ],
        },
      }),
      { ...deps, morphology: [[morphology[0][0], { ...morphology[0][1], reading: null }], morphology[1]] }
    );
    assert.ok(result.ok);
    assert.equal(result.scene.lines[0].tokens[1].reading, "たこやき");
  });

  const skipCases: Array<[string, Partial<SceneSource>, string]> = [
    ["unpublished", { publishedAudioUrl: null }, "no published audio"],
    ["http audio", { publishedAudioUrl: "http://cdn.shizenapp.com/a.m4a" }, "audio is not an https URL"],
    ["no karaoke", { tokenSync: null }, "no published karaoke"],
    ["stale karaoke", { lines: [{ speaker: "Kaito", japanese: "違う。", english: "x" }, { speaker: "Mika", japanese: "食べたい。", english: "y" }] }, "published karaoke does not match the lines"],
    ["no duration", { durationSeconds: null }, "no audio duration"],
    ["no place", { webPlace: "  " }, "no place tag"],
    ["no situation", { webSituation: null }, "no situation"],
    ["no unit", { jlptLevel: null }, "no JLPT level"],
    ["no art", { collectionThumbnailUrl: null }, "no art"],
    ["no english", { lines: [{ speaker: "Kaito", japanese: "あ、たこ焼き。" }, { speaker: "Mika", japanese: "食べたい。", english: "y" }] }, "missing english: line 1"],
    ["no gloss", { tokenGlosses: null }, "missing gloss: あ"],
  ];
  for (const [name, overrides, reason] of skipCases) {
    it(`skips with a reason: ${name}`, () => {
      const result = buildSiteScene(source(overrides), deps);
      assert.equal(result.ok, false);
      if (!result.ok) {
        assert.deepEqual(result.skipped, { id: "festival-day/takoyaki-booth", reason });
      }
    });
  }

  it("skips with the missing override keys when a gloss is missing", () => {
    const result = buildSiteScene(source({ tokenGlosses: null }), deps);
    assert.ok(!result.ok);
    assert.deepEqual(result.missingGlosses, [{ key: "0:0", surface: "あ" }]);
  });

  it("skips when a reading is missing", () => {
    const result = buildSiteScene(source(), {
      ...deps,
      morphology: [morphology[0], [{ morphemes: [morph("食べ", "動詞", "食べる"), morph("たい", "助動詞")], reading: null }]],
    });
    assert.ok(!result.ok);
    assert.equal(result.skipped.reason, "missing reading: 食べたい");
  });

  it("an override with a stale surface does not count", () => {
    const result = buildSiteScene(source({ tokenGlosses: { "0:0": { surface: "ああ", pos: "interjection", meaning: "ah" } } }), deps);
    assert.ok(!result.ok);
    assert.equal(result.skipped.reason, "missing gloss: あ");
  });
});
