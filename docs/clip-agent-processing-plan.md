# Plan: let coding agents run Shizen clip processing

Status: revised 2026-12-18, ready to build on `claude/stoic-brahmagupta-8sesvr` off `origin/main` `3da79ef`. This replaces the first draft (based on `729f1d3`). Nothing that changed between those commits touches the clip pipeline.

## Goal

Claude Code or Codex, running on leftover plan quota, does the text steps of clip processing that Gemini does today: tokenize, translate, level, tag, and the feed verdict. The server stays the only thing that writes clips. Speech-to-text (Gemini 3.1 Pro) and alignment (MMS_FA on Modal) stay on the server.

Analogy: the agent is a contractor working from a work order (the exact prompt the server builds). The server is the inspector and the only one with keys to the building (R2 and Postgres).

## What changed from the first draft

1. **Check quality first, build afterwards.** The offline test (Phase 2) runs before any endpoint, lease or CLI. If agents tokenize worse than Gemini Flash, we stop there.
2. **Tokenize fallbacks are a protocol, not a server step.** `tokenizeJapaneseLine` retries with a different prompt (`buildTokenizePrompt(text, true)`). Then `tokenizeClipLine` (`pipeline.ts:46`) asks Gemini again on clause-sized chunks before the plain word split. The server can't do those without paying for Gemini, so a 422 reply walks the agent through them (below).
3. **Conditional writes instead of a lease table.** `writeClipDraft` overwrites whole drafts, and the existing step routes hold a draft for up to 300 s before writing it back. An `input_hash` check only stops agents overwriting others. An ETag `If-Match` write on R2 stops every writer overwriting every other. The MVP has no `clip_step_lease` table: `clipMissingSteps` plus the hash already tell a driver what is left.
4. **Batching is an experiment, not an assumption.** "One request per line" exists because Gemini splits lines differently when it sees its neighbours. An agent answering 10 lines in one turn sees them too. Phase 2 measures both formats.
5. **`promptVersion` is required** in every packet and submit from day one.
6. **One `drive` command** runs a clip (or N queued clips) end to end. That is the command anyone will actually use.

## Steps and who runs them

| Step | Runs on | Notes |
|---|---|---|
| fetch audio, video-info | local machine / server, as today | yt-dlp, ffmpeg, oEmbed |
| transcribe | server, Gemini 3.1 Pro | quality-critical; agents can't do audio |
| **tokenize** | agent (Stage A) | per-line JSON, strict validator, fallback protocol |
| **translate** | agent (Stage A) | keyed by line number |
| align | server | after tokenize commits |
| **level** | agent (Stage B) | server applies the ≥9 chars/s → N3 floor |
| **tag** | agent (Stage B) | closed vocabulary; server measures pace |
| **feed** | server rules, then agent (Stage B) | agent verdict only when the rules pass |

Stage A needs a transcript. Stage B needs alignment and translation.

## Phases

### Phase 0: prep (done in this commit)
This plan, the branch, deps installed.

### Phase 1: shared modules, no behaviour change (one PR) — done 2026-12-18
Built as planned, with two adjustments: `basicWordSplit`, `JAPANESE_CHAR` and the no-Japanese message went into the existing pure `fallback-tokens.ts` rather than a new file, and tokenize and tag prompts got versions and snapshots too. `pnpm r2:conditional-check` checks the live bucket honours `If-Match`; run it before Phase 3 relies on conditional writes.
- Move the prompt builders and answer parsing out of `server-only` modules into pure ones, with identical text:
  - `translate.ts` `buildPrompt` → `lib/experiments/clips/prompts/translate.ts`
  - `level.ts` `buildPrompt` → `prompts/level.ts`
  - `feed-review.ts` `buildPrompt` → `prompts/feed.ts`
  - Each exports `PROMPT_VERSION`, the builder, and a Zod parser for the answer.
- Move `basicWordSplit`, `clauseChunks` use and the `JAPANESE_CHAR` check from `pipeline.ts` into `lib/experiments/clips/tokenize-fallback.ts` (pure). `tokenizeClipLine` keeps calling Gemini as before.
- Snapshot tests (`node:test`, like the existing `*.test.ts`) pin each prompt for a fixed draft, so a moved prompt can't drift.
- `writeClipDraft(draft, { ifMatch?: string })` and `readClipDraftWithEtag(id)` in `store.ts`, with R2 `PutObject` `IfMatch`. 412 becomes a `ClipConflictError`. Existing callers pass nothing and behave as today. Before relying on it, check R2 honours `If-Match` on `PutObject` against the real bucket.
- Check: `pnpm lint`, `node --test` with tsx, `next build` typecheck.

### Phase 2: offline qualification (scripts only, read-only on prod data)
Status 2026-12-18: scripts built (`clip:agent-export`, `clip:agent-score`, pure helpers in `lib/experiments/clips/agent-eval.ts`) and a first 40-clip export taken read-only from R2. The scorer was checked with an "oracle" agent that copies the current answers (100% where it should be).

Finding: the answer key is thin. Of 879 fully processed clips, 19 carry any hand judgement: 0 hand-set levels, 1 hand-set tag set, 18 hand feed decisions (4 of them on clips that pass the measured rules). So level, tag and feed are scored mostly as agreement with Gemini 3.8 Flash, and the level gate below needs editor ratings first: rate about 30 clips by hand (or point the export at wherever the queue's editor ratings live) before trusting a level verdict. Hand-fixed tokens need the database (line cache), which the export doesn't read yet.

- `pnpm clip:agent-export --clips N --out ./agent-eval`: for N listed clips already processed by Gemini, writes per clip:
  - `tokenize.lines.json` (one prompt per line) and `tokenize.batch.prompt.txt` (instructions once plus a numbered list)
  - `translate.prompt.txt`, `level.prompt.txt`, `tag.prompt.txt`, `feed.prompt.txt`
  - `expected.json` with the stored Gemini results and any manual values (hand-fixed tokens, manual level, tags, feed)
- The agent (Claude Code, then Codex) answers into `./agent-eval/<clip>/<agent>/<step>.json` following a short `README.md` the export writes.
- Score:
  - tokenize: extend `clip-tokenize-compare.ts` with a `file:<dir>` candidate, giving ok/retry/failed rate, agreement with current tokens and with hand fixes, for per-line and batched answers separately.
  - level, tag, feed: `pnpm clip:agent-score` compares with stored and manual values.
  - translate: spot-check 10 clips side by side.
- **Gate, per step and per agent:**
  - tokenize: ok-rate and agreement with hand fixes at least as good as Flash 3.8's run-to-run agreement.
  - level: within ±1 of the editor's rating as often as Gemini.
  - feed: agreement with manual decisions at least Gemini's.
  - tag, translate: no regressions found by spot-check.
- Needs `.env.local` (R2 and DB read). Run it on Colton's Mac or the box, or give this environment read-only credentials.

#### First run, 2026-12-18 (Claude Code subagent, 40 clips, about 14 minutes and 300k tokens in all)
| step | result vs Gemini 3.8 Flash | verdict |
|---|---|---|
| translate | all 572 lines answered; spot check as good or better (Gemini had a mistranslation the agent got right) | pass |
| level | 88% exact, 100% within ±1, mean difference −0.07 | pass vs Gemini; editor calibration untested (no hand-set levels) |
| tokenize | 100% pass production's check; 67% exact, 73% same split, boundary F1 0.96, readings 98% | style call: the agent splits finer (選手+たち, 絶対+に, です+か, 記念+写真) and reads を as お more consistently |
| tokenize, batch per clip | 71% exact, 78% same split; identical to its per-line answer on 74% of lines | batching is no worse, so one turn per clip is fine |
| tag | after the schema fix: 40/40 valid; format 88%, register 95%, speakers 95%, dialect 100%, topics Jaccard 0.68 | pass; it drops secondary topics and daily-life, as the prompt asks |
| feed | 74% agreement; every disagreement is agent "out", Gemini "in" on reaction-heavy clips; 4/4 with hand decisions | stricter, follows "close call → no" literally |

The first run also found a packet bug: the tag prompt never lists its vocabulary (Gemini gets it only through the responseSchema enums), so packets now append each step's answer schema as text.

Open decisions before Phase 3: tokenize granularity (accept finer splits, or add a line asking for Gemini-sized units), and whether the stricter feed verdict is wanted. Codex not run yet.

### Phase 3: endpoints (shadow mode) — built 2026-12-19
Both routes sit behind `proxy.ts`, so the existing named agent tokens work.

As built, this differs from the first plan in three ways:
- There are no stages. Each step comes as its own packet, offered once the clip is ready for it. tokenize and translate come before align; level and tag come after align and translate; feed comes once the clip has a level.
- Each whole-clip packet carries `inputHash` = a hash of the exact prompt. If the clip changes, the prompt changes and the hash no longer matches.
- tokenize is checked line by line. Each line is keyed by its clip line number plus a hash of its text, so the good lines can be saved while the others are retried.

**`GET /api/experiments/clip-agent/packets?count=5&steps=translate,level&clip=<id>`**
- `count` is 1–20 (default 5). `steps` defaults to all five. `clip` picks one clip.
- Returns `{ promptVersions, writeSteps, clips: [{ clipId, title, steps: [packet], serverSteps }] }`.
- Whole-clip packet: `{ step, promptVersion, inputHash, prompt }`. The prompt ends with the JSON answer shape.
- Tokenize packet: `{ step: "tokenize", promptVersion, prompt, lines: [{ input, line, text, textHash }] }`. `prompt` is the batch prompt over the lines that still need tokens. `input` is the batch number, and the answer is keyed by `line`.
- `serverSteps: ["feed"]` means the clip fails the measured feed rules. Run the existing `POST /api/experiments/clips/<id>/feed`, which makes no model call in that case.

**`POST /api/experiments/clips/<id>/agent-step`**
- Body: `{ step, agent, agentModel, promptVersion, inputHash?, overwrite?, output }`.
  - `output` for whole-clip steps is the step's answer JSON.
  - `output` for tokenize is `{ lines: [{ line, textHash, tokens | chunks: [{ tokens }] | giveUp: true }] }`.
- Responses:
  - `400`: the body is malformed.
  - `404`: no such clip.
  - `409 { reason }`, where `reason` is one of:
    - `stale`: the hash doesn't match.
    - `done`: the step is already done (pass `overwrite` to redo it).
    - `manual`: a hand-set value blocks the step.
    - `not-ready`
    - `server-step`
    - `prompt-version`
    - `conflict`: the clip kept changing while saving.
  - `422 { errors, retry? }`: the answer failed checks. Translate errors carry a `retryPrompt` for the missing lines. Tokenize `retry` entries carry a `retryPrompt` on the first failure, then chunk prompts.
  - `200 { ok, mode: "shadow" | "written", step, model, retry?, skipped?, errors?, missingSteps?, agentSteps? }`. Tokenize can be `200` with some lines saved and others in `retry`.
- Fields written match the Gemini routes:
  - tokenize clears `alignment` and the line's `score`.
  - translate sets `en` and `translation`.
  - level sets `difficulty` with `source: "auto"`, after the pace floor.
  - tag sets `tags.auto`, keeping `tags.manual`.
  - feed sets `feed.auto`.
- Provenance is `agent:<agent>/<agentModel>`, and a `usage` run is added with `calls: 0`.
- The write is conditional (`If-Match`). If someone saved the clip meanwhile, the server re-checks against their version, up to 3 tries.
- **Tokenize fallback**, per line:
  1. Retry prompt.
  2. Chunk prompts.
  3. A failed chunk, or `giveUp`, gets the plain split, marked `basicSplit: true`. This is the same path `tokenizeClipLine` takes.
- **Shadow mode:** only steps listed in `CLIP_AGENT_WRITE_STEPS` (a comma list, or `all`; empty by default) are saved to the clip. Every other step is checked the same way, then written to `experiments/clip-agent-shadow/<id>/<step>-<time>.json`.

Code:
- `lib/experiments/clips/agent-steps.ts`: packets, checks and field writes. Pure and tested.
- `agent-commit-core.ts`: the commit loop. Tested with an in-memory store.
- `agent-commit.ts`: R2 and env wiring.

### Phase 4: agent tools and instructions — built 2026-12-19
- Changed from the plan: MCP tools instead of a CLI. Any agent with the Studio MCP can do the work this way.
  - `get_clip_packets` and `submit_clip_step` live in `webapp/studio-mcp/src/clip-agent.ts`.
  - The MCP keeps the packets, so the agent sends only its answer.
  - Results carry `next`, which tells the agent what to do now.
- Align (and feed on a clip that fails the rules) runs through the existing `run_clip_steps` tool with mode `"steps"`.
- `docs/clip-agent-processing.md` has the setup and a prompt to paste.
- A `pnpm clip:agent drive` CLI is only needed for agents without MCP. Not built.

### Phase 5: turn on writes, overnight runs
Set `CLIP_AGENT_WRITE_STEPS` to the steps that passed. Watch the clip report: agent steps show $0 Gemini.

### Phase 6: harden
- Move the existing step routes to read-with-ETag and conditional write, so a Studio edit can't overwrite an agent commit (or the reverse).
- Editor "agent working" hint (optional), MCP tools `get_clip_packets` / `submit_clip_step`, Gemini fallback after repeated 422s, quality by provenance.

## Open questions
- **Plan terms:** check that unattended batch use of the Claude and Codex subscriptions is allowed before Phase 5.
- **Who runs Phase 2:** this environment has no `.env.local`. Either run the export on Colton's machine and hand over the folder, or add read-only R2 and DB credentials here.
- **Tokenize line cache:** don't write agent tokens to `tokenize:v2:*` until agents pass Phase 2, because dialogue tokenization shares that cache.
