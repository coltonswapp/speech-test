//
//  KanjidicStore.swift
//  shizen
//
//  Read-only access to bundled kanjidic.sqlite (character → meanings).
//

import Foundation
import GRDB

struct KanjidicKanjiRow: Decodable, FetchableRecord {
    let character: String
    let meanings: String
}

/// Full record for the kanji detail screen.
struct KanjidicDetail: Decodable, FetchableRecord {
    let character: String
    let onReadings: String?
    let kunReadings: String?
    let meanings: String?
    let grade: Int?
    let jlpt: Int?
    let freq: Int?
    let strokeCount: Int?

    enum CodingKeys: String, CodingKey {
        case character
        case onReadings = "on_readings"
        case kunReadings = "kun_readings"
        case meanings
        case grade
        case jlpt
        case freq
        case strokeCount = "stroke_count"
    }

    private static func splitList(_ raw: String?) -> [String] {
        guard let raw else { return [] }
        return raw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var onReadingList: [String] { Self.splitList(onReadings) }
    var kunReadingList: [String] { Self.splitList(kunReadings) }
    var meaningList: [String] { Self.splitList(meanings) }
}

final class KanjidicStore {
    static let shared = KanjidicStore()

    private var dbQueue: DatabaseQueue?

    private init() {
        openDatabaseIfNeeded()
    }

    private func openDatabaseIfNeeded() {
        guard dbQueue == nil else { return }
        guard let url = Bundle.main.url(forResource: "kanjidic", withExtension: "sqlite") else {
            shizenLog("KanjidicStore: kanjidic.sqlite not found in bundle")
            return
        }
        var config = Configuration()
        config.readonly = true
        do {
            dbQueue = try DatabaseQueue(path: url.path, configuration: config)
        } catch {
            shizenLog("KanjidicStore: failed to open DB: \(error)")
        }
    }

    /// Ordered unique kanji in `surface` (CJK Extension A + Unified Ideographs), with a short English gloss.
    /// The first listed meaning is used, unless it is a rare sense beginners rarely meet (探 → search, not grope).
    func briefInfo(forKanjiIn surface: String) -> [(character: String, briefMeaning: String)] {
        openDatabaseIfNeeded()
        let order = Self.orderedUniqueKanjiScalars(in: surface)
        guard let dbQueue, !order.isEmpty else { return [] }

        var map: [String: String] = [:]
        do {
            try dbQueue.read { db in
                let placeholders = repeatElement("?", count: order.count).joined(separator: ",")
                let sql = "SELECT character, meanings FROM kanji WHERE character IN (\(placeholders))"
                let rows = try KanjidicKanjiRow.fetchAll(db, sql: sql, arguments: StatementArguments(order))
                for row in rows {
                    map[row.character] = row.meanings
                }
            }
        } catch {
            shizenLog("KanjidicStore: query error: \(error)")
            return []
        }

        var result: [(String, String)] = []
        result.reserveCapacity(order.count)
        for char in order {
            guard let raw = map[char], !raw.isEmpty else { continue }
            let brief = Self.briefMeaning(from: raw)
            if !brief.isEmpty {
                result.append((char, brief))
            }
        }
        return result
    }

    /// Full kanjidic record for a single kanji character, or nil if not present.
    func detail(forKanji character: String) -> KanjidicDetail? {
        openDatabaseIfNeeded()
        let trimmed = character.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let dbQueue, !trimmed.isEmpty else { return nil }
        do {
            return try dbQueue.read { db in
                try KanjidicDetail.fetchOne(
                    db,
                    sql: """
                        SELECT character, on_readings, kun_readings, meanings, grade, jlpt, freq, stroke_count
                        FROM kanji WHERE character = ? LIMIT 1
                        """,
                    arguments: [trimmed]
                )
            }
        } catch {
            shizenLog("KanjidicStore: detail query error: \(error)")
            return nil
        }
    }

    /// Highest-frequency kanji first (`freq` ascending; missing freq sorted last).
    func popularKanji(limit: Int = 80) -> [KanjidicDetail] {
        openDatabaseIfNeeded()
        guard let dbQueue, limit > 0 else { return [] }
        do {
            return try dbQueue.read { db in
                try KanjidicDetail.fetchAll(
                    db,
                    sql: """
                        SELECT character, on_readings, kun_readings, meanings, grade, jlpt, freq, stroke_count
                        FROM kanji
                        WHERE freq IS NOT NULL
                        ORDER BY freq ASC, character ASC
                        LIMIT ?
                        """,
                    arguments: [limit]
                )
            }
        } catch {
            shizenLog("KanjidicStore: popularKanji query error: \(error)")
            return []
        }
    }

    /// Search by exact character, meaning substring, or on/kun reading substring.
    func searchKanji(query: String, limit: Int = 40) -> [KanjidicDetail] {
        openDatabaseIfNeeded()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let dbQueue, !trimmed.isEmpty, limit > 0 else { return [] }

        // Single-character queries: prefer exact glyph match, then fall through to LIKE search.
        if trimmed.count == 1, let exact = detail(forKanji: trimmed) {
            return [exact]
        }

        let like = "%\(trimmed)%"
        do {
            return try dbQueue.read { db in
                try KanjidicDetail.fetchAll(
                    db,
                    sql: """
                        SELECT character, on_readings, kun_readings, meanings, grade, jlpt, freq, stroke_count
                        FROM kanji
                        WHERE character = ?
                           OR meanings LIKE ?
                           OR on_readings LIKE ?
                           OR kun_readings LIKE ?
                        ORDER BY
                            CASE WHEN character = ? THEN 0 ELSE 1 END,
                            CASE WHEN freq IS NULL THEN 1 ELSE 0 END,
                            freq ASC,
                            character ASC
                        LIMIT ?
                        """,
                    arguments: [trimmed, like, like, like, trimmed, limit]
                )
            }
        } catch {
            shizenLog("KanjidicStore: searchKanji query error: \(error)")
            return []
        }
    }

    private static func orderedUniqueKanjiScalars(in surface: String) -> [String] {
        var seen = Set<String>()
        var order: [String] = []
        for scalar in surface.unicodeScalars {
            guard isKanjiScalar(scalar) else { continue }
            let s = String(scalar)
            if seen.insert(s).inserted {
                order.append(s)
            }
        }
        return order
    }

    private static func isKanjiScalar(_ s: UnicodeScalar) -> Bool {
        let v = s.value
        return (0x3400...0x4DBF).contains(v) || (0x4E00...0x9FFF).contains(v)
    }

    /// KANJIDIC sometimes leads with a rare sense. Skip those and take the next meaning it lists.
    private static let dispreferredLeadGlosses: Set<String> = [
        "grope",
    ]

    private static func briefMeaning(from meanings: String, maxLen: Int = 40) -> String {
        let parts = meanings
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let chosen = parts.first { !Self.dispreferredLeadGlosses.contains($0.lowercased()) } ?? parts.first ?? ""
        if chosen.count <= maxLen { return chosen }
        return String(chosen.prefix(maxLen)) + "…"
    }
}
