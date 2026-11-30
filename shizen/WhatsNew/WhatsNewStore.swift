//
//  WhatsNewStore.swift
//  shizen
//
//  Last-seen feature version and review-invite counters in UserDefaults.
//

import Foundation

enum WhatsNewStore {
    private static let lastSeenVersionKey = "whatsNew.lastSeenVersion"
    private static let hasLeftReviewKey = "reviewInvite.hasLeftReview"
    private static let shownCountKey = "reviewInvite.shownCount"
    private static let continueCountKey = "reviewInvite.continueCount"
    private static let writeReviewCountKey = "reviewInvite.writeReviewCount"

    private static var defaults: UserDefaults { .standard }

    static var lastSeenVersion: AppVersion? {
        AppVersion(defaults.string(forKey: lastSeenVersionKey))
    }

    static var hasLeftReview: Bool {
        defaults.bool(forKey: hasLeftReviewKey)
    }

    static var shownCount: Int {
        defaults.integer(forKey: shownCountKey)
    }

    static var continueCount: Int {
        defaults.integer(forKey: continueCountKey)
    }

    static var writeReviewCount: Int {
        defaults.integer(forKey: writeReviewCountKey)
    }

    static func recordLastSeen(_ version: AppVersion) {
        defaults.set(version.raw, forKey: lastSeenVersionKey)
    }

    static func markReviewShown() {
        defaults.set(shownCount + 1, forKey: shownCountKey)
    }

    static func markContinueTapped() {
        defaults.set(continueCount + 1, forKey: continueCountKey)
    }

    static func markWriteReviewTapped() {
        defaults.set(writeReviewCount + 1, forKey: writeReviewCountKey)
        markLeftReview()
    }

    /// Cooldown after the first-visit Continue (StoreKit prompt) or Write a review.
    static func markLeftReview() {
        defaults.set(true, forKey: hasLeftReviewKey)
    }

    /// First launch with no last-seen: record the current version and skip What's New.
    static func recordFirstInstallIfNeeded(_ current: AppVersion) -> Bool {
        guard lastSeenVersion == nil else { return false }
        recordLastSeen(current)
        return true
    }

    /// True when this launch should offer What's New (not first install, feature
    /// component changed, and the current feature has presentable changelog items).
    static func shouldPresentWhatsNew(changelog: WhatsNewChangelog, current: AppVersion?) -> Bool {
        guard let current else { return false }
        if recordFirstInstallIfNeeded(current) { return false }
        guard let lastSeen = lastSeenVersion else { return false }
        guard current.hasFeatureChange(comparedTo: lastSeen) else { return false }
        guard let release = changelog.release(for: current), release.hasPresentableItems else {
            return false
        }
        return true
    }
}
