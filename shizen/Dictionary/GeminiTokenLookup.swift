//
//  GeminiTokenLookup.swift
//  shizen
//
//  Gemini lookups for the sentence-scrub detail card: how one word is used
//  (Common Uses), and what a selected span means together (span gloss, break down).
//  Served by the LLM gateway (`POST /v1/generate`); prompts live server-side.
//

import Foundation

/// Feature `common_uses`.
enum GeminiCommonUses {

    struct Result: Equatable {
        let inThisSentence: String
        let otherUses: [String]
        /// Short kanji composition, or empty when the pieces don't add anything.
        let kanjiNote: String
        /// Structured examples, including tokens when the gateway mapped them.
        let examples: [GeminiGrammarUsage.Example]
    }

    struct Explanation {
        let result: Result
        let feedback: LLMFeedbackReceipt?
    }

    struct Request: Equatable {
        let sentence: String
        let surface: String
        let dictionaryGloss: String?
    }

    private actor Cache {
        static let shared = Cache()
        private var storage: [String: Explanation] = [:]

        func result(for key: String) -> Explanation? { storage[key] }

        func store(_ result: Explanation, for key: String) { storage[key] = result }
    }

    static var isConfigured: Bool { LLMGatewayClient.isAvailable }

    static var unavailabilityMessage: String {
        LLMGatewayClient.unavailabilityMessage(signInPrompt: "Sign in to see common uses.")
    }

    static func cachedResult(for request: Request) async -> Explanation? {
        await Cache.shared.result(for: cacheKey(for: request))
    }

    static func explain(_ request: Request) async throws -> Explanation {
        let sentence = request.sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        let surface = request.surface.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sentence.isEmpty, !surface.isEmpty else {
            throw GeminiTokenLookupError.invalidInput
        }

        let cacheKey = Self.cacheKey(for: request)
        if let cached = await Cache.shared.result(for: cacheKey) {
            return cached
        }
        guard isConfigured else {
            throw GeminiTokenLookupError.unavailable(unavailabilityMessage)
        }

        let hint = request.dictionaryGloss?.trimmingCharacters(in: .whitespacesAndNewlines)
        shizenLog("[GeminiCommonUses] explaining \"\(surface)\" in \"\(sentence)\" via gateway")
        let response = try await LLMGatewayClient.postGenerate(
            "v1/generate",
            body: GatewayRequest(
                surface: surface,
                sentence: sentence,
                feature: "common_uses",
                dictionaryGloss: hint?.isEmpty == false ? hint : nil
            ),
            as: Payload.self
        )
        if let usage = response.usage, let model = response.model {
            GeminiUsageTracker.shared.record(feature: .commonUses, model: model, usage: usage)
        }

        let result = sanitized(response.result, surface: surface)
        guard !result.inThisSentence.isEmpty else {
            throw GeminiTokenLookupError.emptyResponse
        }
        let explanation = Explanation(result: result, feedback: response.feedback)
        await Cache.shared.store(explanation, for: cacheKey)
        return explanation
    }

    private struct GatewayRequest: Encodable {
        let surface: String
        let sentence: String
        let feature: String
        let dictionaryGloss: String?
    }

    private struct Payload: Decodable {
        let inThisSentence: String
        let otherUses: [String]
        let kanjiNote: String
        let examples: [CommonUsesGatewayPayload.Example]

        init(from decoder: Decoder) throws {
            let decoded = try CommonUsesGatewayPayload.Result(from: decoder)
            inThisSentence = decoded.inThisSentence
            otherUses = decoded.otherUses
            kanjiNote = decoded.kanjiNote
            examples = decoded.examples
        }
    }

    private static func sanitized(_ payload: Payload, surface: String) -> Result {
        let here = glossWithoutVerbLabel(payload.inThisSentence.trimmingCharacters(in: .whitespacesAndNewlines))
        var seen = Set<String>()
        var others: [String] = []
        for raw in payload.otherUses {
            let phrase = glossWithoutVerbLabel(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !phrase.isEmpty, phrase.count <= 160, phrase != here, phrase != surface else { continue }
            guard seen.insert(phrase).inserted else { continue }
            others.append(phrase)
            if others.count == 4 { break }
        }
        let structured = payload.examples.compactMap { example -> GeminiGrammarUsage.Example? in
            let japanese = example.japanese.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !japanese.isEmpty, japanese.count <= 80 else { return nil }
            let english = glossWithoutVerbLabel(example.english.trimmingCharacters(in: .whitespacesAndNewlines))
            let reading = example.reading.trimmingCharacters(in: .whitespacesAndNewlines)
            let tokens = example.tokens.compactMap { token -> GeminiGrammarUsage.Example.Token? in
                let surface = token.surface.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !surface.isEmpty else { return nil }
                let lemma = token.lemma.trimmingCharacters(in: .whitespacesAndNewlines)
                return GeminiGrammarUsage.Example.Token(
                    surface: surface,
                    lemma: lemma.isEmpty ? surface : lemma,
                    reading: token.reading.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
            return GeminiGrammarUsage.Example(
                japanese: japanese,
                reading: reading.isEmpty ? nil : reading,
                english: english.isEmpty ? nil : english,
                tokens: tokens
            )
        }
        var examples: [GeminiGrammarUsage.Example] = []
        var seenJapanese = Set<String>()
        for example in structured {
            guard seenJapanese.insert(example.japanese).inserted else { continue }
            examples.append(example)
            if examples.count == 4 { break }
        }
        if examples.isEmpty {
            examples = others.compactMap(GeminiGrammarUsage.Example.parse)
        }
        let kanjiNote = sanitizedKanjiNote(payload.kanjiNote, surface: surface, inThisSentence: here)
        return Result(
            inThisSentence: here,
            otherUses: others,
            kanjiNote: kanjiNote,
            examples: examples
        )
    }

    /// Keeps a short composition line that actually names kanji. Drops essays and notes with no kanji.
    private static func sanitizedKanjiNote(_ raw: String, surface: String, inThisSentence: String) -> String {
        let note = glossWithoutVerbLabel(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !note.isEmpty, note.count <= 140, note != inThisSentence, note != surface else { return "" }
        let namesKanji = note.unicodeScalars.contains { scalar in
            let value = scalar.value
            return (0x3400...0x4DBF).contains(value) || (0x4E00...0x9FFF).contains(value) || value == 0x3005
        }
        return namesKanji ? note : ""
    }

    private static func cacheKey(for request: Request) -> String {
        [
            "gemini-common-uses-v9-gateway",
            request.sentence,
            request.surface,
            request.dictionaryGloss ?? "",
        ].joined(separator: "\u{1F}")
    }
}

/// Extra reading for a selected span: how the pieces fit, and other uses only when it is a real expression.
/// Feature `span_breakdown`.
enum GeminiSpanBreakdown {

    /// One content word inside the span. `lemma` is the dictionary form (探そう → 探す).
    struct Component: Equatable {
        let surface: String
        let lemma: String
        let reading: String
        let gloss: String
    }

    struct Result: Equatable {
        let inThisSentence: String
        let otherUses: [String]
        let partsNote: String
        /// Empty when an older response has no structured breakdown. The card keeps the inline parts line.
        let components: [Component]
    }

    struct Explanation {
        let result: Result
        let feedback: LLMFeedbackReceipt?
    }

    struct Request: Equatable {
        let sentence: String
        let surface: String
    }

    private actor Cache {
        static let shared = Cache()
        private var storage: [String: Explanation] = [:]

        func result(for key: String) -> Explanation? { storage[key] }

        func store(_ result: Explanation, for key: String) { storage[key] = result }
    }

    static var isConfigured: Bool { LLMGatewayClient.isAvailable }

    static var unavailabilityMessage: String {
        LLMGatewayClient.unavailabilityMessage(signInPrompt: "Sign in to break down this phrase.")
    }

    static func cachedResult(for request: Request) async -> Explanation? {
        await Cache.shared.result(for: cacheKey(for: request))
    }

    static func explain(_ request: Request) async throws -> Explanation {
        let sentence = request.sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        let surface = request.surface.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sentence.isEmpty, !surface.isEmpty else {
            throw GeminiTokenLookupError.invalidInput
        }

        let cacheKey = Self.cacheKey(for: request)
        if let cached = await Cache.shared.result(for: cacheKey) {
            return cached
        }
        guard isConfigured else {
            throw GeminiTokenLookupError.unavailable(unavailabilityMessage)
        }

        shizenLog("[GeminiSpanBreakdown] explaining \"\(surface)\" in \"\(sentence)\" via gateway")
        let response = try await LLMGatewayClient.postGenerate(
            "v1/generate",
            body: SpanGatewayRequest(feature: "span_breakdown", sentence: sentence, surface: surface),
            as: Payload.self
        )
        if let usage = response.usage, let model = response.model {
            GeminiUsageTracker.shared.record(feature: .spanBreakdown, model: model, usage: usage)
        }

        let result = sanitized(response.result, surface: surface)
        guard !result.inThisSentence.isEmpty else {
            throw GeminiTokenLookupError.emptyResponse
        }
        let explanation = Explanation(result: result, feedback: response.feedback)
        await Cache.shared.store(explanation, for: cacheKey)
        return explanation
    }

    private struct ComponentPayload: Decodable {
        let surface: String
        let lemma: String
        let reading: String
        let gloss: String

        enum CodingKeys: String, CodingKey {
            case surface, lemma, reading, gloss
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            surface = try container.decodeIfPresent(String.self, forKey: .surface) ?? ""
            lemma = try container.decodeIfPresent(String.self, forKey: .lemma) ?? ""
            reading = try container.decodeIfPresent(String.self, forKey: .reading) ?? ""
            gloss = try container.decodeIfPresent(String.self, forKey: .gloss) ?? ""
        }
    }

    private struct Payload: Decodable {
        let inThisSentence: String
        let otherUses: [String]
        let partsNote: String
        let components: [ComponentPayload]

        enum CodingKeys: String, CodingKey {
            case inThisSentence, otherUses, partsNote, components
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            inThisSentence = try container.decode(String.self, forKey: .inThisSentence)
            otherUses = try container.decodeIfPresent([String].self, forKey: .otherUses) ?? []
            partsNote = try container.decodeIfPresent(String.self, forKey: .partsNote) ?? ""
            // A missing or malformed array must not fail the rest of the breakdown.
            components = (try? container.decode([ComponentPayload].self, forKey: .components)) ?? []
        }
    }

    private static func sanitized(_ payload: Payload, surface: String) -> Result {
        let here = glossWithoutVerbLabel(payload.inThisSentence.trimmingCharacters(in: .whitespacesAndNewlines))
        var seen = Set<String>()
        var others: [String] = []
        for raw in payload.otherUses {
            let phrase = glossWithoutVerbLabel(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !phrase.isEmpty, phrase.count <= 160, phrase != here, phrase != surface else { continue }
            guard seen.insert(phrase).inserted else { continue }
            others.append(phrase)
            if others.count == 4 { break }
        }
        var note = glossWithoutVerbLabel(payload.partsNote.trimmingCharacters(in: .whitespacesAndNewlines))
        if note == here || note == surface || note.count > 160 { note = "" }
        return Result(
            inThisSentence: here,
            otherUses: others,
            partsNote: note,
            components: sanitizedComponents(payload.components, span: surface)
        )
    }

    /// Particles and auxiliaries. Exact match only, so 名前 stays and な does not.
    private static let skippedComponentSurfaces: Set<String> = [
        "を", "が", "に", "へ", "で", "と", "は", "も", "の", "か", "や", "ね", "よ", "わ", "ぞ", "さ", "な",
        "から", "まで", "より", "って", "て", "ば", "たら", "なら",
        "です", "ます", "ました", "ません", "でした", "だった", "だ",
        "た", "ない", "なかった", "う", "よう",
    ]

    private static func sanitizedComponents(_ payloads: [ComponentPayload], span: String) -> [Component] {
        var items: [Component] = []
        var seen = Set<String>()
        for payload in payloads {
            let surface = payload.surface.trimmingCharacters(in: .whitespacesAndNewlines)
            let lemmaRaw = payload.lemma.trimmingCharacters(in: .whitespacesAndNewlines)
            let lemma = lemmaRaw.isEmpty ? surface : lemmaRaw
            let written = surface.isEmpty ? lemma : surface
            let gloss = glossWithoutVerbLabel(payload.gloss.trimmingCharacters(in: .whitespacesAndNewlines))
                .trimmingCharacters(in: CharacterSet(charactersIn: ".。"))
            guard !written.isEmpty, !lemma.isEmpty, !gloss.isEmpty else { continue }
            guard written.count <= 40, lemma.count <= 40 else { continue }
            if skippedComponentSurfaces.contains(written) || skippedComponentSurfaces.contains(lemma) { continue }
            guard seen.insert(lemma).inserted else { continue }
            let reading = payload.reading.trimmingCharacters(in: .whitespacesAndNewlines)
            items.append(Component(surface: written, lemma: lemma, reading: reading, gloss: gloss))
            if items.count == 12 { break }
        }
        let pieces = items.filter { item in
            // Drop a single character that is only a piece of another component (学 inside 学食).
            let keys = [item.surface, item.lemma].filter { $0.count == 1 }
            guard !keys.isEmpty else { return true }
            return !items.contains { other in
                guard other.lemma != item.lemma else { return false }
                let hosts = [other.surface, other.lemma]
                return keys.contains { key in hosts.contains { $0.contains(key) } }
            }
        }
        let words = pieces.filter { $0.surface != span && $0.lemma != span }
        return Array((words.isEmpty ? pieces : words).prefix(8))
    }

    private static func cacheKey(for request: Request) -> String {
        [
            "gemini-span-breakdown-v7-gateway",
            request.sentence,
            request.surface,
        ].joined(separator: "\u{1F}")
    }
}

/// Feature `span_gloss`.
enum GeminiSpanGloss {

    struct Result: Equatable {
        let meaning: String
        let note: String
    }

    struct Explanation {
        let result: Result
        let feedback: LLMFeedbackReceipt?
    }

    struct Request: Equatable {
        let sentence: String
        let surface: String
    }

    private actor Cache {
        static let shared = Cache()
        private var storage: [String: Explanation] = [:]

        func result(for key: String) -> Explanation? { storage[key] }

        func store(_ result: Explanation, for key: String) { storage[key] = result }
    }

    static var isConfigured: Bool { LLMGatewayClient.isAvailable }

    static var unavailabilityMessage: String {
        LLMGatewayClient.unavailabilityMessage(signInPrompt: "Sign in to see what this phrase means here.")
    }

    static func cachedResult(for request: Request) async -> Explanation? {
        await Cache.shared.result(for: cacheKey(for: request))
    }

    static func explain(_ request: Request) async throws -> Explanation {
        let sentence = request.sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        let surface = request.surface.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sentence.isEmpty, !surface.isEmpty else {
            throw GeminiTokenLookupError.invalidInput
        }

        let cacheKey = Self.cacheKey(for: request)
        if let cached = await Cache.shared.result(for: cacheKey) {
            return cached
        }
        guard isConfigured else {
            throw GeminiTokenLookupError.unavailable(unavailabilityMessage)
        }

        shizenLog("[GeminiSpanGloss] explaining \"\(surface)\" in \"\(sentence)\" via gateway")
        let response = try await LLMGatewayClient.postGenerate(
            "v1/generate",
            body: SpanGatewayRequest(feature: "span_gloss", sentence: sentence, surface: surface),
            as: Payload.self
        )
        if let usage = response.usage, let model = response.model {
            GeminiUsageTracker.shared.record(feature: .spanGloss, model: model, usage: usage)
        }

        let meaning = response.result.meaning.trimmingCharacters(in: .whitespacesAndNewlines)
        var note = response.result.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if note == meaning { note = "" }
        guard !meaning.isEmpty else {
            throw GeminiTokenLookupError.emptyResponse
        }
        let result = Result(meaning: meaning, note: note)
        let explanation = Explanation(result: result, feedback: response.feedback)
        await Cache.shared.store(explanation, for: cacheKey)
        return explanation
    }

    private struct Payload: Decodable {
        let meaning: String
        let note: String
    }

    private static func cacheKey(for request: Request) -> String {
        [
            "gemini-span-gloss-v3-gateway",
            request.sentence,
            request.surface,
        ].joined(separator: "\u{1F}")
    }
}

enum GeminiTokenLookupError: LocalizedError {
    case invalidInput
    case unavailable(String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .invalidInput:
            return "Missing sentence or selected text."
        case .unavailable(let message):
            return message
        case .emptyResponse:
            return "Gemini returned an empty explanation."
        }
    }
}

// MARK: - Gateway plumbing shared by the token lookups

private struct SpanGatewayRequest: Encodable {
    let feature: String
    let sentence: String
    let surface: String
}

