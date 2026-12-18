// Clip translate prompt and answer shape. Pure: shared by the Gemini step
// (../translate.ts) and by coding agents, which must get the exact same text.
import { z } from "zod";

/** Bump when the prompt text or answer shape changes (prompts.test.ts pins both). */
export const TRANSLATE_PROMPT_VERSION = 1;

export const translateAnswerSchema = z.object({
  translations: z.array(z.object({ line: z.number().int(), en: z.string() })),
});
export type TranslateAnswer = z.infer<typeof translateAnswerSchema>;

/** Gemini responseSchema for the same shape. */
export const TRANSLATE_GEMINI_SCHEMA = {
  type: "object",
  properties: {
    translations: {
      type: "array",
      items: {
        type: "object",
        properties: { line: { type: "integer" }, en: { type: "string" } },
        required: ["line", "en"],
      },
    },
  },
  required: ["translations"],
} as const;

export function buildTranslatePrompt(sentences: string[], wanted: number[]): string {
  const numbered = sentences.map((s, i) => `[${i}] ${s}`).join("\n");
  const scope =
    wanted.length === sentences.length
      ? `Return one translation for every line, [0] to [${sentences.length - 1}].`
      : `Return translations only for these lines: ${wanted.map((i) => `[${i}]`).join(", ")}. The other lines are context.`;
  return `Translate this Japanese video transcript into natural English for a Japanese learner reading along.

Rules:
- ${scope} Each item is {"line": <the line number>, "en": <its translation>}. Never merge or split lines; a short line ("Yes.", "Wow!") still gets its own item.
- Use the whole transcript as context (who is speaking, what "it" refers to), but translate each line on its own so it lines up with its Japanese.
- Keep the speaker's tone and register. Translate fillers lightly ("um", "well") or drop them when English wouldn't say them.
- Keep names as written in romaji (e.g. Shun, Nara). No notes, brackets, romaji or explanations.
- A line cut off mid-sentence stays cut off ("...").

Transcript:
${numbered}`;
}

/**
 * Non-empty translations by line number, trimmed. The first answer for a line
 * wins; empty answers count as missing.
 */
export function translationsByLine(answer: TranslateAnswer): Map<number, string> {
  const byLine = new Map<number, string>();
  for (const { line, en } of answer.translations) {
    const text = en.trim();
    if (text && !byLine.has(line)) byLine.set(line, text);
  }
  return byLine;
}
