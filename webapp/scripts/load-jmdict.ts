// Copies the app's dictionary (shizen/jmdict.sqlite, built by
// scripts/build_jmdict.py) into Postgres `jmdict_entry`, which the site scene
// export (GET /api/site/scenes) reads for base forms, POS and meanings.
//
//   pnpm db:load-jmdict                      # dry run: row counts only
//   pnpm db:load-jmdict --write              # replace jmdict_entry's rows
//   pnpm db:load-jmdict --sqlite path/to/jmdict.sqlite --write
//
// Re-run after rebuilding jmdict.sqlite (new JMdict or supplement rows) so
// the website and the app keep reading the same data.
import path from "node:path";
import { sql } from "drizzle-orm";
import { closeStandaloneDb, db } from "../lib/db/standalone-client";
import { jmdictEntry } from "../lib/db/schema";
import { openJmdictSqlite } from "../lib/site-scenes/sqlite-dict";

const args = process.argv.slice(2);
const write = args.includes("--write");
const sqliteIndex = args.indexOf("--sqlite");
const file =
  sqliteIndex >= 0
    ? path.resolve(args[sqliteIndex + 1])
    : path.resolve(process.cwd(), "../shizen/jmdict.sqlite");

async function main() {
  const source = openJmdictSqlite(file);
  let total = 0;
  if (!write) {
    for (const batch of source.allRows()) total += batch.length;
    console.log(`${file}: ${total} rows. Dry run; pass --write to replace jmdict_entry.`);
    source.close();
    return;
  }
  await db.transaction(async (tx) => {
    await tx.execute(sql`TRUNCATE TABLE jmdict_entry`);
    for (const batch of source.allRows(2000)) {
      await tx.insert(jmdictEntry).values(batch);
      total += batch.length;
      if (total % 50000 < 2000) console.log(`  ${total} rows…`);
    }
  });
  source.close();
  console.log(`jmdict_entry: replaced with ${total} rows from ${file}.`);
}

main()
  .catch((error) => {
    console.error(error);
    process.exitCode = 1;
  })
  .finally(() => closeStandaloneDb());
