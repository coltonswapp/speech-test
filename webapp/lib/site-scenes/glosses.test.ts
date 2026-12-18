import assert from "node:assert/strict";
import { describe, it } from "node:test";
import {
  mergeGloss,
  parseGlossOverrides,
  preferredKanaSequence,
  resolveGloss,
  shortMeaning,
  tagCodes,
  type DictRow,
  type Morpheme,
} from "./glosses";

let nextId = 1;
function row(partial: Partial<DictRow> & Pick<DictRow, "sequence" | "expression" | "reading" | "glossary">): DictRow {
  return { id: nextId++, primaryReading: null, tags: null, score: 0, ...partial };
}

function m(surface: string, pos: string, posDetail1 = "*", basicForm = surface, reading: string | null = null): Morpheme {
  return { surface, pos, posDetail1, basicForm, reading };
}

describe("tagCodes", () => {
  it("turns build_jmdict.py's prose tags back into codes", () => {
    assert.deepEqual([...tagCodes("expressions (phrases v1")].sort(), ["exp", "v1"]);
    assert.deepEqual([...tagCodes("vs-i word usually written using kana alone")].sort(), ["uk", "vs-i"]);
    assert.deepEqual([...tagCodes("copula aux-v polite (teineigo) language")].sort(), ["aux-v", "cop"]);
    // "verb" from "transitive verb" is not a verb code.
    assert.deepEqual([...tagCodes("v5r transitive verb")], ["v5r"]);
  });
});

describe("shortMeaning", () => {
  it("joins glosses of the first sense up to ~40 characters", () => {
    assert.equal(shortMeaning("smell; scent; odour; odor; stench"), "smell; scent; odour");
    assert.equal(shortMeaning("to eat"), "to eat");
  });

  it("drops parentheticals, then cuts at a word with an ellipsis", () => {
    assert.equal(shortMeaning("cart (esp. a food cart); stall; stand"), "cart (esp. a food cart); stall; stand");
    const long = shortMeaning(
      "faint, mist-like pattern along the temper line of a Japanese sword"
    );
    assert.ok(long.length <= 40, long);
    assert.ok(long.endsWith("…"));
  });
});

describe("preferredKanaSequence", () => {
  it("honors the app's pins (する → 為る, not the higher-scored 擦る)", () => {
    const rows = [
      row({ sequence: 1, expression: "擦る", reading: "する", glossary: "to rub", tags: "v5r", score: 6000 }),
      row({ sequence: 2, expression: "為る", reading: "する", glossary: "to do", tags: "vs-i word usually written using kana alone", score: 2000 }),
    ];
    assert.equal(preferredKanaSequence("する", rows), 2);
  });

  it("prefers the clear 'usually kana' owner (ここ → 此処 over 個々)", () => {
    const rows = [
      row({ sequence: 10, expression: "個々", reading: "ここ", glossary: "individual", tags: "n", score: 3000 }),
      row({ sequence: 11, expression: "此処", reading: "ここ", glossary: "here", tags: "pn word usually written using kana alone", score: 2000 }),
    ];
    assert.equal(preferredKanaSequence("ここ", rows), 11);
  });

  it("never prefers by kana for grammar pieces like ます", () => {
    const rows = [row({ sequence: 20, expression: "鱒", reading: "ます", glossary: "trout", tags: "n word usually written using kana alone", score: 2000 })];
    assert.equal(preferredKanaSequence("ます", rows), null);
  });
});

describe("resolveGloss", () => {
  const noRows = [
    row({ sequence: 30, expression: "野", reading: "の", glossary: "field; plain", tags: "n", score: 9000 }),
    row({ sequence: 31, expression: "乃", reading: "の", glossary: "indicates possessive", tags: "prt", score: 2000 }),
  ];

  it("uses kuromoji's part of speech to skip same-reading words of the wrong kind", () => {
    const gloss = resolveGloss({
      surface: "の",
      reading: "の",
      readingTrusted: true,
      morphemes: [m("の", "助詞", "連体化")],
      rows: noRows,
    });
    assert.equal(gloss?.meaning, "indicates possessive");
    assert.equal(gloss?.pos, "particle");
    assert.equal(gloss?.base, undefined);
  });

  it("returns null rather than a wrong word for kana with no entry of the right kind", () => {
    const rows = [
      row({ sequence: 40, expression: "亜", reading: "あ", glossary: "sub-", tags: "pref" }),
      row({ sequence: 41, expression: "阿", reading: "あ", glossary: "Sanskrit letter", tags: "n" }),
    ];
    const gloss = resolveGloss({
      surface: "あ",
      reading: "あ",
      readingTrusted: true,
      morphemes: [m("あ", "感動詞")],
      rows,
    });
    assert.equal(gloss, null);
  });

  const ikko = [
    row({ sequence: 50, expression: "一個", reading: "いっこ", glossary: "one (thing); one piece; one item", tags: "n", score: 4650 }),
  ];

  it("takes JMdict's reading over kuromoji's per-morpheme guess (一個: いちこ → いっこ)", () => {
    const gloss = resolveGloss({
      surface: "一個",
      reading: "いちこ",
      readingTrusted: false,
      morphemes: [m("一", "名詞", "数", "一", "イチ"), m("個", "名詞", "接尾", "個", "コ")],
      rows: ikko,
    });
    assert.equal(gloss?.reading, "いっこ");
    assert.equal(gloss?.match, "exact");
  });

  it("requires a checked reading to agree with a kanji headword", () => {
    const gloss = resolveGloss({
      surface: "一個",
      reading: "ひとつ",
      readingTrusted: true,
      morphemes: [m("一", "名詞", "数"), m("個", "名詞", "接尾")],
      rows: ikko,
    });
    assert.equal(gloss, null);
  });

  it("deinflects to the dictionary form (食べたい → 食べる)", () => {
    const gloss = resolveGloss({
      surface: "食べたい",
      reading: "たべたい",
      readingTrusted: true,
      morphemes: [m("食べ", "動詞", "自立", "食べる"), m("たい", "助動詞")],
      rows: [row({ sequence: 60, expression: "食べる", reading: "たべる", glossary: "to eat", tags: "v1 transitive verb", score: 6000 })],
    });
    assert.deepEqual(
      { base: gloss?.base, pos: gloss?.pos, meaning: gloss?.meaning, match: gloss?.match },
      { base: "食べる", pos: "verb", meaning: "to eat", match: "lemma" }
    );
  });

  it("finds inflected expressions (気をつけて → 気をつける)", () => {
    const gloss = resolveGloss({
      surface: "気をつけて",
      reading: "きをつけて",
      readingTrusted: false,
      morphemes: [m("気", "名詞", "一般"), m("を", "助詞", "格助詞"), m("つけ", "動詞", "自立", "つける"), m("て", "助詞", "接続助詞")],
      rows: [row({ sequence: 70, expression: "気をつける", reading: "きをつける", glossary: "to be careful; to pay attention", tags: "expressions (phrases v1", score: 8000 })],
    });
    assert.equal(gloss?.base, "気をつける");
    assert.equal(gloss?.pos, "expression");
  });

  it("rejects a dictionary form whose reading starts differently (熱っ → 熱る ほてる)", () => {
    const gloss = resolveGloss({
      surface: "熱っ",
      reading: "あつっ",
      readingTrusted: true,
      morphemes: [m("熱っ", "動詞", "自立", "熱る")],
      rows: [row({ sequence: 80, expression: "熱る", reading: "ほてる", glossary: "to feel hot", tags: "v5r" })],
    });
    assert.equal(gloss, null);
  });

  it("falls back to the head word when something is attached (ここで → ここ)", () => {
    const gloss = resolveGloss({
      surface: "ここで",
      reading: "ここで",
      readingTrusted: true,
      morphemes: [m("ここ", "名詞", "代名詞"), m("で", "助詞", "格助詞")],
      rows: [row({ sequence: 90, expression: "此処", reading: "ここ", glossary: "here; this place", tags: "pn word usually written using kana alone", score: 2000 })],
    });
    assert.deepEqual(
      { base: gloss?.base, pos: gloss?.pos, meaning: gloss?.meaning, match: gloss?.match },
      { base: "ここ", pos: "pronoun", meaning: "here; this place", match: "head" }
    );
  });
});

describe("gloss overrides", () => {
  const automatic = { base: "ある", pos: "verb", meaning: "to be", match: "lemma" as const, sequence: 1 };

  it("override fields win one by one over the automatic pass", () => {
    assert.deepEqual(
      mergeGloss({ surface: "あっつ", automatic, override: { surface: "あっつ", meaning: "so hot!", pos: "expression", base: "熱い" } }),
      { base: "熱い", pos: "expression", meaning: "so hot!" }
    );
    // Only meaning overridden: pos and base still come from the lookup.
    assert.deepEqual(
      mergeGloss({ surface: "あっつ", automatic, override: { surface: "あっつ", meaning: "so hot!" } }),
      { base: "ある", pos: "verb", meaning: "so hot!" }
    );
  });

  it("fills a token the lookup missed", () => {
    assert.deepEqual(
      mergeGloss({ surface: "あ", automatic: null, override: { surface: "あ", pos: "interjection", meaning: "oh!" } }),
      { pos: "interjection", meaning: "oh!" }
    );
  });

  it("is void when written for different text (lines were edited)", () => {
    assert.equal(
      mergeGloss({ surface: "あ", automatic: null, override: { surface: "ああ", pos: "interjection", meaning: "ah" } }),
      null
    );
  });

  it("never yields a blank meaning", () => {
    assert.equal(mergeGloss({ surface: "あ", automatic: null, override: undefined }), null);
    assert.equal(mergeGloss({ surface: "あ", automatic: null, override: { surface: "あ", pos: "interjection" } }), null);
  });

  it("parses only well-formed column entries", () => {
    const parsed = parseGlossOverrides({
      "0:1": { surface: "あ", meaning: " oh! ", pos: "interjection" },
      "bad-key": { surface: "x", meaning: "y" },
      "2:0": { meaning: "no surface" },
      "3:0": { surface: "は", meaning: "   " },
    });
    assert.deepEqual([...parsed.keys()], ["0:1", "3:0"]);
    assert.equal(parsed.get("0:1")?.meaning, "oh!");
    assert.equal(parsed.get("3:0")?.meaning, undefined);
  });
});
