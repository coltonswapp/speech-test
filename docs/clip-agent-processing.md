# Clip processing by a coding agent

A coding agent (Claude Code, Codex, Cursor…) can do five clip steps itself instead of Gemini: tokenize, translate, level, tag and feed. It runs on the agent's plan quota, not the Gemini bill. Transcribe and align stay on the server.

The full design is in `docs/clip-agent-processing-plan.md`.

## Before the first run
1. Deploy Studio with the agent endpoints.
2. On your Mac, run `pnpm r2:conditional-check` (from `webapp/`, with R2 write credentials). It checks that R2 refuses a save when someone else saved first, which the saving depends on.
3. Choose what gets saved by setting `CLIP_AGENT_WRITE_STEPS` on the server:
   - empty (the default) is shadow mode: answers are checked and kept in `experiments/clip-agent-shadow/` without changing clips;
   - a list such as `translate,level,tag,feed` saves those steps;
   - `all` saves every step.

## Starting an agent
Open Claude Code in this repo. `.mcp.json` already registers the `shizen-studio` MCP; point it at production with `STUDIO_BASE_URL` and your agent token. Then paste:

> Process Shizen clips with the shizen-studio MCP. Call `get_clip_packets` (count 3). For each clip, answer each step's prompt yourself, as JSON only in the shape the prompt gives, and send it with `submit_clip_step` (pass your model name as `model`). Do what each result's `next` says: on a 422, fix only what it lists and resubmit; on a 409, skip that step. When a clip needs align, run `run_clip_steps` with mode "steps" and steps ["align"], then get its packets again. Never use `run_clip_steps` mode "missing", `patch_clip` or `delete_clip`, and never change a prompt. Stop after these clips and list per clip which steps were saved, shadowed or skipped.

Raise the count once the runs look good. To run only some steps, ask for them by name, e.g. "only translate and level".

## Rules for the agent
The tool descriptions repeat these, so any MCP client gets them:
- Answer with JSON only, in the shape the prompt gives. Never change a prompt or fill in missing context.
- **422:** fix only the lines or fields it lists, then resubmit.
  - translate: resubmit the whole answer, with the missing lines added.
  - tokenize: answer each line's retry prompt, or its chunk prompts. If a line keeps failing, send `giveUp: true`.
- **409:** skip that step on that clip.
- Never edit a clip by hand to get around a check.

## Shadow mode
- Answers are checked as usual, but the clip doesn't change.
- Because the clip doesn't change, the same clips keep being offered.
- Steps that build on an earlier step (level, tag and feed need translate saved) only show up once that earlier step is in `CLIP_AGENT_WRITE_STEPS`.
