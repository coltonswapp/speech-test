//
//  StudyReminders.swift
//  shizen
//
//  Daily study reminder, all on-device (no server, no push). Instead of one repeating
//  notification, the next `daysAhead` days are queued as one-offs at the chosen time, so a day
//  can be dropped: once a scene is finished today, today's reminder is pulled. The queue is
//  topped up whenever the app comes forward or progress changes; if the app goes unopened for
//  a week the reminders simply run out.
//

import UIKit
import UserNotifications

@MainActor
enum StudyReminders {

    /// How many days of reminders sit in the queue at once (iOS allows 64 pending in all).
    private static let daysAhead = 7
    private static let identifierPrefix = "study-reminder."

    private enum Key {
        static let enabled = "studyReminders.enabled"
        static let ownerUserId = "studyReminders.ownerUserId"
        static let hour = "studyReminders.hour"
        static let minute = "studyReminders.minute"
        static let minutesPerDay = "studyReminders.minutesPerDay"
    }

    /// 8 PM until the learner picks a time.
    static let defaultTime = DateComponents(hour: 20, minute: 0)

    private static var defaults: UserDefaults { .standard }

    private static var currentUserId: String? { AuthService.shared.userId }

    private static var isOwnedByCurrentUser: Bool {
        guard let userId = currentUserId else { return false }
        return defaults.string(forKey: Key.ownerUserId) == userId
    }

    static var isEnabled: Bool { isOwnedByCurrentUser && defaults.bool(forKey: Key.enabled) }

    static var time: DateComponents {
        guard isOwnedByCurrentUser, defaults.object(forKey: Key.hour) != nil else { return defaultTime }
        return DateComponents(hour: defaults.integer(forKey: Key.hour), minute: defaults.integer(forKey: Key.minute))
    }

    /// Scheduling and cleanup share one queue. Notification APIs are async and actor reentrancy
    /// alone would otherwise let an old refresh resume after a newer logout.
    private static var serialOperation: Task<Void, Never>?
    private static var lifecycleGeneration = 0

    @discardableResult
    private static func enqueue(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = serialOperation
        let operation = Task { @MainActor in
            await previous?.value
            await work()
        }
        serialOperation = operation
        return operation
    }

    private static func clearStoredPreferences() {
        defaults.removeObject(forKey: Key.enabled)
        defaults.removeObject(forKey: Key.ownerUserId)
        defaults.removeObject(forKey: Key.hour)
        defaults.removeObject(forKey: Key.minute)
        defaults.removeObject(forKey: Key.minutesPerDay)
    }

    private static func isCurrent(_ userId: String?, generation: Int) -> Bool {
        lifecycleGeneration == generation && currentUserId == userId
    }

    // MARK: Turning it on and off

    /// Asks for notification permission (the system prompt shows only the first time) and, if
    /// granted, saves the time and queues the reminders. Returns whether reminders are on.
    @discardableResult
    static func enable(at time: DateComponents, minutesPerDay: Int? = nil) async -> Bool {
        guard let userId = currentUserId else { return false }
        let generation = lifecycleGeneration
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        guard isCurrent(userId, generation: generation) else { return false }
        guard granted else {
            Analytics.track(.studyReminderPermission, ["granted": false])
            return false
        }
        defaults.set(userId, forKey: Key.ownerUserId)
        defaults.set(true, forKey: Key.enabled)
        defaults.set(time.hour ?? 20, forKey: Key.hour)
        defaults.set(time.minute ?? 0, forKey: Key.minute)
        defaults.set(minutesPerDay, forKey: Key.minutesPerDay)
        Analytics.track(.studyReminderPermission, ["granted": true, "hour": time.hour ?? 20])
        await reschedule()
        return isCurrent(userId, generation: generation) && isEnabled
    }

    static func disable() {
        lifecycleGeneration &+= 1
        clearStoredPreferences()
        enqueue {
            await removePending()
        }
    }

    // MARK: Keeping the queue fresh

    private static var observers: [NSObjectProtocol] = []

    /// Call once at launch: refreshes now, then whenever progress changes (a finished scene
    /// pulls today's reminder) or the app comes forward (tops the queue back up).
    static func startObserving() {
        guard observers.isEmpty else { return }
        let refresh: @Sendable (Notification) -> Void = { _ in Task { @MainActor in await reschedule() } }
        observers = [
            NotificationCenter.default.addObserver(
                forName: DialogueProgressStore.didChange, object: nil, queue: .main, using: refresh
            ),
            NotificationCenter.default.addObserver(
                forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main, using: refresh
            ),
        ]
        // Auth is restored before launch observation. Discard unowned legacy settings too.
        guard isOwnedByCurrentUser else {
            disable()
            return
        }
        Task { await reschedule() }
    }

    /// Replaces the queued reminders with the next `daysAhead` days at the saved time. Today is
    /// skipped once its time has passed or a scene has been finished today.
    static func reschedule(now: Date = Date()) async {
        let userId = currentUserId
        let generation = lifecycleGeneration
        await enqueue {
            await rescheduleLocked(userId: userId, generation: generation, now: now)
        }.value
    }

    private static func rescheduleLocked(userId: String?, generation: Int, now: Date) async {
        let center = UNUserNotificationCenter.current()
        await removePending()
        guard isCurrent(userId, generation: generation), isEnabled else { return }
        let settings = await center.notificationSettings()
        guard isCurrent(userId, generation: generation),
              (settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional) else {
            return
        }

        let studiedToday = DialogueProgressStore.shared.completedCountToday(date: now) > 0
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: now)
        let time = self.time

        for offset in 0..<daysAhead {
            guard isCurrent(userId, generation: generation) else { return }
            guard let day = calendar.date(byAdding: .day, value: offset, to: startOfToday),
                  let fireDate = calendar.date(
                      bySettingHour: time.hour ?? 20,
                      minute: time.minute ?? 0,
                      second: 0,
                      of: day
                  )
            else { continue }
            if offset == 0, studiedToday || fireDate <= now { continue }

            let copy = message(forDayOffset: offset, day: day)
            let content = UNMutableNotificationContent()
            content.title = copy.title
            content.body = copy.body
            content.sound = .default

            let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            let request = UNNotificationRequest(
                identifier: identifierPrefix + DialogueProgressStore.dateKey(for: day, calendar: calendar),
                content: content,
                trigger: trigger
            )
            try? await center.add(request)
        }
    }

    private static func removePending() async {
        let center = UNUserNotificationCenter.current()
        let ids = await center.pendingNotificationRequests()
            .map(\.identifier)
            .filter { $0.hasPrefix(identifierPrefix) }
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    // MARK: Copy

    /// Hana's nudges, rotated by calendar day so the same line doesn't repeat back to back.
    private static func message(forDayOffset offset: Int, day: Date) -> (title: String, body: String) {
        let minutes = defaults.object(forKey: Key.minutesPerDay) != nil ? defaults.integer(forKey: Key.minutesPerDay) : nil
        let minutesLine = minutes.map { "\($0) minutes" } ?? "A few minutes"
        let options: [(String, String)] = [
            ("今日も聞こう！", "\(minutesLine) of Japanese today? Hana saved you a spot."),
            ("Hana is waiting 🌸", "A new scene is ready when you are."),
            ("ちょっとだけ聞かない？", "Just one scene. Your ears will thank you."),
            ("Keep your promise 🤙", "\(minutesLine) a day is how Japanese sticks."),
        ]
        let dayIndex = Calendar.current.ordinality(of: .day, in: .era, for: day) ?? offset
        return options[dayIndex % options.count]
    }
}
