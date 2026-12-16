//
//  WhatsNewFlowPresenter.swift
//  shizen
//
//  Presents What's New, then the review invite, as a page sheet after the user
//  is in the main app. Preview is compiled out of Release.
//

import UIKit

enum WhatsNewFlowPresenter {
    static let presentationIdentifier = "shizen.whatsNew"

    private static var didOfferThisLaunch = false

    /// Production path: once per launch, after auth / onboarding / paywall.
    static func presentIfNeeded(from presenter: UIViewController) {
        guard !didOfferThisLaunch else { return }
        guard presenter.presentedViewController == nil else { return }

        let changelog = WhatsNewChangelog.load()
        let current = AppVersion.current
        guard WhatsNewStore.shouldPresentWhatsNew(changelog: changelog, current: current) else {
            didOfferThisLaunch = true
            return
        }
        guard let current, let release = changelog.release(for: current) else {
            didOfferThisLaunch = true
            return
        }

        didOfferThisLaunch = true
        present(
            from: presenter,
            release: release,
            version: current,
            quotes: changelog.reviewQuotes,
            isPreview: false
        )
    }

    /// The current version's release, when it has items this build may show.
    /// Settings shows its What's New row only when this is non-nil.
    static func currentRelease() -> (release: WhatsNewChangelog.Release, version: AppVersion)? {
        guard let current = AppVersion.current,
              let release = WhatsNewChangelog.load().release(for: current),
              release.hasPresentableItems else { return nil }
        return (release, current)
    }

    /// Settings → General → What's New. Records last-seen so launch won't show it again,
    /// and skips the review invite: the user came looking for the changelog.
    static func presentFromSettings(from presenter: UIViewController) {
        guard let (release, version) = currentRelease() else { return }
        let sheet = WhatsNewSheetController(
            release: release,
            version: version,
            quotes: [],
            isPreview: false,
            offersReview: false
        )
        presenter.present(sheet, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    #if DEBUG
    /// Settings → Debug → Playground. Does not record last-seen or review cooldown.
    static func presentPreview(from presenter: UIViewController) {
        let changelog = WhatsNewChangelog.load()
        let current = AppVersion.current ?? AppVersion("1.0")!
        let release = changelog.release(for: current)
            ?? changelog.releases.first
            ?? WhatsNewChangelog.Release(
                version: current.featureKey,
                items: [
                    WhatsNewChangelog.Item(
                        symbol: "sparkles",
                        title: "PLACEHOLDER: First highlight",
                        body: "PLACEHOLDER: Add a 1.0 entry in whats_new.json to preview real copy.",
                        placeholder: true
                    ),
                ]
            )
        present(
            from: presenter,
            release: release,
            version: current,
            quotes: changelog.reviewQuotes.isEmpty ? previewSampleQuotes : changelog.reviewQuotes,
            isPreview: true
        )
    }

    /// Made-up quotes so the Playground preview shows the quotes row layout.
    /// DEBUG only — never move these into whats_new.json or ship them.
    private static let previewSampleQuotes: [WhatsNewChangelog.ReviewQuote] = [
        WhatsNewChangelog.ReviewQuote(
            title: "Finally understanding real conversations",
            body: "The clips are short enough to replay a dozen times, and the word taps mean I never lose momentum looking things up.",
            author: "Sample reviewer",
            source: "Preview",
            rating: 5
        ),
        WhatsNewChangelog.ReviewQuote(
            title: "My daily commute habit",
            body: "Ten minutes of dialogues on the train and I'm catching phrases in anime I used to miss completely.",
            author: "Sample reviewer",
            source: "Preview",
            rating: 5
        ),
        WhatsNewChangelog.ReviewQuote(
            title: nil,
            body: "Listening first before reading made everything click. Love the karaoke-style highlighting.",
            author: "Sample reviewer",
            source: "Preview",
            rating: 4
        ),
    ]
    #endif

    private static func present(
        from presenter: UIViewController,
        release: WhatsNewChangelog.Release,
        version: AppVersion,
        quotes: [WhatsNewChangelog.ReviewQuote],
        isPreview: Bool
    ) {
        let sheet = WhatsNewSheetController(
            release: release,
            version: version,
            quotes: quotes,
            isPreview: isPreview
        )
        presenter.present(sheet, animated: !UIAccessibility.isReduceMotionEnabled)
    }
}

final class WhatsNewSheetController: UINavigationController, UIAdaptivePresentationControllerDelegate {
    private let version: AppVersion
    private let quotes: [WhatsNewChangelog.ReviewQuote]
    private let isPreview: Bool
    private let offersReview: Bool
    private var didFinishWhatsNew = false

    init(
        release: WhatsNewChangelog.Release,
        version: AppVersion,
        quotes: [WhatsNewChangelog.ReviewQuote],
        isPreview: Bool,
        offersReview: Bool = true
    ) {
        self.version = version
        self.quotes = quotes
        self.isPreview = isPreview
        self.offersReview = offersReview
        super.init(nibName: nil, bundle: nil)

        restorationIdentifier = WhatsNewFlowPresenter.presentationIdentifier
        modalPresentationStyle = .pageSheet
        // Stay on What's New until Continue or X; both move to the review invite.
        // Opened from Settings there's no invite, so a swipe down may dismiss it.
        isModalInPresentation = offersReview
        if let sheet = sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
            sheet.prefersEdgeAttachedInCompactHeight = true
            sheet.applySolidNonLargeBackground(ExperimentPalette.pageBackground)
        }

        let whatsNew = WhatsNewViewController(release: release, version: version)
        whatsNew.onContinue = { [weak self] in self?.finishWhatsNew(showReview: true) }
        whatsNew.onClose = { [weak self] in self?.finishWhatsNew(showReview: true) }
        setViewControllers([whatsNew], animated: false)
        setNavigationBarHidden(false, animated: false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ExperimentPalette.pageBackground
        presentationController?.delegate = self
        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        navigationBar.standardAppearance = appearance
        navigationBar.scrollEdgeAppearance = appearance
        navigationBar.compactAppearance = appearance
        navigationBar.tintColor = .label
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        finishWhatsNew(showReview: false)
    }

    private func finishWhatsNew(showReview: Bool) {
        if !didFinishWhatsNew {
            didFinishWhatsNew = true
            if !isPreview {
                WhatsNewStore.recordLastSeen(version)
            }
        }

        guard showReview else { return }
        let skipReview = !offersReview || (!isPreview && WhatsNewStore.hasLeftReview)
        if skipReview {
            dismiss(animated: !UIAccessibility.isReduceMotionEnabled)
            return
        }
        showReviewInvite()
    }

    private func showReviewInvite() {
        if viewControllers.last is ReviewInviteViewController { return }
        isModalInPresentation = false
        let review = ReviewInviteViewController(quotes: quotes, isPreview: isPreview)
        review.onClose = { [weak self] in
            self?.dismiss(animated: !UIAccessibility.isReduceMotionEnabled)
        }
        let animated = !UIAccessibility.isReduceMotionEnabled
        setViewControllers([review], animated: animated)
    }
}
