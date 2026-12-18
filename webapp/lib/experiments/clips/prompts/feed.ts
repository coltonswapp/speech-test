// Clip feed-verdict prompt and answer shape. Pure: shared by the Gemini step
// (../feed-review.ts) and by coding agents. The measured rules (../feed.ts)
// run first; this verdict is only asked for clips that pass them.
import { z } from "zod";

/** Bump when the prompt text or answer shape changes (prompts.test.ts pins both). */
export const FEED_PROMPT_VERSION = 2;

export const feedAnswerSchema = z.object({ suitable: z.boolean(), reason: z.string() });
export type FeedAnswer = z.infer<typeof feedAnswerSchema>;

/** Gemini responseSchema for the same shape. */
export const FEED_GEMINI_SCHEMA = {
  type: "object",
  properties: { suitable: { type: "boolean" }, reason: { type: "string" } },
  required: ["suitable", "reason"],
} as const;

/** The parts of a clip draft the feed prompt reads. */
export type FeedPromptInput = {
  durationSec: number;
  video?: { title: string; channelName: string };
  sentences: Array<{ text: string; en?: string }>;
};

export function buildFeedPrompt(draft: FeedPromptInput): string {
  const lines = draft.sentences
    .map((s, i) => `${i + 1}. ${s.text}${s.en?.trim() ? `\n   ${s.en.trim()}` : ""}`)
    .join("\n");
  const source = draft.video ? `\nVideo: “${draft.video.title}” by ${draft.video.channelName}` : "";
  return `You are choosing clips for the feed of a Japanese learning app. A learner swipes through short clips cut from YouTube videos, one at a time, each with its transcript. They have not seen the rest of the video. This clip was cut automatically at a pause, so it may start or end anywhere.

Decide whether this clip is worth showing in the feed.

Suitable:
- Someone says something: an explanation, a story, an opinion, a description, a real exchange between people. There are sentences to learn from.
- It makes sense on its own. A learner can tell what is being talked about without the minutes before it.
- Short, simple lines are fine, even good, when they add up to something: a little scene or story with a point (a misunderstanding cleared up, a request and a reply, a joke with a payoff). Slow, simple dialogue is what beginners need.
- Reactions are fine. A clip full of exclamations and reactions to what is on screen (うま！, すごい, やばい, なんだこれ？) is suitable as long as people also say some real sentences: reactions are real, everyday Japanese.

Not suitable:
- Almost nothing said in sentences: only single words, greetings or fillers (えー, うん, はい) with hardly a full sentence in the clip.
- A fragment that depends on what came before or stops before its point, so it is confusing alone.
- Channel housekeeping: intro or outro patter, asking for likes and subscriptions, sponsor reads.
- The transcript looks wrong or garbled (lines that don't fit together), so the clip would teach mistakes.

A clip can be casual, short on vocabulary or easy and still be suitable; judge whether it is worth a learner's minute, not how advanced it is. When it is a close call, say no: the clip stays available outside the feed.

"reason": one short English sentence a reviewer can check against the transcript.
${source}
Length: ${draft.durationSec.toFixed(0)} s
Transcript (Japanese, then its English):
${lines}`;
}
