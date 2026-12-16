//
//  ProMembership.swift
//  shizen
//

import Foundation

/// Session state seeded from RevenueCat's customer cache. Never trust legacy mock defaults.
/// With RevenueCat configured, `SubscriptionService` writes it from the `shizen_pro` entitlement.
/// Only Debug builds can grant mock access without a key.
enum ProMembership {
    enum State: String {
        case none
        case trial
        case paid
        /// A lapsed trial or subscription, as opposed to never-subscribed.
        case expired
    }

    /// Posted when the signed-in user's state changes.
    static let didChangeNotification = Notification.Name("ProMembership.didChange")

    private static var current: (uid: String, state: State, expiration: Date?)?

    static var state: State {
        guard let current, current.uid == AuthService.shared.userId else { return .none }
        if let expiration = current.expiration, expiration <= Date(),
           current.state == .trial || current.state == .paid { return .expired }
        return current.state
    }

    /// The real entitlement, ignoring the debug override below.
    static var isEntitled: Bool { state == .trial || state == .paid }

    static var hasAccess: Bool {
        #if DEBUG
        // Debug builds skip every gate unless the scheme sets SHIZEN_ENFORCE_PRO=1.
        guard ProcessInfo.processInfo.environment["SHIZEN_ENFORCE_PRO"] == "1" else { return true }
        #endif
        return isEntitled
    }

    /// Past the sign-up paywall: anyone who has ever had a trial or a plan gets into the app,
    /// where `ProGate` keeps our content behind Pro.
    static var canEnterApp: Bool {
        hasAccess || state != .none
    }

    static var isPro: Bool { hasAccess }

    /// Mock-provider path only: a purchase or restore that found access, trial when the package has
    /// one. With RevenueCat on, customer info decides instead, so this does nothing.
    static func recordAccess(for package: PaywallPackage?) {
        #if DEBUG
        guard !SubscriptionService.isConfigured, let uid = AuthService.shared.userId else { return }
        update(package?.hasTrial == true ? .trial : .paid, forUserId: uid)
        #endif
    }

    static func update(_ newState: State, forUserId uid: String, expiration: Date? = nil) {
        guard current?.uid != uid || current?.state != newState || current?.expiration != expiration else { return }
        current = (uid, newState, expiration)
        Analytics.setPersonProperties(["is_pro": isPro])
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    /// Drops a deleted account's cached state.
    static func removeState(forUserId uid: String) {
        guard current?.uid == uid else { return }
        current = nil
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }
}
