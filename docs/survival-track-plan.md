# Survival Japan track: situational lessons + "listen & respond" quiz

## Context
Live lessons today are story units (Emi, Mika, Kenji) on N5/N4/N3 tracks. We want a separate **Survival** track of situational lessons people actually hit in Japan (konbini, train station, airport, ordering food, taxi, hotel, self-intro…), in the **current lesson format** (listen with karaoke transcript, then quiz). The whole per-scene pipeline (script gen w/ collection premise, TTS takes, tokenize, token-sync, highlights, ambience, thumbnails, publish) is scene-agnostic and is reused untouched.

Two code changes are needed:
1. A **track** concept on curriculum units that isn't a JLPT level (survival content mixes N5 learner replies with ~N3 service keigo).
2. A **"respond" quiz kind**: today the quiz is English comprehension and evidence plays *after* answering as proof. For survival, the evidence span becomes the **stimulus** (play the clerk's line → "What do you say?" with Japanese reply choices or English actions), and feedback is shown on every answer, not just wrong ones.

The real value is content authenticity (fast manual-keigo service phrases + variants), so we pilot content first.

## Phase 0 — Content pilot (no code)
- In Studio, create a unit `survival-japan` with `jlpt_level = 0` and one collection, `konbini` (inactive), 4–5 scenes (checkout, heating a bento, bag/point card, paying with IC/cash, asking where something is).
- Collection **premise** (already fed into `generateScenarioIdea` in `webapp/lib/dialogue/gemini-generate.ts`): learner is an unnamed traveler/customer; staff use real service register (温めますか / 袋ご利用ですか / ポイントカードお持ちですか / よろしかったでしょうか), fast `delivery` tags, and vary phrasing of the same question across scenes.
- Reuse `setting` strings from `webapp/lib/dialogue/scenario-templates.ts` (convenience-store, train-station, airport, restaurant, hotel collections) as scene seeds.
- Use existing **inline-question** rows (pause after the clerk's line, Japanese reply choices) as respond checkpoints. These work in the app today with zero code, so they validate the format before Phase 2.

## Phase 1 — Survival track
**DB / Studio**
- `webapp/lib/db/schema.ts` `curriculumUnit`: add `track text not null default 'jlpt'` (`'jlpt' | 'survival'`) + drizzle migration.
- `webapp/app/api/content/units/route.ts` + `webapp/components/content/curriculum-view.tsx`: track select on create/edit; hide/ignore JLPT level when survival.
- `webapp/lib/dialogue/public-api.ts` `listPublicCurriculumUnits` / `PublicCurriculumUnitSummary`: add `track` to the explicit allowlist.

**iOS**
- `shizen/Content/ContentCMSClient.swift` `CMSCurriculumUnit`: add `track` (decode, default `.jlpt` when absent).
- `shizen/Dialogue/LessonUnitSections.swift`:
  - `DialogueLessonTrack`: add `.survival`. It is currently `Int`-raw and persisted as an Int under `dialogue.lessonTrack`; keep reading the existing 5/4/3 values and store survival as a sentinel so existing users keep their level.
  - `scopedIndex`: survival → units where `track == survival`; JLPT tracks additionally require `track == jlpt`.
  - `CMSLessonTrack` + `init`: add `.survival` chip (title "Survival") derived from unit track, not `jlptLevel`.
  - `sections(from:)`: subtitle fallback must not print "Level N0" for survival.
- `shizen/App/MainViewController.swift` track menu / hold options already iterate `DialogueLessonTrack.allCases`; just verify the title reads "Dialogue · Survival".

**Old builds:** `jlpt_level = 0` keeps survival units off old home paths. They only appear in the old CMS Lessons grid under "NA", which is acceptable.

## Phase 2 — "Respond" quiz kind
**Schema / export (webapp)**
- `webapp/lib/dialogue/types.ts` `quizQuestionSchema` (and `generatedQuizSchema`): add `kind: z.enum(["comprehension","respond"]).optional()` (absent = comprehension) and `tip: z.string().optional()`. `superRefine`: `respond` requires `sourceSpokenStart`.
- `webapp/lib/dialogue/export.ts` `exportQuiz`: emit `kind`/`tip` only when set (keeps existing export hashes stable).
- `webapp/lib/dialogue/scenario-readiness.ts`: flag a respond question without a source span.

**Generation**
- `webapp/lib/dialogue/gemini-generate-quiz.ts`: add `mode: "comprehension" | "respond"` to `GenerateQuizParams`, with a respond prompt branch:
  - Pick spoken lines where staff address the customer; set `sourceSpokenStart/End` to that span.
  - `prompt` in English ("The clerk asks this. What do you say?" / "What do you do?").
  - `choices` are short natural Japanese replies (minimal kanji, since choice buttons have no furigana) or English actions. Distractors answer a different question, misuse politeness, or confuse a similar phrase (温め vs 袋).
  - `wrongAnswerExplanation` says what the line means and why the reply fits. `tip` is an optional usage/cultural note (e.g. 大丈夫です as "no thanks").
- `webapp/app/api/content/dialogues/generate-quiz/route.ts` + request schema: accept `mode`, defaulting from scenario → collection → unit track.
- `webapp/components/dialogue/generate-quiz-panel.tsx` / `quiz-editor.tsx`: mode toggle, kind select, tip field, and an inline error when respond has no span. `lesson-playthrough.tsx`: render respond questions stimulus-first.

**iOS**
- `shizen/Dialogue/DialogueScenarioCollection.swift` `QuizRecord`: decode `kind`, `tip`. `shizen/Dialogue/DialogueQuiz.swift` `DialogueQuizQuestion`: add `kind` (default `.comprehension`) and `tip`. `DialogueInlineQuestion.asQuizQuestion` passes `.comprehension`.
- `shizen/Dialogue/DialogueQuizQuestionView.swift`, for respond questions:
  - Show the evidence row **before** answering, with English hidden until reveal (`configureEvidence` / `revealEvidenceIfNeeded`).
  - On reveal, show the explainer on both correct and wrong answers (today `revealResult` shows it only on wrong), plus a tip label.
- `shizen/Dialogue/DialogueQuizViewController.swift`: when a respond page becomes current, autoplay via the existing `playEvidence(for:on:)` / `playCurrentEvidence()` (already does karaoke + `onEvidencePlaybackWillStart`). Keep tap-to-replay through `onPlayEvidenceLine`.
- Scoring (`DialogueCompletionTally`) and the sampler stay unchanged; a respond question is just a question.
- Old builds ignore the unknown keys and render respond questions as normal comprehension questions with Japanese choices and evidence after answering. That still works.

## Phase 3 — Content rollout
One collection per situation, each with a premise + 4–8 scenes + ambience bed + thumbnail:
- convenience store
- train station / IC card
- airport arrival / immigration
- restaurant ordering
- izakaya
- taxi
- hotel check-in
- self-introduction
- pharmacy
- asking directions

Generate respond quizzes, run the usual take/auto-stamp/publish flow (shizen-studio MCP `generate_take`, `auto_stamp_take`, `patch_scenario`), then activate collections.

## Verification
- **Webapp:** add cases to `lib/dialogue/export.test.ts` and a schema test (respond without span rejected; kind/tip round-trip; comprehension export unchanged). Run with `node --test` (tsx) as the existing tests do, plus `pnpm lint` and `next build` typecheck.
- **Studio (local):** generate a respond quiz on a pilot konbini scene; check that the spans point at staff lines and the playthrough preview plays the stimulus first.
- **iOS:**
  - Build the app. Add a respond question to the bundled fixture `shizen/Resources/Dialogue/train-station.json` (or an Experiments screen) and check stimulus autoplay, English hidden before the answer, and explainer + tip on both outcomes.
  - Check that the Survival track appears in the tab hold menu, the N5/N4/N3 paths no longer show survival units, and a saved N4 selection survives the upgrade.
  - Production: the app reads prod CMS (Info.plist), so publish the pilot unit with `jlpt_level = 0` and confirm in a current App Store build that it stays off the home path.
