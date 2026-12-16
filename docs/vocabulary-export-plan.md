# Export a saved vocabulary folder

## Current implementation

Anki and Quizlet export cards. Bunpro and Renshuu copy a selectable list of Japanese words. A saved dictionary form takes priority over the original spelling. Both word destinations exclude phrases, missing terms, leading # and duplicate forms. No account connection or automatic matching is performed.

## Original product decision

A learner who finds words in Shizen should be able to study them elsewhere without retyping them. Ship **Anki and Quizlet** with one shared text formatter. Investigate **Renshuu** alongside that work as a word-list destination. A learner should know before sharing whether their chosen meanings will travel with the words.

| Destination | What the learner does | What transfers |
| --- | --- | --- |
| Anki | Save a .tsv to Files and open in AnkiMobile, or import on desktop. Choose Basic, the target deck, tab separation, plain text and Front / Back in that order. | One two-sided note per accepted row. Review duplicate settings before importing. |
| Quizlet | Copy the text or transfer the file to a computer and copy its contents. On the website choose Create → Flashcard set → Import, paste, select tab between fields and newline between cards, review languages and visibility, then save. | The same term and definition pairs. No heading row. |
| Renshuu, pending verification | Try pasting one dictionary form per line into the text analyzer or list editor and adding recognized entries to a study list. | Expect dictionary matches only. Check readings and ambiguous entries. No promise of custom definitions or phrase support. |

The [AnkiMobile manual](https://docs.ankimobile.net/deck-list.html) documents opening TSV from Files. The [Anki manual](https://docs.ankiweb.net/importing/text-files.html) covers UTF-8, quoting and first-field matching. The [Quizlet import guide](https://help.quizlet.com/hc/en-us/articles/360029977151-Creating-sets-by-importing-content) documents pasted pairs. The [Renshuu forum discussion](https://www.renshuu.org/forums/topics/12496/Fall_2024_Focus%3A_Text_Analyzer_Improvements/p1) suggests an analyzer-to-list workflow. It does not establish a stable import format. See verification notes below for the scope of testing.

## First implementation ticket

1. Add a trailing **Export** action in `shizen/Experiments/SavedVocabularyListViewController.swift`. This screen handles both the inbox and named folders. Leave Review and Recall alone. Disable export when empty. Use the current folder's loaded items, in display order, regardless of review status. The existing `SavedVocabularyStore.items(inFolderID:)` already excludes deleted items and sorts newest first.
2. Present a native sheet with folder name, count, destination, one front/back preview, any skipped counts by reason, and the relevant short import steps above. Offer **Share TSV** for Anki and **Copy cards** plus **Share TSV** for Quizlet. Show “12 of 14 cards ready” when applicable. Disable delivery if none qualify. Freeze the preview and output from the same snapshot. Dismiss on account change. Do not imply the receiving app has imported anything.
3. Build a Foundation-only formatter in `shizen/Dictionary/VocabularyExport.swift`. Map saved items to small value inputs at the app boundary so formatter tests need neither UIKit nor Firebase. Return rows, warnings and skipped counts. Keep destination instructions and delivery in UIKit. Add a separate word-list formatter only if the Renshuu experiment succeeds.
4. Generate locally on demand. Use a unique temporary directory with a neutral filename such as `Shizen-cards.tsv`. Share its URL via UIActivityViewController, anchor the popover on iPad, and clean up after completion or cancellation. Handle write failures with retry. Only write to the clipboard on explicit Copy. Confirm the copied count. Avoid logging content or folder names.

### Exact card format

- Front is the trimmed saved `surface` for words and whole phrases. Preserve conjugation. Back is the distinct saved reading followed by an em dash and the chosen meaning. Omit the reading and separator when absent or identical to the front.
- Use the first nonblank of `primarySenseText`, legacy `gloss`, then `contextGloss`. Preserve user edits. Skip missing fronts or meanings and report them. Avoid `item.flashcard.english` because it can fall back to a Japanese sentence. Never attach dialogue, translations, links, IDs, timestamps, audio or review state.
- UTF-8 without BOM, two columns, one literal tab between them, LF between rows, no column headings or HTML. Prepend Anki-only directives `#separator:tab` and `#html:false` on separate lines for nonempty Anki files. Without these, the importer can silently interpret literal angle brackets as markup. Replace embedded tabs and line breaks with spaces, trim edges, preserve punctuation and Japanese Unicode. Keep logical fields separate from serialization. For Anki escape double quotes using standard quoted fields where needed and verify leading # is imported as data. For Quizlet paste raw normalized fields. Check literal quotes in both previews before assuming file bytes can be shared unchanged.
- Keep distinct saved cards. Warn on repeated fronts. Anki can update existing notes with matching first fields even across decks. Recommend ignoring existing matches to protect edits, or importing as new notes to keep multiple meanings. Explain that importing as new again creates duplicates.

| Saved item | Front | Back |
| --- | --- | --- |
| 食べた, dictionary form 食べる, reading たべた, chosen meaning “ate” | 食べた | たべた — ate |
| Kana with identical reading | ありがとう | thank you |
| Phrase with no reading | 気をつけて | take care |

### Verification and handoff

- Add Swift tests for the examples, selected non-first sense, edited and legacy glosses, contextual fallback, blank fields, CRLF, tabs, quotes, commas, semicolons, leading #, literal angle brackets, duplicate fronts and empty input. Assert exact text, counts and order. Follow the repo's standalone Swift package test pattern if needed. Build the iOS target and record commands and results.
- Exercise inbox and named folders, deleted items, offline loaded data, a large folder, cancellation, file cleanup, clipboard, iPad and VoiceOver. Verify no store writes or review changes. Check existing dictionary attribution requirements before release.
- Use the same synthetic fixture for actual AnkiMobile, Anki desktop and Quizlet web imports. Compare row counts and both sides, including punctuation. Reimport into a test deck containing an edited match and confirm the advised duplicate setting preserves it. Record versions, steps, expected vs actual and any untested paths. Only advertise verified paths.
- For Renshuu, test 食べた → 食べる, 食べます → 食べる, ありがとう, 生 with different readings, a phrase and an unknown term. Try dictionary form with surface fallback, deduplicate exact terms in first-seen order, count collapsed entries and omit phrases with notice. Document how to review ambiguous or missing matches. Ship **Copy words for Renshuu** only if a reproducible bulk flow yields a reviewable list. Otherwise leave it out and report the blocker.

**Scope for the implementing subagent** — Implement and test the Anki and Quizlet folder flow first. Investigate Renshuu separately without delaying those two. Preserve ongoing edits in the working tree. No backend, credentials, automatic sync, native deck packaging, per-card selection, paywall changes or new third-party dependencies. Return the diff summary, test results and outstanding device checks.


## Implementation checks

- Run `swift test --package-path VocabularyExportTests` for eight tests against the app formatter, including 10,000 cards.
- Anki 26.11 Python backend, temporary collection, generated TSV. Checked literal angle brackets, leading #deck, quotes, Japanese and a phrase. All four notes matched the preview after HTML decoding. Reimporting with PRESERVE kept an edited back and the original note count.
- Used an isolated simulator harness with synthetic cards for the iPhone destination previews and iPad share popover. Verified both rows in the resulting temporary file. No live learner data was sent to any service.
- Still verify the actual AnkiMobile and desktop interfaces, Quizlet web paste, accessibility and attribution before release. Bunpro and Renshuu require live matching checks.

## Word list implementation and remaining checks

The iPhone simulator harness switched among all four destinations. With an in-memory clipboard substitute, both word options copied 食べる, ありがとう and 生 on separate lines from five saves, excluding a phrase and a duplicate form. Quizlet still copied the two cards with meanings. No third-party account was used.

- **Bunpro** documents [Community Deck vocabulary import](https://community.bunpro.jp/t/community-decks-released-aug-6th-2025/143314). Edit a deck, choose Import new Units → Japanese Text, paste one word per line, choose Import List and review matches. Avoid leading # because it defines a unit. Test whether a unit heading is necessary. Defer the optional JMdict ID mode until saved words carry reliable entry IDs.
- **Renshuu** can reuse the plain list. Its [import discussion](https://www.renshuu.org/forums/topics/16964/Importing_Words/platest) confirms a search cap and ambiguous matches. Test Add terms individually in a vocabulary list. Verify counts before recommending a batch size. Show instructions for reviewing matches and adding smaller batches.
- **WaniKani** has no documented way to create arbitrary subjects in its [public API](https://docs.api.wanikani.com/20170710/). Study materials attach to existing subjects. Leave it out of the export picker.

Build the list from saved items before filtering for card meanings. Include words without glosses, prefer dictionary form, fall back to saved surface, collapse duplicate forms in display order and report omissions. In the preview, show the resulting terms and explain that the receiving app supplies definitions. Exercise the Renshuu fixture above in both apps and compare pasted, matched and saved counts separately.
