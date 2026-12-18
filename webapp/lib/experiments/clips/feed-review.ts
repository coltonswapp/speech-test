import "server-only";
import { getProviderKey } from "@/lib/secrets";
import { GEMINI_FEED_MODEL_DEFAULT } from "@/lib/gemini/models";
import { geminiGenerateContentUrl, geminiThinkingConfig } from "@/lib/gemini/text-model";
import { ClipPipelineError } from "@/lib/experiments/clips/asr";
import type { ClipDraft, GeminiTokenCounts } from "@/lib/experiments/clips/types";
import { geminiTokenCounts } from "@/lib/experiments/clips/usage";
import { fetchGemini } from "@/lib/gemini/error-tracking";
import {
  buildFeedPrompt,
  FEED_GEMINI_SCHEMA,
  feedAnswerSchema,
} from "@/lib/experiments/clips/prompts/feed";

/** One Gemini call over the transcript and its English. */
export async function reviewClipForFeed(
  draft: ClipDraft,
  modelOverride?: string
): Promise<{ model: string; suitable: boolean; reason: string; tokens: GeminiTokenCounts }> {
  const apiKey = getProviderKey("gemini");
  if (!apiKey) throw new ClipPipelineError("Missing Gemini API key.");
  const model =
    modelOverride ?? (process.env.GEMINI_FEED_MODEL?.trim() || GEMINI_FEED_MODEL_DEFAULT);
  const thinkingConfig = geminiThinkingConfig(model, "low");

  const response = await fetchGemini(geminiGenerateContentUrl(model), {
    method: "POST",
    headers: { "x-goog-api-key": apiKey, "Content-Type": "application/json" },
    body: JSON.stringify({
      contents: [{ role: "user", parts: [{ text: buildFeedPrompt(draft) }] }],
      generationConfig: {
        ...(thinkingConfig ? { thinkingConfig } : {}),
        responseMimeType: "application/json",
        responseSchema: FEED_GEMINI_SCHEMA,
      },
    }),
    signal: AbortSignal.timeout(120_000),
  },
  { feature: "clip_feed_review", model }
);
  if (!response.ok) {
    const body = await response.text().catch(() => "");
    throw new ClipPipelineError(
      `Gemini feed check failed (HTTP ${response.status}): ${body.slice(0, 500)}`,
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
    parsed = feedAnswerSchema.safeParse(JSON.parse(typeof raw === "string" ? raw : ""));
  } catch {
    throw new ClipPipelineError("Gemini feed check was not JSON.", 502);
  }
  if (!parsed.success) throw new ClipPipelineError("Gemini feed check had no verdict.", 502);
  return { model, suitable: parsed.data.suitable, reason: parsed.data.reason.trim(), tokens };
}
