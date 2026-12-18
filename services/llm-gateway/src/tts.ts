import { createHash } from "node:crypto";

import { getStorage } from "firebase-admin/storage";
import { GoogleAuth } from "google-auth-library";

import { log } from "./log.js";
import { overrideFor, wordKey, type SynthesisContext } from "./pronunciation.js";

/**
 * Word pronunciation through Google Cloud Text-to-Speech (Chirp 3 HD).
 *
 * Every clip is cached in a GCS bucket keyed by voice + exact text sent, so each
 * unique word is synthesized (and billed) once; later taps by anyone are a bucket
 * read. Knobs are env vars so the provider can be retuned or switched off with
 * `gcloud run services update --update-env-vars`, no app release:
 *
 * - `TTS_ENABLED=false`      → 503 `tts_disabled`; the app falls back to the iOS voice.
 * - `TTS_VOICE`              → Chirp voice name (default ja-JP-Chirp3-HD-Aoede).
 * - `TTS_TEXT_STRATEGY`      → `kana` (default) sends the reading; `kanji` sends the
 *                              written form; `kanji_unless_ambiguous` sends kanji unless
 *                              the client flags the spelling as having several readings.
 * - `TTS_CACHE_BUCKET`       → GCS bucket for clips. Unset = no cache (local dev only).
 * - `TTS_REQUESTS_PER_HOUR`  → per-uid cap on all requests (default 600).
 * - `TTS_MISSES_PER_HOUR`    → per-uid cap on uncached syntheses (default 120).
 */

export type TtsInput = { expression: string; reading: string; ambiguous: boolean };
export type TtsResult =
  | { notModified: false; audio: Buffer; cache: "hit" | "miss"; voice: string; text: string; yomigana?: string; etag: string }
  | { notModified: true; voice: string; text: string; yomigana?: string; etag: string };

export class TtsError extends Error {
  constructor(
    readonly status: 400 | 429 | 502 | 503,
    readonly code: string,
    readonly detail?: string,
  ) {
    super(detail ?? code);
  }
}

const MAX_CHARS = 32;
const KANA = /^[ぁ-ゟ゠-ヿ]+$/u;
// Japanese text with no markup characters; Chirp only needs plain words.
const PLAIN_JAPANESE = /^[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}ー々〆ヶ]+$/u;

export const ttsEnabled = () => process.env.TTS_ENABLED?.trim().toLowerCase() !== "false";
const voiceName = () => process.env.TTS_VOICE?.trim() || "ja-JP-Chirp3-HD-Aoede";
const strategy = () => process.env.TTS_TEXT_STRATEGY?.trim() || "kana";
const bucketName = () => process.env.TTS_CACHE_BUCKET?.trim() || "";
const limit = (name: string, fallback: number) => {
  const value = Number(process.env[name]);
  return Number.isFinite(value) && value > 0 ? value : fallback;
};

export function parseTtsInput(body: unknown): TtsInput {
  const object = (body ?? {}) as Record<string, unknown>;
  const expression = typeof object.expression === "string" ? object.expression.trim() : "";
  const reading = typeof object.reading === "string" ? object.reading.trim() : "";
  const ambiguous = object.ambiguous === true;
  if (!reading && !expression) throw new TtsError(400, "invalid_request", "reading or expression required");
  if (reading && (reading.length > MAX_CHARS || !KANA.test(reading))) {
    throw new TtsError(400, "invalid_request", `reading must be kana, at most ${MAX_CHARS} characters`);
  }
  if (expression && (expression.length > MAX_CHARS || !PLAIN_JAPANESE.test(expression))) {
    throw new TtsError(400, "invalid_request", `expression must be Japanese, at most ${MAX_CHARS} characters`);
  }
  return { expression, reading, ambiguous };
}

/** The exact text Chirp receives under the current strategy. */
export function textFor(input: TtsInput): string {
  const kana = input.reading || input.expression;
  const kanji = input.expression || input.reading;
  switch (strategy()) {
    case "kanji":
      return kanji;
    case "kanji_unless_ambiguous":
      return input.ambiguous ? kana : kanji;
    default:
      return kana;
  }
}

// Per-uid hourly windows. In-memory per instance (max-instances keeps the total bounded);
// good enough as an abuse brake, not an accounting system.
const windows = new Map<string, { start: number; requests: number; misses: number }>();
function windowFor(uid: string) {
  const now = Date.now();
  let window = windows.get(uid);
  if (!window || now - window.start > 3_600_000) {
    window = { start: now, requests: 0, misses: 0 };
    windows.set(uid, window);
    if (windows.size > 50_000) windows.clear();
  }
  return window;
}

const auth = new GoogleAuth({ scopes: ["https://www.googleapis.com/auth/cloud-platform"] });
const inflight = new Map<string, Promise<Buffer>>();

async function synthesize(text: string, voice: string, yomigana?: string): Promise<Buffer> {
  const client = await auth.getClient();
  const headers: Record<string, string> = { "Content-Type": "application/json" };
  const quotaProject = process.env.TTS_QUOTA_PROJECT?.trim();
  if (quotaProject) headers["x-goog-user-project"] = quotaProject;
  const token = await client.getAccessToken();
  headers.Authorization = `Bearer ${token.token}`;
  const response = await fetch("https://texttospeech.googleapis.com/v1/text:synthesize", {
    method: "POST",
    headers,
    body: JSON.stringify({
      input: yomigana
        ? {
            text,
            customPronunciations: {
              pronunciations: [{ phrase: text, phoneticEncoding: "PHONETIC_ENCODING_JAPANESE_YOMIGANA", pronunciation: yomigana }],
            },
          }
        : { text },
      voice: { languageCode: "ja-JP", name: voice },
      audioConfig: { audioEncoding: "MP3" },
    }),
    signal: AbortSignal.timeout(10_000),
  });
  const json = (await response.json().catch(() => ({}))) as {
    audioContent?: string;
    error?: { message?: string };
  };
  if (!response.ok || !json.audioContent) {
    throw new TtsError(502, "upstream_error", `google ${response.status}: ${json.error?.message ?? "no audio"}`);
  }
  return Buffer.from(json.audioContent, "base64");
}

function clipHash(voice: string, text: string, yomigana?: string, take = 0): string {
  // Without a pitch override or re-roll the key is unchanged from the first release, so cached
  // clips stay valid. A take > 0 is a new clip for the same input (Studio "Regenerate take").
  let material = yomigana ? `${voice}\n${text}\n${yomigana}` : `${voice}\n${text}`;
  if (take > 0) material += `\ntake:${take}`;
  return createHash("sha256").update(material).digest("hex");
}

function cacheKey(voice: string, hash: string): string {
  return `chirp/v1/${voice}/${hash.slice(0, 2)}/${hash}.mp3`;
}

/** What Chirp gets for this word right now: strategy text, unless Studio set an override. */
export async function describeSynthesis(expression: string, reading: string): Promise<SynthesisContext> {
  const override = await overrideFor(wordKey(expression, reading));
  return {
    voice: voiceName(),
    text: override?.text ?? textFor({ expression, reading, ambiguous: false }),
    yomigana: override?.yomigana,
  };
}

/**
 * Audio for a word. `ifNoneMatch` is the ETag of the clip the phone already has: when the
 * clip hasn't changed (no new override, voice or strategy) the answer is a bodiless 304.
 */
export async function pronounce(uid: string, input: TtsInput, ifNoneMatch?: string): Promise<TtsResult> {
  if (!ttsEnabled()) throw new TtsError(503, "tts_disabled");
  const window = windowFor(uid);
  if (++window.requests > limit("TTS_REQUESTS_PER_HOUR", 600)) {
    throw new TtsError(429, "rate_limited", "too many pronunciation requests this hour");
  }

  const override = await overrideFor(wordKey(input.expression, input.reading));
  const voice = voiceName();
  const text = override?.text ?? textFor(input);
  const yomigana = override?.yomigana;
  const hash = clipHash(voice, text, yomigana, override?.take ?? 0);
  const etag = `"${hash.slice(0, 20)}"`;
  if (ifNoneMatch && ifNoneMatch.split(",").map((value) => value.trim()).includes(etag)) {
    return { notModified: true, voice, text, yomigana, etag };
  }
  const key = cacheKey(voice, hash);
  const bucket = bucketName() ? getStorage().bucket(bucketName()) : null;

  if (bucket) {
    try {
      const [audio] = await bucket.file(key).download();
      return { notModified: false, audio, cache: "hit", voice, text, yomigana, etag };
    } catch (err) {
      if ((err as { code?: number }).code !== 404) {
        log("WARNING", "tts cache read failed", { error: (err as Error).message });
      }
    }
  }

  if (++window.misses > limit("TTS_MISSES_PER_HOUR", 120)) {
    throw new TtsError(429, "rate_limited", "too many new pronunciations this hour");
  }

  // Concurrent taps on the same new word share one synthesis.
  let pending = inflight.get(key);
  if (!pending) {
    pending = synthesize(text, voice, yomigana).finally(() => inflight.delete(key));
    inflight.set(key, pending);
  }
  const audio = await pending;
  if (bucket) {
    bucket
      .file(key)
      .save(audio, { resumable: false, contentType: "audio/mpeg", metadata: { metadata: { text, voice, yomigana: yomigana ?? "" } } })
      .catch((err: Error) => log("WARNING", "tts cache write failed", { error: err.message }));
  }
  return { notModified: false, audio, cache: "miss", voice, text, yomigana, etag };
}
