// Clip JLPT level prompt, answer shape and pace floor. Pure: shared by the
// Gemini step (../level.ts) and by coding agents.
import { z } from "zod";
import { CLIP_PACE_FAST_FROM } from "@/lib/experiments/clips/tags";

/** Bump when the prompt text or answer shape changes (prompts.test.ts pins both). */
export const LEVEL_PROMPT_VERSION = 1;

/**
 * Characters per second of speech at which a clip is at least N3 for a
 * listener, whatever its vocabulary. Same as the "fast" pace tag (tags.ts).
 * The editor rated the 瞬間seju dramas (9.6) N2–N3; the model had said N4.
 */
export const LEVEL_FAST_PACE = CLIP_PACE_FAST_FROM;

export const levelAnswerSchema = z.object({
  jlptLevel: z.number().int().min(1).max(5),
  reason: z.string(),
});
export type LevelAnswer = z.infer<typeof levelAnswerSchema>;

/** Gemini responseSchema for the same shape. */
export const LEVEL_GEMINI_SCHEMA = {
  type: "object",
  properties: { jlptLevel: { type: "integer" }, reason: { type: "string" } },
  required: ["jlptLevel", "reason"],
} as const;

export function buildLevelPrompt(sentences: string[], pace: number | null): string {
  const paceLine =
    pace !== null
      ? `\nPace: ${pace.toFixed(1)} characters per second of speech (pauses between lines left out). For reference: learner materials and slow, careful speech run 4–6; relaxed everyday conversation 6–8; brisk native speech 8–9; fast native speech, as in TV dramas, comedy and many vlogs, 9 or more.`
      : "";
  return `Rate how hard this Japanese video clip is for a learner who is listening to it with the transcript.

Answer with the JLPT level a learner needs to follow most of the clip (roughly 80% of the words and the grammar holding the sentences together):
- 5 = N5: very common words, short simple sentences, basic particles and です/ます or simple plain forms.
- 4 = N4: everyday vocabulary, て-form chains, simple conditionals, potential and giving/receiving forms.
- 3 = N3: natural everyday conversation, casual contractions, wider vocabulary, passive and causative, explanatory のだ.
- 2 = N2: abstract or topical vocabulary, long sentences, formal or written-style grammar, dense casual speech.
- 1 = N1: specialised, literary or idiomatic language, heavy slang or dialect, rare grammar.

Rules:
- Judge the clip as a whole, not its hardest word: one rare noun in an otherwise simple clip does not raise the level; several, or hard grammar throughout, do.
- Names, loanwords in katakana and fillers (えー, あの) are not difficulty.
- This is listening, not reading: simple words said fast by native speakers to each other are hard to follow. At ${LEVEL_FAST_PACE} or more characters per second the clip is N3 or harder. Below that, judge mainly by the words and grammar; most native speech runs 6–9, so an ordinary pace is not a reason to raise the level.
- Fast, contracted or slurred casual speech, and quick back-and-forth between several speakers, are harder than their vocabulary suggests.
- "reason": one short English sentence naming the words or grammar that set the level.

Transcript (one sentence per line):
${sentences.join("\n")}${paceLine}`;
}

/**
 * The prompt asks for this; make sure of it, so fast clips never reach
 * beginners. Applied to every answer, whoever gave it.
 */
export function applyLevelPaceFloor(answer: LevelAnswer, pace: number | null): LevelAnswer {
  const reason = answer.reason.trim();
  if (pace !== null && pace >= LEVEL_FAST_PACE && answer.jlptLevel > 3) {
    return {
      jlptLevel: 3,
      reason: `${reason} Raised to N3 for its pace (${pace.toFixed(1)} characters/s).`,
    };
  }
  return { jlptLevel: answer.jlptLevel, reason };
}
