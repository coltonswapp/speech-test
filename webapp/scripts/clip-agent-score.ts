// Scores a coding agent's answers to a clip:agent-export folder against what
// the clips hold today (Gemini 3.8 Flash, plus any hand judgements). Offline:
// reads only the export folder.
//
//   pnpm clip:agent-score --out ./agent-eval                 # every agent under answers/
//   pnpm clip:agent-score --out ./agent-eval --agent claude-code_opus
//
// Writes answers/<agent>/report.md (numbers, then every disagreement) and
// prints the summary. "vs Gemini" is agreement, not accuracy: run the same
// numbers for Gemini against itself (clip:tokenize-compare) for a ceiling.
import { existsSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import {
  compareTags,
  parseAgentJson,
  parseTokenizeLinesAnswer,
  scoreFeed,
  scoreLevel,
  scoreTag,
  scoreTokenizeLine,
  scoreTranslate,
  type AgentExpected,
  type TagComparison,
  type TokenAgreement,
  type TokenizeLineResult,
} from "../lib/experiments/clips/agent-eval";

const args = process.argv.slice(2);
const option = (name: string) => {
  const i = args.indexOf(name);
  return i >= 0 ? args[i + 1] : undefined;
};
const out = resolve(option("--out") ?? ".");
const onlyAgent = option("--agent");

type Packet = { clipId: string; lineCount: number; tokenizeLines: Array<{ line: number }>; feed: boolean };

function readJson<T>(path: string): T | null {
  if (!existsSync(path)) return null;
  try {
    return parseAgentJson(readFileSync(path, "utf8")) as T;
  } catch {
    return null;
  }
}

const pct = (n: number, d: number) => (d === 0 ? "–" : `${((100 * n) / d).toFixed(0)}%`);
const fmtTok = (t: Array<{ text: string; reading?: string }>) =>
  t.map((x) => (x.reading && x.reading !== x.text ? `${x.text}(${x.reading})` : x.text)).join(" | ");

type TokStats = {
  lines: number;
  missing: number;
  invalid: number;
  ok: number;
  compared: number;
  exact: number;
  sameSplit: number;
  hit: number;
  cand: number;
  ref: number;
  readingSame: number;
  readingCompared: number;
};
const emptyTok = (): TokStats => ({
  lines: 0, missing: 0, invalid: 0, ok: 0, compared: 0, exact: 0, sameSplit: 0,
  hit: 0, cand: 0, ref: 0, readingSame: 0, readingCompared: 0,
});
function addTok(s: TokStats, r: TokenizeLineResult) {
  s.lines++;
  if (r.status === "missing") s.missing++;
  else if (r.status === "invalid") s.invalid++;
  else {
    s.ok++;
    const a: TokenAgreement | null = r.agreement;
    if (a) {
      s.compared++;
      if (a.exact) s.exact++;
      if (a.sameSplit) s.sameSplit++;
      s.hit += a.boundaryHit;
      s.cand += a.boundaryCand;
      s.ref += a.boundaryRef;
      s.readingSame += a.readingSame;
      s.readingCompared += a.readingCompared;
    }
  }
}
function tokRow(label: string, s: TokStats): string {
  const p = s.cand ? s.hit / s.cand : 0;
  const r = s.ref ? s.hit / s.ref : 0;
  const f1 = p + r ? (2 * p * r) / (p + r) : 0;
  return `| ${label} | ${s.lines} | ${s.missing} | ${pct(s.ok, s.lines - s.missing)} | ${pct(s.exact, s.compared)} | ${pct(s.sameSplit, s.compared)} | ${s.compared ? f1.toFixed(3) : "–"} | ${pct(s.readingSame, s.readingCompared)} |`;
}

function scoreAgent(agent: string, clipIds: string[]) {
  const answersDir = join(out, "answers", agent);
  const perLine = emptyTok();
  const batch = emptyTok();
  let batchVsPerLine = 0;
  let batchVsPerLineCompared = 0;
  const tokDiffs: string[] = [];

  let translateClips = 0;
  let translateParsed = 0;
  let translateLines = 0;
  let translateMissing = 0;
  const translateSide: string[] = [];

  const level = { clips: 0, answered: 0, exact: 0, within1: 0, sumDiff: 0, manual: 0, manualExact: 0, manualWithin1: 0 };
  const levelDiffs: string[] = [];

  const tagFacets = { n: 0, format: 0, register: 0, speakers: 0, dialect: 0, topics: 0 };
  const tagManual = { n: 0, format: 0, register: 0, speakers: 0, dialect: 0, topics: 0 };
  let tagAsked = 0;
  let tagParsed = 0;
  const tagDiffs: string[] = [];
  const addFacets = (into: typeof tagFacets, c: TagComparison) => {
    into.n++;
    into.format += Number(c.format);
    into.register += Number(c.register);
    into.speakers += Number(c.speakers);
    into.dialect += Number(c.dialect);
    into.topics += c.topics;
  };

  const feed = { asked: 0, answered: 0, vsAuto: 0, autoCompared: 0, vsManual: 0, manualCompared: 0 };
  const feedDiffs: string[] = [];

  for (const clipId of clipIds) {
    const packet = readJson<Packet>(join(out, "packets", clipId, "packet.json"))!;
    const expected = readJson<AgentExpected>(join(out, "expected", `${clipId}.json`))!;
    const dir = join(answersDir, clipId);

    // Tokenize, both formats.
    if (packet.tokenizeLines.length > 0) {
      const lineAnswers = parseTokenizeLinesAnswer(readJson(join(dir, "tokenize.lines.json")));
      const batchRaw = parseTokenizeLinesAnswer(readJson(join(dir, "tokenize.batch.json")));
      packet.tokenizeLines.forEach(({ line }, batchIndex) => {
        const ref = expected.lines[line]!;
        const one = scoreTokenizeLine(lineAnswers.get(line), ref.text, ref.tokens);
        const many = scoreTokenizeLine(batchRaw.get(batchIndex), ref.text, ref.tokens);
        addTok(perLine, one);
        addTok(batch, many);
        if (one.status === "ok" && many.status === "ok") {
          batchVsPerLineCompared++;
          if (fmtTok(one.tokens) === fmtTok(many.tokens)) batchVsPerLine++;
        }
        if (one.status !== "ok" || !one.agreement?.exact) {
          tokDiffs.push(
            `- **${clipId} #${line}** ${ref.text}\n  - current: ${ref.tokens ? fmtTok(ref.tokens) : "(none)"}\n  - agent:   ${
              one.status === "ok" ? fmtTok(one.tokens) : one.status === "invalid" ? `INVALID ${fmtTok(one.raw)}` : "MISSING"
            }`
          );
        }
      });
    }

    // Translate.
    translateClips++;
    const tr = scoreTranslate(readJson(join(dir, "translate.json")), packet.lineCount);
    translateLines += packet.lineCount;
    if (tr) {
      translateParsed++;
      translateMissing += tr.missing.length;
      if (translateSide.length < 60) {
        translateSide.push(`#### ${clipId}`, "| # | ja | current | agent |", "|---|---|---|---|");
        expected.lines.forEach((l, i) =>
          translateSide.push(`| ${i} | ${l.text} | ${l.en ?? ""} | ${tr.byLine.get(i) ?? "**missing**"} |`)
        );
      }
    } else {
      translateMissing += packet.lineCount;
    }

    // Level (the server's pace floor applied to the agent's answer).
    if (expected.level) {
      level.clips++;
      const got = scoreLevel(readJson(join(dir, "level.json")), expected.pace);
      if (got) {
        level.answered++;
        const diff = got.jlptLevel - expected.level.jlptLevel;
        level.sumDiff += diff;
        if (diff === 0) level.exact++;
        if (Math.abs(diff) <= 1) level.within1++;
        if (expected.level.source === "manual") {
          level.manual++;
          if (diff === 0) level.manualExact++;
          if (Math.abs(diff) <= 1) level.manualWithin1++;
        }
        if (diff !== 0) {
          levelDiffs.push(
            `- **${clipId}** current N${expected.level.jlptLevel} (${expected.level.source}), agent N${got.jlptLevel}, pace ${expected.pace?.toFixed(1) ?? "?"}: ${got.reason}`
          );
        }
      }
    }

    // Tags.
    tagAsked++;
    const tag = scoreTag(readJson(join(dir, "tag.json")));
    if (tag) {
      tagParsed++;
      if (expected.tags.auto) {
        const c = compareTags(tag, expected.tags.auto);
        addFacets(tagFacets, c);
        if (!c.format || !c.register || !c.speakers || !c.dialect || c.topics < 1) {
          tagDiffs.push(
            `- **${clipId}** current ${JSON.stringify(expected.tags.auto)}\n  - agent ${JSON.stringify(tag)}`
          );
        }
      }
      if (expected.tags.manual) addFacets(tagManual, compareTags(tag, expected.tags.manual));
    }

    // Feed (only clips that pass the measured rules were asked).
    if (packet.feed) {
      feed.asked++;
      const verdict = scoreFeed(readJson(join(dir, "feed.json")));
      if (verdict) {
        feed.answered++;
        if (expected.feed.auto) {
          feed.autoCompared++;
          if (verdict.suitable === expected.feed.auto.eligible) feed.vsAuto++;
        }
        if (expected.feed.manual) {
          feed.manualCompared++;
          if (verdict.suitable === expected.feed.manual.eligible) feed.vsManual++;
        }
        const ref = expected.feed.manual ?? expected.feed.auto;
        if (ref && ref.eligible !== verdict.suitable) {
          feedDiffs.push(
            `- **${clipId}** current ${ref.eligible ? "in" : "out"} (${expected.feed.manual ? "hand" : "Gemini"}), agent ${verdict.suitable ? "in" : "out"}: ${verdict.reason}`
          );
        }
      }
    }
  }

  const facetRow = (label: string, f: typeof tagFacets) =>
    `| ${label} | ${f.n} | ${pct(f.format, f.n)} | ${pct(f.register, f.n)} | ${pct(f.speakers, f.n)} | ${pct(f.dialect, f.n)} | ${f.n ? (f.topics / f.n).toFixed(2) : "–"} |`;

  const summary = [
    `# Agent evaluation: ${agent}`,
    "",
    `${clipIds.length} clips. "Current" is what the clip holds today: Gemini 3.8 Flash unless an editor set it by hand.`,
    "",
    "## Tokenize",
    "ok = tokens spell the line and readings are kana (production's check, first try, no retry prompt). Agreement columns are over ok lines whose clip has tokens.",
    "",
    "| format | lines | missing | ok | exact vs current | same split | boundary F1 | reading agree |",
    "|---|---|---|---|---|---|---|---|",
    tokRow("one line per prompt", perLine),
    tokRow("batch per clip", batch),
    "",
    `Batch answer identical to the per-line answer: ${pct(batchVsPerLine, batchVsPerLineCompared)} of ${batchVsPerLineCompared} lines.`,
    "",
    "## Translate",
    `${translateParsed}/${translateClips} answers parsed; ${translateMissing} of ${translateLines} lines missing.`,
    "",
    "## Level (after the pace floor)",
    `${level.answered}/${level.clips} answered. vs current: exact ${pct(level.exact, level.answered)}, within ±1 ${pct(level.within1, level.answered)}, mean (agent − current) ${level.answered ? (level.sumDiff / level.answered).toFixed(2) : "–"} (positive = agent says easier).`,
    `Hand-set levels: ${level.manual} (exact ${pct(level.manualExact, level.manual)}, within ±1 ${pct(level.manualWithin1, level.manual)}).`,
    "",
    "## Tags",
    `${tagParsed}/${tagAsked} answers passed the vocabulary check.`,
    "",
    "| vs | clips | format | register | speakers | dialect | topics (Jaccard) |",
    "|---|---|---|---|---|---|---|",
    facetRow("Gemini", tagFacets),
    facetRow("hand-set", tagManual),
    "",
    "## Feed (clips that pass the measured rules)",
    `${feed.answered}/${feed.asked} answered. Agrees with Gemini ${pct(feed.vsAuto, feed.autoCompared)} of ${feed.autoCompared}; with hand decisions ${pct(feed.vsManual, feed.manualCompared)} of ${feed.manualCompared}.`,
  ].join("\n");

  const report = [
    summary,
    "",
    "---",
    "## Tokenize disagreements (per-line format)",
    ...tokDiffs,
    "",
    "## Level disagreements",
    ...levelDiffs,
    "",
    "## Tag disagreements (vs Gemini)",
    ...tagDiffs,
    "",
    "## Feed disagreements",
    ...feedDiffs,
    "",
    "## Translations side by side (first clips)",
    ...translateSide,
    "",
  ].join("\n");
  writeFileSync(join(answersDir, "report.md"), report);
  console.log(`${summary}\n\nFull report: ${join(answersDir, "report.md")}\n`);
}

function main() {
  const manifest = readJson<{ clips: Array<{ id: string }> }>(join(out, "manifest.json"));
  if (!manifest) throw new Error(`No manifest.json in ${out}; run clip:agent-export first.`);
  const answersRoot = join(out, "answers");
  const agents = onlyAgent
    ? [onlyAgent]
    : existsSync(answersRoot)
      ? readdirSync(answersRoot, { withFileTypes: true }).filter((d) => d.isDirectory()).map((d) => d.name)
      : [];
  if (agents.length === 0) throw new Error(`No answers under ${answersRoot}.`);
  for (const agent of agents) scoreAgent(agent, manifest.clips.map((c) => c.id));
}

main();
