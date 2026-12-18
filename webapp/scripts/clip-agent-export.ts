// Phase 2 of docs/clip-agent-processing-plan.md: exports prompts for clips
// Gemini already processed, so a coding agent can answer them offline and
// clip:agent-score can compare its answers with what the clips hold. Reads
// drafts from R2 only; writes nothing to R2 or the database.
//
//   pnpm clip:agent-export                                # 40 clips, 10 of them with tokenize
//   pnpm clip:agent-export --clips 60 --tokenize-clips 15 --seed 2 --out ./agent-eval
//   pnpm clip:agent-export --ids short-abc,short-def
//
// Clips are drawn from listed, fully processed clips. Up to --manual-share of
// them (default half) are clips an editor judged by hand (level, tags or
// feed), the closest thing to an answer key.
//
// Output:
//   <out>/packets/   give only this folder to the agent (README.md says what to do)
//   <out>/expected/  what the clips hold today; the agent must never see it
//   <out>/answers/<agent>/<clipId>/   where the agent writes its answers
//
// R2: R2_ENDPOINT, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY, R2_BUCKET_NAME, and
// for temporary credentials R2_SESSION_TOKEN (+ R2_FORCE_PATH_STYLE=1).
import { mkdirSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { GetObjectCommand, ListObjectsV2Command, S3Client } from "@aws-sdk/client-s3";
import { clipMissingSteps } from "../lib/experiments/clips/checks";
import {
  AGENT_EVAL_PROMPT_VERSIONS,
  agentExpected,
  buildAgentPacket,
  clipHasManualJudgement,
} from "../lib/experiments/clips/agent-eval";
import { clipDraftSchema, clipIsAligned, type ClipDraft } from "../lib/experiments/clips/types";

const ROOT = "experiments/clips/";

const args = process.argv.slice(2);
const option = (name: string) => {
  const i = args.indexOf(name);
  return i >= 0 ? args[i + 1] : undefined;
};
const clipCount = Number(option("--clips") ?? 40);
const tokenizeClipCount = Number(option("--tokenize-clips") ?? 10);
const seed = Number(option("--seed") ?? 1);
const manualShare = Number(option("--manual-share") ?? 0.5);
const ids = option("--ids")?.split(",").map((s) => s.trim()).filter(Boolean);
const out = resolve(option("--out") ?? `agent-eval-${new Date().toISOString().slice(0, 10)}`);

function env(name: string): string {
  const value = process.env[name]?.trim();
  if (!value) throw new Error(`Missing ${name}`);
  return value;
}

const s3 = new S3Client({
  region: "auto",
  endpoint: process.env.R2_ENDPOINT?.trim() || `https://${env("R2_ACCOUNT_ID")}.r2.cloudflarestorage.com`,
  forcePathStyle: process.env.R2_FORCE_PATH_STYLE === "1",
  credentials: {
    accessKeyId: env("R2_ACCESS_KEY_ID"),
    secretAccessKey: env("R2_SECRET_ACCESS_KEY"),
    ...(process.env.R2_SESSION_TOKEN?.trim() ? { sessionToken: process.env.R2_SESSION_TOKEN.trim() } : {}),
  },
});
const bucket = env("R2_BUCKET_NAME");

async function listDraftIds(): Promise<string[]> {
  const found: string[] = [];
  let token: string | undefined;
  do {
    const res = await s3.send(
      new ListObjectsV2Command({ Bucket: bucket, Prefix: ROOT, Delimiter: "/", ContinuationToken: token })
    );
    for (const p of res.CommonPrefixes ?? []) {
      const id = p.Prefix?.slice(ROOT.length).replace(/\/$/, "");
      if (id) found.push(id);
    }
    token = res.IsTruncated ? res.NextContinuationToken : undefined;
  } while (token);
  return found;
}

async function readDraft(id: string): Promise<ClipDraft | null> {
  try {
    const res = await s3.send(new GetObjectCommand({ Bucket: bucket, Key: `${ROOT}${id}/draft.json` }));
    const parsed = clipDraftSchema.safeParse(JSON.parse(await res.Body!.transformToString("utf8")));
    return parsed.success ? parsed.data : null;
  } catch (error) {
    if ((error as { name?: string }).name === "NoSuchKey") return null;
    throw error;
  }
}

/** Deterministic shuffle (mulberry32), so a seed always picks the same clips. */
function shuffled<T>(items: T[], s: number): T[] {
  let a = s >>> 0;
  const rand = () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
  const copy = [...items];
  for (let i = copy.length - 1; i > 0; i--) {
    const j = Math.floor(rand() * (i + 1));
    [copy[i], copy[j]] = [copy[j]!, copy[i]!];
  }
  return copy;
}

const README = (count: number, tokenizeCount: number) => `# Clip agent evaluation: what to do

You are answering prompts for ${count} Japanese video clips, to test how well a
coding agent does the steps Gemini does today. Each clip has a folder here.

Rules:
- Answer every prompt yourself. Do not run scripts, call other models or APIs, or look anything up.
- Use each prompt exactly as written. Answer with JSON only, in the shape the prompt asks for.
- Never open ../expected/ or anything outside this folder except where you write answers.
- Write answers to ../answers/<agent>/<clipId>/ where <agent> names you and your model,
  e.g. claude-code_opus or codex_gpt. Create the folders as needed.

Per clip folder:
| prompt file | answer file | answer shape |
|---|---|---|
| translate.prompt.txt | translate.json | {"translations": [{"line": 0, "en": "..."}]} |
| level.prompt.txt | level.json | {"jlptLevel": 3, "reason": "..."} |
| tag.prompt.txt | tag.json | {"format", "topics", "register", "speakers", "dialect", "series"?, "suggested"?, "reason"} |
| feed.prompt.txt (only some clips) | feed.json | {"suitable": true, "reason": "..."} |
| tokenize/line-NNN.prompt.txt (${tokenizeCount} clips) | tokenize.lines.json | {"lines": [{"line": NNN, "tokens": [{"text", "reading"}]}]} |
| tokenize.batch.prompt.txt (same clips) | tokenize.batch.json | {"lines": [{"line": <input number>, "tokens": [...]}]} |

Tokenize is asked two ways on purpose:
- tokenize/line-NNN.prompt.txt: one line per prompt. Answer each one on its own,
  as if it were the only line you had seen; NNN is the clip line number to put in "line".
- tokenize.batch.prompt.txt: all of the clip's lines in one prompt. Answer it in one go;
  "line" is the input number shown in that prompt.
Do the per-line prompts for a clip before its batch prompt, and do not copy one into the other.
`;

async function main() {
  const allIds = ids ?? (await listDraftIds());
  const drafts: ClipDraft[] = [];
  for (let i = 0; i < allIds.length; i += 25) {
    const batch = await Promise.all(allIds.slice(i, i + 25).map(readDraft));
    drafts.push(...batch.filter((d): d is ClipDraft => d !== null));
  }
  const done = drafts.filter((d) => !d.deprecated && clipIsAligned(d) && clipMissingSteps(d).length === 0);

  let picked: ClipDraft[];
  if (ids) {
    picked = done;
  } else {
    const manual = shuffled(done.filter(clipHasManualJudgement), seed);
    const rest = shuffled(done.filter((d) => !clipHasManualJudgement(d)), seed);
    const manualTake = Math.min(manual.length, Math.round(clipCount * manualShare));
    picked = [...manual.slice(0, manualTake), ...rest.slice(0, clipCount - manualTake)];
    if (picked.length < clipCount) picked.push(...manual.slice(manualTake, manualTake + clipCount - picked.length));
  }
  const tokenizeIds = new Set(shuffled(picked, seed + 1).slice(0, tokenizeClipCount).map((d) => d.id));

  const packetsDir = join(out, "packets");
  mkdirSync(packetsDir, { recursive: true });
  mkdirSync(join(out, "expected"), { recursive: true });
  mkdirSync(join(out, "answers"), { recursive: true });

  let lines = 0;
  let tokenizeLines = 0;
  let feedPrompts = 0;
  for (const draft of picked) {
    const packet = buildAgentPacket(draft, { tokenize: tokenizeIds.has(draft.id) });
    const dir = join(packetsDir, draft.id);
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, "translate.prompt.txt"), packet.translatePrompt);
    writeFileSync(join(dir, "level.prompt.txt"), packet.levelPrompt);
    writeFileSync(join(dir, "tag.prompt.txt"), packet.tagPrompt);
    if (packet.feedPrompt) {
      writeFileSync(join(dir, "feed.prompt.txt"), packet.feedPrompt);
      feedPrompts++;
    }
    if (packet.tokenizeLines.length > 0) {
      mkdirSync(join(dir, "tokenize"), { recursive: true });
      for (const l of packet.tokenizeLines) {
        writeFileSync(join(dir, "tokenize", `line-${String(l.line).padStart(3, "0")}.prompt.txt`), l.prompt);
      }
      writeFileSync(join(dir, "tokenize.batch.prompt.txt"), packet.tokenizeBatchPrompt!);
    }
    writeFileSync(
      join(dir, "packet.json"),
      `${JSON.stringify(
        {
          clipId: packet.clipId,
          promptVersions: packet.promptVersions,
          lineCount: draft.sentences.length,
          tokenizeLines: packet.tokenizeLines.map((l) => ({ line: l.line })),
          feed: Boolean(packet.feedPrompt),
        },
        null,
        2
      )}\n`
    );
    writeFileSync(join(out, "expected", `${draft.id}.json`), `${JSON.stringify(agentExpected(draft), null, 2)}\n`);
    lines += draft.sentences.length;
    tokenizeLines += packet.tokenizeLines.length;
  }
  writeFileSync(join(packetsDir, "README.md"), README(picked.length, tokenizeIds.size));

  const manifest = {
    exportedAt: new Date().toISOString(),
    seed,
    promptVersions: AGENT_EVAL_PROMPT_VERSIONS,
    pool: { drafts: drafts.length, fullyProcessed: done.length, withManual: done.filter(clipHasManualJudgement).length },
    clips: picked.map((d) => ({
      id: d.id,
      lines: d.sentences.length,
      tokenize: tokenizeIds.has(d.id),
      manual: clipHasManualJudgement(d),
    })),
  };
  writeFileSync(join(out, "manifest.json"), `${JSON.stringify(manifest, null, 2)}\n`);
  console.log(
    `Exported ${picked.length} clips (${manifest.clips.filter((c) => c.manual).length} judged by hand) to ${out}\n` +
      `  pool: ${drafts.length} drafts, ${done.length} fully processed, ${manifest.pool.withManual} with hand judgements\n` +
      `  ${lines} lines; tokenize on ${tokenizeIds.size} clips (${tokenizeLines} lines); ${feedPrompts} feed prompts\n` +
      `Give the agent ${packetsDir} only.`
  );
}

main().catch((error) => {
  console.error(error);
  process.exit(1);
});
