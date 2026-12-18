/**
 * Pure builder for the shizenapp.com scene export (GET /api/site/scenes).
 * Every output field is set by name — never spread a DB row — so Studio-only
 * data (sourceScript, delivery tags, setting notes, QA) cannot leak.
 *
 * Contract: shizen-site/lib/scenes.ts. Times are seconds on the published
 * audio file.
 */

import { exportLineWindows } from "@/lib/dialogue/token-sync";
import {
  isSpokenLine,
  type DialogueLine,
  type PublishedTokenSync,
  type VariantTokenSync,
} from "@/lib/dialogue/types";
import {
  lookupForms,
  mergeGloss,
  overrideKey,
  parseGlossOverrides,
  resolveGloss,
  type DictRow,
} from "@/lib/site-scenes/glosses";
import { isKanaOnly, toHiragana } from "@/lib/site-scenes/kana";
import type { TokenMorphology } from "@/lib/site-scenes/morphology";

export type SceneToken = {
  surface: string;
  reading: string;
  base?: string;
  pos: string;
  meaning: string;
  start: number;
  end: number;
};

export type SceneLine = {
  id: number;
  speaker: string;
  start: number;
  end: number;
  ja: string;
  en: string;
  tokens: SceneToken[];
};

export type Scene = {
  slug: string;
  title: string;
  place: string;
  level: string;
  situation: string;
  art: string;
  audio: string;
  grammar: string[];
  lines: SceneLine[];
};

export type SkippedScene = { id: string; reason: string };

export type SiteScenesResponse = {
  generatedAt: string;
  scenes: Scene[];
  skipped: SkippedScene[];
};

/** Exported only when flagged and `now` is inside the window; null bounds are open. */
export function isWebFreeAt(
  now: Date,
  scenario: {
    webFree: boolean;
    webFreeFrom: Date | null;
    webFreeUntil: Date | null;
  }
): boolean {
  if (!scenario.webFree) return false;
  if (scenario.webFreeFrom && now < scenario.webFreeFrom) return false;
  if (scenario.webFreeUntil && now >= scenario.webFreeUntil) return false;
  return true;
}

/**
 * Permanent site slug. Tail slugs repeat across collections (heading-home
 * ×5), so the collection is always part of it: festival-day-takoyaki-booth.
 */
export function siteSlug(scenarioId: string): string {
  return scenarioId.replace("/", "-");
}

export function normalizePlace(value: string | null | undefined): string | null {
  const tag = (value ?? "")
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "");
  return tag || null;
}

function round3(value: number): number {
  return Math.round(value * 1000) / 1000;
}

function isHttpsUrl(value: string | null | undefined): value is string {
  if (!value) return false;
  try {
    return new URL(value).protocol === "https:";
  } catch {
    return false;
  }
}

/**
 * Line windows on the published audio: the take's line-switch marks (same
 * rule as publish), else each line's first token start. The first line
 * starts at 0 and the last ends at the audio's duration.
 */
export function lineWindows(params: {
  tokenSync: PublishedTokenSync;
  lineSwitchSeconds: number[];
  durationSeconds: number;
}): Array<{ start: number; end: number }> {
  const count = params.tokenSync.lines.length;
  const fromMarks = exportLineWindows({
    lineSwitchSeconds: params.lineSwitchSeconds,
    spokenCount: count,
    durationSeconds: params.durationSeconds,
  });
  if (fromMarks) return fromMarks;
  const starts = params.tokenSync.lines.map((line, index) =>
    index === 0 ? 0 : line.tokens[0].startSeconds
  );
  return starts.map((start, index) => ({
    start,
    end: index + 1 < count ? starts[index + 1] : params.durationSeconds,
  }));
}

/** Token ends: the next token's start; the line's last token ends at the line's end. */
export function tokenTimes(
  starts: number[],
  lineEnd: number
): Array<{ start: number; end: number }> {
  return starts.map((start, index) => ({
    start,
    end: Math.max(start, index + 1 < starts.length ? starts[index + 1] : lineEnd),
  }));
}

export type SceneSource = {
  id: string; // "<collectionId>/<slug>"
  menuTitle: string;
  webPlace: string | null;
  webSituation: string | null;
  thumbnailUrl: string | null;
  collectionThumbnailUrl: string | null;
  publishedAudioUrl: string | null;
  grammarPointIds: string[];
  lines: unknown;
  jlptLevel: number | null;
  /** Learner karaoke (toLearnerExportableScenarios), same as the app's. */
  tokenSync: PublishedTokenSync | null;
  durationSeconds: number | null;
  lineSwitchSeconds: number[];
  /** Published take's working copy, for its per-token readings. */
  workingTokenSync: VariantTokenSync | null;
  tokenGlosses: unknown;
};

export type SceneStats = { tokens: number; automatic: number; overridden: number };

export type BuildResult =
  | { ok: true; scene: Scene; stats: SceneStats }
  | {
      ok: false;
      skipped: SkippedScene;
      /** Override keys a scene skipped for missing glosses still needs. */
      missingGlosses?: Array<{ key: string; surface: string }>;
    };

type SpokenRow = { speaker: string; japanese: string; english: string | null };

/** Spoken lines in TTS order — the same filter as scenarioLinesToConversation. */
export function spokenRows(lines: unknown): SpokenRow[] {
  if (!Array.isArray(lines)) return [];
  const out: SpokenRow[] = [];
  for (const line of lines as DialogueLine[]) {
    if (!isSpokenLine(line)) continue;
    const speaker = line.speaker.trim();
    const japanese = line.japanese.trim();
    if (!speaker || !japanese) continue;
    const english = line.english?.trim();
    out.push({ speaker, japanese, english: english ? english : null });
  }
  return out;
}

/** Index JMdict rows by spelling and reading for per-token lookups. */
export function indexDictRows(rows: DictRow[]) {
  const byKey = new Map<string, DictRow[]>();
  const add = (key: string, row: DictRow) => {
    const list = byKey.get(key);
    if (list) {
      if (!list.includes(row)) list.push(row);
    } else {
      byKey.set(key, [row]);
    }
  };
  for (const row of rows) {
    add(`e:${row.expression}`, row);
    add(`r:${row.reading}`, row);
    if (row.primaryReading) add(`r:${row.primaryReading}`, row);
  }
  return (forms: { expressions: string[]; readings: string[] }): DictRow[] => {
    const found = new Set<DictRow>();
    for (const form of forms.expressions) {
      for (const row of byKey.get(`e:${form}`) ?? []) found.add(row);
    }
    for (const form of forms.readings) {
      for (const row of byKey.get(`r:${form}`) ?? []) found.add(row);
    }
    return [...found];
  };
}

function workingReadingsFor(
  working: VariantTokenSync | null,
  lineIndex: number,
  published: PublishedTokenSync["lines"][number]
): (string | undefined)[] {
  const line = working?.lines[lineIndex];
  if (
    !line ||
    line.text !== published.text ||
    line.tokens.length !== published.tokens.length ||
    line.tokens.some((token, index) => token.text !== published.tokens[index].text)
  ) {
    return [];
  }
  return line.tokens.map((token) => {
    const reading = token.reading?.trim();
    return reading && isKanaOnly(reading) ? toHiragana(reading) : undefined;
  });
}

export function buildSiteScene(
  source: SceneSource,
  deps: {
    /** Per spoken line, per token; null when tokens could not be located. */
    morphology: (TokenMorphology[] | null)[];
    lookup: (forms: { expressions: string[]; readings: string[] }) => DictRow[];
  }
): BuildResult {
  const skip = (
    reason: string,
    missingGlosses?: Array<{ key: string; surface: string }>
  ): BuildResult => ({
    ok: false,
    skipped: { id: source.id, reason },
    ...(missingGlosses ? { missingGlosses } : {}),
  });

  if (!source.publishedAudioUrl) return skip("no published audio");
  if (!isHttpsUrl(source.publishedAudioUrl)) return skip("audio is not an https URL");
  const tokenSync = source.tokenSync;
  if (!tokenSync || tokenSync.lines.length === 0) return skip("no published karaoke");
  const rows = spokenRows(source.lines);
  if (
    rows.length !== tokenSync.lines.length ||
    rows.some((row, index) => row.japanese !== tokenSync.lines[index].text)
  ) {
    return skip("published karaoke does not match the lines");
  }
  if (!source.durationSeconds || source.durationSeconds <= 0) {
    return skip("no audio duration");
  }
  const place = normalizePlace(source.webPlace);
  if (!place) return skip("no place tag");
  const situation = source.webSituation?.trim();
  if (!situation) return skip("no situation");
  if (source.jlptLevel == null) return skip("no JLPT level");
  const art = source.thumbnailUrl ?? source.collectionThumbnailUrl;
  if (!isHttpsUrl(art)) return skip("no art");

  const missingEnglish = rows.findIndex((row) => !row.english);
  if (missingEnglish >= 0) return skip(`missing english: line ${missingEnglish + 1}`);

  const windows = lineWindows({
    tokenSync,
    lineSwitchSeconds: source.lineSwitchSeconds,
    durationSeconds: source.durationSeconds,
  });
  const overrides = parseGlossOverrides(source.tokenGlosses);
  const stats: SceneStats = { tokens: 0, automatic: 0, overridden: 0 };
  const missingReadings: string[] = [];
  const missingGlosses: string[] = [];
  const missingKeys: Array<{ key: string; surface: string }> = [];
  const lines: SceneLine[] = [];

  for (let lineIndex = 0; lineIndex < tokenSync.lines.length; lineIndex++) {
    const published = tokenSync.lines[lineIndex];
    const row = rows[lineIndex];
    const window = windows[lineIndex];
    const morphology = deps.morphology[lineIndex];
    if (!morphology || morphology.length !== published.tokens.length) {
      return skip(`tokens not found in line ${lineIndex + 1}`);
    }
    const workingReadings = workingReadingsFor(
      source.workingTokenSync,
      lineIndex,
      published
    );
    const times = tokenTimes(
      published.tokens.map((token) => token.startSeconds),
      window.end
    );
    const tokens: SceneToken[] = [];
    published.tokens.forEach((token, tokenIndex) => {
      stats.tokens += 1;
      const override = overrides.get(overrideKey(lineIndex, tokenIndex));
      const validOverride =
        override && override.surface === token.text ? override : undefined;
      const morph = morphology[tokenIndex];
      // Readings in order of trust: override, the take's working copy,
      // JMdict's reading of the exact headword, kuromoji's guess.
      const checkedReading =
        (validOverride?.reading ? toHiragana(validOverride.reading) : undefined) ??
        workingReadings[tokenIndex];
      const automatic = resolveGloss({
        surface: token.text,
        reading: checkedReading ?? morph.reading,
        readingTrusted: !!checkedReading,
        morphemes: morph.morphemes,
        rows: deps.lookup(
          lookupForms({ surface: token.text, morphemes: morph.morphemes })
        ),
      });
      const reading = checkedReading ?? automatic?.reading ?? morph.reading ?? undefined;
      if (!reading) missingReadings.push(token.text);
      const gloss = mergeGloss({
        surface: token.text,
        automatic,
        override: validOverride,
      });
      if (!gloss) {
        missingGlosses.push(token.text);
        missingKeys.push({ key: overrideKey(lineIndex, tokenIndex), surface: token.text });
        return;
      }
      if (validOverride && (validOverride.meaning || validOverride.pos || validOverride.base)) {
        stats.overridden += 1;
      } else {
        stats.automatic += 1;
      }
      tokens.push({
        surface: token.text,
        reading: reading ?? "",
        ...(gloss.base ? { base: gloss.base } : {}),
        pos: gloss.pos,
        meaning: gloss.meaning,
        start: round3(times[tokenIndex].start),
        end: round3(times[tokenIndex].end),
      });
    });
    lines.push({
      id: lineIndex + 1,
      speaker: row.speaker,
      start: round3(window.start),
      end: round3(window.end),
      ja: row.japanese,
      en: row.english!,
      tokens,
    });
  }

  if (missingReadings.length > 0) {
    return skip(`missing reading: ${[...new Set(missingReadings)].join(", ")}`);
  }
  if (missingGlosses.length > 0) {
    return skip(
      `missing gloss: ${[...new Set(missingGlosses)].join(", ")}`,
      missingKeys
    );
  }

  return {
    ok: true,
    stats,
    scene: {
      slug: siteSlug(source.id),
      title: source.menuTitle,
      place,
      level: `N${source.jlptLevel}`,
      situation,
      art,
      audio: source.publishedAudioUrl,
      grammar: [...source.grammarPointIds],
      lines,
    },
  };
}
