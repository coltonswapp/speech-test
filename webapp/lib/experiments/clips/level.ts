import "server-only";
import { getProviderKey } from "@/lib/secrets";
import { geminiGenerateContentUrl, geminiThinkingConfig } from "@/lib/gemini/text-model";
import { GEMINI_LEVEL_MODEL_DEFAULT } from "@/lib/gemini/models";
import { ClipPipelineError } from "@/lib/experiments/clips/asr";
import type { GeminiTokenCounts } from "@/lib/experiments/clips/types";
import { geminiTokenCounts } from "@/lib/experiments/clips/usage";
import { clipSpeechPace } from "@/lib/experiments/clips/tags";
import { fetchGemini } from "@/lib/gemini/error-tracking";
import {
  applyLevelPaceFloor,
  buildLevelPrompt,
  LEVEL_FAST_PACE,
  LEVEL_GEMINI_SCHEMA,
  levelAnswerSchema,
} from "@/lib/experiments/clips/prompts/level";

export { LEVEL_FAST_PACE };

export { clipSpeechPace };

/** One Gemini call over the whole transcript. */
export async function estimateClipLevel(
  sentences: string[],
  pace: number | null,
  modelOverride?: string
): Promise<{ model: string; jlptLevel: number; reason: string; tokens: GeminiTokenCounts }> {
  if (sentences.length === 0) {
    throw new ClipPipelineError("Transcribe or enter the transcript first.", 400);
  }
  const apiKey = getProviderKey("gemini");
  if (!apiKey) throw new ClipPipelineError("Missing Gemini API key.");
  const model = modelOverride ?? (process.env.GEMINI_LEVEL_MODEL?.trim() || GEMINI_LEVEL_MODEL_DEFAULT);
  const thinkingConfig = geminiThinkingConfig(model, "low");

  const response = await fetchGemini(geminiGenerateContentUrl(model), {
    method: "POST",
    headers: { "x-goog-api-key": apiKey, "Content-Type": "application/json" },
    body: JSON.stringify({
      contents: [{ role: "user", parts: [{ text: buildLevelPrompt(sentences, pace) }] }],
      generationConfig: {
        ...(thinkingConfig ? { thinkingConfig } : {}),
        responseMimeType: "application/json",
        responseSchema: LEVEL_GEMINI_SCHEMA,
      },
    }),
    signal: AbortSignal.timeout(120_000),
  },
  { feature: "clip_level", model }
);
  if (!response.ok) {
    const body = await response.text().catch(() => "");
    throw new ClipPipelineError(
      `Gemini level estimate failed (HTTP ${response.status}): ${body.slice(0, 500)}`,
      502
    );
  }
  const json = await response.json();
  const tokens = geminiTokenCounts(json);
  const raw = json?.candidates?.[0]?.content?.parts
    ?.map((part: { text?: string }) => part?.text ?? "")
    .join("");
  let parsed;
  try {
    parsed = levelAnswerSchema.safeParse(JSON.parse(typeof raw === "string" ? raw : ""));
  } catch {
    throw new ClipPipelineError("Gemini level estimate was not JSON.", 502);
  }
  if (!parsed.success) {
    throw new ClipPipelineError("Gemini level estimate had no level from 1 to 5.", 502);
  }
  const { jlptLevel, reason } = applyLevelPaceFloor(parsed.data, pace);
  return { model, jlptLevel, reason, tokens };
}
