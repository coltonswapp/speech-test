import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { runAgentCommit, type AgentCommitIO } from "./agent-commit-core";
import { buildStepPacket, type WholeClipPacket } from "./agent-steps";
import type { ClipDraft } from "./types";

const AT = "2026-12-19T00:00:00.000Z";

function draft(): ClipDraft {
  return {
    id: "c1",
    videoId: "abc",
    startSec: 0,
    endSec: 40,
    durationSec: 40,
    shiftSec: 0,
    video: { title: "Test", channelName: "Chan" },
    sentences: [
      { text: "今日は暑いですね。", tokens: null },
      { text: "外に出たくない。", tokens: null },
    ],
    createdAt: AT,
    updatedAt: AT,
  } as unknown as ClipDraft;
}

function translateBody(d: ClipDraft) {
  const p = buildStepPacket(d, "translate") as WholeClipPacket;
  return {
    step: "translate",
    agent: "claude-code",
    agentModel: "opus-5.5",
    promptVersion: p.promptVersion,
    inputHash: p.inputHash,
    output: { translations: [{ line: 0, en: "Hot, huh." }, { line: 1, en: "I don't want to go out." }] },
  };
}

/** In-memory store: `writes` conflicts the first N conditional saves. */
function memory(opts: { write?: boolean; conflicts?: number; missing?: boolean } = {}) {
  let current = draft();
  let etag = "e1";
  let conflicts = opts.conflicts ?? 0;
  const shadows: string[] = [];
  const saved: ClipDraft[] = [];
  const io: AgentCommitIO = {
    writeSteps: new Set(opts.write ? ["translate"] : []),
    read: async () => (opts.missing ? null : { draft: current, etag }),
    write: async (d, ifMatch) => {
      if (ifMatch !== etag) return null;
      if (conflicts > 0) {
        conflicts--;
        etag = `${etag}x`; // someone else saved meanwhile
        return null;
      }
      current = d;
      etag = `${etag}+`;
      saved.push(d);
      return d;
    },
    shadow: async (key) => {
      shadows.push(key);
    },
    withUsage: (d) => d,
    now: () => new Date(AT),
  };
  return { io, shadows, saved };
}

describe("runAgentCommit", () => {
  it("400 on a malformed body", async () => {
    const { io } = memory();
    const r = await runAgentCommit("c1", { step: "nope" }, io);
    assert.equal(r.status, 400);
  });

  it("404 when the clip is gone", async () => {
    const { io } = memory({ missing: true });
    const r = await runAgentCommit("c1", translateBody(draft()), io);
    assert.equal(r.status, 404);
  });

  it("shadow mode writes a shadow file, not the clip", async () => {
    const m = memory();
    const r = await runAgentCommit("c1", translateBody(draft()), m.io);
    assert.equal(r.status, 200);
    assert.equal(r.body.mode, "shadow");
    assert.equal(m.saved.length, 0);
    assert.equal(m.shadows.length, 1);
    assert.ok(m.shadows[0]!.startsWith("c1/translate-"));
  });

  it("write mode saves the clip and reports what's left", async () => {
    const m = memory({ write: true });
    const r = await runAgentCommit("c1", translateBody(draft()), m.io);
    assert.equal(r.status, 200);
    assert.equal(r.body.mode, "written");
    assert.equal(m.saved[0]!.sentences[1]!.en, "I don't want to go out.");
    assert.ok(Array.isArray(r.body.missingSteps));
  });

  it("re-checks and retries after a lost conditional write, then gives up with 409", async () => {
    const once = memory({ write: true, conflicts: 1 });
    assert.equal((await runAgentCommit("c1", translateBody(draft()), once.io)).status, 200);
    const always = memory({ write: true, conflicts: 99 });
    const r = await runAgentCommit("c1", translateBody(draft()), always.io);
    assert.equal(r.status, 409);
    assert.equal(always.saved.length, 0);
  });

  it("409 when the step is already done", async () => {
    const m = memory({ write: true });
    const body = translateBody(draft());
    await runAgentCommit("c1", body, m.io);
    const again = await runAgentCommit("c1", body, m.io);
    assert.equal(again.status, 409);
  });
});
