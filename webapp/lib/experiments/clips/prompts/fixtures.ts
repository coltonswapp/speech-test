// Fixed inputs for the prompt snapshot tests (prompts.test.ts). Test data only.
import type { ClipDraft } from "@/lib/experiments/clips/types";

export const FIXTURE_SENTENCES = [
  "えー、今日は奈良に来てます",
  "見て、鹿がいっぱい！",
  "せんべい買ったんですけど",
  "うわ、めっちゃ来た",
];

/** Only the fields the feed prompt reads; the rest of a draft doesn't matter. */
export const FIXTURE_FEED_DRAFT = {
  durationSec: 42.4,
  video: { title: "Feeding the deer in Nara", channelName: "Shun's Walks" },
  sentences: [
    { text: FIXTURE_SENTENCES[0], en: "Um, today I'm in Nara." },
    { text: FIXTURE_SENTENCES[1], en: "  Look, so many deer!  " },
    { text: FIXTURE_SENTENCES[2], en: "   " },
    { text: FIXTURE_SENTENCES[3] },
  ],
} as unknown as ClipDraft;

export const FIXTURE_FEED_DRAFT_NO_VIDEO = {
  ...FIXTURE_FEED_DRAFT,
  video: undefined,
} as unknown as ClipDraft;
