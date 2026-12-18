/**
 * Morphology + dictionary pass over a batch of scene sources, then the pure
 * builder. No database import: the route passes a Postgres row fetcher, and
 * scripts/site-scenes-preview.ts passes one over the app's jmdict.sqlite.
 */

import {
  buildSiteScene,
  indexDictRows,
  type SceneSource,
  type SceneStats,
  type SiteScenesResponse,
} from "@/lib/site-scenes/build";
import { lookupForms, type DictRow } from "@/lib/site-scenes/glosses";
import {
  analyzeLine,
  loadTokenizer,
  morphologyForTokens,
  type TokenMorphology,
} from "@/lib/site-scenes/morphology";

export type AssembledSiteScenes = SiteScenesResponse & {
  /** Server-side only: per-slug dictionary coverage. */
  stats: Record<string, SceneStats>;
  /** Server-side only: scenario id → override keys still missing a gloss. */
  missingGlosses: Record<string, Array<{ key: string; surface: string }>>;
};

export type DictRowFetcher = (forms: {
  expressions: string[];
  readings: string[];
}) => Promise<DictRow[]>;

export async function assembleSiteScenes(params: {
  sources: SceneSource[];
  fetchRows: DictRowFetcher;
  now?: Date;
}): Promise<AssembledSiteScenes> {
  const tokenizer = await loadTokenizer();

  const morphologyBySource = params.sources.map((source) =>
    (source.tokenSync?.lines ?? []).map(
      (line): TokenMorphology[] | null =>
        morphologyForTokens({
          text: line.text,
          tokens: line.tokens.map((token) => token.text),
          lineMorphemes: analyzeLine(tokenizer, line.text),
        })
    )
  );

  const expressions = new Set<string>();
  const readings = new Set<string>();
  params.sources.forEach((source, sourceIndex) => {
    source.tokenSync?.lines.forEach((line, lineIndex) => {
      const morphology = morphologyBySource[sourceIndex][lineIndex];
      line.tokens.forEach((token, tokenIndex) => {
        const forms = lookupForms({
          surface: token.text,
          morphemes: morphology?.[tokenIndex]?.morphemes ?? [],
        });
        forms.expressions.forEach((form) => expressions.add(form));
        forms.readings.forEach((form) => readings.add(form));
      });
    });
  });
  const rows =
    expressions.size + readings.size > 0
      ? await params.fetchRows({
          expressions: [...expressions],
          readings: [...readings],
        })
      : [];
  const lookup = indexDictRows(rows);

  const response: AssembledSiteScenes = {
    generatedAt: (params.now ?? new Date()).toISOString(),
    scenes: [],
    skipped: [],
    stats: {},
    missingGlosses: {},
  };
  params.sources.forEach((source, sourceIndex) => {
    const result = buildSiteScene(source, {
      morphology: morphologyBySource[sourceIndex],
      lookup,
    });
    if (result.ok) {
      response.scenes.push(result.scene);
      response.stats[result.scene.slug] = result.stats;
    } else {
      response.skipped.push(result.skipped);
      if (result.missingGlosses) {
        response.missingGlosses[source.id] = result.missingGlosses;
      }
    }
  });
  return response;
}
