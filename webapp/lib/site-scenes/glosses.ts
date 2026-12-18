/**
 * Dictionary pass for the site scene export: base form, part of speech and a
 * short English meaning for every karaoke token, from the same JMdict rows
 * the iOS app reads (shizen/jmdict.sqlite → jmdict_entry).
 *
 * Pure: callers pass the token, its kuromoji morphemes and the candidate
 * JMdict rows. Ranking follows the app's JMDictStore where it matters most:
 * reading agreement for kanji surfaces, the "usually written in kana" rule
 * and its pins (する → 為る), then highest score. kuromoji's part of speech
 * filters out same-reading entries of the wrong kind (の → 乃, not 野).
 */

import { isKanaOnly, toHiragana } from "@/lib/site-scenes/kana";

export type DictRow = {
  id: number;
  sequence: number;
  expression: string;
  reading: string;
  primaryReading: string | null;
  glossary: string;
  tags: string | null;
  score: number;
};

/** The parts of a kuromoji (IPADIC) morpheme the resolver uses. */
export type Morpheme = {
  surface: string;
  pos: string; // 名詞, 動詞, 助詞 …
  posDetail1: string; // 一般, 代名詞, 形容動詞語幹 … ("*" when none)
  basicForm: string; // "*" when unknown
  reading: string | null; // katakana; null when unknown
};

export type WordClass =
  | "noun"
  | "pronoun"
  | "number"
  | "verb"
  | "adjective"
  | "adverb"
  | "particle"
  | "auxiliary"
  | "interjection"
  | "conjunction"
  | "prefix"
  | "suffix"
  | "other";

export type ResolvedGloss = {
  base?: string;
  pos: string;
  meaning: string;
  /**
   * JMdict's reading when the token itself is the headword (一個 → いっこ).
   * Better than kuromoji's per-morpheme concatenation (いちこ).
   */
  reading?: string;
  match: "exact" | "lemma" | "head";
  sequence: number;
};

export type GlossOverride = {
  /** Token text the override was written for; a mismatch voids it. */
  surface: string;
  reading?: string;
  base?: string;
  pos?: string;
  meaning?: string;
};

export const MEANING_MAX_CHARS = 40;

// JMDictStore.pinnedKanaHeadwords / kanaPreferenceExclusions.
const PINNED_KANA_HEADWORDS: Record<string, string> = {
  いる: "居る",
  ある: "有る",
  なる: "成る",
  する: "為る",
};
const KANA_PREFERENCE_EXCLUSIONS = new Set(["ます", "して", "だし"]);

// build_jmdict.py writes some JMdict entities as their (truncated) English
// descriptions instead of codes. Longest phrases first.
const TAG_PHRASES: Array<[string, string]> = [
  ["word usually written using kana alone", "uk"],
  ["expressions (phrases", "exp"],
  ["noun or participle w", "vs"],
  ["nouns which may take", "adj-no"],
  ["'taru' adjective", "adj-t"],
  ["pre-noun adjectival", "adj-pn"],
  ["auxiliary adjective", "aux-adj"],
  ["auxiliary verb", "aux-v"],
  ["auxiliary", "aux"],
  ["copula", "cop"],
  ["interjection", "int"],
  ["conjunction", "conj"],
  ["particle", "prt"],
  ["pronoun", "pn"],
  ["counter", "ctr"],
  ["prefix", "pref"],
  ["suffix", "suf"],
];

const CODE_RE =
  /^(n|n-adv|n-pr|n-pref|n-suf|n-t|v1|v1-s|v2[a-z-]*|v4[a-z]|v5[a-z-]*|vk|vn|vr|vs|vs-c|vs-i|vs-s|vz|adj-[a-z]+|adv|adv-to|prt|int|conj|pn|pref|suf|ctr|num|aux|aux-v|aux-adj|cop|exp|uk)$/;

/** Normalized JMdict codes for a row's tag string ("v1", "prt", "uk" …). */
export function tagCodes(tags: string | null | undefined): Set<string> {
  const codes = new Set<string>();
  let rest = (tags ?? "").toLowerCase();
  for (const [phrase, code] of TAG_PHRASES) {
    if (rest.includes(phrase)) {
      codes.add(code);
      rest = rest.split(phrase).join(" ");
    }
  }
  for (const word of rest.split(/\s+/)) {
    if (CODE_RE.test(word)) codes.add(word);
  }
  return codes;
}

function isVerbCode(code: string): boolean {
  return /^v(1|2|4|5|k|n|r|z|s-)/.test(code);
}

/** Coarse class of a kuromoji morpheme. */
export function wordClass(morpheme: Morpheme): WordClass {
  switch (morpheme.pos) {
    case "名詞":
      if (morpheme.posDetail1 === "代名詞") return "pronoun";
      if (morpheme.posDetail1 === "数") return "number";
      if (morpheme.posDetail1 === "形容動詞語幹") return "adjective";
      if (morpheme.posDetail1 === "接尾") return "suffix";
      return "noun";
    case "動詞":
      return "verb";
    case "形容詞":
    case "連体詞":
      return "adjective";
    case "副詞":
      return "adverb";
    case "助詞":
      return "particle";
    case "助動詞":
      return "auxiliary";
    case "感動詞":
    case "フィラー":
      return "interjection";
    case "接続詞":
      return "conjunction";
    case "接頭詞":
      return "prefix";
    default:
      return "other";
  }
}

/** Whether a JMdict sense with these codes can be the given kind of word. */
export function codesMatchClass(codes: Set<string>, cls: WordClass): boolean {
  const has = (...list: string[]) => list.some((code) => codes.has(code));
  switch (cls) {
    case "noun":
      return has("n", "n-adv", "n-t", "n-pr", "n-suf", "n-pref", "vs", "pn", "num", "ctr");
    case "pronoun":
      return has("pn", "n");
    case "number":
      return has("num", "n", "ctr");
    case "verb":
      return [...codes].some(isVerbCode);
    case "adjective":
      return [...codes].some((code) => code.startsWith("adj-"));
    case "adverb":
      return has("adv", "adv-to");
    case "particle":
      return has("prt", "conj");
    case "auxiliary":
      return has("aux", "aux-v", "aux-adj", "cop");
    case "interjection":
      return has("int");
    case "conjunction":
      return has("conj", "prt");
    case "prefix":
      return has("pref");
    case "suffix":
      return has("suf", "n-suf", "ctr");
    case "other":
      return false;
  }
}

const CLASS_LABEL: Record<Exclude<WordClass, "other">, string> = {
  noun: "noun",
  pronoun: "pronoun",
  number: "number",
  verb: "verb",
  adjective: "adjective",
  adverb: "adverb",
  particle: "particle",
  auxiliary: "auxiliary",
  interjection: "interjection",
  conjunction: "conjunction",
  prefix: "prefix",
  suffix: "suffix",
};

const CODE_LABEL_ORDER: Array<[(code: string) => boolean, string]> = [
  [(code) => code === "exp", "expression"],
  [isVerbCode, "verb"],
  [(code) => code.startsWith("adj-") && code !== "adj-no", "adjective"],
  [(code) => code === "n" || code.startsWith("n-") || code === "vs", "noun"],
  [(code) => code === "pn", "pronoun"],
  [(code) => code === "adv" || code === "adv-to", "adverb"],
  [(code) => code === "prt", "particle"],
  [(code) => ["aux", "aux-v", "aux-adj", "cop"].includes(code), "auxiliary"],
  [(code) => code === "int", "interjection"],
  [(code) => code === "conj", "conjunction"],
  [(code) => code === "num", "number"],
  [(code) => code === "ctr", "counter"],
  [(code) => code === "pref", "prefix"],
  [(code) => code === "suf", "suffix"],
];

/** Plain English part of speech for the chosen sense. Never empty. */
export function englishPos(params: {
  codes: Set<string>;
  cls: WordClass | null;
  multiMorpheme: boolean;
}): string {
  const { codes, cls, multiMorpheme } = params;
  if (multiMorpheme && codes.has("exp")) return "expression";
  if (cls && cls !== "other" && codesMatchClass(codes, cls)) {
    return CLASS_LABEL[cls];
  }
  for (const [test, label] of CODE_LABEL_ORDER) {
    if ([...codes].some(test)) return label;
  }
  if (cls && cls !== "other") return CLASS_LABEL[cls];
  return multiMorpheme ? "expression" : "word";
}

/** First sense's glosses, joined while they fit in ~40 characters. */
export function shortMeaning(glossary: string): string {
  const items = glossary
    .split(/;\s*/)
    .map((item) => item.trim())
    .filter(Boolean);
  if (items.length === 0) return "";
  let out = items[0];
  for (let index = 1; index < items.length && index < 3; index++) {
    const next = `${out}; ${items[index]}`;
    if (next.length > MEANING_MAX_CHARS) break;
    out = next;
  }
  if (out.length <= MEANING_MAX_CHARS) return out;
  out = out.replace(/\s*\([^)]*\)/g, "").trim();
  if (out.length <= MEANING_MAX_CHARS) return out;
  const cut = out.slice(0, MEANING_MAX_CHARS - 1);
  const space = cut.lastIndexOf(" ");
  return `${(space > 10 ? cut.slice(0, space) : cut).replace(/[\s,;]+$/, "")}…`;
}

function displayReading(row: DictRow): string {
  const primary = row.primaryReading?.trim();
  return primary ? primary : row.reading;
}

function isUsuallyKana(row: DictRow): boolean {
  return tagCodes(row.tags).has("uk");
}

function hasKanji(text: string): boolean {
  return /\p{Script=Han}/u.test(text);
}

function kindOf(row: DictRow): string {
  const codes = tagCodes(row.tags);
  if ([...codes].some(isVerbCode)) return "verb";
  if (codes.has("adj-i")) return "adj-i";
  if (codes.has("adj-na")) return "adj-na";
  if (codes.has("n")) return "n";
  return [...codes][0] ?? "";
}

/**
 * Port of JMDictStore.preferredKanaSequence: the entry that owns a kana
 * `surface` as its reading (ここ → 此処), or null when it is a toss-up.
 */
export function preferredKanaSequence(
  surface: string,
  rows: DictRow[]
): number | null {
  if (!isKanaOnly(surface) || rows.length === 0) return null;
  if (KANA_PREFERENCE_EXCLUSIONS.has(surface)) return null;

  const pinned = PINNED_KANA_HEADWORDS[surface];
  if (pinned) {
    const row = rows.find((candidate) => candidate.expression === pinned);
    if (row) return row.sequence;
  }

  const sameSpellingScore = Math.max(
    0,
    ...rows.filter((row) => row.expression === surface).map((row) => row.score)
  );
  if (sameSpellingScore > 0) return null;

  type Candidate = { sequence: number; score: number; usuallyKana: boolean; kind: string };
  const bySequence = new Map<number, Candidate>();
  for (const row of [...rows].sort((a, b) => a.id - b.id)) {
    if (row.expression === surface) continue;
    if (row.reading !== surface && row.primaryReading !== surface) continue;
    const existing = bySequence.get(row.sequence);
    if (existing) {
      existing.score = Math.max(existing.score, row.score);
      existing.usuallyKana ||= isUsuallyKana(row);
    } else {
      bySequence.set(row.sequence, {
        sequence: row.sequence,
        score: row.score,
        usuallyKana: isUsuallyKana(row),
        kind: kindOf(row),
      });
    }
  }
  const common = [...bySequence.values()].filter((c) => c.score > 0);
  const ranked = common
    .filter((c) => c.usuallyKana)
    .sort((a, b) => b.score - a.score);
  const top = ranked[0];
  if (!top) return null;
  if (ranked.length > 1 && top.score < ranked[1].score * 2) return null;
  const outranked = common.some(
    (c) => !c.usuallyKana && c.kind === top.kind && c.score * 2 > top.score * 3
  );
  return outranked ? null : top.sequence;
}

/** JMdict spellings and readings to fetch for one token. */
export function lookupForms(params: {
  surface: string;
  morphemes: Morpheme[];
}): { expressions: string[]; readings: string[] } {
  const expressions = new Set<string>([params.surface]);
  const readings = new Set<string>();
  const lemma = lemmaFor(params.surface, params.morphemes);
  if (lemma) expressions.add(lemma);
  const head = headFallback(params.surface, params.morphemes);
  if (head) expressions.add(head.surface);
  for (const form of expressions) {
    if (isKanaOnly(form)) {
      readings.add(form);
      readings.add(toHiragana(form));
    }
  }
  return { expressions: [...expressions], readings: [...readings] };
}

const INFLECTING = new Set<WordClass>(["verb", "adjective", "auxiliary"]);

function headMorpheme(morphemes: Morpheme[]): Morpheme | null {
  const content = morphemes.find(
    (morpheme) => morpheme.pos !== "記号" && morpheme.pos !== "接頭詞"
  );
  return content ?? morphemes[0] ?? null;
}

/** Morphemes that spell exactly `surface`, in order; null otherwise. */
function joinsTo(surface: string, morphemes: Morpheme[]): boolean {
  return morphemes.map((m) => m.surface).join("") === surface;
}

/**
 * Dictionary form of the token: everything before its first inflecting
 * piece, then that piece's basic form. 食べたい → 食べる,
 * 気をつけて → 気をつける.
 */
function lemmaFor(surface: string, morphemes: Morpheme[]): string | null {
  if (!joinsTo(surface, morphemes)) return null;
  const index = morphemes.findIndex((m) => INFLECTING.has(wordClass(m)));
  if (index < 0) return null;
  const basic = morphemes[index].basicForm;
  if (!basic || basic === "*") return null;
  const lemma =
    morphemes
      .slice(0, index)
      .map((m) => m.surface)
      .join("") + basic;
  return lemma === surface ? null : lemma;
}

/**
 * Last resort for a word with something attached (ここで, お茶を): the
 * first content morpheme on its own, like the app's tail trim.
 */
function headFallback(surface: string, morphemes: Morpheme[]): Morpheme | null {
  const content = morphemes.filter((m) => m.pos !== "記号");
  if (content.length < 2 || !joinsTo(surface, morphemes)) return null;
  const head = headMorpheme(morphemes);
  if (!head) return null;
  const cls = wordClass(head);
  if (cls === "particle" || cls === "auxiliary" || cls === "other") return null;
  return head;
}

function rowsMatchingSpelling(rows: DictRow[], form: string): DictRow[] {
  const kana = isKanaOnly(form);
  const hiragana = toHiragana(form);
  return rows.filter(
    (row) =>
      row.expression === form ||
      (kana &&
        (row.reading === form ||
          row.reading === hiragana ||
          row.primaryReading === form ||
          row.primaryReading === hiragana))
  );
}

function choose(params: {
  form: string;
  rows: DictRow[];
  cls: WordClass | null;
  posFilter: boolean;
}): { sequence: number; senses: DictRow[] } | null {
  const { form, rows, cls } = params;
  if (rows.length === 0) return null;
  let pool = rows;
  if (params.posFilter && cls && cls !== "other") {
    const sequences = new Set(
      rows
        .filter((row) => codesMatchClass(tagCodes(row.tags), cls))
        .map((row) => row.sequence)
    );
    if (sequences.size > 0) {
      pool = rows.filter((row) => sequences.has(row.sequence));
    } else if (isKanaOnly(form)) {
      // Kana spellings are shared by unrelated words (あ → 亜 "sub-"). With
      // no entry of the right kind, a miss beats a wrong word.
      return null;
    }
  }
  const sequence =
    preferredKanaSequence(form, pool) ??
    [...pool].sort((a, b) => b.score - a.score || a.id - b.id)[0].sequence;
  const senses = pool
    .filter((row) => row.sequence === sequence)
    .sort((a, b) => a.id - b.id);
  return { sequence, senses };
}

function pickSense(senses: DictRow[], cls: WordClass | null): DictRow {
  if (cls && cls !== "other") {
    const matching = senses.find((row) =>
      codesMatchClass(tagCodes(row.tags), cls)
    );
    if (matching) return matching;
  }
  return senses[0];
}

/**
 * Base form, part of speech and short meaning for one token, or null when
 * JMdict has nothing trustworthy (the caller then needs an override).
 */
export function resolveGloss(params: {
  surface: string;
  /** How the token is read here, if known. */
  reading: string | null;
  /**
   * True for a reading someone checked (working copy, override). kuromoji's
   * concatenated guess is false: it misses sound changes (一個 → いちこ).
   */
  readingTrusted: boolean;
  morphemes: Morpheme[];
  rows: DictRow[];
}): ResolvedGloss | null {
  const { surface, morphemes } = params;
  const reading = params.reading ? toHiragana(params.reading) : null;
  const head = headMorpheme(morphemes);
  const cls = head ? wordClass(head) : null;
  const multiMorpheme =
    morphemes.filter((morpheme) => morpheme.pos !== "記号").length > 1;

  const build = (
    picked: { sequence: number; senses: DictRow[] },
    match: ResolvedGloss["match"],
    base?: string,
    senseClass: WordClass | null = cls,
    multi: boolean = multiMorpheme
  ): ResolvedGloss | null => {
    const sense = pickSense(picked.senses, senseClass);
    // POS carries forward across senses in JMdict; use the first tagged one.
    const tagged =
      [sense, ...picked.senses].find((row) => tagCodes(row.tags).size > 0) ??
      sense;
    const meaning = shortMeaning(sense.glossary);
    if (!meaning) return null;
    const dictReading = toHiragana(displayReading(sense));
    return {
      ...(base && base !== surface ? { base } : {}),
      pos: englishPos({
        codes: tagCodes(tagged.tags),
        cls: senseClass,
        multiMorpheme: multi,
      }),
      meaning,
      ...(match === "exact" && hasKanji(surface) && dictReading
        ? { reading: dictReading }
        : {}),
      match,
      sequence: picked.sequence,
    };
  };

  // 1. The token as written. A kanji spelling must agree with how it is
  // read here (a written headword can also be another word's reading).
  let exact = rowsMatchingSpelling(params.rows, surface);
  if (hasKanji(surface) && reading && params.readingTrusted) {
    exact = exact.filter((row) => toHiragana(displayReading(row)) === reading);
  }
  const exactPick = choose({
    form: surface,
    rows: exact,
    cls,
    // A whole multi-morpheme token found as one headword is its own
    // expression (いらっしゃいませ); kuromoji's head class does not apply.
    posFilter: !multiMorpheme,
  });
  if (exactPick) return build(exactPick, "exact");

  // 2. Dictionary form (食べたい → 食べる, 気をつけて → 気をつける).
  const lemma = lemmaFor(surface, morphemes);
  if (lemma) {
    let lemmaRows = rowsMatchingSpelling(params.rows, lemma);
    if (reading) {
      // kuromoji can pick the wrong verb (熱っ → 熱る ほてる). Its reading
      // must at least start like the token's.
      lemmaRows = lemmaRows.filter(
        (row) => toHiragana(displayReading(row))[0] === reading[0]
      );
    }
    const lemmaPick = choose({
      form: lemma,
      rows: lemmaRows,
      cls,
      // 気をつける is an expression, not a noun like its head 気.
      posFilter: !(multiMorpheme && lemmaRows.some((row) => tagCodes(row.tags).has("exp"))),
    });
    if (lemmaPick) return build(lemmaPick, "lemma", lemma);
  }

  // 3. The word with something attached (ここで → ここ).
  const attached = headFallback(surface, morphemes);
  if (!attached) return null;
  const headClass = wordClass(attached);
  const headPick = choose({
    form: attached.surface,
    rows: rowsMatchingSpelling(params.rows, attached.surface),
    cls: headClass,
    posFilter: true,
  });
  if (!headPick) return null;
  const headBase =
    attached.basicForm && attached.basicForm !== "*"
      ? attached.basicForm
      : attached.surface;
  return build(headPick, "head", headBase, headClass, false);
}

/** Valid override map from the token_glosses column; bad entries dropped. */
export function parseGlossOverrides(raw: unknown): Map<string, GlossOverride> {
  const out = new Map<string, GlossOverride>();
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return out;
  for (const [key, value] of Object.entries(raw as Record<string, unknown>)) {
    if (!/^\d+:\d+$/.test(key)) continue;
    if (!value || typeof value !== "object") continue;
    const entry = value as Record<string, unknown>;
    if (typeof entry.surface !== "string" || !entry.surface) continue;
    const text = (field: string) => {
      const v = entry[field];
      return typeof v === "string" && v.trim() ? v.trim() : undefined;
    };
    const override: GlossOverride = { surface: entry.surface };
    const reading = text("reading");
    const base = text("base");
    const pos = text("pos");
    const meaning = text("meaning");
    if (reading) override.reading = reading;
    if (base) override.base = base;
    if (pos) override.pos = pos;
    if (meaning) override.meaning = meaning;
    out.set(key, override);
  }
  return out;
}

export function overrideKey(lineIndex: number, tokenIndex: number): string {
  return `${lineIndex}:${tokenIndex}`;
}

/**
 * Final dictionary fields for a token: override fields win one by one over
 * the automatic pass. Null when meaning or pos is still missing.
 */
export function mergeGloss(params: {
  surface: string;
  automatic: ResolvedGloss | null;
  override: GlossOverride | undefined;
}): { base?: string; pos: string; meaning: string } | null {
  const override =
    params.override && params.override.surface === params.surface
      ? params.override
      : undefined;
  const pos = override?.pos ?? params.automatic?.pos;
  const meaning = override?.meaning ?? params.automatic?.meaning;
  if (!pos || !meaning) return null;
  const base = override?.base ?? params.automatic?.base;
  return {
    ...(base && base !== params.surface ? { base } : {}),
    pos,
    meaning,
  };
}
