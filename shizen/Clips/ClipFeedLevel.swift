//
//  ClipFeedLevel.swift
//  shizen
//
//  The JLPT level the main clip feed serves (5 = N5 … 1 = N1). Onboarding sets it
//  from the learner's answer; Profile changes it. Unset means every level, as
//  before this existed. Local only, like `ClipSeenStore`.
//

import Foundation

@MainActor
enum ClipFeedLevel {
    static let didChange = Notification.Name("ClipFeedLevelDidChange")

    /// Picker order, easiest first.
    static let options = [5, 4, 3, 2, 1]

    private static let key = "clips.feedLevel"

    /// Nil = every level.
    static var level: Int? {
        let stored = UserDefaults.standard.integer(forKey: key)
        return options.contains(stored) ? stored : nil
    }

    static func setLevel(_ newLevel: Int?, reason: String) {
        let newLevel = newLevel.flatMap { options.contains($0) ? $0 : nil }
        let old = level
        guard newLevel != old else { return }
        UserDefaults.standard.set(newLevel ?? 0, forKey: key)
        Analytics.setPersonProperties(["feed_level": analyticsValue(newLevel)])
        Analytics.track(.clipFeedLevelChanged, [
            "from": analyticsValue(old),
            "to": analyticsValue(newLevel),
            "reason": reason,
        ])
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// Back to unset (every level), for account deletion. No analytics: the account is gone.
    static func clear() {
        guard UserDefaults.standard.object(forKey: key) != nil else { return }
        UserDefaults.standard.removeObject(forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// The onboarding answer's level. A guess the learner can change in Profile.
    static func level(for answer: TutorLevel) -> Int {
        switch answer {
        case .brandNew, .kana: return 5
        case .someKanji: return 4
        case .conversational: return 3
        }
    }

    static func title(for level: Int?) -> String {
        level.map { "N\($0)" } ?? "All Levels"
    }

    /// The `feed_level` analytics value: "n5" … "n1", or "all".
    static func analyticsValue(_ level: Int?) -> String {
        level.map { "n\($0)" } ?? "all"
    }

    /// Where a learner at `level` goes once its unwatched clips run out: one level
    /// harder, or one easier from N1.
    static func nextLevel(after level: Int) -> Int {
        level > 1 ? level - 1 : 2
    }
}
