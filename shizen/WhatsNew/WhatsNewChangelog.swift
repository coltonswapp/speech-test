//
//  WhatsNewChangelog.swift
//  shizen
//
//  Bundled per-feature changelog (`whats_new.json`).
//
//  DEBUG-only fixture: the 1.0 entry is placeholder copy so the flow can be
//  previewed. Replace it before shipping. Release ignores placeholder-only
//  releases and will not present What's New for them.
//

import Foundation

struct WhatsNewChangelog: Decodable {
    var releases: [Release]
    /// Other users' App Store reviews for the invite screen. Empty by default;
    /// the UI omits the section until real quotes are provided. Do not invent any.
    var reviewQuotes: [ReviewQuote]

    init(releases: [Release], reviewQuotes: [ReviewQuote]) {
        self.releases = releases
        self.reviewQuotes = reviewQuotes
    }

    struct Release: Decodable {
        /// Feature version key (`1.0`, `2026.4`), not a full patch string.
        var version: String
        var items: [Item]
    }

    struct Item: Decodable {
        var symbol: String
        var title: String
        var body: String
        var placeholder: Bool

        init(symbol: String, title: String, body: String, placeholder: Bool) {
            self.symbol = symbol
            self.title = title
            self.body = body
            self.placeholder = placeholder
        }

        enum CodingKeys: String, CodingKey {
            case symbol, title, body, placeholder
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            symbol = try container.decodeIfPresent(String.self, forKey: .symbol) ?? "sparkles"
            title = try container.decode(String.self, forKey: .title)
            body = try container.decodeIfPresent(String.self, forKey: .body) ?? ""
            placeholder = try container.decodeIfPresent(Bool.self, forKey: .placeholder) ?? false
        }
    }

    struct ReviewQuote: Decodable {
        var title: String?
        var body: String
        var author: String
        var source: String?
        /// 1–5 stars shown on the card; omit to hide the stars.
        var rating: Int?
    }

    static func load(from bundle: Bundle = .main) -> WhatsNewChangelog {
        let url = bundle.url(forResource: "whats_new", withExtension: "json")
            ?? bundle.url(forResource: "whats_new", withExtension: "json", subdirectory: "WhatsNew")
            ?? bundle.urls(forResourcesWithExtension: "json", subdirectory: nil)?
                .first { $0.deletingPathExtension().lastPathComponent == "whats_new" }
        guard let url, let data = try? Data(contentsOf: url) else {
            return WhatsNewChangelog(releases: [], reviewQuotes: [])
        }
        return (try? JSONDecoder().decode(WhatsNewChangelog.self, from: data))
            ?? WhatsNewChangelog(releases: [], reviewQuotes: [])
    }

    func release(for version: AppVersion) -> Release? {
        let key = version.featureKey
        return releases.first { $0.version == key }
            ?? releases.first { AppVersion($0.version)?.featureKey == key }
    }
}

extension WhatsNewChangelog.Release {
    /// Items that may appear on What's New for this build configuration.
    var displayItems: [WhatsNewChangelog.Item] {
        #if DEBUG
        items
        #else
        items.filter { !$0.placeholder }
        #endif
    }

    var hasPresentableItems: Bool {
        !displayItems.isEmpty
    }
}

extension WhatsNewChangelog {
    enum CodingKeys: String, CodingKey {
        case releases, reviewQuotes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        releases = try container.decodeIfPresent([Release].self, forKey: .releases) ?? []
        reviewQuotes = try container.decodeIfPresent([ReviewQuote].self, forKey: .reviewQuotes) ?? []
    }
}
