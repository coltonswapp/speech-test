//
//  VocabReviewScheduler.swift
//  shizen
//
//  Spaced repetition for saved vocabulary. Pass/fail grading (swipe right/left)
//  on a fixed interval ladder with fuzz. A miss drops two rungs instead of
//  resetting, and only the first grade of a day moves the schedule.
//

import Foundation

/// Review state for one card. Keyed by the card's normalized surface, so it
/// survives moving a word between folders or re-saving it.
struct VocabReviewState: Equatable {
    /// Index into `VocabReviewScheduler.ladder` for the current interval.
    var step: Int
    /// Start of the day the card is next due.
    var due: Date
    /// Last time a grade moved the schedule.
    var lastReviewed: Date?
    var lapses: Int
    /// When the card first entered review. Drives the daily new-card cap.
    var introduced: Date
}

enum VocabReviewGrade {
    case known
    case missed
}

enum VocabReviewScheduler {

    /// Days until the next review at each step.
    static let ladder = [1, 3, 7, 14, 30, 60, 120, 240]
    /// Rungs a miss drops. 60 days → 7 days, not back to 1.
    static let lapseStepDrop = 2
    /// ± fraction applied to intervals of 3+ days so same-day cards spread out.
    static let fuzzFraction = 0.1
    /// Most due cards pulled into one session; the rest wait for "Keep going".
    static let reviewsPerSession = 50

    /// Normalizes the surface the same way for saving and lookup.
    static func key(for surface: String) -> String {
        surface.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isDue(_ state: VocabReviewState, at date: Date = Date()) -> Bool {
        state.due <= date
    }

    /// Applies a grade and returns the new state, or nil when the grade shouldn't
    /// move the schedule (already graded today, or a pass on a card that wasn't due).
    static func grade(
        _ grade: VocabReviewGrade,
        state: VocabReviewState?,
        at date: Date = Date(),
        calendar: Calendar = .current,
        random: () -> Double = { Double.random(in: 0...1) }
    ) -> VocabReviewState? {
        guard var next = state else {
            return introduce(grade, at: date, calendar: calendar)
        }
        if let last = next.lastReviewed, calendar.isDate(last, inSameDayAs: date) {
            return nil
        }
        switch grade {
        case .known:
            // Studying ahead: a pass on a card that wasn't due tells us little.
            guard isDue(next, at: date) else { return nil }
            next.step = min(next.step + 1, ladder.count - 1)
        case .missed:
            next.step = max(next.step - lapseStepDrop, 0)
            next.lapses += 1
        }
        next.lastReviewed = date
        next.due = dueDate(step: grade == .missed ? 0 : next.step, from: date, calendar: calendar, random: random)
        // After a miss the card comes back tomorrow, but keeps its reduced step,
        // so the next pass jumps back up the ladder quickly.
        return next
    }

    private static func introduce(_ grade: VocabReviewGrade, at date: Date, calendar: Calendar) -> VocabReviewState {
        VocabReviewState(
            step: 0,
            due: dueDate(step: 0, from: date, calendar: calendar, random: { 0.5 }),
            lastReviewed: date,
            lapses: grade == .missed ? 1 : 0,
            introduced: date
        )
    }

    static func dueDate(
        step: Int,
        from date: Date,
        calendar: Calendar = .current,
        random: () -> Double = { Double.random(in: 0...1) }
    ) -> Date {
        let base = ladder[min(max(step, 0), ladder.count - 1)]
        var days = base
        if base >= 3 {
            let spread = Double(base) * fuzzFraction
            let offset = (random() * 2 - 1) * spread
            days = max(1, Int((Double(base) + offset).rounded()))
        }
        let today = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: days, to: today) ?? today.addingTimeInterval(Double(days) * 86_400)
    }
}

/// User-adjustable study settings. Local to the device.
enum VocabReviewSettings {
    private static let newCardsPerDayKey = "VocabReviewNewCardsPerDay"
    static let defaultNewCardsPerDay = 10
    static let newCardsPerDayOptions = [5, 10, 15, 20, 30]
    static let didChange = Notification.Name("VocabReviewSettingsDidChange")

    static var newCardsPerDay: Int {
        get {
            let stored = UserDefaults.standard.integer(forKey: newCardsPerDayKey)
            return stored > 0 ? stored : defaultNewCardsPerDay
        }
        set {
            UserDefaults.standard.set(max(1, newValue), forKey: newCardsPerDayKey)
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    /// Back to `defaultNewCardsPerDay`, for account deletion.
    static func reset() {
        guard UserDefaults.standard.object(forKey: newCardsPerDayKey) != nil else { return }
        UserDefaults.standard.removeObject(forKey: newCardsPerDayKey)
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}
