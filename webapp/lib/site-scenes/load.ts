import { asc, eq, inArray, or, sql } from "drizzle-orm";
import { db } from "@/lib/db/client";
import {
  curriculumUnit,
  dialogueCollection,
  dialogueScenario,
  jmdictEntry,
  ttsVariant,
} from "@/lib/db/schema";
import { toLearnerExportableScenarios } from "@/lib/dialogue/public-api";
import {
  lineSwitchSecondsFromMarks,
  parsePublishedTokenSync,
  parseVariantTokenSync,
} from "@/lib/dialogue/token-sync";
import type { DictRowFetcher } from "@/lib/site-scenes/assemble";
import { isWebFreeAt, type SceneSource } from "@/lib/site-scenes/build";

/** Scenes flagged web-free whose window includes `now`. Read-only. */
export async function loadSiteSceneSources(now: Date): Promise<SceneSource[]> {
  const flagged = await db.query.dialogueScenario.findMany({
    where: eq(dialogueScenario.webFree, true),
    orderBy: [asc(dialogueScenario.id)],
  });
  return sceneSourcesFor(
    flagged.filter((scenario) => isWebFreeAt(now, scenario))
  );
}

/** Builder input for these scenario rows (karaoke, timing, unit level). */
export async function sceneSourcesFor(
  scenarios: (typeof dialogueScenario.$inferSelect)[]
): Promise<SceneSource[]> {
  if (scenarios.length === 0) return [];

  const collectionIds = [...new Set(scenarios.map((s) => s.collectionId))];
  const variantIds = [
    ...new Set(
      scenarios
        .map((s) => s.publishedVariantId)
        .filter((id): id is string => !!id)
    ),
  ];
  const [collections, variants, learner] = await Promise.all([
    db.query.dialogueCollection.findMany({
      where: inArray(dialogueCollection.id, collectionIds),
      columns: { id: true, unitId: true, thumbnailUrl: true },
    }),
    variantIds.length
      ? db.query.ttsVariant.findMany({
          where: inArray(ttsVariant.id, variantIds),
          columns: {
            id: true,
            tokenSync: true,
            dialogueLineSwitchSamples: true,
            trimSampleLower: true,
            sampleRate: true,
          },
        })
      : Promise.resolve([]),
    // Same karaoke and duration the app's learner JSON carries.
    toLearnerExportableScenarios(scenarios),
  ]);
  const unitIds = [
    ...new Set(
      collections.map((c) => c.unitId).filter((id): id is string => !!id)
    ),
  ];
  const units = unitIds.length
    ? await db.query.curriculumUnit.findMany({
        where: inArray(curriculumUnit.id, unitIds),
        columns: { id: true, jlptLevel: true },
      })
    : [];

  const collectionById = new Map(collections.map((c) => [c.id, c]));
  const unitById = new Map(units.map((u) => [u.id, u]));
  const variantById = new Map(variants.map((v) => [v.id, v]));
  const learnerById = new Map(learner.map((s) => [s.id, s]));

  return scenarios.map((scenario): SceneSource => {
    const collection = collectionById.get(scenario.collectionId);
    const unit = collection?.unitId ? unitById.get(collection.unitId) : undefined;
    const variant = scenario.publishedVariantId
      ? variantById.get(scenario.publishedVariantId)
      : undefined;
    const exported = learnerById.get(scenario.id);
    return {
      id: scenario.id,
      menuTitle: scenario.menuTitle,
      webPlace: scenario.webPlace,
      webSituation: scenario.webSituation,
      thumbnailUrl: scenario.thumbnailUrl,
      collectionThumbnailUrl: collection?.thumbnailUrl ?? null,
      publishedAudioUrl: scenario.publishedAudioUrl,
      grammarPointIds: scenario.grammarPointIds,
      lines: scenario.lines,
      jlptLevel: unit?.jlptLevel ?? null,
      tokenSync: parsePublishedTokenSync(exported?.tokenSync ?? null),
      durationSeconds: exported?.durationSeconds ?? null,
      lineSwitchSeconds: variant
        ? lineSwitchSecondsFromMarks({
            markSamples: variant.dialogueLineSwitchSamples,
            trimSampleLower: variant.trimSampleLower,
            sampleRate: variant.sampleRate,
          })
        : [],
      workingTokenSync: variant ? parseVariantTokenSync(variant.tokenSync) : null,
      tokenGlosses: scenario.tokenGlosses,
    };
  });
}

export const fetchJmdictRows: DictRowFetcher = async ({ expressions, readings }) => {
  const conditions = [
    expressions.length ? inArray(jmdictEntry.expression, expressions) : undefined,
    readings.length ? inArray(jmdictEntry.reading, readings) : undefined,
    readings.length ? inArray(jmdictEntry.primaryReading, readings) : undefined,
  ].filter((condition) => condition !== undefined);
  if (conditions.length === 0) return [];
  return db.select().from(jmdictEntry).where(or(...conditions));
};

/** False until `pnpm db:load-jmdict` has filled jmdict_entry. */
export async function isJmdictLoaded(): Promise<boolean> {
  const [row] = await db
    .select({ one: sql<number>`1` })
    .from(jmdictEntry)
    .limit(1);
  return !!row;
}
