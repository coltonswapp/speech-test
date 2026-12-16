//
//  ProMembershipViewController.swift
//  shizen
//
//  Settings → Shizen Pro for someone with an active plan. Borrows the onboarding paywall's look
//  (Bold hero · glass compact · plain): the faint grid, the rolling accent headline, and the
//  feature carousel, now as what they have rather than what they'd get. The plan's status sits
//  above the pinned footer: Manage Subscription, then Terms · Restore Purchase · Privacy.
//  Without a plan, Settings shows the paywall instead (`SettingsViewController`).
//

import UIKit

final class ProMembershipViewController: UIViewController {
    private static let accents = ["going Pro", "learning with us", "supporting Shizen"]

    private let accentRotator: PaywallRotatingTokenView
    private let planTitle = UILabel()
    private let planDetail = UILabel()
    /// Same glass as the feature carousel's cards.
    private let planCard = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private let manageButton: PaywallCTAButton
    private var isRestoring = false

    init() {
        let font = UIFont.systemFont(ofSize: 34, weight: .heavy)
        // The paywall's carousel tints, starting on blue like its compact headline.
        let tints = PaywallCopy.features.map(\.tint)
        let start = tints.firstIndex(of: .systemBlue) ?? 0
        accentRotator = PaywallRotatingTokenView(
            words: Self.accents,
            colors: Array(tints[start...] + tints[..<start]),
            font: font
        )
        manageButton = PaywallCTAButton(background: Colors.ctaYellow, foreground: Colors.ctaDarkYellow)
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        installGrid()
        installLayout()
        installCloseButton()
        showPlaceholderPlan()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(membershipDidChange),
            name: ProMembership.didChangeNotification,
            object: nil
        )
        Task { await loadPlan() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        accentRotator.startRotating()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        accentRotator.stopRotating()
    }

    // MARK: - Layout

    private func installGrid() {
        let grid = PaywallGridView()
        grid.lineColor = paywallDynamicColor(
            light: UIColor.black.withAlphaComponent(0.06),
            dark: UIColor.white.withAlphaComponent(0.11)
        )
        grid.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: view.topAnchor),
            grid.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            grid.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func installLayout() {
        let title = UILabel()
        title.numberOfLines = 0
        title.font = .systemFont(ofSize: 34, weight: .heavy)
        title.textColor = .label
        title.text = "Thank you for"
        title.accessibilityLabel = "Thank you for \(Self.accents[0])"
        title.accessibilityTraits = .header

        let headline = UIStackView(arrangedSubviews: [title, accentRotator])
        headline.axis = .vertical
        headline.spacing = 2

        let subhead = UILabel()
        subhead.text = "Every lesson, every clip, and every feature in Shizen is yours."
        subhead.font = .systemFont(ofSize: 17, weight: .semibold)
        subhead.textColor = .label
        subhead.numberOfLines = 0

        let content = UIStackView(arrangedSubviews: [headline, subhead, makePlanCard(), PaywallFeatureCarouselView()])
        content.axis = .vertical
        content.spacing = 14
        content.setCustomSpacing(20, after: subhead)
        content.setCustomSpacing(24, after: content.arrangedSubviews[2])

        manageButton.configuration?.title = "Manage Subscription"
        manageButton.addTarget(self, action: #selector(manageTapped), for: .touchUpInside)

        let links = UIStackView(arrangedSubviews: [makeLegalLinks()])
        links.axis = .vertical
        links.alignment = .center

        let footer = UIStackView(arrangedSubviews: [manageButton, links])
        footer.axis = .vertical
        footer.spacing = 12

        // Same frame as the paywall's `installScrollLayout`: scrolling content above a pinned footer.
        let scrollView = UIScrollView()
        scrollView.alwaysBounceVertical = true
        scrollView.showsVerticalScrollIndicator = false
        for subview in [scrollView, content, footer] {
            subview.translatesAutoresizingMaskIntoConstraints = false
        }
        view.addSubview(scrollView)
        scrollView.addSubview(content)
        view.addSubview(footer)
        let inset: CGFloat = 20
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -8),

            content.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 64),
            content.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -16),
            content.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: inset),
            content.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -inset),

            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: inset),
            footer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -inset),
            footer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
        ])
    }

    /// Glass card: crown, "Shizen Pro · Yearly", and when it renews or ends.
    private func makePlanCard() -> UIView {
        let crown = UIImageView(image: UIImage(systemName: "crown.fill"))
        crown.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        crown.tintColor = Colors.ctaDarkYellow
        crown.contentMode = .center
        let badge = UIView()
        badge.backgroundColor = Colors.ctaYellow
        badge.layer.cornerRadius = 12
        badge.layer.cornerCurve = .continuous
        crown.translatesAutoresizingMaskIntoConstraints = false
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(crown)
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 44),
            badge.heightAnchor.constraint(equalToConstant: 44),
            crown.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            crown.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
        ])

        planTitle.font = .systemFont(ofSize: 17, weight: .semibold)
        planTitle.textColor = .label
        planTitle.adjustsFontForContentSizeCategory = true
        planTitle.numberOfLines = 0
        planDetail.font = .systemFont(ofSize: 14)
        planDetail.textColor = .secondaryLabel
        planDetail.adjustsFontForContentSizeCategory = true
        planDetail.numberOfLines = 0

        let text = UIStackView(arrangedSubviews: [planTitle, planDetail])
        text.axis = .vertical
        text.spacing = 2

        let row = UIStackView(arrangedSubviews: [badge, text])
        row.alignment = .center
        row.spacing = 14
        row.translatesAutoresizingMaskIntoConstraints = false

        let card = planCard
        card.cornerConfiguration = .corners(radius: .fixed(22))
        card.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 16),
            row.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -16),
            row.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -16),
        ])
        card.isAccessibilityElement = true
        card.accessibilityTraits = .staticText
        return card
    }

    private func installCloseButton() {
        var config = UIButton.Configuration.glass()
        config.image = UIImage(systemName: "xmark")
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        config.baseForegroundColor = .label
        config.cornerStyle = .capsule
        let close = UIButton(configuration: config)
        close.accessibilityLabel = "Close"
        close.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        close.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(close)
        NSLayoutConstraint.activate([
            close.widthAnchor.constraint(equalToConstant: 44),
            close.heightAnchor.constraint(equalToConstant: 44),
            close.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            close.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
        ])
    }

    /// The paywall's "Terms · Restore Purchase · Privacy" row.
    private func makeLegalLinks() -> UIStackView {
        let stack = UIStackView()
        stack.alignment = .center
        stack.spacing = 18
        let links: [(String, UIAction)] = [
            ("Terms", UIAction { _ in UIApplication.shared.open(LegalLinks.terms) }),
            ("Restore Purchase", UIAction { [weak self] _ in self?.restoreTapped() }),
            ("Privacy", UIAction { _ in UIApplication.shared.open(LegalLinks.privacy) }),
        ]
        for (title, action) in links {
            var config = UIButton.Configuration.plain()
            config.contentInsets = .zero
            var attributes = AttributeContainer()
            attributes.font = UIFont.systemFont(ofSize: 12)
            config.attributedTitle = AttributedString(title, attributes: attributes)
            config.baseForegroundColor = .secondaryLabel
            stack.addArrangedSubview(UIButton(configuration: config, primaryAction: action))
        }
        return stack
    }

    // MARK: - Plan

    private func showPlaceholderPlan() {
        planTitle.text = "Shizen Pro"
        planDetail.text = ProMembership.state == .trial ? "Free trial · Active" : "Active"
        updatePlanAccessibility()
    }

    @objc private func membershipDidChange() {
        Task { await loadPlan() }
    }

    private func loadPlan() async {
        guard let plan = await SubscriptionService.planSummary(), ProMembership.isEntitled else {
            if !ProMembership.isEntitled {
                planTitle.text = "Shizen Pro"
                planDetail.text = "No active subscription"
                updatePlanAccessibility()
            }
            return
        }
        let periodName: String? = switch plan.period {
        case .yearly: "Yearly"
        case .monthly: "Monthly"
        case nil: nil
        }
        planTitle.text = ["Shizen Pro", periodName].compactMap { $0 }.joined(separator: " · ")

        guard let expiration = plan.expirationDate else {
            planDetail.text = "Active"
            updatePlanAccessibility()
            return
        }
        let date = expiration.formatted(date: .long, time: .omitted)
        planDetail.text = switch (plan.isTrial, plan.willRenew) {
        case (true, true): "Free trial · Your plan starts \(date)"
        case (true, false): "Free trial · Ends \(date)"
        case (false, true): "Renews \(date)"
        case (false, false): "Ends \(date) · Won’t renew"
        }
        updatePlanAccessibility()
    }

    private func updatePlanAccessibility() {
        planCard.accessibilityLabel = [planTitle.text, planDetail.text]
            .compactMap { $0 }
            .joined(separator: ", ")
    }

    // MARK: - Actions

    @objc private func manageTapped() {
        guard !isRestoring, !manageButton.isLoading else { return }
        manageButton.isLoading = true
        Task {
            defer { manageButton.isLoading = false }
            do {
                try await SubscriptionService.showManageSubscriptions()
                await loadPlan()
            } catch {
                presentAlert(title: "Couldn't open subscriptions", message: error.localizedDescription)
            }
        }
    }

    private func restoreTapped() {
        guard !isRestoring, !manageButton.isLoading else { return }
        isRestoring = true
        manageButton.isLoading = true
        Task {
            defer {
                isRestoring = false
                manageButton.isLoading = false
            }
            do {
                let restored = try await PaywallProviders.live().restorePurchases()
                Analytics.track(.restoreCompleted, ["result": restored ? "restored" : "nothing", "source": "settings"])
                presentAlert(
                    title: restored ? "Purchases restored" : "Nothing to restore",
                    message: restored ? nil : "No active subscription was found for this Apple ID."
                )
            } catch {
                Analytics.track(.restoreCompleted, ["result": "failed", "source": "settings"])
                presentAlert(title: "Restore failed", message: error.localizedDescription)
            }
        }
    }

    private func presentAlert(title: String, message: String?) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}
