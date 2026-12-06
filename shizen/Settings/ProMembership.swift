//
//  ProMembership.swift
//  shizen
//

import Foundation

/// Single hook for Pro entitlement, cached per uid so launch can gate without waiting on the network.
/// With RevenueCat configured, `SubscriptionService` writes it from the `shizen_pro` entitlement.
/// Without it (no API key), the mock paywall writes it through `recordAccess(for:)`.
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

    private static let statesKey = "proMembershipStates"

    static var state: State {
        guard let uid = AuthService.shared.userId, let raw = storedStates[uid] else { return State.none }
        return State(rawValue: raw) ?? State.none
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
        guard !SubscriptionService.isConfigured, let uid = AuthService.shared.userId else { return }
        update(package?.hasTrial == true ? .trial : .paid, forUserId: uid)
    }

    static func update(_ newState: State, forUserId uid: String) {
        var states = storedStates
        guard states[uid] != newState.rawValue else { return }
        states[uid] = newState.rawValue
        UserDefaults.standard.set(states, forKey: statesKey)
        Analytics.setPersonProperties(["is_pro": isPro])
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    /// Drops a deleted account's cached state.
    static func removeState(forUserId uid: String) {
        var states = storedStates
        guard states.removeValue(forKey: uid) != nil else { return }
        UserDefaults.standard.set(states, forKey: statesKey)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    private static var storedStates: [String: String] {
        UserDefaults.standard.dictionary(forKey: statesKey) as? [String: String] ?? [:]
    }
}
