/**
 * Reads the app's shizen/jmdict.sqlite directly (node:sqlite). Used by the
 * load and preview scripts only; the deployed route reads jmdict_entry.
 */

import { DatabaseSync } from "node:sqlite";
import type { DictRowFetcher } from "@/lib/site-scenes/assemble";
import type { DictRow } from "@/lib/site-scenes/glosses";

type SqliteRow = {
  id: number;
  sequence: number;
  expression: string;
  reading: string;
  primary_reading: string | null;
  glossary: string;
  tags: string | null;
  score: number;
};

function toDictRow(row: SqliteRow): DictRow {
  return {
    id: Number(row.id),
    sequence: Number(row.sequence),
    expression: row.expression,
    reading: row.reading,
    primaryReading: row.primary_reading,
    glossary: row.glossary,
    tags: row.tags,
    score: Number(row.score ?? 0),
  };
}

export function openJmdictSqlite(file: string) {
  const database = new DatabaseSync(file, { readOnly: true });
  const fetchRows: DictRowFetcher = async ({ expressions, readings }) => {
    const out: DictRow[] = [];
    const seen = new Set<number>();
    const run = (sql: string, values: string[]) => {
      for (let i = 0; i < values.length; i += 500) {
        const chunk = values.slice(i, i + 500);
        const marks = chunk.map(() => "?").join(",");
        const groups = sql.split("$IN").length - 1;
        const rows = database
          .prepare(sql.replaceAll("$IN", `(${marks})`))
          .all(...Array.from({ length: groups }, () => chunk).flat()) as unknown as SqliteRow[];
        for (const row of rows) {
          if (seen.has(Number(row.id))) continue;
          seen.add(Number(row.id));
          out.push(toDictRow(row));
        }
      }
    };
    run("SELECT * FROM entries WHERE expression IN $IN", expressions);
    run(
      "SELECT * FROM entries WHERE reading IN $IN OR primary_reading IN $IN",
      readings
    );
    return out;
  };
  const allRows = function* (batch = 5000): Generator<DictRow[]> {
    let lastId = 0;
    const statement = database.prepare(
      "SELECT * FROM entries WHERE id > ? ORDER BY id LIMIT ?"
    );
    for (;;) {
      const rows = statement.all(lastId, batch) as unknown as SqliteRow[];
      if (rows.length === 0) return;
      lastId = Number(rows[rows.length - 1].id);
      yield rows.map(toDictRow);
    }
  };
  return { fetchRows, allRows, close: () => database.close() };
}
