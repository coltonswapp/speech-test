//
//  ProGate.swift
//  shizen
//
//  Gates on our content (lesson scenes, clips) for anyone in the app without Pro. Signing up has
//  its own hard paywall (`MainViewController`); once someone has had a trial or a plan they can
//  always get into the app, and these gates are what a lapsed account runs into. Their own data
//  (flashcards, saved words) stays open.
//

import UIKit

enum ProGate {
    /// RevenueCat placements, also the paywall's analytics `source`.
    enum Placement: String {
        case lessonScene = "lesson_scene"
        case feedLimit = "feed_limit"
        case clip = "clip"
        /// Settings → Shizen Pro, without a plan: an upgrade the learner asked for, not a gate.
        case settings = "settings"
    }

    static var isUnlocked: Bool { ProMembership.hasAccess }

    /// The in-app paywall: the onboarding design, with a close button.
    static func presentPaywall(from presenter: UIViewController, placement: Placement) {
        Analytics.proGateHit(feature: placement.rawValue)
        presentUpgrade(from: presenter, placement: placement)
    }

    /// The same paywall without logging a gate hit, for an upgrade the learner chose.
    static func presentUpgrade(from presenter: UIViewController, placement: Placement) {
        let paywall = PaywallBoldHeroGlassViewController(
            provider: PaywallProviders.live(),
            placement: placement.rawValue,
            headline: .compact,
            showsColorBlobs: false,
            showsClose: true
        )
        presenter.present(paywall, animated: true)
    }

    /// Runs `action` with Pro; otherwise shows the paywall. True when `action` ran.
    @discardableResult
    static func requirePro(
        from presenter: UIViewController,
        placement: Placement,
        _ action: () -> Void
    ) -> Bool {
        guard isUnlocked else {
            presentPaywall(from: presenter, placement: placement)
            return false
        }
        action()
        return true
    }
}

/// One free clip per rolling week without Pro, stored per uid on this device. A clip is granted
/// once it has been watched (feed) or opened (a link); that clip stays playable all week.
enum FreeClipAllowance {
    static let period: TimeInterval = 7 * 24 * 60 * 60
    private static let storageKey = "freeClipAllowance"

    struct Grant {
        let clipID: String
        let grantedAt: Date

        var renewsAt: Date { grantedAt.addingTimeInterval(FreeClipAllowance.period) }
    }

    /// This week's grant, or nil when the free clip is still available.
    static var currentGrant: Grant? {
        guard let uid = AuthService.shared.userId,
              let entry = stored[uid],
              let clipID = entry["clipID"] as? String,
              let grantedAt = entry["grantedAt"] as? Double
        else { return nil }
        let grant = Grant(clipID: clipID, grantedAt: Date(timeIntervalSince1970: grantedAt))
        return grant.renewsAt > Date() ? grant : nil
    }

    static var isAvailable: Bool { currentGrant == nil }

    static func canPlay(_ clipID: String) -> Bool {
        guard !ProGate.isUnlocked else { return true }
        guard let grant = currentGrant else { return true }
        return grant.clipID == clipID
    }

    /// Spends this week's free clip on `clipID`. Does nothing with Pro or when already spent.
    static func grant(_ clipID: String) {
        guard !ProGate.isUnlocked, isAvailable, let uid = AuthService.shared.userId else { return }
        var all = stored
        all[uid] = ["clipID": clipID, "grantedAt": Date().timeIntervalSince1970]
        UserDefaults.standard.set(all, forKey: storageKey)
        Analytics.track(.freeClipUsed, ["clip_id": clipID])
    }

    /// Drops a deleted account's grant.
    static func removeGrant(forUserId uid: String) {
        var all = stored
        guard all.removeValue(forKey: uid) != nil else { return }
        UserDefaults.standard.set(all, forKey: storageKey)
    }

    private static var stored: [String: [String: Any]] {
        UserDefaults.standard.dictionary(forKey: storageKey) as? [String: [String: Any]] ?? [:]
    }
}
