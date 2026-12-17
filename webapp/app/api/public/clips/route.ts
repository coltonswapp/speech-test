import { NextResponse } from "next/server";
import type { NextRequest } from "next/server";
import { requirePublicContentAccess } from "@/lib/client-auth";
import { CLIP_SHUFFLE_SEED, decodeClipCursor, listPublicClips } from "@/lib/experiments/clips/clip-index";
import { YOUTUBE_ID_PATTERN } from "@/lib/experiments/clips/types";
import { CLIP_TAG_FACETS, type ClipTagFacet } from "@/lib/experiments/clips/tags";

const PUBLIC_CLIPS_MAX_LIMIT = 50;

/**
 * Aligned, non-deprecated experiment clips for the app, newest first. Read
 * from the clip index (lib/experiments/clips/clip-index.ts).
 *
 * `?level=5` (5 = N5 … 1 = N1) is the learner's level: only clips rated at
 * that level or easier come back, and unrated clips are left out. Without it,
 * every clip is listed.
 *
 * `?jlpt=3` keeps only clips rated exactly that level (N3), for browsing one
 * level at a time. Combines with everything else, including `level`.
 *
 * `?feed=1` keeps only feed clips (see lib/experiments/clips/feed.ts): the
 * ones worth a swipe. The rest stay listed without it, and by `video_id`.
 *
 * `?limit=20` pages the list (at most 50): the response's `next_cursor`,
 * passed back as `?cursor=`, gets the next page; null on the last one.
 * Without `limit`, every clip comes back at once (older app builds).
 *
 * `?seed=<random>` shuffles instead of newest first: the same seed gives the
 * same order (so paging works), a new seed a new one. The app sends a fresh
 * seed per feed. Ignored with `video_id`.
 *
 * `?video_id=<YouTube id>` keeps only the clips cut from that video, in video
 * order (earliest first): "more from this video" next to a clip. Not paged.
 *
 * Tag filters (values in lib/experiments/clips/tags.ts; /api/public/clips/facets
 * lists the ones in use, with counts): `?format=`, `?topic=`, `?register=`,
 * `?speakers=`, `?dialect=`, `?pace=` (slow, natural, fast) and `?series=`.
 * Comma-separate values for "any of" within a facet; facets combine with "and":
 * `?format=vlog,anime&topic=food&pace=slow`. Untagged clips never match a tag
 * filter (pace only needs alignment).
 *
 * `?q=` searches the video title, channel, the clip's first line and its tag
 * values (case-insensitive substring), e.g. `?q=ラーメン` or `?q=kansai`.
 */
export async function GET(request: NextRequest) {
  const denied = await requirePublicContentAccess(request);
  if (denied) return denied;

  const params = request.nextUrl.searchParams;
  const levelParam = params.get("level");
  const level = levelParam === null ? null : Number(levelParam);
  if (level !== null && !(Number.isInteger(level) && level >= 1 && level <= 5)) {
    return NextResponse.json({ error: "level must be 1 (N1) to 5 (N5)." }, { status: 400 });
  }
  const jlptParam = params.get("jlpt");
  const jlpt = jlptParam === null ? null : Number(jlptParam);
  if (jlpt !== null && !(Number.isInteger(jlpt) && jlpt >= 1 && jlpt <= 5)) {
    return NextResponse.json({ error: "jlpt must be 1 (N1) to 5 (N5)." }, { status: 400 });
  }
  const videoId = params.get("video_id");
  if (videoId !== null && !YOUTUBE_ID_PATTERN.test(videoId)) {
    return NextResponse.json({ error: "video_id must be a YouTube video id." }, { status: 400 });
  }
  const limitParam = params.get("limit");
  const limit = limitParam === null ? null : Number(limitParam);
  if (limit !== null && !(Number.isInteger(limit) && limit >= 1 && limit <= PUBLIC_CLIPS_MAX_LIMIT)) {
    return NextResponse.json(
      { error: `limit must be 1 to ${PUBLIC_CLIPS_MAX_LIMIT}.` },
      { status: 400 }
    );
  }
  const cursorParam = params.get("cursor");
  const cursor = cursorParam ? decodeClipCursor(cursorParam) : null;
  if (cursorParam && !cursor) {
    return NextResponse.json({ error: "Bad cursor." }, { status: 400 });
  }
  const seed = params.get("seed");
  if (seed !== null && !CLIP_SHUFFLE_SEED.test(seed)) {
    return NextResponse.json({ error: "seed must be 1–64 letters, digits, - or _." }, { status: 400 });
  }
  if (cursor && videoId === null && (cursor.kind === "shuffle") !== (seed !== null)) {
    return NextResponse.json({ error: "cursor doesn’t match seed." }, { status: 400 });
  }
  const feedOnly = ["1", "true"].includes(params.get("feed") ?? "");
  const q = params.get("q")?.trim() || null;
  if (q !== null && q.length > 100) {
    return NextResponse.json({ error: "q is at most 100 characters." }, { status: 400 });
  }
  const tags: Partial<Record<ClipTagFacet, string[]>> = {};
  for (const facet of CLIP_TAG_FACETS) {
    const raw = params.get(facet);
    if (raw === null) continue;
    // Series names are free text and may hold commas; one series per request.
    const values = (facet === "series" ? [raw] : raw.split(",")).map((v) => v.trim()).filter(Boolean);
    if (values.length === 0 || values.length > 20 || values.some((v) => v.length > 80)) {
      return NextResponse.json({ error: `Bad ${facet} filter.` }, { status: 400 });
    }
    tags[facet] = values;
  }
  try {
    const { clips, nextCursor } = await listPublicClips({
      feedOnly, level, jlpt, videoId, tags, q, seed, limit, cursor,
    });
    return NextResponse.json(
      { clips, ...(limit !== null ? { next_cursor: nextCursor } : {}) },
      { headers: { "Cache-Control": "private, no-store" } }
    );
  } catch (error) {
    console.error("[public/clips]", error);
    return NextResponse.json({ error: "Couldn’t list clips." }, { status: 500 });
  }
}
