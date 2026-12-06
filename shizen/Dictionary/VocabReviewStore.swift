//
//  VocabReviewStore.swift
//  shizen
//
//  Spaced repetition state for saved vocabulary, in one Firestore document per
//  user: users/{uid}/progress/vocabReview, with `cards.{surface}` holding each card.
//
//  Cost model: grades stay in memory during a session and go out as one merge
//  write when the session ends (or the app backgrounds), however many cards changed.
//  Reads are the single progress-document listener.
//

import FirebaseFirestore
import UIKit

/// A card ready for a session, with the key its grade is recorded under.
struct VocabReviewEntry {
    let key: String
    let card: VocabFlashcard
}

struct VocabReviewSummary: Equatable {
    var due: Int
    /// New cards still allowed today (capped by the daily setting).
    var newAvailable: Int
    /// Earliest future due date, for "next review tomorrow".
    var nextDue: Date?

    var total: Int { due + newAvailable }
}

final class VocabReviewStore {

    static let shared = VocabReviewStore()
    static let didChange = Notification.Name("VocabReviewStore.didChange")

    private(set) var states: [String: VocabReviewState] = [:]
    /// Cards whose schedule moved, per progress-calendar day key ("yyyy-MM-dd").
    /// Feeds the Daily Review grid. Only ever grows, so merges take the max.
    private(set) var reviewedPerDay: [String: Int] = [:]
    /// Day increments not yet flushed.
    private var pendingDayCounts: [String: Int] = [:]
    /// Sessions with at least one swipe (review, folder or practice), per day key.
    /// Sets the Daily Review grid's square opacity. Only ever grows, so merges take the max.
    private(set) var sessionsPerDay: [String: Int] = [:]
    /// Session increments not yet flushed.
    private var pendingSessionCounts: [String: Int] = [:]
    /// Graded since the last flush.
    private var dirty: [String: VocabReviewState] = [:]
    /// Flushed but not yet echoed back by the listener.
    private var inFlight: [String: VocabReviewState] = [:]

    private let connection: LearnerProgressConnection
    private var backgroundObserver: NSObjectProtocol?

    private init() {
        let callbacks = LearnerProgressCallbacks()
        connection = LearnerProgressConnection(
            documentID: LearnerFirestore.progressVocabReview,
            shell: [
                "schemaVersion": 1,
                "updatedAt": FieldValue.serverTimestamp(),
                "cards": [String: Any](),
                "days": [String: Any](),
                "sessions": [String: Any](),
            ],
            onSnapshot: { callbacks.onSnapshot?($0) },
            onSignedOut: { callbacks.onSignedOut?() }
        )
        callbacks.onSnapshot = { [weak self] snapshot in
            self?.apply(snapshot)
        }
        callbacks.onSignedOut = { [weak self] in
            self?.clearLocal()
        }
        connection.start()

        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.flush() }
        }
    }

    // MARK: - Grading

    /// Records a swipe. Returns true when it moved the schedule.
    @discardableResult
    func record(_ grade: VocabReviewGrade, forKey key: String, at date: Date = Date()) -> Bool {
        guard !key.isEmpty,
              let next = VocabReviewScheduler.grade(grade, state: states[key], at: date)
        else { return false }
        states[key] = next
        dirty[key] = next
        let day = Self.dayKey(for: date)
        reviewedPerDay[day, default: 0] += 1
        pendingDayCounts[day, default: 0] += 1
        notify()
        return true
    }

    /// Counts a finished (or abandoned) session toward today's grid square. Sent with the
    /// session's grades in the same write; a practice session writes only this.
    func recordSession(at date: Date = Date()) {
        let day = Self.dayKey(for: date)
        sessionsPerDay[day, default: 0] += 1
        pendingSessionCounts[day, default: 0] += 1
        notify()
    }

    /// Sends every grade and session count since the last flush as one write.
    func flush() {
        guard !dirty.isEmpty || !pendingSessionCounts.isEmpty else { return }
        var cards: [String: Any] = [:]
        for (key, state) in dirty {
            cards[key] = Self.payload(state)
            inFlight[key] = state
        }
        var days: [String: Any] = [:]
        for (day, count) in pendingDayCounts {
            days[day] = FieldValue.increment(Int64(count))
        }
        var sessions: [String: Any] = [:]
        for (day, count) in pendingSessionCounts {
            sessions[day] = FieldValue.increment(Int64(count))
        }
        dirty.removeAll()
        pendingDayCounts.removeAll()
        pendingSessionCounts.removeAll()
        // Nested maps + merge: only these card, day and session keys change. Still one write.
        connection.enqueue(["cards": cards, "days": days, "sessions": sessions])
    }

    // MARK: - Sessions

    /// Daily review across all folders: due cards (oldest first, capped), then
    /// today's allowance of new cards (oldest saves first).
    func dailySession(at date: Date = Date()) -> [VocabReviewEntry] {
        let entries = Self.uniqueEntries(Self.allItems())
        let due = entries
            .compactMap { entry in states[entry.key].map { (entry, $0) } }
            .filter { VocabReviewScheduler.isDue($0.1, at: date) }
            .sorted { $0.1.due < $1.1.due }
            .prefix(VocabReviewScheduler.reviewsPerSession)
            .map { $0.0 }
        let fresh = entries
            .filter { states[$0.key] == nil }
            .prefix(newAllowance(at: date))
        return due.shuffled() + Array(fresh)
    }

    /// Extra practice after the daily review: already-learned words, weakest first, in random
    /// order. Hosts don't grade these, so practice never moves the schedule.
    func practiceSession(limit: Int = 20) -> [VocabReviewEntry] {
        Self.uniqueEntries(Self.allItems())
            .compactMap { entry in states[entry.key].map { (entry, $0) } }
            .sorted { lhs, rhs in
                lhs.1.step != rhs.1.step ? lhs.1.step < rhs.1.step : lhs.1.lapses > rhs.1.lapses
            }
            .prefix(limit)
            .map { $0.0 }
            .shuffled()
    }

    /// Practice on one folder: every word, unseen ones counted weakest, then lowest step first.
    func practiceSession(items: [SavedVocabularyItem], limit: Int = 20) -> [VocabReviewEntry] {
        Self.uniqueEntries(items)
            .map { entry in (entry, states[entry.key]?.step ?? -1) }
            .sorted { $0.1 < $1.1 }
            .prefix(limit)
            .map { $0.0 }
            .shuffled()
    }

    /// One folder, studied on demand: due, then new (uncapped), then the rest by due date.
    func folderSession(items: [SavedVocabularyItem], at date: Date = Date()) -> [VocabReviewEntry] {
        let entries = Self.uniqueEntries(items)
        var due: [VocabReviewEntry] = []
        var fresh: [VocabReviewEntry] = []
        var later: [(entry: VocabReviewEntry, due: Date)] = []
        for entry in entries {
            guard let state = states[entry.key] else {
                fresh.append(entry)
                continue
            }
            if VocabReviewScheduler.isDue(state, at: date) {
                due.append(entry)
            } else {
                later.append((entry, state.due))
            }
        }
        let upcoming: [VocabReviewEntry] = later.sorted { $0.due < $1.due }.map { $0.entry }
        return due.shuffled() + fresh + upcoming
    }

    func summary(at date: Date = Date()) -> VocabReviewSummary {
        let entries = Self.uniqueEntries(Self.allItems())
        var due = 0
        var unseen = 0
        var nextDue: Date?
        for entry in entries {
            guard let state = states[entry.key] else {
                unseen += 1
                continue
            }
            if VocabReviewScheduler.isDue(state, at: date) {
                due += 1
            } else if nextDue.map({ state.due < $0 }) ?? true {
                nextDue = state.due
            }
        }
        return VocabReviewSummary(
            due: due,
            newAvailable: min(unseen, newAllowance(at: date)),
            nextDue: nextDue
        )
    }

    private func newAllowance(at date: Date) -> Int {
        let calendar = Calendar.current
        let introducedToday = states.values.filter { calendar.isDate($0.introduced, inSameDayAs: date) }.count
        return max(0, VocabReviewSettings.newCardsPerDay - introducedToday)
    }

    private static func allItems() -> [SavedVocabularyItem] {
        SavedVocabularyStore.shared.folders().flatMap(\.items)
    }

    /// One entry per key, oldest save first. A word saved in two folders shares one schedule.
    private static func uniqueEntries(_ items: [SavedVocabularyItem]) -> [VocabReviewEntry] {
        var seen: Set<String> = []
        var entries: [VocabReviewEntry] = []
        for item in items.sorted(by: { $0.createdAt < $1.createdAt }) where !item.isDeleted {
            let key = VocabReviewScheduler.key(for: item.surface)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            entries.append(VocabReviewEntry(key: key, card: item.flashcard))
        }
        return entries
    }

    // MARK: - Sync

    private func apply(_ document: DocumentSnapshot?) {
        var next: [String: VocabReviewState] = [:]
        for (key, value) in LearnerSnapshotValue.map(document?.data()?["cards"]) {
            if let state = Self.state(from: value) {
                next[key] = state
            }
        }
        for (key, local) in inFlight {
            if let remote = next[key], Self.matches(remote, local) {
                inFlight[key] = nil
            } else {
                next[key] = local
            }
        }
        for (key, local) in dirty {
            next[key] = local
        }
        var days: [String: Int] = [:]
        for (day, value) in LearnerSnapshotValue.map(document?.data()?["days"]) {
            days[day] = LearnerSnapshotValue.int(value) ?? 0
        }
        // Local counts include grades the server hasn't echoed yet.
        days.merge(reviewedPerDay) { max($0, $1) }
        var sessions: [String: Int] = [:]
        for (day, value) in LearnerSnapshotValue.map(document?.data()?["sessions"]) {
            sessions[day] = LearnerSnapshotValue.int(value) ?? 0
        }
        sessions.merge(sessionsPerDay) { max($0, $1) }
        guard next != states || days != reviewedPerDay || sessions != sessionsPerDay else { return }
        states = next
        reviewedPerDay = days
        sessionsPerDay = sessions
        notify()
    }

    private func clearLocal() {
        dirty.removeAll()
        inFlight.removeAll()
        pendingDayCounts.removeAll()
        pendingSessionCounts.removeAll()
        guard !states.isEmpty || !reviewedPerDay.isEmpty || !sessionsPerDay.isEmpty else { return }
        states.removeAll()
        reviewedPerDay.removeAll()
        sessionsPerDay.removeAll()
        notify()
    }

    /// Firestore timestamps round to microseconds, so compare dates loosely.
    private static func matches(_ lhs: VocabReviewState, _ rhs: VocabReviewState) -> Bool {
        lhs.step == rhs.step
            && lhs.lapses == rhs.lapses
            && abs(lhs.due.timeIntervalSince(rhs.due)) < 1
    }

    private static func state(from value: Any) -> VocabReviewState? {
        let map = LearnerSnapshotValue.map(value)
        guard let step = LearnerSnapshotValue.int(map["step"]),
              let due = LearnerSnapshotValue.date(map["due"]),
              let introduced = LearnerSnapshotValue.date(map["intro"])
        else { return nil }
        return VocabReviewState(
            step: min(max(step, 0), VocabReviewScheduler.ladder.count - 1),
            due: due,
            lastReviewed: LearnerSnapshotValue.date(map["last"]),
            lapses: LearnerSnapshotValue.int(map["lapses"]) ?? 0,
            introduced: introduced
        )
    }

    private static func payload(_ state: VocabReviewState) -> [String: Any] {
        [
            "step": state.step,
            "due": Timestamp(date: state.due),
            "last": state.lastReviewed.map { Timestamp(date: $0) } ?? NSNull(),
            "lapses": state.lapses,
            "intro": Timestamp(date: state.introduced),
        ]
    }

    /// Same day keys and calendar as the dialogue progress grid.
    static func dayKey(for date: Date) -> String {
        DialogueProgressStore.dateKey(for: date, calendar: DialogueProgressStore.shared.progressCalendar)
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}
