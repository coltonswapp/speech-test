//
//  ImmersionPaywallStep.swift
//  shizen
//
//  The onboarding gate's paywall step, shared by the immersion flows. Reaching it marks this
//  uid's lesson steps done, so a relaunch before paying shows just the paywall
//  (`ImmersionOnboardingHostController.Mode.paywallOnly`).
//

import UIKit

/// The compact plain glass paywall ("Bold hero · glass compact · plain") as an onboarding step. The only way past it is access: a trial,
/// purchase, or restore writes the entitlement, then finishes setup into the app.
final class ImmersionPaywallStepViewController: OnboardingViewController {

    override var hidesOnboardingBackButton: Bool { true }
    override var locksOnboardingBack: Bool { true }
    override var hidesOnboardingProgress: Bool { true }

    /// Access moves on to the next step instead of finishing setup (the welcome screen comes
    /// after it in the full flow; the paywall-only gate finishes straight into the app).
    var continuesToNextStep = false
    var personalizedSubtitle: (() -> String?)?

    /// Built on first use, once the coordinator is set: previews never charge, so they keep the mock.
    private lazy var paywall = PaywallBoldHeroGlassViewController(
        provider: coordinator?.isPreviewMode == true ? MockPaywallProvider() : PaywallProviders.live(),
        headline: .compact,
        showsColorBlobs: false,
        showsClose: false
    )

    override func setupContent() {
        paywall.subtitleOverride = personalizedSubtitle?()
        paywall.onAccessGranted = { [weak self] package in
            guard let coordinator = self?.coordinator else { return }
            if !coordinator.isPreviewMode {
                ProMembership.recordAccess(for: package)
            }
            if self?.continuesToNextStep == true {
                coordinator.next()
            } else {
                coordinator.finishSetup()
            }
        }
        addChild(paywall)
        paywall.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(paywall.view)
        NSLayoutConstraint.activate([
            paywall.view.topAnchor.constraint(equalTo: view.topAnchor),
            paywall.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            paywall.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            paywall.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        paywall.didMove(toParent: self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if coordinator?.isPreviewMode == false {
            OnboardingStore.markLessonStepsFinishedForCurrentUser()
        }
    }

    func trackAbandoned() {
        paywall.trackAbandoned()
    }
}
