//
//  PaywallBaseViewController.swift
//  shizen
//
//  Shared plumbing for every custom paywall variant: load the offering, track an
//  impression on each appearance, hold the selected package, and run purchase /
//  restore / close. Subclasses only build UI in `render(_:)` and react in
//  `selectedPackageDidChange(animated:)`.
//

import UIKit

class PaywallBaseViewController: UIViewController {
    let provider: PaywallProviding
    let placement: String?
    private(set) var offering: PaywallOffering?
    private(set) var selectedPackage: PaywallPackage?
    /// Subclasses assign this so purchase can show its spinner.
    var ctaButton: PaywallCTAButton?

    private(set) var isOnScreen = false
    private let selectionHaptics = UISelectionFeedbackGenerator()
    private var firstAppearedAt: Date?
    /// `reason` on `paywall_dismissed`; set by whatever closes the paywall.
    private var exitReason = "system"
    /// A hard gate sets this and has no way out: it never dismisses itself, and a failed load
    /// retries in place. Runs once, only when a trial, purchase, or restore actually grants
    /// access, with the package to record (nil if none was selected).
    var onAccessGranted: ((PaywallPackage?) -> Void)?
    private var didGrantAccess = false
    private var didTrackDismiss = false
    private weak var logoutButton: UIButton?
    private var loadFailureView: UIView?
    /// A purchase or restore is running; it grants access itself, with its package and exit reason.
    private var isTransacting = false

    init(provider: PaywallProviding, placement: String? = "onboarding") {
        self.provider = provider
        self.placement = placement
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if onAccessGranted != nil, provider is RevenueCatPaywallProvider {
            let logout = UIButton(type: .system)
            logout.setTitle("Log Out", for: .normal)
            logout.addTarget(self, action: #selector(signOutTapped), for: .touchUpInside)
            logout.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(logout)
            NSLayoutConstraint.activate([
                logout.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
                logout.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
                logout.heightAnchor.constraint(equalToConstant: 44)
            ])
            logoutButton = logout
        }
        Task { await loadOffering() }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(membershipDidChange),
            name: ProMembership.didChangeNotification,
            object: nil
        )
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isOnScreen = true
        if firstAppearedAt == nil { firstAppearedAt = Date() }
        // Every appearance counts, so experiment results include returning viewers.
        if let offering { trackImpression(offering) }
        // A gate re-checks so a subscriber on a new device, or an Ask to Buy that was approved,
        // gets through without tapping Restore.
        if provider is RevenueCatPaywallProvider {
            membershipDidChange()
            Task { await SubscriptionService.refresh() }
        }
    }

    /// Access that arrived from outside this paywall (refresh, renewal, another device).
    @objc private func membershipDidChange() {
        guard isOnScreen, !isTransacting, !didGrantAccess, presentedViewController == nil,
              provider is RevenueCatPaywallProvider, ProMembership.isEntitled else { return }
        exitReason = "entitled"
        if !grantAccessIfGated(nil) { dismiss(animated: true) }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        isOnScreen = false
        if isBeingDismissed || isMovingFromParent {
            trackDismiss()
        }
    }

    private func trackDismiss() {
        guard !didTrackDismiss else { return }
        didTrackDismiss = true
        trackFunnel(.paywallDismissed, ["reason": exitReason])
    }

    /// The app backgrounded on a hard gate without access. They can still come back to it.
    func trackAbandoned() {
        guard !didGrantAccess else { return }
        trackFunnel(.paywallDismissed, ["reason": "abandoned"])
    }

    /// Hands a hard gate its access. False when there's no gate, so the caller keeps its own ending.
    private func grantAccessIfGated(_ package: PaywallPackage?) -> Bool {
        guard let onAccessGranted else { return false }
        guard !didGrantAccess else { return true }
        didGrantAccess = true
        // The gate lives inside the flow, so its own disappearance doesn't report the dismiss.
        trackDismiss()
        onAccessGranted(package)
        return true
    }

    // MARK: Subclass hooks

    /// `variant` on `paywall_viewed`; nil keeps a variant out of funnel analytics.
    var analyticsVariant: String? { nil }

    /// Extra properties a variant adds to the CTA tap and dismiss (e.g. carousel state).
    var analyticsExtraProperties: [String: Any] { [:] }

    func render(_ offering: PaywallOffering) {}

    func selectedPackageDidChange(animated: Bool) {}

    // MARK: Selection

    func select(_ package: PaywallPackage) {
        guard !isTransacting, package != selectedPackage else { return }
        selectedPackage = package
        trackFunnel(.paywallPlanSelected, Self.properties(of: package))
        selectionHaptics.selectionChanged()
        selectedPackageDidChange(animated: true)
    }

    /// Wires plan rows or tiles to selection.
    func bind(_ rows: [any PaywallPlanControl]) {
        for row in rows {
            row.addAction(UIAction { [weak self, weak row] _ in
                guard let row else { return }
                self?.select(row.package)
            }, for: .touchUpInside)
        }
    }

    // MARK: Loading

    /// Funnel events carry the variant, offering, source, and time on screen. Variants
    /// without `analyticsVariant` stay out of analytics, same as `paywall_viewed`.
    func trackFunnel(_ event: Analytics.Event, _ properties: [String: Any] = [:]) {
        guard let analyticsVariant else { return }
        var all = properties
        all["variant"] = analyticsVariant
        all["offering_id"] = offering?.identifier
        all["source"] = placement ?? "unknown"
        if let firstAppearedAt {
            all["seconds_on_screen"] = Int(Date().timeIntervalSince(firstAppearedAt).rounded())
        }
        if event == .paywallDismissed {
            all.merge(analyticsExtraProperties) { current, _ in current }
        }
        Analytics.track(event, all)
    }

    private static func properties(of package: PaywallPackage) -> [String: Any] {
        return [
            "package_id": package.identifier,
            "product_id": package.productIdentifier,
            "period": package.period.analyticsName,
            "price": NSDecimalNumber(decimal: package.price).doubleValue,
            "currency": package.currencyCode,
            "has_trial": package.hasTrial,
        ]
    }

    private func trackImpression(_ offering: PaywallOffering) {
        provider.trackImpression(offering: offering)
        if let analyticsVariant {
            Analytics.paywallViewed(variant: analyticsVariant, offeringId: offering.identifier, source: placement ?? "unknown")
        }
    }

    private func loadOffering() async {
        do {
            let offering = try await provider.fetchOffering(placement: placement)
            loadFailureView?.removeFromSuperview()
            loadFailureView = nil
            self.offering = offering
            selectedPackage = offering.defaultPackage
            render(offering)
            if let logoutButton { view.bringSubviewToFront(logoutButton) }
            selectedPackageDidChange(animated: false)
            if isOnScreen { trackImpression(offering) }
        } catch {
            showLoadFailure(error)
        }
    }

    /// Inline rather than an alert: the first load can fail before this view is in a window.
    private func showLoadFailure(_ error: Error) {
        loadFailureView?.removeFromSuperview()

        let title = UILabel()
        title.text = "Couldn't load plans"
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        title.textAlignment = .center
        title.numberOfLines = 0

        let message = UILabel()
        message.text = error.localizedDescription
        message.font = .preferredFont(forTextStyle: .subheadline)
        message.adjustsFontForContentSizeCategory = true
        message.textColor = .secondaryLabel
        message.textAlignment = .center
        message.numberOfLines = 0

        var retryConfig = UIButton.Configuration.glass()
        retryConfig.title = "Try again"
        retryConfig.baseForegroundColor = .label
        retryConfig.cornerStyle = .capsule
        let retry = UIButton(configuration: retryConfig)
        retry.addAction(UIAction { [weak self, weak retry] _ in
            guard self?.isTransacting == false else { return }
            retry?.configuration?.showsActivityIndicator = true
            retry?.isUserInteractionEnabled = false
            Task { await self?.loadOffering() }
        }, for: .touchUpInside)

        let restore = UIButton(type: .system)
        restore.setTitle("Restore Purchases", for: .normal)
        restore.addTarget(self, action: #selector(restoreTapped), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [title, message, retry, restore])
        if onAccessGranted == nil {
            let close = UIButton(type: .system)
            close.setTitle("Close", for: .normal)
            close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
            stack.addArrangedSubview(close)
        }
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        stack.setCustomSpacing(20, after: message)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),
        ])
        loadFailureView = stack
    }

    // MARK: Actions

    @objc private func signOutTapped() {
        guard !isTransacting else { return }
        do {
            try AuthService.shared.signOut()
        } catch {
            presentAlert(title: "Couldn’t log out", message: error.localizedDescription)
        }
    }

    @objc func closeTapped() {
        guard !isTransacting else { return }
        exitReason = "close"
        dismiss(animated: true)
    }

    /// Intent only. `trial_started` / `purchased` come from RevenueCat via `PurchaseAnalytics`.
    @objc func purchaseTapped() {
        guard let package = selectedPackage, !isTransacting else { return }
        trackFunnel(.paywallCTATapped, Self.properties(of: package).merging(analyticsExtraProperties) { _, new in new })
        ctaButton?.isLoading = true
        isTransacting = true
        Task {
            defer {
                ctaButton?.isLoading = false
                isTransacting = false
                if exitReason == "system" { membershipDidChange() }
            }
            do {
                let purchased = try await provider.purchase(package)
                guard purchased else {
                    trackFunnel(.purchaseCancelled, Self.properties(of: package))
                    return
                }
                exitReason = "purchased"
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                guard !grantAccessIfGated(package) else { return }
                presentAlert(
                    title: "Welcome to Pro",
                    message: provider is MockPaywallProvider ? "Mock purchase of \(package.productIdentifier) succeeded." : nil,
                    dismissAfter: true
                )
            } catch RevenueCatPaywallError.paymentPending {
                presentAlert(title: "Purchase pending", message: RevenueCatPaywallError.paymentPending.localizedDescription)
            } catch {
                var properties = Self.properties(of: package)
                properties["error_domain"] = (error as NSError).domain
                properties["error_code"] = (error as NSError).code
                trackFunnel(.purchaseFailed, properties)
                presentAlert(title: "Purchase failed", message: error.localizedDescription)
            }
        }
    }

    @objc func restoreTapped() {
        guard !isTransacting else { return }
        isTransacting = true
        ctaButton?.isLoading = true
        Task {
            defer {
                ctaButton?.isLoading = false
                isTransacting = false
            }
            do {
                let restored = try await provider.restorePurchases()
                trackFunnel(.restoreCompleted, ["result": restored ? "restored" : "nothing"])
                if restored {
                    exitReason = "restored"
                    guard !grantAccessIfGated(selectedPackage) else { return }
                }
                presentAlert(
                    title: restored ? "Purchases restored" : "Nothing to restore",
                    message: restored ? nil : "No active subscription was found for this Apple ID.",
                    dismissAfter: restored
                )
            } catch {
                trackFunnel(.restoreCompleted, ["result": "failed"])
                presentAlert(title: "Restore failed", message: error.localizedDescription)
            }
        }
    }

    private func presentAlert(title: String, message: String?, dismissAfter: Bool = false) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self, weak alert] _ in
            if dismissAfter {
                self?.dismiss(animated: true)
            } else {
                alert?.dismiss(animated: true) { self?.membershipDidChange() }
            }
        })
        present(alert, animated: true)
    }

    // MARK: Layout helpers

    let scrollView = UIScrollView()

    /// Scrolling `content` above a `footer` pinned to the bottom safe area.
    func installScrollLayout(content: UIView, footer: UIView, horizontalInset: CGFloat = 24, topInset: CGFloat = 64) {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.showsVerticalScrollIndicator = false
        content.translatesAutoresizingMaskIntoConstraints = false
        footer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        scrollView.addSubview(content)
        view.addSubview(footer)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -8),

            content.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: topInset),
            content.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -16),
            content.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: horizontalInset),
            content.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -horizontalInset),

            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: horizontalInset),
            footer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -horizontalInset),
            footer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
        ])
    }

    /// Glass close (leading) and optional Restore (trailing) buttons over everything.
    func installTopBar(tint: UIColor, showsClose: Bool = true, showsRestore: Bool = true) {
        var closeConfig = UIButton.Configuration.glass()
        closeConfig.image = UIImage(systemName: "xmark")
        closeConfig.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        closeConfig.baseForegroundColor = tint
        closeConfig.cornerStyle = .capsule
        let close = UIButton(configuration: closeConfig)
        close.accessibilityLabel = "Close"
        close.isHidden = !showsClose
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        close.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(close)
        NSLayoutConstraint.activate([
            close.widthAnchor.constraint(equalToConstant: 44),
            close.heightAnchor.constraint(equalToConstant: 44),
            close.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            close.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
        ])

        guard showsRestore else { return }
        var restoreConfig = UIButton.Configuration.glass()
        restoreConfig.title = "Restore"
        restoreConfig.baseForegroundColor = tint
        restoreConfig.cornerStyle = .capsule
        restoreConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = .systemFont(ofSize: 15, weight: .medium)
            return attributes
        }
        let restore = UIButton(configuration: restoreConfig)
        restore.addTarget(self, action: #selector(restoreTapped), for: .touchUpInside)
        restore.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(restore)
        NSLayoutConstraint.activate([
            restore.heightAnchor.constraint(equalToConstant: 44),
            restore.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            restore.centerYAnchor.constraint(equalTo: close.centerYAnchor),
        ])
    }

    func makeCTA(background: UIColor, foreground: UIColor) -> PaywallCTAButton {
        let button = PaywallCTAButton(background: background, foreground: foreground)
        button.addTarget(self, action: #selector(purchaseTapped), for: .touchUpInside)
        ctaButton = button
        return button
    }

    func makeFinePrintLabel(color: UIColor) -> UILabel {
        let label = UILabel()
        label.font = .systemFont(ofSize: 12)
        label.textColor = color
        label.textAlignment = .center
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        return label
    }

    /// "Terms · Restore · Privacy" row.
    func makeLegalLinks(color: UIColor, includesRestore: Bool = false, underlined: Bool = false) -> UIStackView {
        var titles = ["Terms"]
        if includesRestore { titles.append("Restore Purchase") }
        titles.append("Privacy")

        let stack = UIStackView()
        stack.alignment = .center
        stack.spacing = 18
        for title in titles {
            var config = UIButton.Configuration.plain()
            config.contentInsets = .zero
            var attributes = AttributeContainer()
            attributes.font = UIFont.systemFont(ofSize: 12)
            if underlined { attributes.underlineStyle = .single }
            config.attributedTitle = AttributedString(title, attributes: attributes)
            config.baseForegroundColor = color
            let button = UIButton(configuration: config)
            switch title {
            case "Terms":
                button.addAction(UIAction { _ in UIApplication.shared.open(LegalLinks.terms) }, for: .touchUpInside)
            case "Privacy":
                button.addAction(UIAction { _ in UIApplication.shared.open(LegalLinks.privacy) }, for: .touchUpInside)
            default:
                button.addTarget(self, action: #selector(restoreTapped), for: .touchUpInside)
            }
            stack.addArrangedSubview(button)
        }
        return stack
    }
}
