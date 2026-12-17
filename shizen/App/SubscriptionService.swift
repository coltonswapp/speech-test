//
//  SubscriptionService.swift
//  shizen
//
//  RevenueCat setup, identity, and the `shizen_pro` entitlement. Customer info from RevenueCat is
//  the source of truth for Pro: every update lands in `apply(_:)`, which writes `ProMembership`
//  and reports `trial_started` / `purchased` through `PurchaseAnalytics`.
//
//  The API key comes from `REVENUECAT_API_KEY` (environment, then Secrets.plist). Release builds
//  refuse a Test Store key (`test_…`), because the SDK crashes on one there. Without a usable key
//  RevenueCat stays off and Release paywalls report that plans are unavailable.
//

import Foundation
import FirebaseAuth
import RevenueCat
import UIKit

/// Links every paywall and the membership screen show.
enum LegalLinks {
    /// Apple's standard EULA. Swap in our own terms page if we publish one.
    static let terms = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    // TODO: confirm this page is live before App Review.
    static let privacy = URL(string: "https://shizenapp.com/privacy")!
    static let appStoreSubscriptions = URL(string: "https://apps.apple.com/account/subscriptions")!
}

enum SubscriptionService {
    static let entitlementID = "shizen_pro"

    private(set) static var isConfigured = false
    private static var customerInfoTask: Task<Void, Never>?
    /// Serializes logIn, logOut, purchase and restore so the SDK keeps one customer per receipt.
    private static var identityTask: Task<Void, Never>?
    /// The package a purchase is running for, so analytics can report its price and period.
    private static var pendingPackage: PaywallPackage?

    /// Call once at launch, after `FirebaseApp.configure()` and before `AuthService.shared.start()`.
    static func configure() {
        guard !isConfigured, let apiKey = apiKey() else { return }

        #if DEBUG
        Purchases.logLevel = .debug
        #endif

        // A restored Firebase session configures as that user, so RevenueCat never makes an
        // anonymous customer for someone who is already signed in.
        let uid = Auth.auth().currentUser.flatMap { $0.isAnonymous ? nil : $0.uid }
        Purchases.configure(with: Configuration.Builder(withAPIKey: apiKey).with(appUserID: uid))
        isConfigured = true

        customerInfoTask = Task {
            // Emits the cached value first, then every change: purchases, renewals, expiry, restores.
            for await _ in Purchases.shared.customerInfoStream {
                // A queued event may belong to the previous customer. Read the current ID's cache.
                applyCachedInfo()
            }
        }
    }

    private static func applyCachedInfo() {
        guard let uid = AuthService.shared.userId, matches(uid),
              let info = Purchases.shared.cachedCustomerInfo else { return }
        apply(info, for: uid)
    }

    static func matches(_ uid: String) -> Bool {
        isConfigured && AuthService.shared.userId == uid && Auth.auth().currentUser?.uid == uid
            && Purchases.shared.appUserID == uid
    }

    /// Wait for the identity queue and retry a failed login before any store operation.
    static func requireCustomer() async throws -> String {
        guard isConfigured else { throw RevenueCatPaywallError.noOffering }
        let uid = try AuthService.requireSignedInUserId()
        await identityTask?.value
        if !matches(uid), AuthService.shared.userId == uid {
            userDidChange(uid)
            await identityTask?.value
        }
        guard matches(uid) else { throw RevenueCatPaywallError.accountUnavailable }
        return uid
    }

    /// Keeps RevenueCat's app user ID equal to the Firebase uid. Called by `AuthService`.
    static func userDidChange(_ uid: String?) {
        guard isConfigured else { return }
        pendingPackage = nil
        applyCachedInfo()
        let previous = identityTask
        identityTask = Task {
            await previous?.value
            do {
                if let uid {
                    guard Purchases.shared.appUserID != uid else { return }
                    let (info, _) = try await Purchases.shared.logIn(uid)
                    apply(info, for: uid)
                } else {
                    guard !Purchases.shared.isAnonymous else { return }
                    _ = try await Purchases.shared.logOut()
                }
            } catch {
                log("identity change failed: \(error.localizedDescription)")
            }
        }
    }

    /// Fetches fresh customer info (e.g. when a gate opens) instead of waiting for the stream.
    static func refresh() async {
        guard isConfigured else { return }
        guard AuthService.shared.userId != nil else {
            userDidChange(nil)
            return
        }
        do {
            let uid = try await requireCustomer()
            apply(try await Purchases.shared.customerInfo(fetchPolicy: .fetchCurrent), for: uid)
        } catch {
            log("customer info refresh failed: \(error.localizedDescription)")
        }
    }

    /// The active Pro plan, for the membership screen. Nil without RevenueCat or an active entitlement.
    struct PlanSummary {
        enum Period { case monthly, yearly }

        let period: Period?
        let isTrial: Bool
        /// Nil for a plan that never expires.
        let expirationDate: Date?
        let willRenew: Bool
    }

    static func planSummary() async -> PlanSummary? {
        guard isConfigured else { return nil }
        guard let uid = try? await requireCustomer(),
              let info = try? await Purchases.shared.customerInfo(), matches(uid),
              let entitlement = info.entitlements.activeInCurrentEnvironment[entitlementID]
        else { return nil }
        let product = entitlement.productIdentifier.lowercased()
        let period: PlanSummary.Period? = if product.contains("year") || product.contains("annual") {
            .yearly
        } else if product.contains("month") {
            .monthly
        } else {
            nil
        }
        return PlanSummary(
            period: period,
            isTrial: entitlement.periodType == .trial,
            expirationDate: entitlement.expirationDate,
            willRenew: entitlement.willRenew
        )
    }

    /// Apple's manage-subscriptions sheet. Without RevenueCat, the App Store's subscriptions page.
    static func showManageSubscriptions() async throws {
        guard isConfigured else {
            _ = await UIApplication.shared.open(LegalLinks.appStoreSubscriptions)
            return
        }
        try await Purchases.shared.showManageSubscriptions()
        // Picks up a cancel or plan change made in the sheet.
        await refresh()
    }

    /// StoreKit may suspend for approval before RevenueCat reads its app user ID to post
    /// the receipt. Keep SDK identity changes queued until the operation finishes or throws.
    static func withStoreIdentity(
        for uid: String,
        package: PaywallPackage? = nil,
        operation: @escaping @MainActor () async throws -> Bool
    ) async throws -> Bool {
        let previous = identityTask
        let transaction = Task {
            await previous?.value
            guard matches(uid) else { throw RevenueCatPaywallError.accountUnavailable }
            pendingPackage = package
            defer { pendingPackage = nil }
            return try await operation()
        }
        identityTask = Task { _ = await transaction.result }
        return try await transaction.value
    }

    /// Writes the entitlement for the signed-in user and reports purchase analytics.
    private static func apply(_ info: CustomerInfo, for uid: String) {
        // Customer info for a previous user can still arrive while logIn / logOut runs.
        guard matches(uid) else { return }

        let entitlement = info.entitlements[entitlementID].flatMap {
            $0.isSandbox == Purchases.shared.isSandbox ? $0 : nil
        }
        let isActive = entitlement?.isActiveInCurrentEnvironment == true
        let state: ProMembership.State
        if let entitlement, isActive {
            state = entitlement.periodType == .trial ? .trial : .paid
        } else {
            state = entitlement == nil ? .none : .expired
        }
        ProMembership.update(state, forUserId: uid, expiration: entitlement?.expirationDate)

        let periodType: PurchaseAnalytics.PeriodType = switch entitlement?.periodType {
        case .trial: .trial
        case .intro: .intro
        default: .normal
        }
        let productId = entitlement?.productIdentifier ?? ""
        let package = pendingPackage.flatMap { $0.productIdentifier == productId ? $0 : nil }
        PurchaseAnalytics.customerInfoDidUpdate(
            isActive: isActive,
            periodType: periodType,
            purchase: Analytics.Purchase(
                productId: productId,
                packageId: package?.identifier,
                period: package.map(\.period.analyticsName),
                price: package?.price,
                currency: package?.currencyCode
            )
        )
        if isActive { pendingPackage = nil }
    }

    static func accept(_ info: CustomerInfo, for uid: String) throws -> Bool {
        guard matches(uid) else { throw RevenueCatPaywallError.accountUnavailable }
        apply(info, for: uid)
        return ProMembership.isEntitled
    }

    // MARK: Key

    private static func apiKey() -> String? {
        let key = ProcessInfo.processInfo.environment["REVENUECAT_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }
            ?? SecretsPlist.value(for: "REVENUECAT_API_KEY")
        guard let key else {
            log("REVENUECAT_API_KEY missing")
            return nil
        }
        #if !DEBUG
        guard key.hasPrefix("appl_"), key.count > 5 else { return nil }
        #endif
        return key
    }

    private static func log(_ message: @autoclosure () -> String) {
        #if DEBUG
        shizenLog("[Subscriptions] \(message())")
        #endif
    }
}

extension PaywallPackage.Period {
    /// `period` on purchase analytics events.
    var analyticsName: String {
        switch self {
        case .weekly: return "weekly"
        case .monthly: return "monthly"
        case .annual: return "annual"
        }
    }
}
