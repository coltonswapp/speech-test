import {
  boolean,
  index,
  integer,
  jsonb,
  pgTable,
  primaryKey,
  real,
  text,
  timestamp,
  uniqueIndex,
  uuid,
} from "drizzle-orm/pg-core";
import { sql } from "drizzle-orm";

// --- TTS Studio ---

export const ttsDialogueGroup = pgTable("tts_dialogue_group", {
  id: text("id").primaryKey(), // slug
  title: text("title").notNull(),
});

export const ttsProject = pgTable(
  "tts_project",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    createdAt: timestamp("created_at", { withTimezone: true })
      .notNull()
      .defaultNow(),
    updatedAt: timestamp("updated_at", { withTimezone: true })
      .notNull()
      .defaultNow(),
    promptText: text("prompt_text").notNull().default(""),
    instructions: text("instructions"),
    provider: text("provider").notNull(), // openai | elevenlabs | gemini
    voice: text("voice").notNull(),
    model: text("model").notNull(),
    selectedVariantId: uuid("selected_variant_id"),
    compositionMode: text("composition_mode").notNull().default("narration"), // narration | conversation
    speaker1Voice: text("speaker1_voice"),
    speaker2Voice: text("speaker2_voice"),
    speaker1Name: text("speaker1_name"),
    speaker2Name: text("speaker2_name"),
    trackName: text("track_name"),
    groupId: text("group_id").references(() => ttsDialogueGroup.id),
    // Scenario-backed projects read their lines from dialogue_scenario.lines
    // at generation time; tts_dialogue_line only backs ad-hoc tracks.
    sourceScenarioId: text("source_scenario_id").references(
      () => dialogueScenario.id,
      { onDelete: "cascade" }
    ),
    groupOrderIndex: integer("group_order_index"),
  },
  (t) => [
    uniqueIndex("tts_project_source_scenario_idx").on(t.sourceScenarioId),
  ]
);

export const ttsDialogueLine = pgTable("tts_dialogue_line", {
  id: uuid("id").primaryKey().defaultRandom(),
  projectId: uuid("project_id")
    .notNull()
    .references(() => ttsProject.id, { onDelete: "cascade" }),
  speaker: text("speaker").notNull(), // speaker1 | speaker2
  text: text("text").notNull(),
  orderIndex: integer("order_index").notNull(),
});

export const ttsVariant = pgTable("tts_variant", {
  id: uuid("id").primaryKey().defaultRandom(),
  projectId: uuid("project_id")
    .notNull()
    .references(() => ttsProject.id, { onDelete: "cascade" }),
  createdAt: timestamp("created_at", { withTimezone: true })
    .notNull()
    .defaultNow(),
  audioObjectKey: text("audio_object_key").notNull(), // R2 key, WAV
  sampleRate: real("sample_rate").notNull(),
  audioByteCount: integer("audio_byte_count").notNull(),
  trimSampleLower: integer("trim_sample_lower"),
  trimSampleUpper: integer("trim_sample_upper"),
  dialogueLineSwitchSamples: integer("dialogue_line_switch_samples").array(),
  notes: text("notes"),
  rating: integer("rating"),
  isSelected: boolean("is_selected").notNull().default(false),
  voice: text("voice").notNull(),
  provider: text("provider").notNull(),
  // sha256 of the spoken content (mapped speaker + text sequence) at
  // generation time; null on takes generated before this column existed.
  contentHash: text("content_hash"),
  // Optional learner-token karaoke timing for this take (working copy).
  tokenSync: jsonb("token_sync"),
});

export const ttsVariantSentence = pgTable("tts_variant_sentence", {
  id: uuid("id").primaryKey().defaultRandom(),
  variantId: uuid("variant_id")
    .notNull()
    .references(() => ttsVariant.id, { onDelete: "cascade" }),
  index: integer("index").notNull(),
  text: text("text").notNull(),
  sampleLower: integer("sample_lower").notNull(),
  sampleUpper: integer("sample_upper").notNull(),
  peaks: real("peaks").array(),
});

export const voicePreview = pgTable(
  "voice_preview",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    createdAt: timestamp("created_at", { withTimezone: true })
      .notNull()
      .defaultNow(),
    provider: text("provider").notNull(), // openai | gemini
    voice: text("voice").notNull(),
    audioObjectKey: text("audio_object_key").notNull(), // R2 key, WAV
    sampleRate: real("sample_rate").notNull(),
  },
  (t) => [uniqueIndex("voice_preview_provider_voice_idx").on(t.provider, t.voice)]
);

// Studio notes + gender for TTS casting (Gemini-first). Seeded from the
// voice catalog on list; pitch/breathiness/etc. axes can land later.
export const ttsVoiceProfile = pgTable(
  "tts_voice_profile",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    createdAt: timestamp("created_at", { withTimezone: true })
      .notNull()
      .defaultNow(),
    updatedAt: timestamp("updated_at", { withTimezone: true })
      .notNull()
      .defaultNow(),
    provider: text("provider").notNull(), // gemini
    voice: text("voice").notNull(),
    gender: text("gender").notNull().default("unknown"), // female|male|neutral|unknown
    notes: text("notes").notNull().default(""),
  },
  (t) => [
    uniqueIndex("tts_voice_profile_provider_voice_idx").on(t.provider, t.voice),
  ]
);

// Same-gender cast distinguishability. voice_a < voice_b lexicographically.
export const ttsVoicePairRating = pgTable(
  "tts_voice_pair_rating",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    createdAt: timestamp("created_at", { withTimezone: true })
      .notNull()
      .defaultNow(),
    updatedAt: timestamp("updated_at", { withTimezone: true })
      .notNull()
      .defaultNow(),
    provider: text("provider").notNull(), // gemini
    voiceA: text("voice_a").notNull(),
    voiceB: text("voice_b").notNull(),
    rating: text("rating").notNull(), // green|yellow|red
    notes: text("notes"),
  },
  (t) => [
    uniqueIndex("tts_voice_pair_rating_provider_voices_idx").on(
      t.provider,
      t.voiceA,
      t.voiceB
    ),
  ]
);

export const ttsExport = pgTable("tts_export", {
  id: uuid("id").primaryKey().defaultRandom(),
  variantId: uuid("variant_id")
    .notNull()
    .references(() => ttsVariant.id, { onDelete: "cascade" }),
  createdAt: timestamp("created_at", { withTimezone: true })
    .notNull()
    .defaultNow(),
  format: text("format").notNull(), // wav | mp3 | m4a
  objectKey: text("object_key").notNull(),
  byteCount: integer("byte_count").notNull(),
  durationSeconds: real("duration_seconds").notNull(),
  sourceByteCount: integer("source_byte_count").notNull(),
});

// One-off Generate workspace clips. Keys stay under tts/generate/ so save/delete
// cannot touch TTS Studio takes, voice takes, or published learner audio.
export const ttsGeneration = pgTable(
  "tts_generation",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    createdAt: timestamp("created_at", { withTimezone: true })
      .notNull()
      .defaultNow(),
    updatedAt: timestamp("updated_at", { withTimezone: true })
      .notNull()
      .defaultNow(),
    savedAt: timestamp("saved_at", { withTimezone: true }),
    expiresAt: timestamp("expires_at", { withTimezone: true }),
    status: text("status").notNull().default("ready"), // pending | ready | failed | purging
    revision: integer("revision").notNull().default(0),
    error: text("error"),
    title: text("title").notNull().default(""),
    kind: text("kind").notNull().default("tts"), // tts | upload
    model: text("model"),
    requestId: text("request_id"),
    contentHash: text("content_hash"),
    lines: jsonb("lines").notNull(),
    lineTimings: jsonb("line_timings"),
    tokenSync: jsonb("token_sync"),
    transcript: text("transcript"),
    wavObjectKey: text("wav_object_key"),
    mp3ObjectKey: text("mp3_object_key"),
    obsoleteObjectKeys: jsonb("obsolete_object_keys").$type<string[]>().notNull().default([]),
    sampleRate: real("sample_rate"),
    durationSeconds: real("duration_seconds").notNull(),
    byteCount: integer("byte_count"),
  },
  (t) => [
    uniqueIndex("tts_generation_request_id_idx").on(t.requestId),
    index("tts_generation_cleanup_idx").on(t.expiresAt),
  ],
);

// Reusable loopable ambience beds. Published as their own CDN object;
// the learner app plays them as a second looping track under dry dialogue.
export const ambienceAsset = pgTable("ambience_asset", {
  id: uuid("id").primaryKey().defaultRandom(),
  createdAt: timestamp("created_at", { withTimezone: true })
    .notNull()
    .defaultNow(),
  updatedAt: timestamp("updated_at", { withTimezone: true })
    .notNull()
    .defaultNow(),
  title: text("title").notNull(),
  kind: text("kind").notNull(), // preset slug or custom kebab-case type
  audioObjectKey: text("audio_object_key").notNull(),
  contentType: text("content_type").notNull(),
  durationSeconds: real("duration_seconds").notNull(),
  sampleRate: real("sample_rate"),
  byteCount: integer("byte_count").notNull(),
});

// --- Content Studio ---

export const grammarPoint = pgTable("grammar_point", {
  id: text("id").primaryKey(),
  orderIndex: integer("order_index").notNull(),
  title: text("title").notNull(),
  headlineEnglish: text("headline_english").notNull(),
  blurb: text("blurb"),
  forms: text("forms").array().notNull().default([]),
  formation: jsonb("formation").notNull().default([]),
  formationExamples: text("formation_examples").array(),
  usage: jsonb("usage"),
  usageLadders: jsonb("usage_ladders"),
  relatedPointIds: text("related_point_ids").array().notNull().default([]),
  examples: jsonb("examples").notNull().default([]),
  drills: jsonb("drills").notNull().default([]),
  pattern: text("pattern"),
  reading: text("reading"),
  shortDefinition: text("short_definition"),
  structure: text("structure"),
  register: text("register"), // casual | polite | formal
  contrastDrills: jsonb("contrast_drills"),
  status: text("status").notNull().default("draft"), // draft | needsRevision | approved
  reviewNotes: text("review_notes"),
  provenance: jsonb("provenance"),
  updatedAt: timestamp("updated_at", { withTimezone: true })
    .notNull()
    .defaultNow(),
});

export const grammarCheckpoint = pgTable("grammar_checkpoint", {
  id: text("id").primaryKey(),
  orderIndex: integer("order_index").notNull(),
  title: text("title").notNull(),
  subtitle: text("subtitle"),
  pointIds: text("point_ids").array().notNull().default([]),
});

export const grammarCurriculumBundleSnapshot = pgTable(
  "grammar_curriculum_bundle_snapshot",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    createdAt: timestamp("created_at", { withTimezone: true })
      .notNull()
      .defaultNow(),
    jlptLevel: integer("jlpt_level").notNull(),
    objectKey: text("object_key").notNull(), // backup JSON in R2
  }
);

export const recentPointView = pgTable("recent_point_view", {
  id: uuid("id").primaryKey().defaultRandom(),
  pointId: text("point_id")
    .notNull()
    .references(() => grammarPoint.id, { onDelete: "cascade" }),
  viewedAt: timestamp("viewed_at", { withTimezone: true })
    .notNull()
    .defaultNow(),
});

// Curriculum units — the grammar-band layer above dialogue collections.
// jlptLevel ties a unit to the grammar catalog's spine (5 = N5 … 4 = N4);
// orderIndex sequences units across the whole curriculum.
export const curriculumUnit = pgTable("curriculum_unit", {
  id: text("id").primaryKey(), // slug, immutable after create
  title: text("title").notNull(),
  subtitle: text("subtitle"),
  jlptLevel: integer("jlpt_level").notNull().default(5),
  orderIndex: integer("order_index").notNull().default(0),
  // Studio-only writer notes (storyboard / characters / background / freeform).
  // Never exported to /api/public/dialogues or the iOS app.
  notes: jsonb("notes"),
  updatedAt: timestamp("updated_at", { withTimezone: true })
    .notNull()
    .defaultNow(),
});

// Shizen dialogue collections (e.g. train-station.json) — one row per
// collection plus one row per scenario. Scenario ids store the full slug
// ("train-station/buying-a-ticket") exactly as exported.
export const dialogueCollection = pgTable("dialogue_collection", {
  id: text("id").primaryKey(), // slug, immutable after create
  unitId: text("unit_id").references(() => curriculumUnit.id, {
    onDelete: "set null",
  }), // null = unfiled (experiments, legacy content)
  title: text("title").notNull(),
  subtitle: text("subtitle"),
  // Admin-only: setting + recurring cast, kept out of exported collection
  // files. Fed into scenario/line generation so new scenarios in this
  // collection stay consistent with established characters and voices.
  premise: text("premise"),
  sceneImage: text("scene_image"), // optional bundled asset-catalog name (legacy / fallback)
  thumbnailUrl: text("thumbnail_url"), // public CDN URL for lesson card thumbnail
  thumbnailSmallUrl: text("thumbnail_small_url"), // 512px WebP for path/grid stones
  orderIndex: integer("order_index").notNull().default(0), // position within unit (or unfiled list)
  // App visibility. Studio always lists every collection; the public CMS
  // only serves rows where this is true. New lessons start hidden.
  isActive: boolean("is_active").notNull().default(false),
  updatedAt: timestamp("updated_at", { withTimezone: true })
    .notNull()
    .defaultNow(),
});

export const dialogueScenario = pgTable("dialogue_scenario", {
  id: text("id").primaryKey(), // "<collectionId>/<slug>"
  collectionId: text("collection_id")
    .notNull()
    .references(() => dialogueCollection.id, { onDelete: "cascade" }),
  orderIndex: integer("order_index").notNull(),
  menuTitle: text("menu_title").notNull(),
  menuSubtitle: text("menu_subtitle"),
  japanese: text("japanese").notNull(), // headline example
  romaji: text("romaji").notNull(),
  english: text("english").notNull(),
  targetSubstring: text("target_substring"),
  audioKey: text("audio_key"), // absent → on-device TTS fallback
  publishedAudioUrl: text("published_audio_url"),
  publishedVariantId: uuid("published_variant_id"),
  publishedContentHash: text("published_content_hash"),
  publishedAt: timestamp("published_at", { withTimezone: true }),
  grammarPointIds: text("grammar_point_ids").array().notNull().default([]),
  setting: text("setting"),
  // Optional per-scenario CDN thumbnail. Null = inherit the collection's
  // thumbnail_url (the common case); set only for scenarios that deserve
  // their own art.
  thumbnailUrl: text("thumbnail_url"),
  thumbnailSmallUrl: text("thumbnail_small_url"),
  lines: jsonb("lines").notNull().default([]),
  highlights: jsonb("highlights"),
  quiz: jsonb("quiz"),
  // Snapshot of complete token karaoke timing, copied from the published
  // take. Omitted from export when null.
  tokenSync: jsonb("token_sync"),
  // Optional looping bed attached to the scene. Published dialogue stays dry;
  // the app plays this bed as a second track. Null = dialogue only.
  ambienceAssetId: uuid("ambience_asset_id").references(() => ambienceAsset.id, {
    onDelete: "set null",
  }),
  ambienceGainDb: real("ambience_gain_db"),
  ambienceOffsetSeconds: real("ambience_offset_seconds"),
  // One or more beds with optional start/end on the take. Empty/null = dry
  // or fall back to the single-column fields above.
  ambienceLayers: jsonb("ambience_layers"),
  // Ambience config fingerprint written at publish (not mixed into the m4a).
  publishedAmbienceHash: text("published_ambience_hash"),
  // Original Claude `.md` brief used to author the scene (Studio-only; never
  // exported to /api/public/dialogues or the iOS app).
  sourceScript: text("source_script"),
  // shizenapp.com free scene pages (GET /api/site/scenes). Opt-in; exported
  // only while now falls inside [webFreeFrom, webFreeUntil] (null = open).
  webFree: boolean("web_free").notNull().default(false),
  webFreeFrom: timestamp("web_free_from", { withTimezone: true }),
  webFreeUntil: timestamp("web_free_until", { withTimezone: true }),
  // Short lowercase place tag for site filtering ("festival", "cafe").
  webPlace: text("web_place"),
  // One public English sentence setting the scene. `setting` holds writer
  // notes and is never shown on the site.
  webSituation: text("web_situation"),
  // Per-token dictionary overrides for the site export, keyed
  // "<spokenLineIndex>:<tokenIndex>". See lib/site-scenes/glosses.ts.
  tokenGlosses: jsonb("token_glosses"),
  updatedAt: timestamp("updated_at", { withTimezone: true })
    .notNull()
    .defaultNow(),
});

/**
 * JMdict rows copied from the app's shizen/jmdict.sqlite (scripts/
 * build_jmdict.py) by `pnpm db:load-jmdict`, one row per sense. The site
 * scene export looks words up here so web glosses come from the same data
 * the app shows. Read-only at runtime.
 */
export const jmdictEntry = pgTable(
  "jmdict_entry",
  {
    id: integer("id").primaryKey(),
    sequence: integer("sequence").notNull(),
    expression: text("expression").notNull(),
    reading: text("reading").notNull(),
    primaryReading: text("primary_reading"),
    glossary: text("glossary").notNull(),
    tags: text("tags"),
    score: integer("score").notNull().default(0),
  },
  (table) => [
    index("jmdict_entry_expression_idx").on(table.expression),
    index("jmdict_entry_reading_idx").on(table.reading),
    index("jmdict_entry_primary_reading_idx").on(table.primaryReading),
  ]
);

/**
 * Learner-client content QA for a scenario (dialogue + quiz looked over).
 * Distinct from Studio take review (`reviewedAt` / flag clear on TTS variants).
 * One row per scenario; missing row = nothing reviewed yet.
 */
export const dialogueScenarioContentQa = pgTable(
  "dialogue_scenario_content_qa",
  {
    scenarioId: text("scenario_id")
      .primaryKey()
      .references(() => dialogueScenario.id, { onDelete: "cascade" }),
    dialogueReviewedAt: timestamp("dialogue_reviewed_at", {
      withTimezone: true,
    }),
    quizReviewedAt: timestamp("quiz_reviewed_at", { withTimezone: true }),
    reviewNote: text("review_note"),
    /** Optional reviewer label from the client (staff email, device id, etc.). */
    reviewedBy: text("reviewed_by"),
    createdAt: timestamp("created_at", { withTimezone: true })
      .notNull()
      .defaultNow(),
    updatedAt: timestamp("updated_at", { withTimezone: true })
      .notNull()
      .defaultNow(),
  },
);

// Teaching patterns — curated curriculum spine (N5 seed first).
// Distinct from full grammarPoint teaching docs; ids may later align with
// grammarPoint ids so scenario tags (grammarPointIds) light up coverage counts.
export const teachingPattern = pgTable("teaching_pattern", {
  id: text("id").primaryKey(), // slug
  form: text("form").notNull(), // Japanese form
  gloss: text("gloss").notNull(),
  /** Textbook-style 1–2 sentence learner definition. Optional. */
  description: text("description"),
  jlptBand: integer("jlpt_band").notNull().default(5),
  category: text("category").notNull(), // communicative function
  status: text("status").notNull().default("seed"), // seed | planned | tagged | live
  notes: text("notes"),
  orderIndex: integer("order_index").notNull().default(0),
  updatedAt: timestamp("updated_at", { withTimezone: true })
    .notNull()
    .defaultNow(),
});

// --- Shizen notes (QA notes relayed to Shohei) ---

export const shizenNoteJob = pgTable("shizen_note_job", {
  id: text("id").primaryKey(), // job_<random>
  createdAt: timestamp("created_at", { withTimezone: true })
    .notNull()
    .defaultNow(),
  updatedAt: timestamp("updated_at", { withTimezone: true })
    .notNull()
    .defaultNow(),
  source: text("source").notNull(), // dialogue | quiz | screen
  sourceId: text("source_id").notNull(),
  title: text("title"),
  note: text("note").notNull(),
  agent: text("agent").notNull().default("shohei"), // shohei | vikram | hana
  url: text("url").notNull(),
  noteCreatedAt: timestamp("note_created_at", { withTimezone: true }).notNull(),
  screenshotJpeg: text("screenshot_jpeg"), // legacy inline base64; new notes use screenshotObjectKey
  screenshotObjectKey: text("screenshot_object_key"), // private R2 key, sent to Shohei as a signed URL
  status: text("status").notNull().default("queued"), // queued | delivered | failed
  error: text("error"),
});

// --- Shared ---

export const appSettings = pgTable("app_settings", {
  key: text("key").primaryKey(),
  value: jsonb("value").notNull(),
});

// --- Slideshow studio ---

export const slideshowPhoto = pgTable("slideshow_photo", {
  id: uuid("id").primaryKey().defaultRandom(),
  createdAt: timestamp("created_at", { withTimezone: true })
    .notNull()
    .defaultNow(),
  updatedAt: timestamp("updated_at", { withTimezone: true })
    .notNull()
    .defaultNow(),
  title: text("title").notNull(),
  tags: text("tags").array().notNull().default([]),
  objectKey: text("object_key").notNull(),
  thumbObjectKey: text("thumb_object_key").notNull(),
  contentType: text("content_type").notNull(),
  byteCount: integer("byte_count").notNull(),
  width: integer("width").notNull(),
  height: integer("height").notNull(),
});

export const slideshowDeck = pgTable("slideshow_deck", {
  id: uuid("id").primaryKey().defaultRandom(),
  createdAt: timestamp("created_at", { withTimezone: true })
    .notNull()
    .defaultNow(),
  updatedAt: timestamp("updated_at", { withTimezone: true })
    .notNull()
    .defaultNow(),
  kind: text("kind").notNull(), // spotlight | decomposition
  status: text("status").notNull().default("draft"), // draft | approved | exported
  usedSubject: text("used_subject").notNull(),
  recipeId: text("recipe_id").notNull().default("studio-light"),
  exportSize: text("export_size").notNull().default("story"),
  photoSet: text("photo_set").notNull().default("all"),
  photoSeed: integer("photo_seed").notNull().default(0),
  payload: jsonb("payload").notNull().default({}),
});

// --- Clip experiment index ---
// One row per clip draft (the draft itself stays in R2), so lists and the
// app's feed page through Postgres instead of reading every draft. Written
// on every draft save (lib/experiments/clips/store.ts); rebuilt from R2 by
// `pnpm clip:index-backfill`, which also creates the table.

export const clipIndex = pgTable(
  "clip_index",
  {
    id: text("id").primaryKey(),
    videoId: text("video_id").notNull(),
    /** Aligned and not deprecated: in the public clip list. */
    listed: boolean("listed").notNull(),
    inFeed: boolean("in_feed").notNull(),
    /** 5 = N5 … 1 = N1; null until rated. */
    jlptLevel: integer("jlpt_level"),
    /** Catalog tags as `facet:value` (`format:vlog`, `topic:food`, `pace:fast`…); see clipTagKeys. */
    tags: text("tags").array().notNull().default([]),
    /** Characters per second of speech; null until aligned. */
    pace: real("pace"),
    startSec: real("start_sec").notNull(),
    /** When the clip first appeared in the app (clipListedAt); the public list's order. */
    listedAt: timestamp("listed_at", { withTimezone: true }),
    createdAt: timestamp("created_at", { withTimezone: true }).notNull(),
    updatedAt: timestamp("updated_at", { withTimezone: true }).notNull(),
    /** Studio's ClipSummary. */
    summary: jsonb("summary").notNull(),
    /** The app's ClipPayloadSummary; null when not listed. */
    publicSummary: jsonb("public_summary"),
  },
  (t) => [
    index("clip_index_listed_idx").on(t.listed, t.inFeed, t.listedAt),
    index("clip_index_video_idx").on(t.videoId),
    index("clip_index_tags_idx").using("gin", t.tags),
  ]
);

// --- Clip token index ---
// One row per token per clip line, for surface / reading search (v1 is exact
// surface, including a word split across adjacent tokens). Drafts stay in R2;
// this is kept in step by writeClipDraft / deleteClip (same path as
// clip_index) and rebuilt by `pnpm clip:index-backfill`. lemma / grammar_tags
// are unused in v1.

export const clipTokenIndex = pgTable(
  "clip_token_index",
  {
    clipId: text("clip_id").notNull(),
    videoId: text("video_id").notNull(),
    lineIndex: integer("line_index").notNull(),
    lineText: text("line_text").notNull(),
    tokenIndex: integer("token_index").notNull(),
    surface: text("surface").notNull(),
    reading: text("reading"),
    /** YouTube-timeline seconds (clip start + clip-relative + shift). */
    startSec: real("start_sec").notNull(),
    endSec: real("end_sec").notNull(),
    /** Clip-relative seconds (0 = draft.startSec, before shift). */
    clipStartSec: real("clip_start_sec").notNull(),
    clipEndSec: real("clip_end_sec").notNull(),
    listed: boolean("listed").notNull(),
    inFeed: boolean("in_feed").notNull(),
    /** 5 = N5 … 1 = N1; null until rated. */
    jlptLevel: integer("jlpt_level"),
    /** Reserved: unused in v1 (exact surface only). */
    lemma: text("lemma"),
    /** Reserved: unused in v1. */
    grammarTags: text("grammar_tags").array(),
  },
  (t) => [
    primaryKey({ columns: [t.clipId, t.lineIndex, t.tokenIndex], name: "clip_token_index_pk" }),
    index("clip_token_index_surface_idx").on(t.surface),
    index("clip_token_index_reading_idx").on(t.reading),
    index("clip_token_index_listed_idx").on(t.listed, t.inFeed, t.jlptLevel),
    index("clip_token_index_clip_idx").on(t.clipId),
  ]
);

// --- Clip feedback (learner thumbs + "report an issue") ---
// Written by POST /api/client/clips/[id]/feedback. Created by
// scripts/clip-feedback-table.ts (CLIP_FEEDBACK_DDL in lib/clip-feedback/schema.ts).

export const clipFeedback = pgTable(
  "clip_feedback",
  {
    id: text("id").primaryKey(), // cfb_<random>
    /** clip_index.id (soft: drafts live in R2). */
    clipId: text("clip_id").notNull(),
    /** Firebase uid; `qa-client` / `local-dev` for debug builds. */
    userId: text("user_id").notNull(),
    kind: text("kind").notNull(), // rating | flag
    rating: text("rating"), // up | down; set when kind = rating
    /** translation | transcription | tokenization | reading | timing | video | other */
    reason: text("reason"),
    note: text("note"),
    /** The line the learner reported from; null for clip-wide feedback. */
    sentenceIndex: integer("sentence_index"),
    tokenPosition: integer("token_position"),
    /** The line (text, English, tokens) as the learner saw it; clips get re-aligned. */
    snapshot: jsonb("snapshot"),
    appVersion: text("app_version"),
    appBuild: text("app_build"),
    /** open | resolved | wontfix | duplicate; null for a plain rating with no issue. */
    status: text("status"),
    resolvedAt: timestamp("resolved_at", { withTimezone: true }),
    resolvedNote: text("resolved_note"),
    createdAt: timestamp("created_at", { withTimezone: true }).notNull().defaultNow(),
    updatedAt: timestamp("updated_at", { withTimezone: true }).notNull().defaultNow(),
  },
  (t) => [
    index("clip_feedback_status_idx").on(t.status, t.createdAt),
    index("clip_feedback_status_cursor_idx").on(t.status, t.createdAt, t.id),
    index("clip_feedback_issue_cursor_idx").on(t.createdAt, t.id).where(sql`${t.status} IS NOT NULL`),
    index("clip_feedback_clip_idx").on(t.clipId),
    index("clip_feedback_user_idx").on(t.userId, t.createdAt),
    // One thumbs rating per learner per clip; flags can repeat.
    uniqueIndex("clip_feedback_rating_uniq").on(t.clipId, t.userId).where(sql`kind = 'rating'`),
  ]
);

// --- Agent attempts at clip feedback (docs/clip-agent-tickets-plan.md) ---
// One row per try at one report. Created by scripts/clip-agent-attempt-table.ts
// (CLIP_AGENT_ATTEMPT_DDL in lib/clip-agent/schema.ts).

export const clipAgentAttempt = pgTable(
  "clip_agent_attempt",
  {
    id: text("id").primaryKey(), // att_<random>
    /** clip_feedback.id */
    feedbackId: text("feedback_id").notNull(),
    clipId: text("clip_id").notNull(),
    /** grokbot | openbot, or the name a claiming agent gave. */
    agent: text("agent").notNull(),
    /** Studio session email, or `agent-token`. */
    dispatchedBy: text("dispatched_by").notNull(),
    instructions: text("instructions"),
    /** dispatched | working | done | failed */
    status: text("status").notNull(),
    /** Webhook result: { status?, error?, at }. */
    delivery: jsonb("delivery"),
    runUrl: text("run_url"),
    /** ClipSnapshot at claim and at finish (lib/clip-agent/snapshot.ts). */
    before: jsonb("before"),
    after: jsonb("after"),
    /** fixed | no_change_needed | needs_review | could_not_fix */
    outcome: text("outcome"),
    summary: text("summary"),
    /** Pipeline runs on the clip while the attempt was open (from its usage log), set at finish. */
    runs: jsonb("runs"),
    createdAt: timestamp("created_at", { withTimezone: true }).notNull().defaultNow(),
    startedAt: timestamp("started_at", { withTimezone: true }),
    finishedAt: timestamp("finished_at", { withTimezone: true }),
    updatedAt: timestamp("updated_at", { withTimezone: true }).notNull().defaultNow(),
  },
  (t) => [
    index("clip_agent_attempt_feedback_idx").on(t.feedbackId, t.createdAt),
    index("clip_agent_attempt_clip_idx").on(t.clipId),
    index("clip_agent_attempt_status_idx").on(t.status),
  ]
);

// Named Studio API tokens for bots (Settings → Agent tokens). Only the SHA-256
// is stored; plaintext is shown once at creation. The env STUDIO_AGENT_TOKEN
// remains valid during migration.
export const studioAgentToken = pgTable(
  "studio_agent_token",
  {
    id: text("id").primaryKey(), // atk_<random>
    name: text("name").notNull(),
    tokenHash: text("token_hash").notNull(),
    prefix: text("prefix").notNull(),
    createdAt: timestamp("created_at", { withTimezone: true }).notNull().defaultNow(),
    lastUsedAt: timestamp("last_used_at", { withTimezone: true }),
    revokedAt: timestamp("revoked_at", { withTimezone: true }),
  },
  (t) => [
    uniqueIndex("studio_agent_token_hash_idx").on(t.tokenHash),
    uniqueIndex("studio_agent_token_active_name_idx")
      .on(t.name)
      .where(sql`${t.revokedAt} IS NULL`),
  ]
);
