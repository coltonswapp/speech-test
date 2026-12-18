import { createHash } from "node:crypto";

import { FieldValue, Timestamp, getFirestore } from "firebase-admin/firestore";

import { FeedbackError } from "./feedback.js";
import { log, userHash } from "./log.js";
import { isObject, type Body } from "./validate.js";

/**
 * Word pronunciation issues: one Firestore document per word (written form + kana
 * reading) in `pronunciationIssues`, so every report of 病院 lands on the same issue.
 * Individual reports live under it in `reports/` and expire like lesson reports.
 *
 * Studio resolves an issue by writing `override` ({ text?, yomigana?, take? }) with
 * `hasOverride: true` and bumping `override.revision`; the TTS route reads overrides
 * through the small cache below, so a fix reaches every user within a minute.
 * `take` is a re-roll counter: same input, new clip, for when Chirp's read is just off.
 */

export const PRONUNCIATION_COLLECTION = "pronunciationIssues";
export const PRONUNCIATION_REASONS = ["pitch", "reading", "unnatural", "other"] as const;
export type PronunciationReason = (typeof PRONUNCIATION_REASONS)[number];

const LIMIT_PER_HOUR = 20;
const NOTE_MAX = 500;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const OVERRIDE_TTL_MS = 60_000;

/** Stable document id for a word. The same expression + reading always maps to one issue. */
export function wordKey(expression: string, reading: string): string {
  return "w_" + createHash("sha256").update(`${expression}\n${reading}`).digest("hex").slice(0, 32);
}

// MARK: Overrides

export type PronunciationOverride = { text?: string; yomigana?: string; take: number; revision: number };

let overrides = new Map<string, PronunciationOverride>();
let loadedAt = 0;
let loading: Promise<void> | null = null;

function loadOverrides(): Promise<void> {
  if (loading) return loading;
  loading = getFirestore()
    .collection(PRONUNCIATION_COLLECTION)
    .where("hasOverride", "==", true)
    .select("override")
    .get()
    .then((snapshot) => {
      const next = new Map<string, PronunciationOverride>();
      for (const doc of snapshot.docs) {
        const raw = doc.get("override") as Record<string, unknown> | undefined;
        if (!raw) continue;
        const text = typeof raw.text === "string" && raw.text.trim() ? raw.text.trim() : undefined;
        const yomigana = typeof raw.yomigana === "string" && raw.yomigana.trim() ? raw.yomigana.trim() : undefined;
        const take = typeof raw.take === "number" && raw.take > 0 ? Math.floor(raw.take) : 0;
        if (!text && !yomigana && !take) continue;
        next.set(doc.id, { text, yomigana, take, revision: typeof raw.revision === "number" ? raw.revision : 0 });
      }
      overrides = next;
      loadedAt = Date.now();
    })
    .catch((err: Error) => {
      // Keep serving the last good table; retry on the next request.
      log("WARNING", "pronunciation overrides load failed", { error: err.message });
      if (loadedAt === 0) loadedAt = Date.now() - OVERRIDE_TTL_MS + 5_000;
    })
    .finally(() => {
      loading = null;
    });
  return loading;
}

/** Override for a word, from a table refreshed at most once a minute per instance. */
export async function overrideFor(key: string): Promise<PronunciationOverride | undefined> {
  if (loadedAt === 0) await loadOverrides();
  else if (Date.now() - loadedAt > OVERRIDE_TTL_MS) void loadOverrides();
  return overrides.get(key);
}

// MARK: Reports

type ParsedReport = {
  reportId: string;
  expression: string;
  reading: string;
  reasons: PronunciationReason[];
  note?: string;
  appVersion?: string;
  osVersion?: string;
};

/** What the gateway sent Chirp for this word when the report came in. */
export type SynthesisContext = { voice: string; text: string; yomigana?: string };

export async function recordPronunciationReport(
  uid: string,
  body: unknown,
  retentionDays: number,
  describe: (expression: string, reading: string) => Promise<SynthesisContext>,
): Promise<{ issueId: string; reopened: boolean }> {
  const report = parseReport(body);
  const key = wordKey(report.expression, report.reading);
  const context = await describe(report.expression, report.reading);
  const db = getFirestore();
  const issueRef = db.collection(PRONUNCIATION_COLLECTION).doc(key);
  const reportRef = issueRef.collection("reports").doc(report.reportId);
  const rateRef = db.collection("pronunciationReportRate").doc(uid).collection("hours").doc(hourKey());

  const outcome = await db.runTransaction(async (tx) => {
    const [existing, rateSnap, issueSnap] = await Promise.all([tx.get(reportRef), tx.get(rateRef), tx.get(issueRef)]);
    if (existing.exists) return { created: false, reopened: false };
    if (numberField(rateSnap.get("count")) >= LIMIT_PER_HOUR) {
      throw new FeedbackError(429, "rate_limited", "too many pronunciation reports this hour");
    }

    const now = Timestamp.now();
    const previous = issueSnap.exists ? String(issueSnap.get("status") ?? "open") : null;
    // A word reported again after it was fixed goes back to the queue; won't-fix and
    // duplicate stay closed (the counts still go up so the decision can be revisited).
    const reopened = previous === "resolved";
    const status = previous === null || reopened ? "open" : previous;

    const reasonCounts: Record<string, FieldValue> = {};
    for (const reason of report.reasons) reasonCounts[reason] = FieldValue.increment(1);

    const issue: Record<string, unknown> = {
      expression: report.expression,
      reading: report.reading,
      status,
      reportCount: FieldValue.increment(1),
      reasonCounts,
      lastReportedAt: now,
      lastVoice: context.voice,
      lastSentText: context.text,
      lastSentYomigana: context.yomigana ?? null,
      updatedAt: now,
    };
    if (!issueSnap.exists) {
      issue.createdAt = now;
      issue.hasOverride = false;
    }
    if (reopened) {
      issue.reopenedAt = now;
      issue.statusUpdatedAt = now;
    }
    if (report.note) issue.lastNote = report.note;

    const entry: Record<string, unknown> = {
      uid,
      reasons: report.reasons,
      voice: context.voice,
      sentText: context.text,
      sentYomigana: context.yomigana ?? null,
      createdAt: now,
      expiresAt: Timestamp.fromMillis(now.toMillis() + retentionDays * 86_400_000),
    };
    if (report.note) entry.note = report.note;
    if (report.appVersion) entry.appVersion = report.appVersion;
    if (report.osVersion) entry.osVersion = report.osVersion;

    tx.set(issueRef, issue, { merge: true });
    tx.set(reportRef, entry);
    tx.set(rateRef, { count: FieldValue.increment(1), updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    return { created: true, reopened };
  });

  log("INFO", "pronunciation report", {
    issue: key,
    user: userHash(uid),
    text: context.text,
    reasons: report.reasons.join(","),
    created: outcome.created,
    reopened: outcome.reopened,
  });
  return { issueId: `word-${key}`, reopened: outcome.reopened };
}

function parseReport(body: unknown): ParsedReport {
  if (!isObject(body)) throw invalid("body must be an object");
  const reportId = stringField(body, "reportId", 64, true);
  if (!UUID_RE.test(reportId)) throw invalid("reportId must be a uuid");
  const reading = stringField(body, "reading", 32, true);
  if (!/^[ぁ-ゟ゠-ヿ]+$/u.test(reading)) throw invalid("reading must be kana");
  const expression = stringField(body, "expression", 32, false);

  const raw = body.reasons ?? [];
  if (!Array.isArray(raw) || raw.length > PRONUNCIATION_REASONS.length) throw invalid("reasons must be an array");
  const reasons: PronunciationReason[] = [];
  for (const value of raw) {
    if (typeof value !== "string" || !(PRONUNCIATION_REASONS as readonly string[]).includes(value)) {
      throw invalid(`reason ${String(value)} is not recognized`);
    }
    if (!reasons.includes(value as PronunciationReason)) reasons.push(value as PronunciationReason);
  }
  const note = stringField(body, "note", NOTE_MAX, false) || undefined;
  if (reasons.length === 0 && !note) throw invalid("a reason or a note is required");

  return {
    reportId: reportId.toLowerCase(),
    expression,
    reading,
    reasons,
    note,
    appVersion: stringField(body, "appVersion", 32, false) || undefined,
    osVersion: stringField(body, "osVersion", 32, false) || undefined,
  };
}

function stringField(body: Body, key: string, maxLength: number, required: boolean): string {
  const value = body[key];
  if (value === undefined || value === null) {
    if (required) throw invalid(`${key} is required`);
    return "";
  }
  if (typeof value !== "string" || value.trim().length > maxLength) {
    throw invalid(`${key} must be a string of at most ${maxLength} chars`);
  }
  const trimmed = value.trim();
  if (required && !trimmed) throw invalid(`${key} is required`);
  return trimmed;
}

function invalid(detail: string): FeedbackError {
  return new FeedbackError(400, "invalid_request", detail);
}

function hourKey(at = new Date()): string {
  return at.toISOString().slice(0, 13);
}

function numberField(value: unknown): number {
  return typeof value === "number" && Number.isFinite(value) ? value : 0;
}
