// Dry run of GET /api/site/scenes for chosen scenes, before they are flagged
// and before jmdict_entry is loaded. Read-only: reads Postgres (existing
// columns only) and the app's shizen/jmdict.sqlite, writes nothing.
//
//   pnpm site:scenes-preview festival-day/takoyaki-booth \
//     --place festival --situation "Kaito buys takoyaki at a festival stall." \
//     [--json out.json] [--sqlite ../shizen/jmdict.sqlite]
//
// Prints each scene's dictionary coverage and every token's gloss, so wrong
// meanings can be spotted and fixed with token_glosses overrides.
import { writeFileSync } from "node:fs";
import path from "node:path";
import { inArray } from "drizzle-orm";
import { closeStandaloneDb, db } from "../lib/db/standalone-client";
import { dialogueScenario } from "../lib/db/schema";
import { assembleSiteScenes } from "../lib/site-scenes/assemble";
import { sceneSourcesFor } from "../lib/site-scenes/load";
import { openJmdictSqlite } from "../lib/site-scenes/sqlite-dict";

function flag(name: string): string | undefined {
  const index = process.argv.indexOf(name);
  return index >= 0 ? process.argv[index + 1] : undefined;
}

const ids = process.argv
  .slice(2)
  .filter((arg, index, all) => !arg.startsWith("--") && !all[index - 1]?.startsWith("--"));

async function main() {
  if (ids.length === 0) throw new Error("Pass one or more scenario ids.");
  // Explicit columns: this runs before migration 0027 adds the web_* ones.
  const rows = await db
    .select({
      id: dialogueScenario.id,
      collectionId: dialogueScenario.collectionId,
      orderIndex: dialogueScenario.orderIndex,
      menuTitle: dialogueScenario.menuTitle,
      menuSubtitle: dialogueScenario.menuSubtitle,
      japanese: dialogueScenario.japanese,
      romaji: dialogueScenario.romaji,
      english: dialogueScenario.english,
      targetSubstring: dialogueScenario.targetSubstring,
      audioKey: dialogueScenario.audioKey,
      publishedAudioUrl: dialogueScenario.publishedAudioUrl,
      publishedVariantId: dialogueScenario.publishedVariantId,
      publishedContentHash: dialogueScenario.publishedContentHash,
      publishedAt: dialogueScenario.publishedAt,
      grammarPointIds: dialogueScenario.grammarPointIds,
      setting: dialogueScenario.setting,
      thumbnailUrl: dialogueScenario.thumbnailUrl,
      thumbnailSmallUrl: dialogueScenario.thumbnailSmallUrl,
      lines: dialogueScenario.lines,
      highlights: dialogueScenario.highlights,
      quiz: dialogueScenario.quiz,
      tokenSync: dialogueScenario.tokenSync,
      ambienceAssetId: dialogueScenario.ambienceAssetId,
      ambienceGainDb: dialogueScenario.ambienceGainDb,
      ambienceOffsetSeconds: dialogueScenario.ambienceOffsetSeconds,
      ambienceLayers: dialogueScenario.ambienceLayers,
      publishedAmbienceHash: dialogueScenario.publishedAmbienceHash,
      sourceScript: dialogueScenario.sourceScript,
      updatedAt: dialogueScenario.updatedAt,
    })
    .from(dialogueScenario)
    .where(inArray(dialogueScenario.id, ids));
  const missing = ids.filter((id) => !rows.some((row) => row.id === id));
  if (missing.length) throw new Error(`Not found: ${missing.join(", ")}`);

  const scenarios = rows.map((row) => ({
    ...row,
    webFree: true,
    webFreeFrom: null,
    webFreeUntil: null,
    webPlace: flag("--place") ?? null,
    webSituation: flag("--situation") ?? null,
    tokenGlosses: null,
  }));
  const dict = openJmdictSqlite(
    path.resolve(flag("--sqlite") ?? path.join(process.cwd(), "../shizen/jmdict.sqlite"))
  );
  const sources = await sceneSourcesFor(scenarios);
  const first = await assembleSiteScenes({ sources, fetchRows: dict.fetchRows });
  // Show every token even for scenes skipped for missing glosses: rerun with
  // a visible placeholder in those slots (preview only; never stored).
  const placeholders = Object.keys(first.missingGlosses).length > 0;
  const result = placeholders
    ? await assembleSiteScenes({
        sources: sources.map((source) => ({
          ...source,
          tokenGlosses: Object.fromEntries(
            (first.missingGlosses[source.id] ?? []).map(({ key, surface }) => [
              key,
              { surface, pos: "?", meaning: "⟨MISSING — needs override⟩" },
            ])
          ),
        })),
        fetchRows: dict.fetchRows,
      })
    : first;
  dict.close();
  for (const [id, keys] of Object.entries(first.missingGlosses)) {
    console.log(`\n${id} needs overrides for: ${keys.map((k) => `${k.key} ${k.surface}`).join(", ")}`);
  }

  for (const scene of result.scenes) {
    const stats = result.stats[scene.slug];
    console.log(
      `\n${scene.slug}: ${stats.automatic}/${stats.tokens} tokens resolved automatically, ${stats.overridden} overridden`
    );
    for (const line of scene.lines) {
      console.log(`  ${line.id}. [${line.start.toFixed(2)}–${line.end.toFixed(2)}] ${line.speaker}: ${line.ja}`);
      for (const token of line.tokens) {
        console.log(
          `       ${token.surface}【${token.reading}】${token.base ? ` → ${token.base}` : ""}  ${token.pos}: ${token.meaning}`
        );
      }
    }
  }
  for (const skipped of result.skipped) {
    console.log(`\nSKIPPED ${skipped.id}: ${skipped.reason}`);
  }
  const out = flag("--json");
  if (out) {
    writeFileSync(out, JSON.stringify({ generatedAt: first.generatedAt, scenes: first.scenes, skipped: first.skipped }, null, 2));
    console.log(`\nWrote ${out}`);
  }
}

main()
  .catch((error) => {
    console.error(error);
    process.exitCode = 1;
  })
  // lib/db/client (via the learner export helpers) holds its own pool.
  .finally(async () => {
    await closeStandaloneDb();
    process.exit();
  });
