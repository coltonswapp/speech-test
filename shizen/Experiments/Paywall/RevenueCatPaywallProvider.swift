//
//  RevenueCatPaywallProvider.swift
//  shizen
//
//  The live `PaywallProviding`: RevenueCat offerings mapped to `PaywallOffering`, and purchase /
//  restore through the SDK. A purchase reports success only when `shizen_pro` is active, and its
//  customer info is applied before returning, so a gate's `onAccessGranted` already sees access.
//

import Foundation
import RevenueCat

enum PaywallProviders {
    /// RevenueCat when it's configured, otherwise the mock (no API key, or a Test Store key in Release).
    static func live() -> PaywallProviding {
        SubscriptionService.isConfigured ? RevenueCatPaywallProvider() : MockPaywallProvider()
    }
}

enum RevenueCatPaywallError: LocalizedError {
    case noOffering
    case packageUnavailable
    case paymentPending
    case entitlementMissing

    var errorDescription: String? {
        switch self {
        case .noOffering:
            return "No plans are available right now. Please try again later."
        case .packageUnavailable:
            return "That plan isn't available anymore. Please choose another."
        case .paymentPending:
            return "Your purchase is waiting for approval. Pro unlocks as soon as it goes through."
        case .entitlementMissing:
            return "The purchase went through, but Pro didn't unlock. Tap Restore to try again."
        }
    }
}

final class RevenueCatPaywallProvider: PaywallProviding {
    /// RevenueCat packages behind the last fetched offering, by package identifier.
    private var packages: [String: Package] = [:]
    private var rcOffering: Offering?

    func fetchOffering(placement: String?) async throws -> PaywallOffering {
        let offerings = try await Purchases.shared.offerings()
        guard let offering = placement.flatMap({ offerings.currentOffering(forPlacement: $0) }) ?? offerings.current else {
            throw RevenueCatPaywallError.noOffering
        }

        let eligibility = await Purchases.shared.checkTrialOrIntroDiscountEligibility(packages: offering.availablePackages)
        let mapped: [(Package, PaywallPackage)] = offering.availablePackages.compactMap { package in
            guard let period = Self.period(of: package) else { return nil }
            let product = package.storeProduct
            // Unknown eligibility still shows the trial; Apple's purchase sheet states the real terms.
            let isEligible = eligibility[package]?.status != .ineligible
            let trialDays = isEligible ? Self.freeTrialDays(product.introductoryDiscount) : nil
            return (package, PaywallPackage(
                identifier: package.identifier,
                productIdentifier: product.productIdentifier,
                period: period,
                price: product.price,
                currencyCode: product.currencyCode ?? Locale.current.currency?.identifier ?? "USD",
                trialDays: trialDays
            ))
        }
        guard !mapped.isEmpty else { throw RevenueCatPaywallError.noOffering }

        rcOffering = offering
        packages = Dictionary(mapped.map { ($0.0.identifier, $0.0) }, uniquingKeysWith: { first, _ in first })
        return PaywallOffering(
            identifier: offering.identifier,
            packages: mapped.map(\.1),
            metadata: offering.metadata.compactMapValues { $0 as? String }
        )
    }

    func trackImpression(offering: PaywallOffering) {
        // Passing the offering keeps the placement and targeting it came from.
        guard let rcOffering, rcOffering.identifier == offering.identifier else { return }
        Purchases.shared.trackCustomPaywallImpression(CustomPaywallImpressionParams(offering: rcOffering))
    }

    func purchase(_ package: PaywallPackage) async throws -> Bool {
        guard let rcPackage = packages[package.identifier] else {
            throw RevenueCatPaywallError.packageUnavailable
        }
        SubscriptionService.willPurchase(package)
        do {
            let result = try await Purchases.shared.purchase(package: rcPackage)
            guard !result.userCancelled else { return false }
            SubscriptionService.apply(result.customerInfo)
            guard result.customerInfo.entitlements[SubscriptionService.entitlementID]?.isActive == true else {
                // The product isn't attached to `shizen_pro` in the RevenueCat dashboard.
                throw RevenueCatPaywallError.entitlementMissing
            }
            return true
        } catch ErrorCode.purchaseCancelledError {
            return false
        } catch ErrorCode.paymentPendingError {
            throw RevenueCatPaywallError.paymentPending
        }
    }

    func restorePurchases() async throws -> Bool {
        let info = try await Purchases.shared.restorePurchases()
        SubscriptionService.apply(info)
        return info.entitlements[SubscriptionService.entitlementID]?.isActive == true
    }

    // MARK: Mapping

    private static func period(of package: Package) -> PaywallPackage.Period? {
        switch package.packageType {
        case .annual: return .annual
        case .monthly: return .monthly
        case .weekly: return .weekly
        default: break
        }
        // Custom package identifiers fall back to the product's own period.
        guard let period = package.storeProduct.subscriptionPeriod, period.value == 1 else { return nil }
        switch period.unit {
        case .year: return .annual
        case .month: return .monthly
        case .week: return .weekly
        case .day: return nil
        @unknown default: return nil
        }
    }

    private static func freeTrialDays(_ discount: StoreProductDiscount?) -> Int? {
        guard let discount, discount.paymentMode == .freeTrial else { return nil }
        let period = discount.subscriptionPeriod
        let daysPerUnit = switch period.unit {
        case .day: 1
        case .week: 7
        case .month: 30
        case .year: 365
        @unknown default: 1
        }
        return period.value * daysPerUnit
    }
}
