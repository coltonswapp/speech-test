/**
 * kuromoji (IPADIC) morphemes for karaoke tokens. Gives the site export a
 * dictionary form, part of speech and fallback reading without a model call.
 * The dictionary ships in node_modules/kuromoji/dict; next.config.ts traces
 * it into the /api/site/scenes function.
 */

import path from "node:path";
import kuromoji from "kuromoji";
import type { Morpheme } from "@/lib/site-scenes/glosses";
import { isKanaOnly, toHiragana } from "@/lib/site-scenes/kana";

type Tokenizer = kuromoji.Tokenizer<kuromoji.IpadicFeatures>;

let tokenizerPromise: Promise<Tokenizer> | null = null;

export function loadTokenizer(): Promise<Tokenizer> {
  tokenizerPromise ??= new Promise<Tokenizer>((resolve, reject) => {
    kuromoji
      .builder({
        dicPath: path.join(process.cwd(), "node_modules/kuromoji/dict"),
      })
      .build((error, tokenizer) => {
        if (error) {
          tokenizerPromise = null;
          reject(error);
        } else {
          resolve(tokenizer);
        }
      });
  });
  return tokenizerPromise;
}

type Span = { start: number; end: number };
type LineMorpheme = Morpheme & Span;

/** Character spans of `tokens` found in order inside `text`; null if one is missing. */
export function tokenSpans(text: string, tokens: string[]): Span[] | null {
  const spans: Span[] = [];
  let from = 0;
  for (const token of tokens) {
    const index = text.indexOf(token, from);
    if (index < 0) return null;
    spans.push({ start: index, end: index + token.length });
    from = index + token.length;
  }
  return spans;
}

export type TokenMorphology = {
  morphemes: Morpheme[];
  /** Hiragana from kuromoji when its morphemes line up with the token exactly. */
  reading: string | null;
};

/**
 * Morphemes for each token of one line. A morpheme belongs to every token
 * it overlaps; a reading is only offered when the token starts and ends on
 * morpheme boundaries (a straddling morpheme's reading cannot be split).
 */
export function morphologyForTokens(params: {
  text: string;
  tokens: string[];
  lineMorphemes: LineMorpheme[];
}): TokenMorphology[] | null {
  const spans = tokenSpans(params.text, params.tokens);
  if (!spans) return null;
  return spans.map((span, index) => {
    const surface = params.tokens[index];
    const overlapping = params.lineMorphemes.filter(
      (m) => m.start < span.end && m.end > span.start
    );
    const aligned =
      overlapping.length > 0 &&
      overlapping[0].start === span.start &&
      overlapping[overlapping.length - 1].end === span.end;
    let reading: string | null = null;
    if (isKanaOnly(surface)) {
      reading = toHiragana(surface);
    } else if (aligned && overlapping.every((m) => m.reading)) {
      reading = toHiragana(overlapping.map((m) => m.reading).join(""));
    }
    return {
      morphemes: overlapping.map((m) => ({
        surface: m.surface,
        pos: m.pos,
        posDetail1: m.posDetail1,
        basicForm: m.basicForm,
        reading: m.reading,
      })),
      reading,
    };
  });
}

export function analyzeLine(tokenizer: Tokenizer, text: string): LineMorpheme[] {
  return tokenizer.tokenize(text).map((m) => {
    const start = m.word_position - 1;
    return {
      surface: m.surface_form,
      pos: m.pos,
      posDetail1: m.pos_detail_1,
      basicForm: m.basic_form,
      reading: m.reading && m.reading !== "*" ? m.reading : null,
      start,
      end: start + m.surface_form.length,
    };
  });
}
