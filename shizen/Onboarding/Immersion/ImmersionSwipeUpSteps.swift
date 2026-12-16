//
//  ImmersionSwipeUpSteps.swift
//  shizen
//
//  Playground variant of the immersion flow: each method is one step with two vertical
//  pages, using the same scroll handoff as lessons and the clip feed
//  (`NestedVerticalScrollHandoffCoordinator`):
//
//    Top    what this method gives you, with the back button and progress bar showing
//    Demo   one lesson scene or one clip at full height; the chrome fades out on the way in
//
//  The top page leads with a preview of the real scene or clip (so it's clear at a glance which
//  method this is), then the three benefits with Hana right under them. When the demo plays
//  through, the ↑ beside its play button grows into a glowing "Back to the top" bar at the
//  bottom (where the eyes end up), and back up top Hana wraps up before the CTA.
//  One scene and one clip per level, no sideways swiping. Scrolling down to the demo is the
//  clip feed's own gesture, so the step teaches it while it explains.
//
//  Hana's Japanese lines need native-speaker review before they ship, like all content.
//

import InteractionKit
import NNKit
import UIKit

enum ImmersionVerticalOnboarding {

    /// The production gate's full flow (`ImmersionOnboardingHostController(gate: .fullFlow)`).
    static func makeSteps(session: ImmersionSession) -> [OnboardingViewController] {
        let paywall = makePaywallStep(session: session, continuesToWelcome: true)
        // Step ids are the analytics `step_name`s; the method steps keep the immersion flow's.
        let steps: [OnboardingViewController] = [
            ImmersionGoalIntroStepViewController(session: session).withStepId("intro"),
            ImmersionWhyStepViewController(session: session).withStepId("why"),
            ImmersionSwipeUpLessonStepViewController(session: session).withStepId("lessons"),
            ImmersionSwipeUpClipStepViewController(session: session).withStepId("clips"),
            // The route, then the daily minutes (`ImmersionJourneySteps.swift`).
            ImmersionPathStepViewController(session: session).withStepId("plan"),
            ImmersionPaceStepViewController(session: session).withStepId("pace"),
            // The promise and the daily reminder share a screen here (`ImmersionCommitReminderStepViewController`).
            ImmersionCommitReminderStepViewController(session: session).withStepId("commit"),
            ImmersionOutlookStepViewController(session: session).withStepId("outlook"),
            NaturalTeamNoteHanaStepViewController(session: session).withStepId(NaturalOnboardingFlow.teamNoteStepId),
            paywall,
            ImmersionWelcomeStepViewController(session: session).withStepId("welcome"),
        ]
        steps.forEach { $0.showsGridUnderlay = true }
        return steps
    }

    /// The paywall step. In the full flow it moves on to the welcome; alone (the paywall-only
    /// gate, after a relaunch) it finishes straight into the app. Its subtitle uses the reason
    /// asked in the intro chat, when there is one this session, and what their pace adds up to
    /// (the outlook step's week 8 line).
    static func makePaywallStep(session: ImmersionSession, continuesToWelcome: Bool) -> OnboardingViewController {
        let paywall = ImmersionPaywallStepViewController()
        paywall.continuesToNextStep = continuesToWelcome
        paywall.personalizedSubtitle = {
            guard let goal = session.listeningGoal else { return nil }
            let outlook = ImmersionOutlook(minutesPerDay: session.minutesPerDay)
            return "You want to \(goal.wish). At \(session.minutesPerDay) min a day, that's \(outlook.weekEightListens) by week 8."
        }
        paywall.showsGridUnderlay = true
        return paywall.withStepId("paywall")
    }
}

// MARK: - Base

/// One method as two vertical pages (top, demo). Subclasses supply the copy and load the
/// demo, then hand it over with `installDemo`.
class ImmersionSwipeUpStepViewController: ImmersionStepViewController {

    struct Benefit {
        let symbol: String
        let title: String
        let detail: String
    }

    enum Page: Int {
        case top, demo
    }

    // Pager feel: the clip feed's, with a lower commit point so a first-timer's
    // deliberate drag is enough.
    private static let pageCommitThreshold: CGFloat = 0.35
    private static let pageVelocityThreshold: CGFloat = 1.15
    private static let pageTransitionResistance: CGFloat = 1
    /// Room above the demo for the hint, where the progress bar was.
    private static let demoTopBand: CGFloat = 56

    // MARK: Subclass content

    var topTitle: String { "" }
    var topSubtitle: String { "" }
    /// A small label over the title saying where this method sits ("METHOD 1 OF 2"); nil for none.
    var topEyebrow: String? { nil }
    var benefits: [Benefit] { [] }
    /// The benefit tiles' color: the one the plan card uses for this method.
    var benefitTint: UIColor { .label }
    /// The preview's badge over the scene or clip image ("STORY LESSON").
    var previewBadge: (symbol: String, title: String) { ("sparkles", "") }
    /// A play button over the preview image, for video.
    var previewShowsPlayBadge: Bool { false }
    var topHanaLine: String { "" }
    /// Says where the demo is: below. "Scroll down", not "swipe down", which reads as the
    /// finger moving down (pull to refresh) and does nothing here.
    var scrollDownTitle: String { "Scroll down" }
    /// Hana on the top page after the demo. The full-width CTA comes in with her last line.
    var wrapUpHanaLines: [String] { [] }
    /// The full-width CTA's title once the demo's been seen.
    var continueTitle: String { "Continue" }
    var tapHint: String { "**Tap any word** to see what it means" }
    /// The bottom back-up bar's title, once the demo has played through.
    var backUpTitle: String { "Back to the top" }
    /// Room the demo's content keeps clear at the bottom, above the home indicator: for the ↑
    /// when it sits on the page itself (no play bar to sit beside).
    var demoBottomReserve: CGFloat { 0 }

    /// Where the way back up sits, at the bottom where the eyes end up: added to the demo's own
    /// bar, beside its play button. `compact` sizes the ↑ while the demo plays; `expanded` grows
    /// it into the "Back to the top" bar when it ends, over `yielding` (which fade out). Nil puts
    /// it in the page's bottom-right corner, stretching across the bottom.
    struct BackUpPlacement {
        let compact: [NSLayoutConstraint]
        let expanded: [NSLayoutConstraint]
        var yielding: [UIView] = []
    }

    func backUpPlacement(for control: UIView) -> BackUpPlacement? { nil }
    var loadFailureText: String { "Couldn't load this right now. It'll be waiting for you in the app." }

    /// Start loading the demo, then call `installDemo` (or `demoFailedToLoad`).
    func loadDemo() {}
    func playDemo() {}
    func pauseDemo() {}
    /// The demo runs edge to edge: content should start `top` below the screen's top (under the
    /// hint) and clear `bottom` (the home indicator). The step's own insets, so they hold steady
    /// while the page moves (a page's own safe area changes as it scrolls).
    func applyDemoInsets(top: CGFloat, bottom: CGFloat) {}
    /// Where the pager is between the pages: 0 on top, 1 on the demo.
    func demoTransitionProgressDidChange(_ progress: CGFloat) {}

    // MARK: State

    private(set) var currentPage = Page.top
    private var pages: Pages?
    private var handoff: NestedVerticalScrollHandoffCoordinator?
    private var demoChild: UIViewController?
    private(set) var isDemoLoaded = false
    private var hasVisitedDemo = false
    private var hasWrappedUp = false
    private var isCTAShown = false
    private var backUpControl: DemoBackUpControl?

    private var isOnScreen: Bool { view.window != nil && presentedViewController == nil }

    override var progressBeatCount: Int { 2 }
    override var onboardingChromeFade: CGFloat { currentPage == .top ? 1 : 0 }
    /// On the demo, the ↑ at the bottom, the top band, or a pull down is the way back; the edge swipe would
    /// leave the step.
    override var locksOnboardingBack: Bool { currentPage != .top }

    // MARK: Lifecycle

    /// The pages fill the screen: the stage runs edge to edge, under the full-width CTA
    /// (hidden until the wrap-up).
    override func viewDidLoad() {
        super.viewDidLoad()
        let stagePins = view.constraints.filter { constraint in
            constraint.firstItem === stage && (constraint.firstAttribute == .top || constraint.firstAttribute == .bottom)
        }
        NSLayoutConstraint.deactivate(stagePins)
        NSLayoutConstraint.activate([
            stage.topAnchor.constraint(equalTo: view.topAnchor),
            stage.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        view.accessibilityCustomActions = (view.accessibilityCustomActions ?? []) + [
            UIAccessibilityCustomAction(name: "Show the example") { [weak self] _ in
                guard let self, self.currentPage == .top else { return false }
                self.snap(to: .demo)
                return true
            },
            UIAccessibilityCustomAction(name: "Back to the top") { [weak self] _ in
                guard let self, self.currentPage == .demo else { return false }
                self.snap(to: .top)
                return true
            },
        ]
    }

    override func buildStage() {
        tearDownDemo()
        handoff?.detachFromInnerScrollViews()
        handoff = nil
        currentPage = .top
        isDemoLoaded = false
        hasVisitedDemo = false
        hasWrappedUp = false
        isCTAShown = false
        backUpControl?.removeFromSuperview()
        backUpControl = nil

        let pages = Pages(
            eyebrow: topEyebrow,
            title: topTitle,
            subtitle: topSubtitle,
            benefits: benefits,
            tint: benefitTint,
            previewBadge: previewBadge,
            previewShowsPlayBadge: previewShowsPlayBadge,
            scrollDownTitle: scrollDownTitle
        )
        stage.addSubview(pages.pager)
        NSLayoutConstraint.activate([
            pages.pager.topAnchor.constraint(equalTo: stage.topAnchor),
            pages.pager.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            pages.pager.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            pages.pager.bottomAnchor.constraint(equalTo: stage.bottomAnchor),
        ])
        pages.scrollDownButton.addAction(UIAction { [weak self] _ in self?.snap(to: .demo) }, for: .touchUpInside)
        // Like tapping the status bar: anywhere in the demo's top band goes back up, any time.
        pages.onTopBandTap = { [weak self] in self?.snap(to: .top) }
        pages.preview.onTap = { [weak self] in self?.snap(to: .demo) }
        pages.topRevealViews.forEach { $0.alpha = 0 }
        self.pages = pages

        let handoff = NestedVerticalScrollHandoffCoordinator(
            outerScrollView: pages.pager,
            innerScrollViews: [pages.topScrollView, pages.demoPlaceholderScrollView],
            pageCommitThreshold: Self.pageCommitThreshold,
            velocityThreshold: Self.pageVelocityThreshold,
            pageTransitionResistance: Self.pageTransitionResistance
        )
        handoff.onPageChanged = { [weak self] index in
            guard let page = Page(rawValue: index) else { return }
            self?.pageDidChange(to: page)
        }
        handoff.onPageTransitionProgressChanged = { [weak self] progress in
            self?.applyTransitionProgress(progress)
        }
        self.handoff = handoff

        pages.spinner.startAnimating()
        loadDemo()
    }

    override func play() {
        guard let pages else { return }
        slideIn(pages.topRevealViews, initialDelay: 0.1)
        timeline.after(0.9) { [weak self] in
            guard let self, let pages = self.pages else { return }
            pages.guide.say(self.topHanaLine)
        }
        // After the button's slide-in has landed.
        timeline.after(1.3) { [weak self] in self?.pages?.startScrollDownBob() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Back from a later step: the coordinator showed the chrome; match the page.
        coordinator?.setChromeFade(onboardingChromeFade, from: self)
        updateBackGestures()
        if currentPage == .demo, isDemoLoaded { playDemo() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pauseDemo()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        pages?.applySafeArea(view.safeAreaInsets, demoTopBand: Self.demoTopBand)
        if isDemoLoaded { applyCurrentDemoInsets() }
    }

    private func applyCurrentDemoInsets() {
        let insets = view.safeAreaInsets
        applyDemoInsets(top: insets.top + Self.demoTopBand, bottom: insets.bottom + demoBottomReserve)
    }

    /// Taps and drags in the pages (and on a definition) are theirs, never tap-to-skip.
    override func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let pager = pages?.pager, let touched = touch.view, touched.isDescendant(of: pager) { return false }
        if DefinitionCalloutPresenter.shared.isShowingCallout(at: touch.location(in: view), in: view) {
            return false
        }
        return super.gestureRecognizer(gestureRecognizer, shouldReceive: touch)
    }

    override func ctaTapped() {
        pauseDemo()
        super.ctaTapped()
    }

    // MARK: Demo

    /// Puts the loaded demo on the second page. `scrollView` (its transcript) becomes the page's
    /// inner scroll view, so pulling down past its top goes back up. `forwardingDelegate` gets
    /// that scroll view's callbacks, which the handoff takes over.
    func installDemo(
        _ child: UIViewController,
        scrollView: UIScrollView,
        forwardingDelegate: UIScrollViewDelegate? = nil
    ) {
        guard let pages else { return }
        pages.spinner.stopAnimating()
        addChild(child)
        child.view.translatesAutoresizingMaskIntoConstraints = false
        child.view.backgroundColor = .clear
        pages.demoContainer.addSubview(child.view)
        NSLayoutConstraint.activate([
            child.view.topAnchor.constraint(equalTo: pages.demoContainer.topAnchor),
            child.view.leadingAnchor.constraint(equalTo: pages.demoContainer.leadingAnchor),
            child.view.trailingAnchor.constraint(equalTo: pages.demoContainer.trailingAnchor),
            child.view.bottomAnchor.constraint(equalTo: pages.demoContainer.bottomAnchor),
        ])
        child.didMove(toParent: self)
        demoChild = child

        scrollView.alwaysBounceVertical = true
        handoff?.forwardingDelegate = forwardingDelegate
        handoff?.replaceInnerScrollViews([pages.topScrollView, scrollView])
        pages.demoPlaceholderScrollView.isHidden = true
        // The transcript scrolls under the hint and the floating arrow, softened, not cut off.
        pages.attachScrollPockets(to: scrollView)
        isDemoLoaded = true
        installBackUpControl()
        applyCurrentDemoInsets()
        demoTransitionProgressDidChange(currentPage == .demo ? 1 : 0)

        if currentPage == .demo {
            pages.hint.show(tapHint)
            if isOnScreen { playDemo() }
        }
    }

    /// The scene's or clip's first line, under the preview image.
    func setPreviewCaption(_ japanese: String?, english: String?) {
        pages?.preview.setCaption(japanese, english: english)
    }

    /// The real scene or clip frame, crossfaded over the placeholder.
    func setPreviewImage(_ image: UIImage?) {
        pages?.preview.setImage(image)
    }

    func demoFailedToLoad() {
        guard let pages else { return }
        pages.spinner.stopAnimating()
        pages.statusLabel.text = loadFailureText
        // Nothing to play through: the way back is the bar, straight away.
        installBackUpControl()
        backUpControl?.expand()
    }

    /// Subclasses call this when the demo plays to its end: the ↑ beside the play button grows
    /// into a glowing "Back to the top" bar. (The ↑, the top band, and a pull down all go back up
    /// all along; this just points at it, down where the transcript ended.)
    func showBackUpHint() {
        backUpControl?.expand()
    }

    /// The ↑, beside the demo's play button (or in the page's bottom-right corner).
    private func installBackUpControl() {
        guard backUpControl == nil, let pages else { return }
        let control = DemoBackUpControl(title: backUpTitle)
        control.addAction(UIAction { [weak self] _ in
            HapticsHelper.lightHaptic()
            self?.snap(to: .top)
        }, for: .primaryActionTriggered)
        let placement = backUpPlacement(for: control)
            ?? pages.placeBackUpControlInCorner(control)
        control.compactConstraints = placement.compact
        control.expandedConstraints = placement.expanded
        control.yieldingViews = placement.yielding
        NSLayoutConstraint.activate(placement.compact)
        backUpControl = control
    }

    /// Takes the demo off its page. Subclasses stop their player first, then call super.
    func tearDownDemo() {
        guard let child = demoChild else { return }
        child.willMove(toParent: nil)
        child.view.removeFromSuperview()
        child.removeFromParent()
        demoChild = nil
    }

    // MARK: Paging

    private func snap(to page: Page) {
        handoff?.snapToPage(page.rawValue)
    }

    private func pageDidChange(to page: Page) {
        currentPage = page
        advanceProgressBeat(to: page.rawValue)
        DefinitionCalloutPresenter.shared.dismiss(animated: true)
        updateBackGestures()
        switch page {
        case .top:
            pauseDemo()
            wrapUpIfNeeded()
        case .demo:
            if isDemoLoaded, isOnScreen { playDemo() }
            demoDidArrive()
        }
    }

    private func demoDidArrive() {
        guard !hasVisitedDemo else { return }
        hasVisitedDemo = true
        if isDemoLoaded { pages?.hint.show(tapHint) }
    }

    /// Back on top after the demo: the scroll-down button goes, Hana wraps up, and the
    /// full-width CTA comes in with her last line.
    private func wrapUpIfNeeded() {
        guard hasVisitedDemo, !hasWrappedUp, let pages else { return }
        hasWrappedUp = true
        pages.hideScrollDownButton()
        let lines = wrapUpHanaLines
        guard !lines.isEmpty else {
            showContinueCTA()
            return
        }
        for (index, line) in lines.enumerated() {
            let isLast = index == lines.count - 1
            timeline.after(0.35 + 2.6 * Double(index)) { [weak self] in
                guard let self, let pages = self.pages else { return }
                pages.guide.say(line)
                if isLast { self.showContinueCTA() }
            }
        }
    }

    /// Off the top page (they went back down before Hana finished), it just gets its title;
    /// the page transition fades it in on the way back up.
    private func showContinueCTA() {
        isCTAShown = true
        guard currentPage == .top else {
            ctaButton?.setTitle(continueTitle, for: .normal)
            ctaButton?.alpha = 0
            ctaButton?.isUserInteractionEnabled = false
            return
        }
        revealCTA(continueTitle)
    }

    /// The chrome fades as the demo comes up, and is gone a little before it lands.
    private func applyTransitionProgress(_ progress: CGFloat) {
        let fade = max(0, 1 - progress * 1.6)
        coordinator?.setChromeFade(fade, from: self)
        if isDemoLoaded { demoTransitionProgressDidChange(min(max(progress, 0), 1)) }
        // Once shown, the CTA belongs to the top page: it leaves with it if they go back down.
        if isCTAShown, let ctaButton {
            ctaButton.alpha = fade
            ctaButton.isUserInteractionEnabled = fade > 0.5
        }
    }

    private func updateBackGestures() {
        guard let navigationController else { return }
        navigationController.interactivePopGestureRecognizer?.isEnabled = !locksOnboardingBack
        navigationController.interactiveContentPopGestureRecognizer?.isEnabled = !locksOnboardingBack
    }
}

// MARK: - Pages

/// The two pages' views, rebuilt with the stage. Constraints that depend on the safe area
/// use the step's (stable) insets, not each page's: a page's own safe area changes as it scrolls.
private final class Pages {

    let pager = UIScrollView()
    private let pagesStack = UIStackView()

    // Top
    let topScrollView = UIScrollView()
    private let topContent = UIView()
    private let eyebrowLabel = UILabel()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    let preview: ProductPreview
    private let benefitsCard: BenefitsCard
    let guide = ImmersionHanaGuideView()
    let scrollDownButton: UIButton
    private var previewTop: NSLayoutConstraint!
    private var scrollDownBottom: NSLayoutConstraint!

    // Demo
    private let demoPage = UIView()
    let demoPlaceholderScrollView = UIScrollView()
    let demoContainer = UIView()
    let hint = SwipeUpHintChip()
    let spinner = UIActivityIndicatorView(style: .large)
    let statusLabel = UILabel()
    private var hintCenterY: NSLayoutConstraint!
    /// Host for the demo's top scroll pocket, as in the lesson pager: an edge interaction only
    /// shapes its soft effect around the controls inside its container, so the hint lives here.
    /// The whole band is a tap target back to the top, like a status bar tap. (The bottom pocket
    /// is the lesson's transport bar's own, or just the transcript's soft edge on a clip.)
    private let topPocket = TopBandView()
    /// Any tap in the top band (the hint included).
    var onTopBandTap: (() -> Void)? {
        didSet {
            topPocket.onTap = onTopBandTap
            hint.onActivate = onTopBandTap
        }
    }
    private var topPocketHeight: NSLayoutConstraint!
    /// The corner ↑'s distance from the page bottom, kept to the step's safe area.
    private var backUpBottom: NSLayoutConstraint?
    private var safeBottom: CGFloat = 0
    private let topPocketInteraction: UIScrollEdgeElementContainerInteraction = {
        let interaction = UIScrollEdgeElementContainerInteraction()
        interaction.edge = .top
        return interaction
    }()

    /// What slides in when the step first plays.
    var topRevealViews: [UIView] {
        [preview, eyebrowLabel, titleLabel, subtitleLabel, benefitsCard, scrollDownButton]
    }

    init(
        eyebrow: String?,
        title: String,
        subtitle: String,
        benefits: [ImmersionSwipeUpStepViewController.Benefit],
        tint: UIColor,
        previewBadge: (symbol: String, title: String),
        previewShowsPlayBadge: Bool,
        scrollDownTitle: String
    ) {
        scrollDownButton = UIButton(configuration: Self.scrollDownConfiguration(title: scrollDownTitle))
        scrollDownButton.accessibilityHint = "Shows the example."
        preview = ProductPreview(
            badgeSymbol: previewBadge.symbol,
            badgeTitle: previewBadge.title,
            tint: tint,
            showsPlayBadge: previewShowsPlayBadge
        )
        benefitsCard = BenefitsCard(benefits: benefits, tint: tint)

        pager.translatesAutoresizingMaskIntoConstraints = false
        // The handoff moves the pager; it never scrolls on its own.
        pager.isPagingEnabled = true
        pager.isScrollEnabled = false
        pager.showsVerticalScrollIndicator = false
        pager.showsHorizontalScrollIndicator = false
        pager.bounces = true
        pager.decelerationRate = .fast
        pager.delaysContentTouches = false
        pager.contentInsetAdjustmentBehavior = .never
        pager.clipsToBounds = true
        pager.backgroundColor = .clear

        pagesStack.axis = .vertical
        pagesStack.translatesAutoresizingMaskIntoConstraints = false
        pager.addSubview(pagesStack)
        NSLayoutConstraint.activate([
            pagesStack.topAnchor.constraint(equalTo: pager.contentLayoutGuide.topAnchor),
            pagesStack.leadingAnchor.constraint(equalTo: pager.contentLayoutGuide.leadingAnchor),
            pagesStack.trailingAnchor.constraint(equalTo: pager.contentLayoutGuide.trailingAnchor),
            pagesStack.bottomAnchor.constraint(equalTo: pager.contentLayoutGuide.bottomAnchor),
            pagesStack.widthAnchor.constraint(equalTo: pager.frameLayoutGuide.widthAnchor),
        ])
        let topPage = UIView()
        for page in [topPage, demoPage] {
            page.translatesAutoresizingMaskIntoConstraints = false
            page.clipsToBounds = true
            pagesStack.addArrangedSubview(page)
            page.heightAnchor.constraint(equalTo: pager.frameLayoutGuide.heightAnchor).isActive = true
        }

        buildTopPage(in: topPage, eyebrow: eyebrow, tint: tint, title: title, subtitle: subtitle)
        buildDemoPage()
    }

    // MARK: Top

    private func buildTopPage(in page: UIView, eyebrow: String?, tint: UIColor, title: String, subtitle: String) {
        Self.configurePageScrollView(topScrollView)
        topScrollView.showsVerticalScrollIndicator = false
        page.addSubview(topScrollView)
        Self.pin(topScrollView, to: page)

        // Exactly one screen tall: any drag past the edge goes to the pager.
        topContent.translatesAutoresizingMaskIntoConstraints = false
        topScrollView.addSubview(topContent)
        NSLayoutConstraint.activate([
            topContent.topAnchor.constraint(equalTo: topScrollView.contentLayoutGuide.topAnchor),
            topContent.leadingAnchor.constraint(equalTo: topScrollView.contentLayoutGuide.leadingAnchor),
            topContent.trailingAnchor.constraint(equalTo: topScrollView.contentLayoutGuide.trailingAnchor),
            topContent.bottomAnchor.constraint(equalTo: topScrollView.contentLayoutGuide.bottomAnchor),
            topContent.widthAnchor.constraint(equalTo: topScrollView.frameLayoutGuide.widthAnchor),
            topContent.heightAnchor.constraint(equalTo: topScrollView.frameLayoutGuide.heightAnchor),
        ])

        // Empty (zero height) when there's no eyebrow, so the title sits where it always did.
        if let eyebrow {
            eyebrowLabel.attributedText = NSAttributedString(string: eyebrow.uppercased(), attributes: [
                .font: UIFont.systemFont(ofSize: 12, weight: .heavy),
                .kern: 1.4,
                .foregroundColor: tint,
            ])
        }
        eyebrowLabel.textAlignment = .center
        eyebrowLabel.accessibilityLabel = eyebrow

        titleLabel.text = title
        titleLabel.font = OnboardingChrome.titleFont
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0
        titleLabel.accessibilityTraits = .header

        subtitleLabel.text = subtitle
        subtitleLabel.font = OnboardingChrome.subtitleFont
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 0
        subtitleLabel.adjustsFontForContentSizeCategory = true

        for subview in [preview, eyebrowLabel, titleLabel, subtitleLabel, benefitsCard, guide, scrollDownButton] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            topContent.addSubview(subview)
        }
        let inset = OnboardingChrome.titleHorizontalInset
        // Below the back button and progress bar.
        previewTop = preview.topAnchor.constraint(equalTo: topContent.topAnchor, constant: 64)
        scrollDownBottom = scrollDownButton.bottomAnchor.constraint(equalTo: topContent.bottomAnchor, constant: -16)
        // The preview gives up height first on a short screen.
        let previewHeight = preview.heightAnchor.constraint(equalToConstant: 180)
        previewHeight.priority = .defaultLow
        NSLayoutConstraint.activate([
            previewTop,
            preview.leadingAnchor.constraint(equalTo: topContent.leadingAnchor, constant: 20),
            preview.trailingAnchor.constraint(equalTo: topContent.trailingAnchor, constant: -20),
            preview.heightAnchor.constraint(lessThanOrEqualToConstant: 180),
            preview.heightAnchor.constraint(greaterThanOrEqualToConstant: 72),
            previewHeight,

            eyebrowLabel.topAnchor.constraint(equalTo: preview.bottomAnchor, constant: eyebrow == nil ? 20 : 16),
            eyebrowLabel.leadingAnchor.constraint(equalTo: topContent.leadingAnchor, constant: inset),
            eyebrowLabel.trailingAnchor.constraint(equalTo: topContent.trailingAnchor, constant: -inset),

            titleLabel.topAnchor.constraint(equalTo: eyebrowLabel.bottomAnchor, constant: eyebrow == nil ? 0 : 4),
            titleLabel.leadingAnchor.constraint(equalTo: topContent.leadingAnchor, constant: inset),
            titleLabel.trailingAnchor.constraint(equalTo: topContent.trailingAnchor, constant: -inset),

            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 6),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),

            // The plan step's card margins.
            benefitsCard.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 20),
            benefitsCard.leadingAnchor.constraint(equalTo: topContent.leadingAnchor, constant: 20),
            benefitsCard.trailingAnchor.constraint(equalTo: topContent.trailingAnchor, constant: -20),

            // Hana right under the benefits; a longer line grows down into the free space.
            guide.topAnchor.constraint(equalTo: benefitsCard.bottomAnchor, constant: 14),
            guide.leadingAnchor.constraint(equalTo: topContent.leadingAnchor),
            guide.trailingAnchor.constraint(equalTo: topContent.trailingAnchor),
            guide.bottomAnchor.constraint(lessThanOrEqualTo: scrollDownButton.topAnchor, constant: -12),

            scrollDownButton.centerXAnchor.constraint(equalTo: topContent.centerXAnchor),
            scrollDownBottom,
        ])
    }

    /// The title over a down chevron: the demo is below.
    private static func scrollDownConfiguration(title: String) -> UIButton.Configuration {
        var config = UIButton.Configuration.glass()
        config.image = UIImage(
            systemName: "chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold)
        )
        config.imagePlacement = .bottom
        config.imagePadding = 4
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 22, bottom: 12, trailing: 22)
        var attributes = AttributeContainer()
        attributes.font = UIFont.systemFont(
            ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize,
            weight: .semibold
        )
        config.attributedTitle = AttributedString(title, attributes: attributes)
        config.baseForegroundColor = .label
        return config
    }

    /// Makes way for the full-width CTA. Stays in the layout, so Hana doesn't move.
    func hideScrollDownButton() {
        scrollDownButton.isUserInteractionEnabled = false
        UIView.animate(withDuration: AnimationDefaults.fastDuration, delay: 0, options: [.beginFromCurrentState]) {
            self.scrollDownButton.alpha = 0
        }
    }

    /// A slow downward bob on the scroll-down button, until the step is rebuilt.
    func startScrollDownBob() {
        guard !TutorStepViewController.reducesMotion else { return }
        UIView.animate(
            withDuration: 0.9,
            delay: 0,
            options: [.repeat, .autoreverse, .allowUserInteraction, .curveEaseInOut]
        ) {
            self.scrollDownButton.transform = CGAffineTransform(translationX: 0, y: 5)
        }
    }

    // MARK: Demo

    private func buildDemoPage() {
        let page = demoPage
        // Until the demo loads (or if it can't), drags on the empty page still move the pager.
        Self.configurePageScrollView(demoPlaceholderScrollView)
        page.addSubview(demoPlaceholderScrollView)
        Self.pin(demoPlaceholderScrollView, to: page)

        // Edge to edge, like a lesson: the demo insets its own content (`applyDemoInsets`).
        demoContainer.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(demoContainer)
        Self.pin(demoContainer, to: page)

        // Top pocket: the status bar and the hint's band, over the transcript.
        topPocket.translatesAutoresizingMaskIntoConstraints = false
        topPocket.addInteraction(topPocketInteraction)
        page.addSubview(topPocket)
        topPocketHeight = topPocket.heightAnchor.constraint(equalToConstant: 56)
        NSLayoutConstraint.activate([
            topPocket.topAnchor.constraint(equalTo: page.topAnchor),
            topPocket.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            topPocket.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            topPocketHeight,
        ])

        topPocket.addSubview(hint)
        hintCenterY = hint.centerYAnchor.constraint(equalTo: topPocket.topAnchor, constant: 30)
        NSLayoutConstraint.activate([
            hintCenterY,
            hint.centerXAnchor.constraint(equalTo: topPocket.centerXAnchor),
            hint.leadingAnchor.constraint(greaterThanOrEqualTo: topPocket.leadingAnchor, constant: 20),
            hint.trailingAnchor.constraint(lessThanOrEqualTo: topPocket.trailingAnchor, constant: -20),
        ])

        spinner.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        page.addSubview(spinner)
        page.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: page.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: page.centerYAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: page.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 32),
            statusLabel.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -32),
        ])
    }

    /// The ↑ with no play bar to sit beside: the page's bottom-right corner, stretching across
    /// the bottom when it grows.
    func placeBackUpControlInCorner(_ control: UIView) -> ImmersionSwipeUpStepViewController.BackUpPlacement {
        demoPage.addSubview(control)
        let bottom = control.bottomAnchor.constraint(equalTo: demoPage.bottomAnchor, constant: -(safeBottom + 8))
        backUpBottom = bottom
        NSLayoutConstraint.activate([
            bottom,
            control.trailingAnchor.constraint(equalTo: demoPage.trailingAnchor, constant: -20),
            control.heightAnchor.constraint(equalToConstant: DemoBackUpControl.cornerSize),
        ])
        return .init(
            compact: [control.widthAnchor.constraint(equalToConstant: DemoBackUpControl.cornerSize)],
            expanded: [control.leadingAnchor.constraint(equalTo: demoPage.leadingAnchor, constant: 20)]
        )
    }

    /// Points the top pocket at the demo's transcript, so it blurs under the hint; the bottom
    /// edge softens too.
    func attachScrollPockets(to scrollView: UIScrollView) {
        scrollView.topEdgeEffect.style = .soft
        scrollView.topEdgeEffect.isHidden = false
        scrollView.bottomEdgeEffect.style = .soft
        scrollView.bottomEdgeEffect.isHidden = false
        topPocketInteraction.scrollView = scrollView
        demoPage.bringSubviewToFront(topPocket)
    }

    // MARK: Layout

    func applySafeArea(_ insets: UIEdgeInsets, demoTopBand: CGFloat) {
        let previewTopConstant = insets.top + 64
        if previewTop.constant != previewTopConstant { previewTop.constant = previewTopConstant }
        let scrollDownConstant = -(insets.bottom + 12)
        if scrollDownBottom.constant != scrollDownConstant { scrollDownBottom.constant = scrollDownConstant }

        // The step's insets, not the page's (which change as it scrolls).
        let pocketHeight = insets.top + demoTopBand
        if topPocketHeight.constant != pocketHeight { topPocketHeight.constant = pocketHeight }
        let hintConstant = insets.top + demoTopBand / 2
        if hintCenterY.constant != hintConstant { hintCenterY.constant = hintConstant }
        safeBottom = insets.bottom
        let backUpConstant = -(insets.bottom + 8)
        if let backUpBottom, backUpBottom.constant != backUpConstant { backUpBottom.constant = backUpConstant }
    }

    // MARK: Helpers

    private static func configurePageScrollView(_ scrollView: UIScrollView) {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.delaysContentTouches = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.backgroundColor = .clear
    }

    private static func pin(_ child: UIView, to parent: UIView) {
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: parent.topAnchor),
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
        ])
    }
}

// MARK: - Product preview

/// What the method looks like, before any words: a rounded tile with the method's badge.
/// It starts as a tinted placeholder and crossfades to the real scene image or clip frame,
/// with the first line captioned over it, once the demo loads. Tapping it opens the demo.
private final class ProductPreview: UIView {

    var onTap: (() -> Void)?

    private let placeholderIcon = UIImageView()
    private let imageView = UIImageView()
    private let shade = GradientShadeView()
    private let badge = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private let playBadge = UIVisualEffectView(effect: UIGlassEffect(style: .clear))
    private let captionStack = UIStackView()
    private let japaneseLabel = UILabel()
    private let englishLabel = UILabel()
    private let badgeTitle: String
    private let showsPlayBadge: Bool

    init(badgeSymbol: String, badgeTitle: String, tint: UIColor, showsPlayBadge: Bool) {
        self.badgeTitle = badgeTitle
        self.showsPlayBadge = showsPlayBadge
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = tint.withAlphaComponent(0.12)
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous
        layer.borderWidth = ExperimentCardStroke.normalWidth
        layer.borderColor = ExperimentPalette.cardBorder.cgColor
        clipsToBounds = true

        placeholderIcon.image = UIImage(
            systemName: badgeSymbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 40, weight: .semibold)
        )
        placeholderIcon.tintColor = tint
        placeholderIcon.contentMode = .center

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.alpha = 0
        shade.alpha = 0

        // Badge: icon + caps title in a glass capsule, top leading.
        let badgeIcon = UIImageView(image: UIImage(
            systemName: badgeSymbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)
        ))
        badgeIcon.tintColor = tint
        let badgeLabel = UILabel()
        badgeLabel.text = badgeTitle
        badgeLabel.font = .systemFont(ofSize: 11, weight: .bold)
        badgeLabel.textColor = .label
        let badgeRow = UIStackView(arrangedSubviews: [badgeIcon, badgeLabel])
        badgeRow.spacing = 5
        badgeRow.alignment = .center
        badgeRow.translatesAutoresizingMaskIntoConstraints = false
        badge.contentView.addSubview(badgeRow)
        badge.clipsToBounds = true
        badge.layer.cornerRadius = 13
        badge.layer.cornerCurve = .continuous

        let playIcon = UIImageView(image: UIImage(
            systemName: "play.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .bold)
        ))
        playIcon.tintColor = .white
        playIcon.translatesAutoresizingMaskIntoConstraints = false
        playBadge.contentView.addSubview(playIcon)
        playBadge.clipsToBounds = true
        playBadge.layer.cornerRadius = 26
        playBadge.alpha = 0

        japaneseLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        japaneseLabel.textColor = .white
        japaneseLabel.numberOfLines = 1
        englishLabel.font = .preferredFont(forTextStyle: .footnote)
        englishLabel.textColor = UIColor.white.withAlphaComponent(0.85)
        englishLabel.numberOfLines = 1
        captionStack.axis = .vertical
        captionStack.spacing = 1
        captionStack.alpha = 0
        captionStack.addArrangedSubview(japaneseLabel)
        captionStack.addArrangedSubview(englishLabel)

        for subview in [placeholderIcon, imageView, shade, playBadge, captionStack, badge] as [UIView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
        }
        NSLayoutConstraint.activate([
            placeholderIcon.centerXAnchor.constraint(equalTo: centerXAnchor),
            placeholderIcon.centerYAnchor.constraint(equalTo: centerYAnchor),

            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),

            shade.leadingAnchor.constraint(equalTo: leadingAnchor),
            shade.trailingAnchor.constraint(equalTo: trailingAnchor),
            shade.bottomAnchor.constraint(equalTo: bottomAnchor),
            shade.heightAnchor.constraint(equalTo: heightAnchor, multiplier: 0.65),

            badge.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            badge.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            badgeRow.topAnchor.constraint(equalTo: badge.contentView.topAnchor, constant: 6),
            badgeRow.bottomAnchor.constraint(equalTo: badge.contentView.bottomAnchor, constant: -6),
            badgeRow.leadingAnchor.constraint(equalTo: badge.contentView.leadingAnchor, constant: 10),
            badgeRow.trailingAnchor.constraint(equalTo: badge.contentView.trailingAnchor, constant: -10),

            playBadge.centerXAnchor.constraint(equalTo: centerXAnchor),
            playBadge.centerYAnchor.constraint(equalTo: centerYAnchor),
            playBadge.widthAnchor.constraint(equalToConstant: 52),
            playBadge.heightAnchor.constraint(equalToConstant: 52),
            playIcon.centerXAnchor.constraint(equalTo: playBadge.contentView.centerXAnchor, constant: 2),
            playIcon.centerYAnchor.constraint(equalTo: playBadge.contentView.centerYAnchor),

            captionStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            captionStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            captionStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
        ])

        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = badgeTitle.capitalized
        accessibilityHint = "Shows the example."

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ProductPreview, _) in
            view.layer.borderColor = ExperimentPalette.cardBorder.cgColor
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setCaption(_ japanese: String?, english: String?) {
        japaneseLabel.text = japanese
        englishLabel.text = english
        englishLabel.isHidden = english?.isEmpty ?? true
        accessibilityLabel = [badgeTitle.capitalized, japanese, english].compactMap { $0 }.joined(separator: ". ")
        if imageView.image != nil { revealCaption() }
    }

    func setImage(_ image: UIImage?) {
        guard let image else { return }
        imageView.image = image
        UIView.animate(withDuration: 0.4, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.imageView.alpha = 1
            self.shade.alpha = 1
            self.placeholderIcon.alpha = 0
            if self.showsPlayBadge { self.playBadge.alpha = 1 }
        }
        revealCaption()
    }

    private func revealCaption() {
        guard japaneseLabel.text?.isEmpty == false else { return }
        UIView.animate(withDuration: 0.4, delay: 0.1, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.captionStack.alpha = 1
        }
    }

    @objc private func tapped() {
        onTap?()
    }
}

/// Clear at the top to dark at the bottom, so a white caption reads over any image.
private final class GradientShadeView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        if let gradient = layer as? CAGradientLayer {
            gradient.colors = [UIColor.black.withAlphaComponent(0).cgColor, UIColor.black.withAlphaComponent(0.62).cgColor]
            gradient.locations = [0, 1]
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// MARK: - Benefits card

/// The method's benefits in the plan step's card style (`ImmersionDailyMixCard`): a card
/// surface with hairline dividers, each row a soft tinted tile with its icon in the method's color.
private final class BenefitsCard: UIView {

    init(benefits: [ImmersionSwipeUpStepViewController.Benefit], tint: UIColor) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = ExperimentPalette.cardSurface
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous
        layer.borderWidth = ExperimentCardStroke.normalWidth
        layer.borderColor = ExperimentPalette.cardBorder.cgColor

        let rows = UIStackView(arrangedSubviews: benefits.enumerated().map { index, benefit in
            Self.row(benefit, tint: tint, showsDivider: index > 0)
        })
        rows.axis = .vertical
        rows.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rows)
        NSLayoutConstraint.activate([
            rows.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            rows.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            rows.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: BenefitsCard, _) in
            view.layer.borderColor = ExperimentPalette.cardBorder.cgColor
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func row(
        _ benefit: ImmersionSwipeUpStepViewController.Benefit,
        tint: UIColor,
        showsDivider: Bool
    ) -> UIView {
        let tile = UIView()
        tile.backgroundColor = tint.withAlphaComponent(0.14)
        tile.layer.cornerRadius = 12
        tile.layer.cornerCurve = .continuous
        tile.translatesAutoresizingMaskIntoConstraints = false
        let icon = UIImageView(image: UIImage(
            systemName: benefit.symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        ))
        icon.tintColor = tint
        icon.contentMode = .center
        icon.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(icon)
        NSLayoutConstraint.activate([
            tile.widthAnchor.constraint(equalToConstant: 42),
            tile.heightAnchor.constraint(equalToConstant: 42),
            icon.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
        ])

        let title = UILabel()
        title.text = benefit.title
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.textColor = .label
        title.numberOfLines = 0

        let detail = UILabel()
        detail.text = benefit.detail
        detail.font = .preferredFont(forTextStyle: .subheadline)
        detail.textColor = .secondaryLabel
        detail.numberOfLines = 0

        let text = UIStackView(arrangedSubviews: [title, detail])
        text.axis = .vertical
        text.spacing = 1

        let content = UIStackView(arrangedSubviews: [tile, text])
        content.spacing = 12
        content.alignment = .center
        content.translatesAutoresizingMaskIntoConstraints = false

        let container = UIView()
        container.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            content.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
            content.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        if showsDivider {
            let divider = UIView()
            divider.backgroundColor = ExperimentPalette.cardBorder
            divider.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(divider)
            NSLayoutConstraint.activate([
                divider.topAnchor.constraint(equalTo: container.topAnchor),
                divider.leadingAnchor.constraint(equalTo: text.leadingAnchor),
                divider.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                divider.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale),
            ])
        }
        container.isAccessibilityElement = true
        container.accessibilityLabel = "\(benefit.title), \(benefit.detail)"
        return container
    }
}

// MARK: - Hint

/// The demo's top band (status bar + hint): a tap anywhere in it goes back to the top.
private final class TopBandView: UIView {
    var onTap: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func tapped() {
        guard let onTap else { return }
        HapticsHelper.lightHaptic()
        onTap()
    }
}

/// One short direction in a glass capsule over the top of the demo, where the progress bar
/// was. A new line cross-fades in. `**word**` is bold. Taps go to the band it sits in; VoiceOver
/// activates it as that band's button. (The glowing way back up is at the bottom:
/// `DemoBackUpControl`.)
private final class SwipeUpHintChip: UIView {

    private let glass = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private let label = UILabel()
    private(set) var text: String?
    /// Back to the top, for VoiceOver (sighted taps land on the band).
    var onActivate: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        alpha = 0

        glass.translatesAutoresizingMaskIntoConstraints = false
        glass.clipsToBounds = true
        glass.layer.cornerCurve = .continuous
        label.translatesAutoresizingMaskIntoConstraints = false
        label.numberOfLines = 2
        label.textAlignment = .center
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityHint = "Goes back to the top."
        addSubview(glass)
        glass.contentView.addSubview(label)
        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            label.topAnchor.constraint(equalTo: glass.contentView.topAnchor, constant: 9),
            label.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor, constant: -16),
            label.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor, constant: -9),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glass.layer.cornerRadius = min(bounds.height / 2, 22)
    }

    override func accessibilityActivate() -> Bool {
        guard let onActivate else { return false }
        onActivate()
        return true
    }

    func show(_ text: String) {
        guard text != self.text else { return }
        self.text = text
        let attributed = Self.attributed(text)
        if alpha < 0.01 {
            label.attributedText = attributed
            transform = CGAffineTransform(translationX: 0, y: -TutorStepViewController.slideDistance(8))
            UIView.animate(springDuration: 0.5, bounce: 0.2) {
                self.alpha = 1
                self.transform = .identity
            }
        } else {
            UIView.transition(with: label, duration: 0.25, options: [.transitionCrossDissolve, .allowUserInteraction]) {
                self.label.attributedText = attributed
            }
        }
        accessibilityLabel = BubbleHighlightMarkup.plain(text)
        HapticsHelper.superLightHaptic()
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement, argument: BubbleHighlightMarkup.plain(text))
        }
    }

    private static func attributed(_ text: String) -> NSAttributedString {
        let parsed = BubbleHighlightMarkup.parse(text)
        let body = UIFont.preferredFont(forTextStyle: .subheadline)
        let result = NSMutableAttributedString(
            string: parsed.text,
            attributes: [.font: body, .foregroundColor: UIColor.label]
        )
        let bold = UIFont.systemFont(ofSize: body.pointSize, weight: .bold)
        parsed.highlights.forEach { result.addAttribute(.font, value: bold, range: $0) }
        return result
    }
}

// MARK: - Back up

/// The way back up from the demo, at the bottom where the eyes end up. While it plays, a glass ↑
/// the size of the play button beside it; when it ends (`expand`), it grows into a glowing
/// "↑ Back to the top" bar, over whatever it yields. The host supplies both sets of constraints.
private final class DemoBackUpControl: UIControl {

    /// Its size in the page's corner (no play button to match).
    static let cornerSize: CGFloat = 48
    private static let glowColor = UIColor.systemYellow

    var compactConstraints: [NSLayoutConstraint] = []
    var expandedConstraints: [NSLayoutConstraint] = []
    /// Views the bar covers when it grows (the lesson's elapsed time); they fade out.
    var yieldingViews: [UIView] = []
    private(set) var isExpanded = false

    private let glass = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
    private let titleLabel = UILabel()

    init(title: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        glass.translatesAutoresizingMaskIntoConstraints = false
        glass.isUserInteractionEnabled = false
        glass.clipsToBounds = true
        glass.layer.cornerCurve = .continuous
        glass.layer.borderColor = Self.glowColor.cgColor
        glass.layer.borderWidth = 0
        addSubview(glass)

        let arrow = UIImageView(image: UIImage(
            systemName: "arrow.up",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .bold)
        ))
        arrow.tintColor = .label
        arrow.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.isHidden = true
        titleLabel.alpha = 0
        let content = UIStackView(arrangedSubviews: [arrow, titleLabel])
        content.axis = .horizontal
        content.alignment = .center
        content.spacing = 8
        content.isUserInteractionEnabled = false
        content.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(content)

        layer.shadowColor = Self.glowColor.cgColor
        layer.shadowOffset = .zero
        layer.shadowOpacity = 0
        layer.shadowRadius = 8

        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.centerXAnchor.constraint(equalTo: glass.contentView.centerXAnchor),
            content.centerYAnchor.constraint(equalTo: glass.contentView.centerYAnchor),
            content.leadingAnchor.constraint(greaterThanOrEqualTo: glass.contentView.leadingAnchor, constant: 8),
        ])

        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = title
        accessibilityHint = "Goes back to the top."
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let radius = bounds.height / 2
        glass.layer.cornerRadius = radius
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.96, y: 0.96) : .identity
            }
        }
    }

    /// Grows from the ↑ into the bar, title fading in, then glows until the step is rebuilt.
    func expand() {
        guard !isExpanded else { return }
        isExpanded = true
        NSLayoutConstraint.deactivate(compactConstraints)
        NSLayoutConstraint.activate(expandedConstraints)
        let yielding = yieldingViews
        UIView.animate(springDuration: 0.55, bounce: 0.22) {
            self.titleLabel.isHidden = false
            self.titleLabel.alpha = 1
            yielding.forEach { $0.alpha = 0 }
            self.superview?.layoutIfNeeded()
        }
        startGlow()
        HapticsHelper.lightHaptic()
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement, argument: accessibilityLabel)
        }
    }

    /// A yellow outline and a slow pulse.
    private func startGlow() {
        let border = CABasicAnimation(keyPath: "borderWidth")
        border.fromValue = 0
        border.toValue = 1.5
        border.duration = 0.3
        glass.layer.add(border, forKey: "glowBorder")
        glass.layer.borderWidth = 1.5
        guard !TutorStepViewController.reducesMotion else {
            layer.shadowOpacity = 0.55
            layer.shadowRadius = 12
            return
        }
        let opacity = CABasicAnimation(keyPath: "shadowOpacity")
        opacity.fromValue = 0.25
        opacity.toValue = 0.8
        let radius = CABasicAnimation(keyPath: "shadowRadius")
        radius.fromValue = 6
        radius.toValue = 16
        let pulse = CAAnimationGroup()
        pulse.animations = [opacity, radius]
        pulse.duration = 1.1
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // Survives backgrounding and the page moving.
        pulse.isRemovedOnCompletion = false
        layer.shadowOpacity = 0.5
        layer.shadowRadius = 11
        layer.add(pulse, forKey: "glow")
    }
}

// MARK: - Method 1 · Lesson

/// One lesson scene per level (`ImmersionContent.previewScene`), in the lessons screen's
/// preview player. When it finishes, the hint becomes the way back up.
final class ImmersionSwipeUpLessonStepViewController: ImmersionSwipeUpStepViewController {

    private var player: ImmersionLessonPreviewViewController?
    private var loadTask: Task<Void, Never>?

    override var topEyebrow: String? { "Immersion method 1 of 2" }
    override var topTitle: String { "Stories made for listening" }
    override var topSubtitle: String { "Short scenes, written for your level." }
    override var benefits: [Benefit] {
        [
            Benefit(symbol: "dial.low", title: "Just above your level",
                    detail: "Mostly words you know, plus a few new ones."),
            Benefit(symbol: "hand.tap", title: "Help on every word",
                    detail: "Tap anything you don't catch for its meaning."),
            Benefit(symbol: "repeat", title: "Replay until it clicks",
                    detail: "Each scene is short, so hearing it again is easy."),
        ]
    }
    /// The plan card's story-scenes color.
    override var benefitTint: UIColor { TutorPalette.sakura }
    override var previewBadge: (symbol: String, title: String) { ("headphones", "STORY LESSON") }
    override var topHanaLine: String { "Let's hear one. **Scroll down!**" }
    override var scrollDownTitle: String { "Scroll down to hear a story" }
    override var wrapUpHanaLines: [String] {
        [
            "That's a lesson: short scenes, with help on **every word**.",
            "Next, let's try a **real clip**.",
        ]
    }
    override var continueTitle: String { "Try a real clip" }

    override func loadDemo() {
        let level = immersion.jlptLevel
        // The clip step is next: get its clip and player loading now. The plan's lessons too.
        immersion.clipPreloader.start(level: level)
        immersion.startLoadingPathLessons()
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            let scene = await ImmersionContent.previewScene(level: level)
            guard !Task.isCancelled, let self else { return }
            guard let scene else {
                self.demoFailedToLoad()
                return
            }
            self.immersion.heardScene = scene
            let firstLine = scene.scenario.example.scenario?.lines.first(where: \.isSpokenLine)
            self.setPreviewCaption(firstLine?.japanese, english: firstLine?.english)
            if let image = scene.thumbnailAssetName.flatMap({ UIImage(named: $0) }) {
                self.setPreviewImage(image)
            } else if let url = scene.thumbnailURL {
                if let cached = LessonThumbnailLoader.cachedImage(for: url) {
                    self.setPreviewImage(cached)
                } else {
                    LessonThumbnailLoader.load(url: url) { [weak self] image in self?.setPreviewImage(image) }
                }
            }
            // The lesson pager's layout: edge to edge, with the transport bar on the step
            // (steady while the page moves), sliding in as the lesson arrives.
            let player = ImmersionLessonPreviewViewController(scene: scene, presentationContext: .nestedPagingHost)
            player.onPlaybackFinished = { [weak self] in self?.showBackUpHint() }
            self.player = player
            player.loadViewIfNeeded()
            player.installHostedTransportBar(in: self.stage)
            self.installDemo(player, scrollView: player.handoffScrollView)
        }
    }

    override func playDemo() {
        player?.playFromHost()
    }

    /// In the play bar, just left of play; when it grows, it runs from restart to play, over
    /// the time.
    override func backUpPlacement(for control: UIView) -> BackUpPlacement? {
        guard let player else { return nil }
        let play = player.dialoguePlayButtonTipAnchor
        player.nestedPagingTransportBarView.addSubview(control)
        NSLayoutConstraint.activate([
            control.trailingAnchor.constraint(equalTo: play.leadingAnchor, constant: -10),
            control.centerYAnchor.constraint(equalTo: play.centerYAnchor),
            control.heightAnchor.constraint(equalTo: play.heightAnchor),
        ])
        return BackUpPlacement(
            compact: [control.widthAnchor.constraint(equalTo: play.heightAnchor)],
            expanded: [control.leadingAnchor.constraint(
                equalTo: player.nestedPagingLeadingControlsView.trailingAnchor, constant: 10
            )],
            yielding: [player.nestedPagingElapsedView]
        )
    }

    override func pauseDemo() {
        player?.pauseFromHost()
    }

    override func applyDemoInsets(top: CGFloat, bottom: CGFloat) {
        // The bar keeps itself above the home indicator; the transcript starts under the hint.
        player?.applyNestedPagingTopContentInset(top)
    }

    /// Off the lesson, the transport bar slides away (as between a lesson's pages).
    override func demoTransitionProgressDidChange(_ progress: CGFloat) {
        player?.applyNestedPagingTransportProgress(1 - progress)
    }

    override func tearDownDemo() {
        loadTask?.cancel()
        loadTask = nil
        player?.pauseFromHost()
        player?.onPlaybackFinished = nil
        // Hosted on the stage, not in the player's view.
        player?.nestedPagingTransportBarView.removeFromSuperview()
        super.tearDownDemo()
        player = nil
    }
}

// MARK: - Method 2 · Clip

/// The level's first pinned clip (`ImmersionContent.pinnedTasteClipIDs`), in the clip
/// player's onboarding stage. Its transcript is the demo page's inner scroll view, as in the
/// feed. When the clip plays to its end, the hint becomes the way back up.
final class ImmersionSwipeUpClipStepViewController: ImmersionSwipeUpStepViewController {

    private var player: ClipPlayerViewController?
    private var loadTask: Task<Void, Never>?

    override var topEyebrow: String? { "Immersion method 2 of 2" }
    override var topTitle: String { "Real clips, real Japanese" }
    override var topSubtitle: String { "Short moments from Japanese videos, picked for your level." }
    override var benefits: [Benefit] {
        [
            Benefit(symbol: "play.rectangle", title: "Real people, real speed",
                    detail: "Hear how Japanese sounds outside the classroom."),
            Benefit(symbol: "captions.bubble", title: "Transcripts that follow along",
                    detail: "Every line is synced. Tap any word for its meaning."),
            Benefit(symbol: "sparkles", title: "New clips every day",
                    detail: "A few picked for you daily."),
        ]
    }
    /// The plan card's clips color.
    override var benefitTint: UIColor { .systemIndigo }
    override var previewBadge: (symbol: String, title: String) { ("play.rectangle.fill", "REAL CLIP") }
    override var previewShowsPlayBadge: Bool { true }
    override var topHanaLine: String { "Method two: **the real thing**. Scroll down!" }
    override var scrollDownTitle: String { "Scroll down to watch a clip" }
    override var wrapUpHanaLines: [String] {
        [
            "Clips like that, picked for **your level**, every day.",
            "Now let's build **your plan**.",
        ]
    }
    override var continueTitle: String { "Build my plan" }

    override func loadDemo() {
        let level = immersion.jlptLevel
        let preloader = immersion.clipPreloader
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            let clips = await preloader.clips(level: level)
            guard !Task.isCancelled, let self else { return }
            guard let clip = clips.first else {
                self.demoFailedToLoad()
                return
            }
            let player = preloader.player(for: clip)
            player.onClipFinished = { [weak self] in self?.showBackUpHint() }
            self.player = player
            let firstLine = clip.payload.sentences.first
            self.setPreviewCaption(firstLine?.textJP, english: firstLine?.textEN)
            self.installDemo(player, scrollView: player.transcriptScrollView, forwardingDelegate: player)
            // The video's own frame for the preview.
            let image = await ClipThumbnail.image(videoID: clip.summary.videoID)
            guard !Task.isCancelled else { return }
            self.setPreviewImage(image)
        }
    }

    override func playDemo() {
        player?.startPlayback()
    }

    /// The ↑ sits in the corner (onboarding clips have no play bar); the transcript clears it.
    override var demoBottomReserve: CGFloat { DemoBackUpControl.cornerSize + 8 }

    /// Like a feed page: steady insets from the host, since the page's own move as it scrolls.
    /// The top one leaves room for the hint above the video.
    override func applyDemoInsets(top: CGFloat, bottom: CGFloat) {
        player?.feedSafeAreaInsets = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
    }

    override func pauseDemo() {
        player?.pausePlayback()
    }

    override func tearDownDemo() {
        loadTask?.cancel()
        loadTask = nil
        player?.pausePlayback()
        player?.onClipFinished = nil
        super.tearDownDemo()
        player = nil
    }
}
