//
//  DialogueScenarioCollection.swift
//  shizen
//
//  Standalone, curriculum-ordered dialogue collections (e.g. "At the Train
//  Station"). Each collection bundles its own scene image and a set of
//  progressively harder scenarios with curated learning highlights. Loaded from
//  JSON in the app bundle, decoupled from the grammar-point catalog.
//

import Foundation

// MARK: - Runtime model

struct DialogueScenarioCollection: Hashable {
    let id: String
    let title: String
    let subtitle: String?
    /// Asset-catalog image shown at the top of every scenario in this collection.
    let sceneImageName: String?
    /// Public CDN thumbnail for lesson cards when served from the CMS.
    let thumbnailURL: URL?
    /// Curriculum unit from the collection detail export. Nil when the lesson is unfiled.
    let unitId: String?
    let unitTitle: String?
    /// 5 = N5 … 1 = N1. Nil when the lesson is unfiled or the export omitted it.
    let jlptLevel: Int?
    /// Pattern library cards referenced by scene grammar highlights (`patternId`).
    let patterns: [DialogueTeachingPattern]
    let scenarios: [Scenario]

    /// Thumbnail to show for a scenario: its own override when the CMS set
    /// one, otherwise the collection-wide thumbnail.
    func thumbnailURL(for scenario: Scenario) -> URL? {
        scenario.thumbnailURL ?? thumbnailURL
    }

    func teachingPattern(id: String) -> DialogueTeachingPattern? {
        patterns.first { $0.id == id }
    }

    /// Prefer `patternId`; fall back to `grammarPointID` when the highlight is legacy.
    func teachingPattern(for highlight: DialogueGrammarPatternRef) -> DialogueTeachingPattern? {
        if let patternId = highlight.patternId, let found = teachingPattern(id: patternId) {
            return found
        }
        if let grammarPointID = highlight.grammarPointID {
            return teachingPattern(id: grammarPointID)
        }
        return nil
    }

    struct Scenario: Hashable {
        let id: String
        let menuTitle: String
        let menuSubtitle: String?
        let example: GrammarExample
        let highlights: DialogueLearningHighlights
        let quiz: [DialogueQuizQuestion]
        let grammarPointIDs: [String]
        /// Optional per-scenario CDN thumbnail. Prefer
        /// `DialogueScenarioCollection.thumbnailURL(for:)`, which applies the
        /// collection fallback.
        let thumbnailURL: URL?
        /// Published-take length in seconds. Nil when the scene has no take.
        let durationSeconds: Double?
        let lines: [TaggedLine]

        struct TaggedLine: Hashable {
            let lineID: String
            let speaker: String
            let japanese: String
            let romaji: String?
            let english: String?
            let grammarPointIDs: [String]
        }
    }
}

// MARK: - JSON decoding shapes

private struct DialogueScenarioCollectionFile: Decodable {
    let id: String
    let title: String
    let subtitle: String?
    let sceneImage: String?
    let thumbnailUrl: String?
    let unitId: String?
    let unitTitle: String?
    let jlptLevel: Int?
    let patterns: [TeachingPatternRecord]?
    let scenarios: [ScenarioRecord]

    struct TeachingPatternRecord: Decodable {
        let id: String
        let label: String
        let description: String?
        let shortMeaning: String?
        let formNote: String?

        var model: DialogueTeachingPattern {
            DialogueTeachingPattern(
                id: id,
                label: label,
                description: Self.nilIfBlank(description),
                shortMeaning: shortMeaning,
                formNote: formNote
            )
        }

        private static func nilIfBlank(_ value: String?) -> String? {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    struct ScenarioRecord: Decodable {
        let id: String
        let menuTitle: String
        let menuSubtitle: String?
        let japanese: String
        let romaji: String
        let english: String
        let targetSubstring: String?
        let audioKey: String?
        let publishedAudioUrl: String?
        let publishedVariantId: String?
        let publishedContentHash: String?
        let publishedAt: String?
        let grammarPointIDs: [String]?
        let thumbnailUrl: String?
        let scenario: ScenarioBody
        let highlights: HighlightsRecord?
        let quiz: [QuizRecord]?
        let tokenSync: TokenSyncRecord?
        let ambienceId: String?
        let ambienceUrl: String?
        let ambienceGainDb: Double?
        let durationSeconds: Double?

        enum CodingKeys: String, CodingKey {
            case id, menuTitle, menuSubtitle, japanese, romaji, english
            case targetSubstring, audioKey, publishedAudioUrl, publishedVariantId
            case publishedContentHash, publishedAt, grammarPointIDs, thumbnailUrl
            case scenario, highlights, quiz, tokenSync
            case ambienceId, ambienceUrl, ambienceGainDb, durationSeconds
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            menuTitle = try container.decode(String.self, forKey: .menuTitle)
            menuSubtitle = try container.decodeIfPresent(String.self, forKey: .menuSubtitle)
            japanese = try container.decode(String.self, forKey: .japanese)
            romaji = try container.decode(String.self, forKey: .romaji)
            english = try container.decode(String.self, forKey: .english)
            targetSubstring = try container.decodeIfPresent(String.self, forKey: .targetSubstring)
            audioKey = try container.decodeIfPresent(String.self, forKey: .audioKey)
            publishedAudioUrl = try container.decodeIfPresent(String.self, forKey: .publishedAudioUrl)
            publishedVariantId = try container.decodeIfPresent(String.self, forKey: .publishedVariantId)
            publishedContentHash = try container.decodeIfPresent(String.self, forKey: .publishedContentHash)
            publishedAt = try container.decodeIfPresent(String.self, forKey: .publishedAt)
            grammarPointIDs = try container.decodeIfPresent([String].self, forKey: .grammarPointIDs)
            thumbnailUrl = try container.decodeIfPresent(String.self, forKey: .thumbnailUrl)
            scenario = try container.decode(ScenarioBody.self, forKey: .scenario)
            highlights = try container.decodeIfPresent(HighlightsRecord.self, forKey: .highlights)
            quiz = try container.decodeIfPresent([QuizRecord].self, forKey: .quiz)
            // Karaoke is optional — a bad stamp payload must not drop the lesson.
            tokenSync = try? container.decode(TokenSyncRecord.self, forKey: .tokenSync)
            ambienceId = try container.decodeIfPresent(String.self, forKey: .ambienceId)
            ambienceUrl = try container.decodeIfPresent(String.self, forKey: .ambienceUrl)
            ambienceGainDb = try container.decodeIfPresent(Double.self, forKey: .ambienceGainDb)
            if let seconds = try? container.decode(Double.self, forKey: .durationSeconds), seconds.isFinite {
                durationSeconds = seconds
            } else {
                durationSeconds = nil
            }
        }
    }

    struct TokenSyncRecord: Decodable {
        let version: Int
        let variantId: String
        let contentHash: String
        let lines: [Line]

        struct Line: Decodable {
            let text: String
            let tokens: [Token]
        }

        struct Token: Decodable {
            let text: String
            let startSeconds: Double

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                text = try container.decode(String.self, forKey: .text)
                if let seconds = try? container.decode(Double.self, forKey: .startSeconds) {
                    startSeconds = seconds
                } else {
                    startSeconds = Double(try container.decode(Int.self, forKey: .startSeconds))
                }
            }

            private enum CodingKeys: String, CodingKey {
                case text, startSeconds
            }
        }

        func model() -> DialogueTokenSync {
            DialogueTokenSync(
                version: version,
                variantId: variantId,
                contentHash: contentHash,
                lines: lines.map { line in
                    DialogueTokenSync.Line(
                        text: line.text,
                        tokens: line.tokens.map {
                            DialogueTokenSync.Token(text: $0.text, startSeconds: $0.startSeconds)
                        }
                    )
                }
            )
        }
    }

    struct QuizRecord: Decodable {
        let prompt: String
        let layout: DialogueQuizQuestion.Layout
        let choices: [String]
        let correctChoice: String
        let wrongAnswerExplanation: String
        let sourceSpokenStart: Int?
        let sourceSpokenEnd: Int?
    }

    struct ScenarioBody: Decodable {
        let setting: String?
        let lines: [LineRecord]
    }

    struct LineRecord: Decodable {
        let id: String?
        let type: String?
        let speaker: String?
        let japanese: String?
        let romaji: String?
        let english: String?
        let grammarPointIDs: [String]?
        let text: String?
        let visibility: String?
        let prompt: String?
        let target: String?
        let layout: DialogueQuizQuestion.Layout?
        let choices: [String]?
        let correctChoice: String?
        let wrongAnswerExplanation: String?

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decodeIfPresent(String.self, forKey: .id)
            type = try container.decodeIfPresent(String.self, forKey: .type)
            speaker = try container.decodeIfPresent(String.self, forKey: .speaker)
            japanese = try container.decodeIfPresent(String.self, forKey: .japanese)
            romaji = try container.decodeIfPresent(String.self, forKey: .romaji)
            english = try container.decodeIfPresent(String.self, forKey: .english)
            grammarPointIDs = try container.decodeIfPresent([String].self, forKey: .grammarPointIDs)
            text = try container.decodeIfPresent(String.self, forKey: .text)
            visibility = try container.decodeIfPresent(String.self, forKey: .visibility)
            prompt = try container.decodeIfPresent(String.self, forKey: .prompt)
            target = try container.decodeIfPresent(String.self, forKey: .target)
            if let raw = try container.decodeIfPresent(String.self, forKey: .layout) {
                layout = DialogueQuizQuestion.Layout(rawValue: raw) ?? .grid
            } else {
                layout = nil
            }
            choices = try container.decodeIfPresent([String].self, forKey: .choices)
            correctChoice = try container.decodeIfPresent(String.self, forKey: .correctChoice)
            wrongAnswerExplanation = try container.decodeIfPresent(
                String.self,
                forKey: .wrongAnswerExplanation
            )
        }

        private enum CodingKeys: String, CodingKey {
            case id, type, speaker, japanese, romaji, english, grammarPointIDs
            case text, visibility, prompt, target, layout, choices
            case correctChoice, wrongAnswerExplanation
        }

        func grammarScenarioLine(scenarioID: String, fallbackIndex: Int) -> GrammarScenarioLine? {
            if type == "inline-question" {
                let promptText = prompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let optionChoices = (choices ?? []).map {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines)
                }.filter { !$0.isEmpty }
                let correct = correctChoice?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !promptText.isEmpty else {
                    shizenLog("[inline-question] DROPPED \(scenarioID)#\(fallbackIndex): empty prompt choices=\(optionChoices.count) correct=\(correct.isEmpty ? "empty" : "ok")")
                    return nil
                }
                shizenLog("[inline-question] decoded \(scenarioID)#\(fallbackIndex) prompt=\(promptText) choices=\(optionChoices.count)")
                return GrammarScenarioLine(
                    speaker: "",
                    japanese: promptText,
                    romaji: nil,
                    english: nil,
                    grammarPointIDs: [],
                    lineID: id ?? "\(scenarioID)/inline-question-\(fallbackIndex)",
                    inlineQuestion: DialogueInlineQuestion(
                        prompt: promptText,
                        target: target?.trimmingCharacters(in: .whitespacesAndNewlines),
                        choices: optionChoices,
                        correctChoice: correct,
                        wrongAnswerExplanation: wrongAnswerExplanation ?? "",
                        layout: layout ?? .grid
                    )
                )
            }
            if type == "stage" {
                let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !trimmed.isEmpty else { return nil }
                let stageVisibility = DialogueStageLineVisibility(rawValue: visibility ?? "cold") ?? .cold
                return GrammarScenarioLine(
                    speaker: "",
                    japanese: trimmed,
                    romaji: nil,
                    english: nil,
                    grammarPointIDs: [],
                    lineID: id ?? "\(scenarioID)/stage-\(fallbackIndex)",
                    stageVisibility: stageVisibility
                )
            }
            let speakerName = speaker?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let japaneseText = japanese?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !speakerName.isEmpty, !japaneseText.isEmpty else { return nil }
            return GrammarScenarioLine(
                speaker: speakerName,
                japanese: japaneseText,
                romaji: romaji,
                english: english,
                grammarPointIDs: grammarPointIDs ?? [],
                lineID: id ?? "\(scenarioID)/line-\(fallbackIndex)"
            )
        }

        func taggedLine(scenarioID: String, fallbackIndex: Int) -> DialogueScenarioCollection.Scenario.TaggedLine? {
            guard type != "stage", type != "inline-question" else { return nil }
            let speakerName = speaker?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let japaneseText = japanese?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !speakerName.isEmpty, !japaneseText.isEmpty else { return nil }
            return DialogueScenarioCollection.Scenario.TaggedLine(
                lineID: id ?? "\(scenarioID)/line-\(fallbackIndex)",
                speaker: speakerName,
                japanese: japaneseText,
                romaji: romaji,
                english: english,
                grammarPointIDs: grammarPointIDs ?? []
            )
        }
    }

    struct HighlightsRecord: Decodable {
        let vocabulary: [String]?
        let grammarPatterns: [GrammarPatternRecord]?
        let contextNotes: [String]?
    }

    struct GrammarPatternRecord: Decodable {
        let label: String
        let patternId: String?
        let grammarPointID: String?
        let sourceSpokenStart: Int?
        let sourceSpokenEnd: Int?

        init(from decoder: Decoder) throws {
            if let single = try? decoder.singleValueContainer(),
               let string = try? single.decode(String.self) {
                label = string
                patternId = nil
                grammarPointID = nil
                sourceSpokenStart = nil
                sourceSpokenEnd = nil
                return
            }
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let decodedLabel = try container.decodeIfPresent(String.self, forKey: .label)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            patternId = try container.decodeIfPresent(String.self, forKey: .patternId)
            grammarPointID = try container.decodeIfPresent(String.self, forKey: .grammarPointID)
            sourceSpokenStart = try container.decodeIfPresent(Int.self, forKey: .sourceSpokenStart)
            sourceSpokenEnd = try container.decodeIfPresent(Int.self, forKey: .sourceSpokenEnd)
            // Prefer stamped label; fall back to patternId so new writes without label still decode.
            label = decodedLabel.isEmpty ? (patternId ?? "") : decodedLabel
        }

        private enum CodingKeys: String, CodingKey {
            case label, patternId, grammarPointID, sourceSpokenStart, sourceSpokenEnd
        }
    }
}

private extension DialogueScenarioCollection {
    init(file: DialogueScenarioCollectionFile) {
        id = file.id
        title = file.title
        subtitle = file.subtitle
        sceneImageName = file.sceneImage
        thumbnailURL = file.thumbnailUrl.flatMap(URL.init(string:))
        unitId = file.unitId
        unitTitle = file.unitTitle
        jlptLevel = file.jlptLevel
        let patternCatalog = (file.patterns ?? []).map(\.model)
        patterns = patternCatalog
        let patternLabelById = Dictionary(
            patternCatalog.map { ($0.id, $0.label) },
            uniquingKeysWith: { first, _ in first }
        )
        scenarios = file.scenarios.map { record in
            let taggedLines = record.scenario.lines.enumerated().compactMap { index, line in
                line.taggedLine(scenarioID: record.id, fallbackIndex: index)
            }
            let lines = record.scenario.lines.enumerated().compactMap { index, line in
                line.grammarScenarioLine(scenarioID: record.id, fallbackIndex: index)
            }
            let example = GrammarExample(
                japanese: record.japanese,
                romaji: record.romaji,
                english: record.english,
                targetSubstring: record.targetSubstring,
                audioKey: record.audioKey,
                publishedAudioUrl: record.publishedAudioUrl,
                publishedVariantId: record.publishedVariantId,
                publishedContentHash: record.publishedContentHash,
                publishedAt: record.publishedAt,
                scenario: GrammarScenario(
                    setting: record.scenario.setting,
                    lines: lines
                ),
                sourceScenarioId: record.id,
                tokenSync: DialogueTokenSync.validated(
                    record.tokenSync?.model(),
                    spokenTexts: lines.filter(\.isSpokenLine).map(\.japanese),
                    publishedContentHash: record.publishedContentHash
                ),
                ambience: AmbienceBedRef.fromPublished(
                    id: record.ambienceId,
                    urlString: record.ambienceUrl,
                    gainDb: record.ambienceGainDb
                )
            )
            let grammarPatterns = (record.highlights?.grammarPatterns ?? []).compactMap { pattern -> DialogueGrammarPatternRef? in
                let trimmed = pattern.label.trimmingCharacters(in: .whitespacesAndNewlines)
                let catalogLabel = pattern.patternId.flatMap { patternLabelById[$0] }?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let label: String = {
                    if !trimmed.isEmpty, trimmed != pattern.patternId { return trimmed }
                    if !catalogLabel.isEmpty { return catalogLabel }
                    if !trimmed.isEmpty { return trimmed }
                    return pattern.patternId ?? ""
                }()
                guard !label.isEmpty else { return nil }
                return DialogueGrammarPatternRef(
                    label: label,
                    patternId: pattern.patternId,
                    grammarPointID: pattern.grammarPointID,
                    sourceSpokenStart: pattern.sourceSpokenStart,
                    sourceSpokenEnd: pattern.sourceSpokenEnd
                )
            }
            let highlights = DialogueLearningHighlights(
                vocabulary: record.highlights?.vocabulary ?? [],
                grammarPatterns: grammarPatterns,
                contextNotes: record.highlights?.contextNotes ?? []
            )
            let scenarioGrammarIDs = record.grammarPointIDs
                ?? Array(Set(grammarPatterns.compactMap(\.grammarPointID) + taggedLines.flatMap(\.grammarPointIDs)))
            let quiz = (record.quiz ?? []).map {
                DialogueQuizQuestion(
                    prompt: $0.prompt,
                    target: nil,
                    choices: $0.choices,
                    correctChoice: $0.correctChoice,
                    wrongAnswerExplanation: $0.wrongAnswerExplanation,
                    layout: $0.layout,
                    sourceSpokenStart: $0.sourceSpokenStart,
                    sourceSpokenEnd: $0.sourceSpokenEnd
                )
            }
            return Scenario(
                id: record.id,
                menuTitle: record.menuTitle,
                menuSubtitle: record.menuSubtitle,
                example: example,
                highlights: highlights,
                quiz: quiz,
                grammarPointIDs: scenarioGrammarIDs,
                thumbnailURL: record.thumbnailUrl.flatMap(URL.init(string:)),
                durationSeconds: record.durationSeconds,
                lines: taggedLines
            )
        }
    }
}

// MARK: - Catalog / loader

enum DialogueScenarioCollectionCatalog {

    static let trainStationID = "train-station"

    /// Posted on the main queue when a background refresh brings a newer copy of a
    /// collection than the one already handed out. `userInfo[collectionIDKey]` is the id.
    static let didRefreshCollection = Notification.Name("DialogueScenarioCollectionCatalog.didRefreshCollection")
    static let collectionIDKey = "collectionID"

    private static let cacheLock = NSLock()
    private static var remoteCollections: [String: DialogueScenarioCollection] = [:]
    /// Raw JSON behind each entry in `remoteCollections`, so a refresh can tell
    /// whether the network copy actually changed.
    private static var remoteCollectionData: [String: Data] = [:]
    /// Completions waiting on an in-flight CMS fetch for a given collection id.
    /// An empty list means a background refresh with nobody waiting.
    private static var inFlightCompletions: [String: [(DialogueScenarioCollection?) -> Void]] = [:]
    private static let diskQueue = DispatchQueue(label: "shizen.dialogue-collection-disk", qos: .userInitiated)

    static func collection(id: String) -> DialogueScenarioCollection? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let remote = remoteCollections[id] {
            return remote
        }
        return bundledCollections[id]
    }

    /// Collection that can be presented immediately — memory cache, the saved disk
    /// copy, or bundled when the CMS is not configured. Returns `nil` when a network
    /// fetch is needed.
    static func readyCollection(id: String) -> DialogueScenarioCollection? {
        cacheLock.lock()
        if let remote = remoteCollections[id] {
            cacheLock.unlock()
            return remote
        }
        cacheLock.unlock()
        guard ContentCMSClient.isConfigured else { return bundledCollections[id] }
        return loadDiskCopy(id: id)
    }

    /// Keep a packaged lesson paired with its local recording even after a CMS refresh.
    static func bundledCollection(id: String) -> DialogueScenarioCollection? {
        bundledCollections[id]
    }

    static var trainStation: DialogueScenarioCollection? {
        collection(id: trainStationID)
    }

    static var allCollections: [DialogueScenarioCollection] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        var merged = bundledCollections
        for (id, remote) in remoteCollections {
            merged[id] = remote
        }
        return Array(merged.values).sorted { $0.title < $1.title }
    }

    /// Fetches a collection from the CMS when configured; falls back to bundled JSON.
    /// When a saved copy exists (memory or disk) the completion gets it right away and
    /// the network refresh runs quietly. A changed copy replaces the cache for the next
    /// open and posts `didRefreshCollection`. In-flight fetches for the same id are joined.
    static func fetchCollection(
        id: String,
        completion: @escaping (DialogueScenarioCollection?) -> Void
    ) {
        refreshCachesIfExportFormatChanged()
        shizenLog("[inline-question] fetch \(id) cms=\(ContentCMSClient.isConfigured) base=\(ContentCMSClient.baseURL?.absoluteString ?? "nil")")
        guard ContentCMSClient.isConfigured else {
            shizenLog("[inline-question] fetch \(id) using bundled/cache — CMS not configured")
            let result = collection(id: id)
            DispatchQueue.main.async { completion(result) }
            return
        }

        cacheLock.lock()
        let cached = remoteCollections[id]
        cacheLock.unlock()
        if let cached {
            DispatchQueue.main.async { completion(cached) }
            refreshFromNetwork(id: id, completion: nil)
            return
        }

        diskQueue.async {
            if let saved = loadDiskCopy(id: id) {
                DispatchQueue.main.async { completion(saved) }
                refreshFromNetwork(id: id, completion: nil)
            } else {
                refreshFromNetwork(id: id, completion: completion)
            }
        }
    }

    /// Joins or starts the CMS fetch. `completion` is nil for a background refresh.
    private static func refreshFromNetwork(
        id: String,
        completion: ((DialogueScenarioCollection?) -> Void)?
    ) {
        cacheLock.lock()
        if inFlightCompletions[id] != nil {
            if let completion {
                inFlightCompletions[id, default: []].append(completion)
            }
            cacheLock.unlock()
            return
        }
        inFlightCompletions[id] = completion.map { [$0] } ?? []
        cacheLock.unlock()

        ContentCMSClient.fetchDialogueCollection(id: id) { result in
            switch result {
            case .success(let data):
                cacheLock.lock()
                let unchanged = remoteCollectionData[id] == data
                let current = remoteCollections[id]
                cacheLock.unlock()
                if unchanged, let current {
                    finishFetch(id: id, result: current)
                    return
                }
                Self.logRawInlineQuestions(in: data, collectionID: id)
                do {
                    let decoded = try decodeRemote(data)
                    Self.logDecodedInlineQuestions(in: decoded)
                    cacheLock.lock()
                    remoteCollections[id] = decoded
                    remoteCollectionData[id] = data
                    cacheLock.unlock()
                    finishFetch(id: id, result: decoded)
                    if current != nil {
                        DispatchQueue.main.async {
                            NotificationCenter.default.post(
                                name: didRefreshCollection,
                                object: nil,
                                userInfo: [collectionIDKey: id]
                            )
                        }
                    }
                } catch {
                    shizenLog("[inline-question] DECODE FAILED \(id): \(error)")
                    shizenLog("DialogueScenarioCollection: decode failed for \(id): \(error)")
                    finishFetch(id: id, result: collection(id: id))
                }
            case .failure(let error):
                shizenLog("[inline-question] FETCH FAILED \(id): \(error) — falling back to cache/bundle")
                shizenLog("DialogueScenarioCollection: fetch failed for \(id): \(error)")
                finishFetch(id: id, result: collection(id: id))
            }
        }
    }

    /// Decodes the saved lesson JSON into the memory cache. Nil when nothing is saved
    /// or it no longer decodes.
    private static func loadDiskCopy(id: String) -> DialogueScenarioCollection? {
        guard let data = ContentCMSClient.cachedDialogueCollectionData(id: id),
              let decoded = try? decodeRemote(data)
        else { return nil }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        // A network result may have landed while this was decoding; keep it.
        if let newer = remoteCollections[id] {
            return newer
        }
        remoteCollections[id] = decoded
        remoteCollectionData[id] = data
        return decoded
    }

    private static func decodeRemote(_ data: Data) throws -> DialogueScenarioCollection {
        let file = try JSONDecoder().decode(DialogueScenarioCollectionFile.self, from: data)
        return DialogueScenarioCollection(file: file)
    }

    private static func logRawInlineQuestions(in data: Data, collectionID: String) {
        guard
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let scenarios = root["scenarios"] as? [[String: Any]]
        else {
            shizenLog("[inline-question] raw \(collectionID): could not parse JSON object")
            return
        }
        for scenario in scenarios {
            let scenarioID = scenario["id"] as? String ?? "?"
            let lines = (scenario["scenario"] as? [String: Any])?["lines"] as? [[String: Any]] ?? []
            let types = lines.map { $0["type"] as? String ?? "spoken" }
            let inlineCount = types.filter { $0 == "inline-question" }.count
            shizenLog("[inline-question] raw \(scenarioID): \(inlineCount)/\(lines.count) inline-question types=\(types)")
        }
    }

    private static func logDecodedInlineQuestions(in collection: DialogueScenarioCollection) {
        for scenario in collection.scenarios {
            let lines = scenario.example.scenario?.lines ?? []
            let inline = lines.enumerated().compactMap { index, line -> String? in
                guard line.isInlineQuestion else { return nil }
                return "#\(index) \(line.inlineQuestion?.prompt ?? "?")"
            }
            shizenLog("[inline-question] decoded \(scenario.id): \(inline.count)/\(lines.count) kept \(inline)")
        }
    }

    private static func finishFetch(id: String, result: DialogueScenarioCollection?) {
        cacheLock.lock()
        let completions = inFlightCompletions.removeValue(forKey: id) ?? []
        cacheLock.unlock()
        DispatchQueue.main.async {
            for completion in completions {
                completion(result)
            }
        }
    }

    static func prefetchConfiguredCollections() {
        refreshCachesIfExportFormatChanged()
        guard ContentCMSClient.isConfigured else { return }
        fetchCollection(id: trainStationID) { _ in }
    }

    private static func refreshCachesIfExportFormatChanged() {
        guard ContentCMSClient.bustDialogueCacheIfFormatChanged() else { return }
        cacheLock.lock()
        remoteCollections.removeAll()
        remoteCollectionData.removeAll()
        cacheLock.unlock()
    }

    static func scenarios(containingGrammarPointID grammarID: String) -> [ScenarioReference] {
        allCollections.flatMap { collection in
            collection.scenarios.compactMap { scenario in
                guard scenario.grammarPointIDs.contains(grammarID) else { return nil }
                return ScenarioReference(collection: collection, scenario: scenario)
            }
        }
    }

    static func meaningChoiceLines(
        forGrammarPointID grammarID: String,
        completedScenarioIDs: Set<String>
    ) -> [MeaningChoiceLineSource] {
        var results: [MeaningChoiceLineSource] = []
        for collection in allCollections {
            for scenario in collection.scenarios where completedScenarioIDs.contains(scenario.id) {
                for line in scenario.lines {
                    guard line.grammarPointIDs.contains(grammarID),
                          let english = line.english?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !english.isEmpty
                    else { continue }
                    results.append(
                        MeaningChoiceLineSource(
                            japanese: line.japanese,
                            reading: line.romaji ?? line.japanese,
                            english: english,
                            sourceLineId: line.lineID,
                            sourceScenarioId: scenario.id,
                            collectionID: collection.id
                        )
                    )
                }
                if results.isEmpty, scenario.grammarPointIDs.contains(grammarID) {
                    let english = scenario.example.english.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !english.isEmpty {
                        results.append(
                            MeaningChoiceLineSource(
                                japanese: scenario.example.japanese,
                                reading: scenario.example.romaji,
                                english: english,
                                sourceLineId: scenario.lines.first?.lineID ?? "\(scenario.id)/line-0",
                                sourceScenarioId: scenario.id,
                                collectionID: collection.id
                            )
                        )
                    }
                }
            }
        }
        return results
    }

    struct ScenarioReference: Hashable {
        let collection: DialogueScenarioCollection
        let scenario: DialogueScenarioCollection.Scenario

        var scenarioID: String { scenario.id }
        var menuTitle: String { scenario.menuTitle }
        var collectionTitle: String { collection.title }
    }

    struct MeaningChoiceLineSource: Hashable {
        let japanese: String
        let reading: String
        let english: String
        let sourceLineId: String
        let sourceScenarioId: String
        let collectionID: String
    }

    private static let bundledCollections: [String: DialogueScenarioCollection] = {
        var byID: [String: DialogueScenarioCollection] = [:]
        for resourceName in bundledResourceNames {
            guard let collection = decodeCollection(resourceName: resourceName) else { continue }
            byID[collection.id] = collection
        }
        return byID
    }()

    /// Collection JSON files bundled with the app. Add new collection ids here.
    private static let bundledResourceNames = ["train-station", "onboarding-sample"]

    private static func decodeCollection(resourceName: String) -> DialogueScenarioCollection? {
        guard let url = bundleJSONURL(resourceName: resourceName),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(DialogueScenarioCollectionFile.self, from: data)
        else { return nil }
        return DialogueScenarioCollection(file: file)
    }

    /// Xcode folder-sync layouts vary; try known paths, then scan the bundle.
    private static func bundleJSONURL(resourceName: String) -> URL? {
        let subdirectories = [
            "Dialogue",
            "Resources/Dialogue",
            "shizen/Dialogue",
            "shizen/Resources/Dialogue",
            "collections",
        ]
        for subdirectory in subdirectories {
            if let url = Bundle.main.url(
                forResource: resourceName,
                withExtension: "json",
                subdirectory: subdirectory
            ) {
                return url
            }
        }
        if let url = Bundle.main.url(forResource: resourceName, withExtension: "json") {
            return url
        }
        return findResourceInBundle(named: "\(resourceName).json")
    }

    private static func findResourceInBundle(named filename: String) -> URL? {
        guard let resourcePath = Bundle.main.resourcePath else { return nil }
        let root = URL(fileURLWithPath: resourcePath)
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: nil
        ) else { return nil }
        for case let fileURL as URL in enumerator where fileURL.lastPathComponent == filename {
            return fileURL
        }
        return nil
    }
}
