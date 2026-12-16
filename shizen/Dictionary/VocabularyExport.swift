import Foundation

/// A snapshot shared by the folder preview, clipboard and exported file.
struct VocabularyExport {
    struct Input {
        let surface: String
        let reading: String?
        let primarySenseText: String?
        let gloss: String?
        let contextGloss: String?
        var dictionaryForm: String? = nil
        var isPhrase = false
    }

    struct Row: Equatable {
        let front: String
        let back: String
    }

    /// Dictionary matching needs only the word, including when no gloss was saved.
    struct WordList {
        private(set) var terms: [String] = []
        private(set) var phraseCount = 0
        private(set) var missingCount = 0
        private(set) var headingCount = 0
        private(set) var duplicateCount = 0
        var text: String { terms.joined(separator: "\n") }

        init(_ items: [Input]) {
            var seen = Set<String>()
            for item in items {
                guard !item.isPhrase else {
                    phraseCount += 1
                    continue
                }
                guard let term = field(item.dictionaryForm) ?? field(item.surface) else {
                    missingCount += 1
                    continue
                }
                // Bunpro interprets leading # as a new unit.
                guard !term.hasPrefix("#") else {
                    headingCount += 1
                    continue
                }
                guard seen.insert(term).inserted else {
                    duplicateCount += 1
                    continue
                }
                terms.append(term)
            }
        }
    }

    let words: WordList
    private(set) var rows: [Row] = []
    private(set) var missingFrontCount = 0
    private(set) var missingMeaningCount = 0
    /// Number of eligible cards beyond the first for each repeated front.
    private(set) var duplicateFrontCount = 0

    init(_ items: [Input]) {
        words = WordList(items)
        var fronts = Set<String>()
        for item in items {
            guard let front = Self.field(item.surface) else {
                missingFrontCount += 1
                continue
            }
            guard let meaning = Self.field(item.primarySenseText)
                ?? Self.field(item.gloss)
                ?? Self.field(item.contextGloss) else {
                missingMeaningCount += 1
                continue
            }

            let back: String
            if let reading = Self.field(item.reading), reading != front {
                back = "\(reading) — \(meaning)"
            } else {
                back = meaning
            }
            if !fronts.insert(front).inserted { duplicateFrontCount += 1 }
            rows.append(Row(front: front, back: back))
        }
    }

    var ankiTSV: String {
        guard !rows.isEmpty else { return "" }
        // Disable HTML detection so literal angle brackets survive Anki's importer.
        return "#separator:tab\n#html:false\n" + rows.map { "\(Self.ankiField($0.front))\t\(Self.ankiField($0.back))" }
            .joined(separator: "\n")
    }

    var quizletTSV: String {
        rows.map { "\($0.front)\t\($0.back)" }.joined(separator: "\n")
    }

    private static func field(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        // Swift treats CRLF as a single Character.
        return String(trimmed.map { $0.isNewline || $0 == "\t" ? " " : $0 })
    }

    private static func ankiField(_ text: String) -> String {
        // Anki treats lines beginning with # as comments or import directives.
        guard text.hasPrefix("#") || text.contains("\"") else { return text }
        let escaped = text.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }
}
