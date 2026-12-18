import type {
  AuditScenarioResult,
  CollectionFile,
  DialogueHighlights,
  DialogueLine,
  ExtractedHighlights,
  GeneratedLines,
  GeneratedQuiz,
  GeneratedScenario,
  PublishedTokenSync,
  QuizQuestion,
  ReviseLinesResult,
  SanitizeGrammarResult,
  TokenizeLinesResult,
  UnitNotes,
} from "@/lib/dialogue/types";
import type { AmbienceLayer } from "@/lib/tts/ambience";
import type { Project as TtsProject } from "@/lib/tts/client";
import { formatApiError } from "@/lib/api-error";

export type { UnitNotes };

export type ScenarioAudio = {
  project: TtsProject | null;
  currentContentHash: string;
  speakerNames: string[];
  castVoices?: Array<{ name: string; voice: string }>;
};

export type ScenarioAudioStatus = {
  id: string;
  hasProject: boolean;
  hasSelectedTake: boolean;
  stale: boolean;
  published: boolean;
  publishStale: boolean;
};

export type ScenarioReadinessSummary = {
  audio: "published" | "stale" | "draft";
  /** Lockstep fallbacks; chips prefer `align`. */
  timing: "missing" | "partial" | "ready" | "done";
  sync: "missing" | "stale" | "tokens-only" | "ready" | "complete";
  /** Combined aligner (timing + karaoke). */
  align?: "missing" | "partial" | "ready" | "done" | "stale";
  /** Human-ear review of the selected take alignment. */
  review?: "pending" | "flagged" | "reviewed";
  /** Gate A: scene has a published take. */
  published?: "unpublished" | "published" | "stale";
  publishedAt?: string | null;
  quiz?: "missing" | "ready" | "published";
  quizCount: number;
  quizWithEvidence: number;
  /** Scene thumb: own override, inherits lesson, or neither set. */
  thumbnail?: "own" | "inherited" | "missing";
  /** Learner-client content QA (dialogue + quiz looked over). */
  contentQa?: "pending" | "dialogue" | "quiz" | "done";
  contentQaHasNote?: boolean;
};

export type ScenarioSummary = {
  id: string;
  collectionId: string;
  orderIndex: number;
  menuTitle: string;
  menuSubtitle: string | null;
  audioKey: string | null;
  publishedAudioUrl: string | null;
  publishedVariantId: string | null;
  publishedContentHash: string | null;
  publishedAt: string | null;
  updatedAt: string;
  readiness: ScenarioReadinessSummary;
};

export type CollectionSummary = {
  id: string;
  unitId: string | null;
  title: string;
  subtitle: string | null;
  premise: string | null;
  sceneImage: string | null;
  thumbnailUrl: string | null;
  thumbnailSmallUrl: string | null;
  orderIndex: number;
  isActive: boolean;
  updatedAt: string;
  scenarios: ScenarioSummary[];
};

export type Unit = {
  id: string;
  title: string;
  subtitle: string | null;
  jlptLevel: number;
  orderIndex: number;
  /** Studio-only writer notes; never exported to the learner app. */
  notes: UnitNotes | null;
  updatedAt: string;
};

export type UnitSummary = Unit & {
  collections: Array<{ id: string; unitId: string | null; title: string }>;
};

/** Studio-facing "last published Sep 18, 4:02 PM" label. */
export function formatPublishedAt(
  iso: string | Date | null | undefined
): string | null {
  if (!iso) return null;
  const date = iso instanceof Date ? iso : new Date(iso);
  if (Number.isNaN(date.getTime())) return null;
  return date.toLocaleString(undefined, {
    month: "short",
    day: "numeric",
    hour: "numeric",
    minute: "2-digit",
  });
}

export type DialogueScenario = {
  id: string;
  collectionId: string;
  orderIndex: number;
  menuTitle: string;
  menuSubtitle: string | null;
  japanese: string;
  romaji: string;
  english: string;
  targetSubstring: string | null;
  audioKey: string | null;
  publishedAudioUrl: string | null;
  publishedVariantId: string | null;
  publishedContentHash: string | null;
  publishedAt: string | null;
  grammarPointIds: string[];
  setting: string | null;
  thumbnailUrl: string | null;
  thumbnailSmallUrl: string | null;
  lines: DialogueLine[];
  highlights: DialogueHighlights | null;
  quiz: QuizQuestion[] | null;
  tokenSync: PublishedTokenSync | null;
  ambienceAssetId: string | null;
  ambienceGainDb: number | null;
  ambienceOffsetSeconds: number | null;
  ambienceLayers: AmbienceLayer[] | null;
  publishedAmbienceHash: string | null;
  /** Original Claude `.md` brief (Studio-only; never exported to the app). */
  sourceScript: string | null;
  /** shizenapp.com free scene export (GET /api/site/scenes). */
  webFree: boolean;
  webFreeFrom: string | null;
  webFreeUntil: string | null;
  webPlace: string | null;
  webSituation: string | null;
  tokenGlosses: Record<
    string,
    { surface: string; reading?: string; base?: string; pos?: string; meaning?: string }
  > | null;
  updatedAt: string;
};

/** Collection GET attaches curriculum-style readiness on each scenario. */
export type DialogueCollectionScenario = DialogueScenario & {
  readiness: ScenarioReadinessSummary;
};

export type DialogueCollection = Omit<CollectionSummary, "scenarios"> & {
  scenarios: DialogueCollectionScenario[];
};

// Scenario ids are "<collectionId>/<slug>"; routes take the pieces separately.
export function scenarioSlug(scenario: { id: string; collectionId: string }) {
  return scenario.id.slice(scenario.collectionId.length + 1);
}

async function request<T>(url: string, init?: RequestInit): Promise<T> {
  const res = await fetch(url, {
    ...init,
    headers: { "Content-Type": "application/json", ...init?.headers },
  });
  if (!res.ok) {
    const body = await res.json().catch(() => ({}));
    throw new Error(formatApiError(body, res.status));
  }
  return res.json();
}

export const dialogueApi = {
  listCollections: () =>
    request<{ collections: CollectionSummary[] }>("/api/content/dialogues"),
  listUnits: () => request<{ units: UnitSummary[] }>("/api/content/units"),
  createUnit: (body: {
    id: string;
    title: string;
    subtitle?: string;
    jlptLevel?: number;
    orderIndex?: number;
    notes?: UnitNotes | null;
  }) =>
    request<{ unit: Unit }>("/api/content/units", {
      method: "POST",
      body: JSON.stringify(body),
    }),
  updateUnit: (
    unitId: string,
    body: {
      title?: string;
      subtitle?: string | null;
      jlptLevel?: number;
      orderIndex?: number;
      notes?: UnitNotes | null;
      collectionOrder?: string[];
    },
  ) =>
    request<{ unit: Unit }>(`/api/content/units/${unitId}`, {
      method: "PATCH",
      body: JSON.stringify(body),
    }),
  deleteUnit: (unitId: string) =>
    request<{ ok: true }>(`/api/content/units/${unitId}`, {
      method: "DELETE",
    }),
  createCollection: (body: {
    id: string;
    title: string;
    subtitle?: string;
    premise?: string;
    sceneImage?: string;
    unitId?: string;
  }) =>
    request<{ collection: DialogueCollection }>("/api/content/dialogues", {
      method: "POST",
      body: JSON.stringify(body),
    }),
  getCollection: (collectionId: string) =>
    request<{ collection: DialogueCollection }>(
      `/api/content/dialogues/${collectionId}`,
    ),
  updateCollection: (
    collectionId: string,
    body: {
      title?: string;
      unitId?: string | null;
      subtitle?: string | null;
      premise?: string | null;
      sceneImage?: string | null;
      thumbnailUrl?: string | null;
      orderIndex?: number;
      isActive?: boolean;
      scenarioOrder?: string[];
    },
  ) =>
    request<{ collection: DialogueCollection }>(
      `/api/content/dialogues/${collectionId}`,
      { method: "PATCH", body: JSON.stringify(body) },
    ),
  uploadThumbnail: async (collectionId: string, file: File) => {
    const formData = new FormData();
    formData.append("file", file);
    const res = await fetch(
      `/api/content/dialogues/${collectionId}/thumbnail`,
      { method: "POST", body: formData },
    );
    if (!res.ok) {
      const body = await res.json().catch(() => ({}));
      throw new Error(
        typeof body?.error === "string"
          ? body.error
          : "Thumbnail upload failed",
      );
    }
    return res.json() as Promise<{
      collection: DialogueCollection;
      thumbnailUrl: string;
    }>;
  },
  clearThumbnail: (collectionId: string) =>
    request<{ collection: DialogueCollection }>(
      `/api/content/dialogues/${collectionId}/thumbnail`,
      { method: "DELETE" },
    ),
  replaceCollection: (collectionId: string, file: CollectionFile) =>
    request<{ collection: DialogueCollection }>(
      `/api/content/dialogues/${collectionId}`,
      { method: "PUT", body: JSON.stringify(file) },
    ),
  deleteCollection: (collectionId: string) =>
    request<{ ok: true }>(`/api/content/dialogues/${collectionId}`, {
      method: "DELETE",
    }),
  createScenario: (
    collectionId: string,
    body: {
      slug: string;
      menuTitle: string;
      menuSubtitle?: string;
      setting?: string;
    },
  ) =>
    request<{ scenario: DialogueScenario }>(
      `/api/content/dialogues/${collectionId}/scenarios`,
      { method: "POST", body: JSON.stringify(body) },
    ),
  getScenario: (collectionId: string, slug: string) =>
    request<{ scenario: DialogueScenario; ambienceMixHash: string | null }>(
      `/api/content/dialogues/${collectionId}/scenarios/${slug}`,
    ),
  updateScenario: (
    collectionId: string,
    slug: string,
    body: Partial<Omit<DialogueScenario, "id" | "collectionId" | "updatedAt">>,
  ) =>
    request<{ scenario: DialogueScenario }>(
      `/api/content/dialogues/${collectionId}/scenarios/${slug}`,
      { method: "PATCH", body: JSON.stringify(body) },
    ),
  updateScenarioAmbience: (
    collectionId: string,
    slug: string,
    body: {
      assetId?: string | null;
      gainDb?: number | null;
      offsetSeconds?: number | null;
      layers?: AmbienceLayer[];
    },
  ) =>
    request<{
      scenario: DialogueScenario;
      ambienceMixHash: string | null;
    }>(
      `/api/content/dialogues/${collectionId}/scenarios/${slug}/ambience`,
      { method: "PATCH", body: JSON.stringify(body) },
    ),
  deleteScenario: (collectionId: string, slug: string) =>
    request<{ ok: true }>(
      `/api/content/dialogues/${collectionId}/scenarios/${slug}`,
      { method: "DELETE" },
    ),
  uploadScenarioThumbnail: async (
    collectionId: string,
    slug: string,
    file: File,
  ) => {
    const formData = new FormData();
    formData.append("file", file);
    const res = await fetch(
      `/api/content/dialogues/${collectionId}/scenarios/${slug}/thumbnail`,
      { method: "POST", body: formData },
    );
    if (!res.ok) {
      const body = await res.json().catch(() => ({}));
      throw new Error(
        typeof body?.error === "string"
          ? body.error
          : "Thumbnail upload failed",
      );
    }
    return res.json() as Promise<{
      scenario: DialogueScenario;
      thumbnailUrl: string;
    }>;
  },
  clearScenarioThumbnail: (collectionId: string, slug: string) =>
    request<{ scenario: DialogueScenario }>(
      `/api/content/dialogues/${collectionId}/scenarios/${slug}/thumbnail`,
      { method: "DELETE" },
    ),
  importCollection: async (file: File) => {
    const formData = new FormData();
    formData.append("file", file);
    const res = await fetch("/api/content/dialogues/import", {
      method: "POST",
      body: formData,
    });
    if (!res.ok) {
      const body = await res.json().catch(() => ({}));
      throw new Error(
        typeof body?.error === "string" ? body.error : "Import failed",
      );
    }
    return res.json() as Promise<{
      collectionId: string;
      scenarioCount: number;
      title: string;
    }>;
  },
  generateLines: (body: {
    prompt: string;
    collectionId?: string;
    setting?: string;
    speakerNames?: string[];
    grammarPointIds?: string[];
    existingLines?: DialogueLine[];
    mode: "replace" | "append";
    lineCount?: number;
    variantIndex?: number;
    variantCount?: number;
    difficulty?: "beginner" | "intermediate" | "advanced" | "expert";
    formality?: "casual" | "polite" | "formal" | "very-formal";
  }) =>
    request<{ generated: GeneratedLines }>(
      "/api/content/dialogues/generate-lines",
      { method: "POST", body: JSON.stringify(body) },
    ),
  generateScenario: (body: {
    prompt: string;
    collectionId?: string;
    existingSlugs?: string[];
    difficulty?: "beginner" | "intermediate" | "advanced" | "expert";
    formality?: "casual" | "polite" | "formal" | "very-formal";
  }) =>
    request<{ generated: GeneratedScenario }>(
      "/api/content/dialogues/generate-scenario",
      { method: "POST", body: JSON.stringify(body) },
    ),
  getScenarioAudio: (collectionId: string, slug: string) =>
    request<ScenarioAudio>(
      `/api/content/dialogues/${collectionId}/scenarios/${slug}/audio`,
    ),
  ensureScenarioAudio: (
    collectionId: string,
    slug: string,
    body: { speaker1Voice?: string; speaker2Voice?: string } = {},
  ) =>
    request<ScenarioAudio>(
      `/api/content/dialogues/${collectionId}/scenarios/${slug}/audio`,
      { method: "POST", body: JSON.stringify(body) },
    ),
  reviseLines: (body: {
    lines: DialogueLine[];
    scope: "selection" | "all";
    selectedIndices?: number[];
    instructions: string;
    setting?: string;
    menuTitle?: string;
    grammarPointIds?: string[];
    difficulty?: "beginner" | "intermediate" | "advanced" | "expert";
    formality?: "casual" | "polite" | "formal" | "very-formal";
  }) =>
    request<{ result: ReviseLinesResult }>(
      "/api/content/dialogues/revise-lines",
      { method: "POST", body: JSON.stringify(body) },
    ),
  extractHighlights: (body: {
    lines: DialogueLine[];
    setting?: string;
    menuTitle?: string;
    grammarPointIds?: string[];
  }) =>
    request<{ extracted: ExtractedHighlights }>(
      "/api/content/dialogues/extract-highlights",
      { method: "POST", body: JSON.stringify(body) },
    ),
  generateQuiz: (body: {
    lines: DialogueLine[];
    setting?: string;
    menuTitle?: string;
    existingQuiz?: QuizQuestion[];
    count?: number;
  }) =>
    request<{ generated: GeneratedQuiz }>(
      "/api/content/dialogues/generate-quiz",
      { method: "POST", body: JSON.stringify(body) },
    ),
  tokenizeLines: (texts: string[]) =>
    request<TokenizeLinesResult>("/api/content/dialogues/tokenize-lines", {
      method: "POST",
      body: JSON.stringify({ texts }),
    }),
  auditScenario: (body: {
    lines: DialogueLine[];
    highlights?: DialogueHighlights | null;
    grammarPointIds?: string[];
    setting?: string;
    menuTitle?: string;
  }) =>
    request<{ result: AuditScenarioResult }>("/api/content/dialogues/audit", {
      method: "POST",
      body: JSON.stringify(body),
    }),
  sanitizeGrammarTags: (body: {
    lines: DialogueLine[];
    highlights?: DialogueHighlights | null;
    grammarPointIds?: string[];
  }) =>
    request<{ result: SanitizeGrammarResult }>(
      "/api/content/dialogues/sanitize-grammar",
      { method: "POST", body: JSON.stringify(body) },
    ),
  audioStatus: (collectionId: string) =>
    request<{ scenarios: ScenarioAudioStatus[] }>(
      `/api/content/dialogues/${collectionId}/audio-status`,
    ),
  publishScenario: (collectionId: string, slug: string) =>
    request<{
      scenario: DialogueScenario;
      publishedAudioUrl: string;
      objectKey: string;
      hasTokenKaraoke: boolean;
    }>(`/api/content/dialogues/${collectionId}/scenarios/${slug}/publish`, {
      method: "POST",
    }),
  unpublishScenario: (collectionId: string, slug: string) =>
    request<{ scenario: DialogueScenario }>(
      `/api/content/dialogues/${collectionId}/scenarios/${slug}/publish`,
      { method: "DELETE" },
    ),
  publishLesson: (collectionId: string) =>
    request<{
      collectionId: string;
      results: Array<{
        id: string;
        menuTitle: string;
        status: "published" | "unchanged" | "skipped" | "failed";
        publishedAudioUrl: string | null;
        hasTokenKaraoke?: boolean;
        error?: string;
      }>;
      lesson: CollectionFile;
      publishedCount: number;
      skippedCount: number;
      failedCount: number;
    }>(`/api/content/dialogues/${collectionId}/publish`, {
      method: "POST",
    }),
  listContentQa: (collectionId?: string) =>
    request<{
      reviews: Array<{
        scenarioId: string;
        collectionId: string;
        dialogueReviewedAt: string | null;
        quizReviewedAt: string | null;
        reviewNote: string | null;
        reviewedBy: string | null;
        status: "pending" | "dialogue" | "quiz" | "done";
        createdAt: string;
        updatedAt: string;
      }>;
      summary: {
        total: number;
        pending: number;
        dialogueOnly: number;
        quizOnly: number;
        done: number;
        withNotes: number;
      };
    }>(
      collectionId
        ? `/api/content/content-qa?collectionId=${encodeURIComponent(collectionId)}`
        : "/api/content/content-qa",
    ),
  /** Studio-side seed/demo submit for learner-client content QA. */
  upsertContentQa: (
    collectionId: string,
    slug: string,
    body: {
      checkedOff?: boolean;
      dialogueReviewed?: boolean;
      quizReviewed?: boolean;
      reviewNote?: string | null;
      reviewedBy?: string | null;
    },
  ) =>
    request<{
      review: {
        scenarioId: string;
        status: "pending" | "dialogue" | "quiz" | "done";
        checkedOff: boolean;
        dialogueReviewedAt: string | null;
        quizReviewedAt: string | null;
        reviewNote: string | null;
      };
      readiness: {
        contentQa: "pending" | "dialogue" | "quiz" | "done";
        contentQaHasNote: boolean;
        checkedOff: boolean;
      };
      created: boolean;
      alreadyCheckedOff: boolean;
    }>(
      `/api/content/content-qa/dialogues/${collectionId}/scenarios/${slug}`,
      { method: "PUT", body: JSON.stringify(body) },
    ),
  /**
   * Prefer this for demos of the learner-client scene check-off path
   * (proxied through Studio auth via the content seed route when needed).
   * Production client calls POST /api/client/.../check-off with bearer token.
   */
  checkOffContentQa: (
    collectionId: string,
    slug: string,
    body: { reviewNote?: string | null; reviewedBy?: string | null } = {},
  ) =>
    request<{
      review: {
        scenarioId: string;
        status: "done";
        checkedOff: true;
        dialogueReviewedAt: string | null;
        quizReviewedAt: string | null;
        reviewNote: string | null;
      };
      readiness: {
        contentQa: "done";
        contentQaHasNote: boolean;
        checkedOff: true;
      };
      created: boolean;
      alreadyCheckedOff: boolean;
    }>(
      `/api/content/content-qa/dialogues/${collectionId}/scenarios/${slug}`,
      {
        method: "PUT",
        body: JSON.stringify({ checkedOff: true, ...body }),
      },
    ),
  exportUrl: (collectionId: string) =>
    `/api/content/dialogues/${collectionId}/export`,
  exportZipUrl: (collectionId: string) =>
    `/api/content/dialogues/${collectionId}/export-zip`,
  thumbnailFileUrl: (
    collectionId: string,
    item: { kind: "lesson" | "scene"; slug: string | null },
  ) => {
    const params = new URLSearchParams({ kind: item.kind });
    if (item.kind === "scene" && item.slug) params.set("slug", item.slug);
    return `/api/content/dialogues/${encodeURIComponent(collectionId)}/thumbnails/file?${params}`;
  },
  thumbnailZipUrl: (collectionId: string) =>
    `/api/content/dialogues/${encodeURIComponent(collectionId)}/thumbnails/zip`,
};
