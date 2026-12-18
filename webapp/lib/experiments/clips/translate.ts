import "server-only";
import { getProviderKey } from "@/lib/secrets";
import {
  geminiGenerateContentUrl,
  geminiTextModel,
  geminiThinkingConfig,
} from "@/lib/gemini/text-model";
import { ClipPipelineError } from "@/lib/experiments/clips/asr";
import type { GeminiTokenCounts } from "@/lib/experiments/clips/types";
import { addTokenCounts, geminiTokenCounts, ZERO_TOKENS } from "@/lib/experiments/clips/usage";
import { fetchGemini } from "@/lib/gemini/error-tracking";
import {
  buildTranslatePrompt,
  TRANSLATE_GEMINI_SCHEMA,
  translateAnswerSchema,
  translationsByLine,
} from "@/lib/experiments/clips/prompts/translate";

/** Calls after the first only ask for lines still missing. */
const MAX_ATTEMPTS = 3;

async function requestTranslations(
  apiKey: string,
  model: string,
  prompt: string
): Promise<{ byLine: Map<number, string>; tokens: GeminiTokenCounts }> {
  const thinkingConfig = geminiThinkingConfig(model, "low");
  const response = await fetchGemini(geminiGenerateContentUrl(model), {
    method: "POST",
    headers: { "x-goog-api-key": apiKey, "Content-Type": "application/json" },
    body: JSON.stringify({
      contents: [{ role: "user", parts: [{ text: prompt }] }],
      generationConfig: {
        ...(thinkingConfig ? { thinkingConfig } : {}),
        responseMimeType: "application/json",
        responseSchema: TRANSLATE_GEMINI_SCHEMA,
      },
    }),
    signal: AbortSignal.timeout(120_000),
  },
  { feature: "clip_translate", model }
);

  if (!response.ok) {
    const body = await response.text().catch(() => "");
    throw new ClipPipelineError(
      `Gemini translate failed (HTTP ${response.status}): ${body.slice(0, 500)}`,
      502
    );
  }
  const json = await response.json();
  const tokens = geminiTokenCounts(json);
  const empty = { byLine: new Map<number, string>(), tokens };
  const raw = json?.candidates?.[0]?.content?.parts
    ?.map((part: { text?: string }) => part?.text ?? "")
    .join("");
  if (typeof raw !== "string" || raw.trim().length === 0) return empty;
  let parsed;
  try {
    parsed = translateAnswerSchema.safeParse(JSON.parse(raw));
  } catch {
    return empty;
  }
  if (!parsed.success) return empty;
  return { byLine: translationsByLine(parsed.data), tokens };
}

/**
 * Translates the whole transcript in one Gemini call, keyed by line number so
 * a dropped or merged line can't shift the rest. Lines still missing are
 * re-requested (with the full transcript as context) up to MAX_ATTEMPTS.
 */
export async function translateClipSentences(
  sentences: string[],
  modelOverride?: string
): Promise<{ model: string; translations: string[]; calls: number; tokens: GeminiTokenCounts }> {
  if (sentences.length === 0) {
    throw new ClipPipelineError("Transcribe or enter the transcript first.", 400);
  }
  const apiKey = getProviderKey("gemini");
  if (!apiKey) throw new ClipPipelineError("Missing Gemini API key.");
  const model = modelOverride ?? geminiTextModel();

  const translations: (string | undefined)[] = sentences.map(() => undefined);
  let missing = sentences.map((_, i) => i);
  let calls = 0;
  let tokens = ZERO_TOKENS;
  for (let attempt = 0; attempt < MAX_ATTEMPTS && missing.length > 0; attempt++) {
    const result = await requestTranslations(apiKey, model, buildTranslatePrompt(sentences, missing));
    calls += 1;
    tokens = addTokenCounts(tokens, result.tokens);
    const byLine = result.byLine;
    for (const i of missing) {
      const en = byLine.get(i);
      if (en) translations[i] = en;
    }
    missing = missing.filter((i) => translations[i] === undefined);
  }
  if (missing.length > 0) {
    throw new ClipPipelineError(
      `Gemini didn't translate line${missing.length === 1 ? "" : "s"} ${missing
        .map((i) => i + 1)
        .join(", ")} after ${MAX_ATTEMPTS} tries. Try again, or fill ${
        missing.length === 1 ? "it" : "them"
      } in by hand.`,
      502
    );
  }
  return { model, translations: translations as string[], calls, tokens };
}
