import "server-only";
import { FieldValue, Timestamp } from "firebase-admin/firestore";
import { z } from "zod";
import { getFirebaseAdminStatus, getUsageFirestore } from "@/lib/usage/firebase-admin";
import { AttemptError } from "@/lib/clip-agent/store";
import { timestampIso } from "@/lib/lesson-feedback/types";

/**
 * Word pronunciation issues written by the LLM gateway (`POST /v1/tts/report`,
 * services/llm-gateway/src/pronunciation.ts): one document per word in
 * `pronunciationIssues`, reports under `reports/`. Studio resolves a word by
 * saving an override; the gateway picks it up within a minute and phones
 * revalidate their cached clip by ETag.
 */

export const WORD_COLLECTION = "pronunciationIssues";
export const WORD_REASONS = ["pitch", "reading", "unnatural", "other"] as const;
export const WORD_STATUSES = ["open", "resolved", "wontfix", "duplicate"] as const;
export type WordStatus = (typeof WORD_STATUSES)[number];

/** `take` > 0 re-rolls the clip for the same input ("Regenerate take"). */
export type WordOverride = {
  text: string | null;
  yomigana: string | null;
  take: number;
  revision: number;
  updatedAt: string | null;
};

export type WordIssueRow = {
  key: string;
  expression: string;
  reading: string;
  status: WordStatus;
  reportCount: number;
  reasonCounts: Record<string, number>;
  reasons: string[];
  lastNote: string | null;
  lastVoice: string | null;
  lastSentText: string | null;
  lastSentYomigana: string | null;
  createdAt: string | null;
  lastReportedAt: string | null;
  lastReportedTimestamp: Timestamp | null;
  statusUpdatedAt: string | null;
  override: WordOverride | null;
};

export type WordReport = {
  id: string;
  userId: string | null;
  reasons: string[];
  note: string | null;
  voice: string | null;
  sentText: string | null;
  sentYomigana: string | null;
  appVersion: string | null;
  osVersion: string | null;
  createdAt: string | null;
};

function collection() {
  if (!getFirebaseAdminStatus().ok) throw new AttemptError("Word reports are unavailable.", 503);
  return getUsageFirestore().collection(WORD_COLLECTION);
}

const str = (value: unknown) => (typeof value === "string" && value.trim() ? value.trim() : null);

export function parseWordIssue(id: string, data: FirebaseFirestore.DocumentData): WordIssueRow {
  const counts: Record<string, number> = {};
  const raw = (data.reasonCounts ?? {}) as Record<string, unknown>;
  for (const [reason, value] of Object.entries(raw)) {
    if (typeof value === "number" && value > 0) counts[reason] = value;
  }
  const override = data.override as Record<string, unknown> | undefined;
  const status = WORD_STATUSES.includes(data.status) ? (data.status as WordStatus) : "open";
  return {
    key: id,
    expression: str(data.expression) ?? "",
    reading: str(data.reading) ?? "",
    status,
    reportCount: typeof data.reportCount === "number" ? data.reportCount : 0,
    reasonCounts: counts,
    reasons: Object.entries(counts).sort((a, b) => b[1] - a[1]).map(([reason]) => reason),
    lastNote: str(data.lastNote),
    lastVoice: str(data.lastVoice),
    lastSentText: str(data.lastSentText),
    lastSentYomigana: str(data.lastSentYomigana),
    createdAt: timestampIso(data.createdAt),
    lastReportedAt: timestampIso(data.lastReportedAt),
    lastReportedTimestamp: data.lastReportedAt instanceof Timestamp ? data.lastReportedAt : null,
    statusUpdatedAt: timestampIso(data.statusUpdatedAt),
    override:
      data.hasOverride && override
        ? {
            text: str(override.text),
            yomigana: str(override.yomigana),
            take: typeof override.take === "number" ? override.take : 0,
            revision: typeof override.revision === "number" ? override.revision : 0,
            updatedAt: timestampIso(override.updatedAt),
          }
        : null,
  };
}

/** Issue list page: newest activity first. `before` is the cursor (lastReportedAt, doc id). */
export async function listWordIssues(options: {
  status: WordStatus | "all";
  before?: { time: Timestamp; id?: string };
  limit: number;
}): Promise<WordIssueRow[]> {
  let query: FirebaseFirestore.Query = collection();
  if (options.status !== "all") query = query.where("status", "==", options.status);
  query = query.orderBy("lastReportedAt", "desc").orderBy("__name__", "desc");
  if (options.before) {
    query = options.before.id ? query.startAfter(options.before.time, options.before.id) : query.startAt(options.before.time);
  }
  const snapshot = await query.limit(options.limit).get();
  return snapshot.docs.map((doc) => parseWordIssue(doc.id, doc.data()));
}

export async function wordDetail(
  key: string,
): Promise<Omit<WordIssueRow, "lastReportedTimestamp"> & { reports: WordReport[] }> {
  const ref = collection().doc(key);
  const [doc, reports] = await Promise.all([
    ref.get(),
    ref.collection("reports").orderBy("createdAt", "desc").limit(50).get(),
  ]);
  if (!doc.exists) throw new AttemptError("Issue not found", 404);
  // Timestamp objects can't cross into client components; the ISO strings cover display.
  const { lastReportedTimestamp: _timestamp, ...issue } = parseWordIssue(doc.id, doc.data() ?? {});
  void _timestamp;
  return {
    ...issue,
    reports: reports.docs.map((report) => {
      const data = report.data();
      return {
        id: report.id,
        userId: str(data.uid),
        reasons: Array.isArray(data.reasons) ? data.reasons.filter((r): r is string => typeof r === "string") : [],
        note: str(data.note),
        voice: str(data.voice),
        sentText: str(data.sentText),
        sentYomigana: str(data.sentYomigana),
        appVersion: str(data.appVersion),
        osVersion: str(data.osVersion),
        createdAt: timestampIso(data.createdAt),
      };
    }),
  };
}

const KANA = /^[ぁ-ゟ゠-ヿ]+$/u;
const PLAIN_JAPANESE = /^[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}ー々〆ヶ]+$/u;
// Yomigana with accent marks: ^ starts an accent phrase, ! marks the drop. Kana otherwise.
const YOMIGANA = /^[ぁ-ゟ゠-ヿ^!]+$/u;

export const wordUpdate = z.object({
  status: z.enum(WORD_STATUSES).optional(),
  /** null clears the override; omitted leaves it alone. */
  override: z
    .object({
      text: z.string().trim().max(32).refine((v) => v === "" || PLAIN_JAPANESE.test(v), "Text must be plain Japanese").optional(),
      yomigana: z
        .string()
        .trim()
        .max(64)
        .refine((v) => v === "" || YOMIGANA.test(v), "Yomigana is kana with ^ and ! only")
        .optional(),
    })
    .nullable()
    .optional(),
  /** New clip for the same input; keeps any text/pitch override. */
  regenerate: z.literal(true).optional(),
});

export async function updateWordIssue(key: string, update: z.output<typeof wordUpdate>, editor: string) {
  const ref = collection().doc(key);
  await getUsageFirestore().runTransaction(async (tx) => {
    const doc = await tx.get(ref);
    if (!doc.exists) throw new AttemptError("Issue not found", 404);
    const patch: Record<string, unknown> = { updatedAt: FieldValue.serverTimestamp() };
    if (update.status && update.status !== doc.get("status")) {
      patch.status = update.status;
      patch.statusUpdatedAt = FieldValue.serverTimestamp();
    }
    const current = (doc.get("override") ?? {}) as Record<string, unknown>;
    const previousRevision = typeof current.revision === "number" ? current.revision : 0;
    const previousTake = typeof current.take === "number" ? current.take : 0;
    let next: { text: string | null; yomigana: string | null; take: number } | undefined;

    if (update.override === null) {
      // Clearing the fix keeps any re-roll so the word doesn't fall back to the clip that was rejected.
      next = { text: null, yomigana: null, take: previousTake };
    } else if (update.override) {
      const text = update.override.text || null;
      const yomigana = update.override.yomigana || null;
      if (yomigana && !KANA.test(yomigana.replace(/[\^!]/g, ""))) throw new AttemptError("Yomigana needs kana", 400);
      if (!text && !yomigana) throw new AttemptError("Set text, yomigana, or both", 400);
      next = { text, yomigana, take: previousTake };
    }
    if (update.regenerate) {
      next = {
        text: next ? next.text : str(current.text),
        yomigana: next ? next.yomigana : str(current.yomigana),
        take: previousTake + 1,
      };
    }

    if (next) {
      if (!next.text && !next.yomigana && !next.take) {
        patch.hasOverride = false;
        patch.override = FieldValue.delete();
      } else {
        patch.hasOverride = true;
        patch.override = {
          ...next,
          revision: previousRevision + 1,
          updatedAt: FieldValue.serverTimestamp(),
          updatedBy: editor,
        };
      }
    }
    tx.update(ref, patch);
  });
  return wordDetail(key);
}
