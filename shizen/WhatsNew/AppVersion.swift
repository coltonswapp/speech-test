//
//  AppVersion.swift
//  shizen
//
//  Marketing version helper for What's New. Treats CFBundleShortVersionString as
//  major.minor.patch, and also accepts year.feature.patch (2026.XX.YY).
//

import Foundation

/// `CFBundleShortVersionString` parsed into three numeric components.
nonisolated struct AppVersion: Equatable, Sendable {
    /// First component: semver major, or a four-digit year when `isYearBased`.
    let major: Int
    /// Second component: semver minor, or the feature number in a year-based version.
    let minor: Int
    let patch: Int
    /// Original string from the bundle or UserDefaults.
    let raw: String

    /// Year-based scheme such as `2026.4.1` (first component ≥ 2000).
    var isYearBased: Bool { major >= 2000 }

    /// Changelog lookup key: `major.minor` for both schemes (`1.0`, `2026.4`).
    var featureKey: String { "\(major).\(minor)" }

    static var current: AppVersion? {
        let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return AppVersion(raw)
    }

    init?(_ raw: String?) {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        func int(at index: Int) -> Int {
            guard parts.indices.contains(index) else { return 0 }
            let digits = parts[index].prefix { $0.isNumber }
            return Int(digits) ?? 0
        }

        self.major = int(at: 0)
        self.minor = int(at: 1)
        self.patch = int(at: 2)
        self.raw = trimmed
    }

    /// Feature-level change versus a previously recorded version.
    ///
    /// * `1.x.y` (semver): major or minor changed.
    /// * `2026.x.y` (year-based): the middle number changed.
    func hasFeatureChange(comparedTo other: AppVersion) -> Bool {
        if isYearBased, other.isYearBased {
            return minor != other.minor
        }
        return major != other.major || minor != other.minor
    }
}
