//
//  ClipFeedViewController.swift
//  shizen
//
//  Experiment: a vertical feed of clips. Each page is a full ClipPlayerViewController;
//  scrolling the transcript past its top or bottom hands off to the next or previous
//  clip (the same handoff the dialogue lesson uses between pages). Highlights open as a
//  sheet in the feed, since vertical swipe now means "next clip".
//
//  The feed holds a growing array of clips, served a batch at a time, and tops it up
//  when the viewer gets near the end. Only the current clip and its neighbours have a
//  live player, so a long feed doesn't hold a web view per clip.
//
//  When the clips run out, one more page follows the last clip: the end of the feed,
//  with a way back to the start and into Explore Clips.
//

import UIKit

/// Hands out clips a batch at a time, paging through the server's feed list
/// (`?limit=&cursor=`) as the viewer nears the end of what's loaded.
///
/// The server feed is shuffled by a seed picked per feed, so every launch
/// opens on different clips, and clips this device has already watched
/// (`ClipSeenStore`) are held back until the unwatched ones run out.
///
/// With a `feedLevel` (`ClipFeedLevel`), the feed runs in stages: unwatched clips
/// at that level, then one level harder, then the watched ones from both, then
/// every other level. Each stage is its own server list (`?jlpt=`), same seed.
@MainActor
private final class ClipFeedSource {
    /// Clips per server request. Enough that a mostly-watched catalog (whose
    /// pages are mostly held back) takes a few requests, not dozens.
    private static let pageSize = 25

    /// One server list: `jlpt` = exactly that level, nil = every level.
    /// `flushesBacklog`: watched clips held back so far follow once it ends.
    private struct Stage {
        let jlpt: Int?
        let flushesBacklog: Bool
    }

    private let learnerLevel: Int?
    private let shuffleSeed = String(UInt64.random(in: .min ... .max), radix: 36)
    private var stages: [Stage]
    private var buffer: [ClipSummary] = []
    /// Already-watched clips, in feed order, shown after everything else.
    private var watchedBacklog: [ClipSummary] = []
    private var cursor: String?
    private var fetchedIDs = Set<String>()

    private var reachedEnd: Bool { stages.isEmpty }

    /// `learnerLevel`: that level or easier (debug list). `feedLevel`: the staged
    /// feed above (main tab).
    init(learnerLevel: Int?, feedLevel: Int? = nil) {
        self.learnerLevel = learnerLevel
        if let feedLevel {
            stages = [
                Stage(jlpt: feedLevel, flushesBacklog: false),
                Stage(jlpt: ClipFeedLevel.nextLevel(after: feedLevel), flushesBacklog: true),
                Stage(jlpt: nil, flushesBacklog: true),
            ]
        } else {
            stages = [Stage(jlpt: nil, flushesBacklog: true)]
        }
    }

    /// A fixed set of clips (e.g. every clip from one video), in the order given.
    init(clips: [ClipSummary]) {
        learnerLevel = nil
        stages = []
        buffer = clips
        isFixedList = true
    }

    /// A list handed in up front, rather than the server's feed.
    private(set) var isFixedList = false

    var hasMore: Bool { !buffer.isEmpty || !reachedEnd }

    func nextBatch(count: Int) async throws -> [ClipSummary] {
        while buffer.count < count, let stage = stages.first {
            let page = try await ContentCMSClient.fetchClipPage(
                learnerLevel: learnerLevel,
                jlptLevel: stage.jlpt,
                feedOnly: true,
                shuffleSeed: shuffleSeed,
                limit: Self.pageSize,
                cursor: cursor
            )
            // A clip re-saved between pages, or already served by an earlier stage,
            // can't show up twice.
            for clip in page.clips where fetchedIDs.insert(clip.clipID).inserted {
                if ClipSeenStore.contains(clip.clipID) {
                    watchedBacklog.append(clip)
                } else {
                    buffer.append(clip)
                }
            }
            cursor = page.nextCursor
            if page.nextCursor == nil {
                stages.removeFirst()
                if stage.flushesBacklog {
                    buffer.append(contentsOf: watchedBacklog)
                    watchedBacklog = []
                }
                #if DEBUG
                shizenLog("[ClipFeed] stage jlpt=\(stage.jlpt.map(String.init) ?? "all") done, \(buffer.count) queued")
                #endif
            }
        }
        let batch = Array(buffer.prefix(count))
        buffer.removeFirst(batch.count)
        return batch
    }
}

final class ClipFeedViewController: UIViewController, UIScrollViewDelegate {

    enum Presentation {
        /// Pushed or presented on a navigation stack: the clip menu goes in the navigation bar.
        case pushed
        /// A page of the main screen: playback follows `setActive(_:)`, and the main
        /// screen shows the clip menu (`currentClipMenu`) in its own navigation bar.
        case mainTab
    }

    /// Clips added per fetch.
    private static let batchSize = 3
    /// Top up when this many clips or fewer remain after the current one.
    private static let prefetchRemaining = 1
    /// Clips either side of the current one that keep a live player.
    private static let liveNeighbors = 1
    private static let pageCommitThreshold: CGFloat = 0.52
    private static let pageVelocityThreshold: CGFloat = 1.15
    /// 1:1 so a transcript overscroll moves the feed like a direct drag does.
    private static let pageTransitionResistance: CGFloat = 1

    private let source: ClipFeedSource
    private var clips: [ClipSummary] = []
    private var currentIndex = 0
    private var isFetching = false
    /// Marks the current clip watched once it has been on screen long enough.
    private var watchTimer: Task<Void, Never>?

    private let pagerScrollView = UIScrollView()
    private var pages: [Int: ClipPlayerViewController] = [:]
    /// Stand-ins for pages without a live player, so inner scroll views line up with page indices.
    private var placeholders: [Int: UIScrollView] = [:]
    private var coordinator: NestedVerticalScrollHandoffCoordinator?
    /// The page after the last clip: `ClipFeedEndPage` once the source has run dry, or
    /// `ProUpsellPage` after the free clip of the week without Pro.
    private var endPage: UIScrollView?
    /// Fetched while locked and held back; they join the feed if the viewer upgrades.
    private var heldClips: [ClipSummary] = []
    private var isLocked: Bool { !ProGate.isUnlocked }
    /// Clips, plus the end page when it's showing.
    private var pageCount: Int { clips.count + (endPage == nil ? 0 : 1) }
    private let spinner = UIActivityIndicatorView(style: .large)
    private let statusLabel = UILabel()
    private let presentation: Presentation
    /// Where this feed was opened from (`ClipAnalytics`). Set before the feed appears.
    var analyticsSource = "unknown"
    /// Whether this feed is on screen and allowed to play. Pushed feeds are always active.
    private(set) var isActive = true
    /// The clip on screen. Nil on the end page, and until the first clip is showing.
    private var visit: ClipVisitAnalytics?
    private var didTrackOpened = false
    /// Main tab: the viewer moved to another clip.
    var onClipChanged: (() -> Void)?
    /// The clip on screen started (or resumed) playing.
    var onCurrentClipPlaying: (() -> Void)?
    /// The clip on screen is playing, not still loading or buffering.
    var isCurrentClipPlaying: Bool { pages[currentIndex]?.isPlaybackPlaying == true }
    /// Off for a feed reached from Explore, a search, or a tag's list: no search button,
    /// no Explore on the end page, and Clip Details tags don't link. To explore again
    /// the learner goes back to the root. Set before the feed loads.
    var allowsExploring = true
    /// Clip Details still links to a channel's and tags' lists although `allowsExploring`
    /// is off (the saved list). Set before the feed loads.
    var linksFromDetails = false
    /// Line breakdowns open as sheets (`ClipPlayerViewController.presentsBreakdownAsSheet`).
    /// Set before the feed loads.
    var presentsBreakdownAsSheet = false
    /// The current clip's options menu, for a host that shows it in its own navigation bar.
    var currentClipMenu: UIMenu? { pages[currentIndex]?.navigationMenuItem?.menu }

    /// `feedLevel`: the main tab's level (`ClipFeedLevel`), served first; nil = every level.
    init(learnerLevel: Int?, feedLevel: Int? = nil, presentation: Presentation = .pushed) {
        source = ClipFeedSource(learnerLevel: learnerLevel, feedLevel: feedLevel)
        self.presentation = presentation
        super.init(nibName: nil, bundle: nil)
        title = "Feed"
    }

    /// Plays exactly these clips, in order (Clip Details → More From This Video → Play All).
    /// With `startingAt`, opens on that clip and carries on through the rest, wrapping
    /// round to the ones before it (the Feed tab opening on the card you tapped).
    init(clips: [ClipSummary], startingAt start: Int = 0) {
        let start = clips.indices.contains(start) ? start : 0
        source = ClipFeedSource(clips: Array(clips[start...] + clips[..<start]))
        presentation = .pushed
        super.init(nibName: nil, bundle: nil)
        title = "Feed"
    }

    /// Wraps the feed for full-screen presentation from the Feed tab: ✕ to close, and the
    /// clip menu in its own navigation bar.
    static func makePresented(clips: [ClipSummary], startingAt start: Int) -> UINavigationController {
        let feed = ClipFeedViewController(clips: clips, startingAt: start)
        feed.navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close,
            primaryAction: UIAction { [weak feed] _ in feed?.dismiss(animated: true) }
        )
        let nav = UINavigationController(rootViewController: feed)
        nav.modalPresentationStyle = .fullScreen
        return nav
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ExperimentPalette.pageBackground
        navigationItem.largeTitleDisplayMode = .never

        // Moved only by the handoff coordinator, like the dialogue lesson's outer pager.
        pagerScrollView.isPagingEnabled = true
        pagerScrollView.isScrollEnabled = false
        pagerScrollView.showsVerticalScrollIndicator = false
        pagerScrollView.alwaysBounceVertical = false
        pagerScrollView.contentInsetAdjustmentBehavior = .never
        pagerScrollView.clipsToBounds = true
        pagerScrollView.decelerationRate = .fast
        view.addSubview(pagerScrollView)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),
        ])

        spinner.startAnimating()
        Task { await fetchNextBatch() }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(membershipDidChange),
            name: ProMembership.didChangeNotification,
            object: nil
        )
    }

    /// Plays the current clip when the feed comes on screen, pauses it when it leaves.
    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active {
            beginVisitIfNeeded()
            pages[currentIndex]?.startPlayback()
        } else {
            pages[currentIndex]?.pausePlayback()
        }
        restartWatchTimer()
    }

    /// Counts the current clip as watched (`ClipSeenStore`) after it has been on
    /// screen for `ClipSeenStore.watchedAfter`; moving on sooner doesn't count.
    private func restartWatchTimer() {
        watchTimer?.cancel()
        watchTimer = nil
        // A restarted timer throws away a stretch that hasn't reached `watchedAfter`.
        visit?.closeWatchWindow()
        guard isActive, view.window != nil, clips.indices.contains(currentIndex) else { return }
        beginVisitIfNeeded()
        visit?.openWatchWindow()
        let clipID = clips[currentIndex].clipID
        watchTimer = Task {
            try? await Task.sleep(for: ClipSeenStore.watchedAfter)
            guard !Task.isCancelled else { return }
            ClipSeenStore.markSeen(clipID)
            // Without Pro, a watched clip is the free one of the week (no-op with Pro or once spent).
            FreeClipAllowance.grant(clipID)
        }
    }


    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutPages()
    }

    // MARK: - Data

    private func fetchNextBatch() async {
        guard !isFetching else { return }
        isFetching = true
        defer { isFetching = false }
        do {
            let fetched = try await source.nextBatch(count: Self.batchSize)
            spinner.stopAnimating()
            let batch = admit(fetched)
            guard !batch.isEmpty else {
                if clips.isEmpty, fetched.isEmpty { statusLabel.text = "No aligned clips yet." }
                installEndPageIfFinished()
                return
            }
            append(batch)
        } catch {
            spinner.stopAnimating()
            if clips.isEmpty { statusLabel.text = "Couldn’t load clips. \(error.localizedDescription)" }
        }
    }

    private func append(_ batch: [ClipSummary]) {
        statusLabel.text = nil
        let isFirstBatch = clips.isEmpty
        clips.append(contentsOf: batch)
        if isFirstBatch {
            installCoordinator()
            navigationItem.title = nil
        }
        syncPages()
        installEndPageIfFinished()
        // The first batch, or clips landing under a viewer who was on the upsell page.
        if isFirstBatch || (visit == nil && clips.indices.contains(currentIndex)) {
            beginVisitIfNeeded()
            if isActive { pages[currentIndex]?.startPlayback() }
            restartWatchTimer()
            if !isFirstBatch { onClipChanged?() }
        }
    }

    /// Without Pro the feed holds one clip: this week's free one, or the first fetched while it's
    /// unspent. Everything else waits in `heldClips`.
    private func admit(_ fetched: [ClipSummary]) -> [ClipSummary] {
        guard isLocked else { return fetched }
        var allowed: [ClipSummary] = []
        if clips.isEmpty {
            if let grant = FreeClipAllowance.currentGrant {
                allowed = fetched.first { $0.clipID == grant.clipID }.map { [$0] } ?? []
            } else {
                allowed = Array(fetched.prefix(1))
            }
        }
        let allowedIDs = Set(allowed.map(\.clipID))
        heldClips += fetched.filter { !allowedIDs.contains($0.clipID) }
        return allowed
    }

    /// Upgraded while the feed was capped: drop the upsell and carry on with the held clips.
    @objc private func membershipDidChange() {
        guard !isLocked else {
            lockAfterCurrentClip()
            return
        }
        guard endPage is ProUpsellPage else { return }
        endPage?.removeFromSuperview()
        endPage = nil
        coordinator?.replaceInnerScrollViews(innerScrollViews())
        let held = heldClips
        heldClips = []
        if held.isEmpty {
            spinner.startAnimating()
            Task { await fetchNextBatch() }
        } else {
            append(held)
        }
    }

    /// Pro lapsed with clips already admitted: the clip on screen stays, the ones after it go
    /// back to `heldClips`, and the upsell comes next instead of after the whole batch.
    private func lockAfterCurrentClip() {
        guard !(endPage is ProUpsellPage), clips.indices.contains(currentIndex) else { return }
        let cut = currentIndex + 1
        heldClips = Array(clips[cut...]) + heldClips
        clips.removeSubrange(cut...)
        placeholders = placeholders.filter { $0.key < cut }
        // A "that's everything" end page, if the source had run dry.
        endPage?.removeFromSuperview()
        endPage = nil
        syncPages()
        installUpsellPage()
    }

    /// Keeps a clip or two ahead of the viewer.
    private func topUpIfNeeded() {
        guard !isLocked else {
            // Pro lapsed mid-scroll: no more clips, the upsell comes next.
            installEndPageIfFinished()
            return
        }
        guard source.hasMore, clips.count - 1 - currentIndex <= Self.prefetchRemaining else { return }
        Task { await fetchNextBatch() }
    }

    // MARK: - Pages

    private func placeholder(for index: Int) -> UIScrollView {
        if let existing = placeholders[index] { return existing }
        let scrollView = UIScrollView()
        placeholders[index] = scrollView
        return scrollView
    }

    private func innerScrollViews() -> [UIScrollView] {
        clips.indices.map { pages[$0]?.transcriptScrollView ?? placeholder(for: $0) }
            + [endPage].compactMap { $0 }
    }

    /// Adds the end page after the last clip once there are no more to fetch, or the Pro
    /// upsell once the free clip is in (alone, when this week's free clip was spent elsewhere).
    private func installEndPageIfFinished() {
        guard endPage == nil else { return }
        if isLocked {
            installUpsellPage()
            return
        }
        guard !clips.isEmpty, !source.hasMore else { return }
        let endPage = ClipFeedEndPage(isFixedList: source.isFixedList, offersExplore: allowsExploring)
        endPage.onStartOver = { [weak self] in self?.returnToStart() }
        endPage.onExplore = { [weak self] in
            guard let self else { return }
            ClipExplorerViewController.open(from: self)
        }
        self.endPage = endPage
        pagerScrollView.addSubview(endPage)
        layoutPages()
        // The end page scrolls like a transcript, so pulling it down hands back to the last clip.
        coordinator?.replaceInnerScrollViews(innerScrollViews())
    }

    private func installUpsellPage() {
        let upsell = ProUpsellPage()
        upsell.onUpgrade = { [weak self] in
            guard let self else { return }
            ProGate.presentPaywall(from: self, placement: .feedLimit)
        }
        endPage = upsell
        pagerScrollView.addSubview(upsell)
        layoutPages()
        coordinator?.replaceInnerScrollViews(innerScrollViews())
    }

    /// Back to the first clip. A long feed jumps there (behind a crossfade) rather than
    /// scrolling through every clip on the way.
    private func returnToStart() {
        guard currentIndex != 0 else { return }
        UIView.transition(
            with: pagerScrollView,
            duration: 0.3,
            options: [.transitionCrossDissolve, .allowUserInteraction]
        ) { [self] in
            pageDidChange(to: 0)
            coordinator?.settleOnPage(0)
        }
    }

    private func installCoordinator() {
        // Pages need a real height before the coordinator reads the pager's size.
        view.layoutIfNeeded()
        layoutPages()
        syncPages(updatingCoordinator: false)
        let coordinator = NestedVerticalScrollHandoffCoordinator(
            outerScrollView: pagerScrollView,
            innerScrollViews: innerScrollViews(),
            pageCommitThreshold: Self.pageCommitThreshold,
            velocityThreshold: Self.pageVelocityThreshold,
            pageTransitionResistance: Self.pageTransitionResistance
        )
        coordinator.forwardingDelegate = self
        coordinator.onPageChanged = { [weak self] page in
            self?.pageDidChange(to: page)
        }
        self.coordinator = coordinator
    }

    /// Creates players for the current clip and its neighbours, drops the rest.
    private func syncPages(updatingCoordinator: Bool = true) {
        let lower = max(0, currentIndex - Self.liveNeighbors)
        let upper = min(clips.count - 1, currentIndex + Self.liveNeighbors)
        let wanted = lower <= upper ? Set(lower ... upper) : []

        for index in pages.keys where !wanted.contains(index) {
            guard let page = pages.removeValue(forKey: index) else { continue }
            page.willMove(toParent: nil)
            page.view.removeFromSuperview()
            page.removeFromParent()
        }
        for index in wanted.sorted() where pages[index] == nil {
            let clip = clips[index]
            let page = ClipPlayerViewController(clipID: clip.clipID, preview: clip)
            page.isInFeed = true
            page.allowsExploring = allowsExploring
            page.linksFromDetails = linksFromDetails
            page.presentsBreakdownAsSheet = presentsBreakdownAsSheet
            page.analyticsSource = analyticsSource
            page.onFeedPan = { [weak self] pan in
                self?.handleFeedPan(pan)
            }
            page.onPlaybackPlaying = { [weak self, weak page] in
                guard let self, let page, self.pages[self.currentIndex] === page else { return }
                self.onCurrentClipPlaying?()
            }
            addChild(page)
            pagerScrollView.addSubview(page.view)
            page.didMove(toParent: self)
            page.loadViewIfNeeded()
            pages[index] = page
        }
        layoutPages()
        attachVisit()
        if updatingCoordinator {
            // Re-claims the transcripts' delegates for the feed's handoff.
            coordinator?.replaceInnerScrollViews(innerScrollViews())
        }
        syncNavigationItem()
    }

    private func layoutPages() {
        let bounds = view.bounds
        guard bounds.height > 0 else { return }
        pagerScrollView.frame = bounds
        let contentHeight = bounds.height * CGFloat(max(pageCount, 1))
        if pagerScrollView.contentSize != CGSize(width: bounds.width, height: contentHeight) {
            pagerScrollView.contentSize = CGSize(width: bounds.width, height: contentHeight)
        }
        for (index, page) in pages {
            page.feedSafeAreaInsets = view.safeAreaInsets
            let frame = CGRect(x: 0, y: CGFloat(index) * bounds.height, width: bounds.width, height: bounds.height)
            if page.view.frame != frame { page.view.frame = frame }
        }
        if let endPage {
            let frame = CGRect(x: 0, y: CGFloat(clips.count) * bounds.height, width: bounds.width, height: bounds.height)
            if endPage.frame != frame { endPage.frame = frame }
        }
        // The offset is `clip × height`, so a rotation or window resize would leave the
        // pager between two clips: put it back on the current one.
        if lastLayoutHeight > 0, abs(bounds.height - lastLayoutHeight) > 0.5 {
            if let coordinator {
                coordinator.settleOnPage(currentIndex)
            } else {
                pagerScrollView.contentOffset.y = CGFloat(currentIndex) * bounds.height
            }
        }
        lastLayoutHeight = bounds.height
    }
    private var lastLayoutHeight: CGFloat = 0

    // MARK: - Direct drag (outside the transcript)

    /// Past the first clip or the last page, the pager moves this much per point dragged.
    private static let edgeRubberBand: CGFloat = 0.3
    /// Release past this share of a page, or faster than `flickVelocity`, to change clips.
    private static let dragCommitFraction: CGFloat = 0.35
    private static let flickVelocity: CGFloat = 500
    private var dragStartOffsetY: CGFloat = 0

    /// Moves the pager 1:1 with the finger, then springs to the nearest clip
    /// (or the next one on a flick) through the coordinator so page changes fire once.
    private func handleFeedPan(_ pan: UIPanGestureRecognizer) {
        let pageHeight = pagerScrollView.bounds.height
        guard pageHeight > 0, !clips.isEmpty else { return }
        // Measured in the feed's view: the page itself moves under the finger.
        let translation = pan.translation(in: view).y
        switch pan.state {
        case .began:
            pagerScrollView.layer.removeAllAnimations()
            dragStartOffsetY = pagerScrollView.contentOffset.y
        case .changed:
            let maxY = CGFloat(pageCount - 1) * pageHeight
            var y = dragStartOffsetY - translation
            if y < 0 {
                y *= Self.edgeRubberBand
            } else if y > maxY {
                y = maxY + (y - maxY) * Self.edgeRubberBand
            }
            pagerScrollView.contentOffset.y = y
        case .ended, .cancelled, .failed:
            let velocity = pan.state == .ended ? pan.velocity(in: view).y : 0
            let progress = (pagerScrollView.contentOffset.y - CGFloat(currentIndex) * pageHeight) / pageHeight
            var target = currentIndex
            if progress > Self.dragCommitFraction || (progress > 0 && velocity < -Self.flickVelocity) {
                target += 1
            } else if progress < -Self.dragCommitFraction || (progress < 0 && velocity > Self.flickVelocity) {
                target -= 1
            }
            target = min(max(target, 0), pageCount - 1)
            coordinator?.snapToPage(target)
        default:
            break
        }
    }

    private func pageDidChange(to page: Int) {
        guard page != currentIndex, page >= 0, page < pageCount else { return }
        let previous = currentIndex
        pages[previous]?.pausePlayback()
        pages[previous]?.analyticsVisit = nil
        if clips.indices.contains(previous), clips.indices.contains(page) {
            visit?.swiped(direction: page > previous ? "next" : "previous")
        } else {
            visit?.closeWatchWindow()
        }
        visit = nil
        currentIndex = page
        syncPages()
        beginVisitIfNeeded()
        if isActive { pages[page]?.startPlayback() }
        restartWatchTimer()
        topUpIfNeeded()
        onClipChanged?()
    }

    /// Opens a visit for the clip on screen. The end page has none. `already_seen` is
    /// read before this visit can mark the clip, so a first watch stays false.
    private func beginVisitIfNeeded() {
        guard visit == nil, clips.indices.contains(currentIndex) else {
            attachVisit()
            return
        }
        let clip = clips[currentIndex]
        visit = ClipVisitAnalytics(
            clipID: clip.clipID,
            source: analyticsSource,
            jlptLevel: clip.jlptLevel,
            orientation: clip.orientation?.rawValue,
            alreadySeen: ClipSeenStore.contains(clip.clipID)
        )
        attachVisit()
    }

    /// Only the current page holds the visit, so a neighbor's embed can't log playback.
    private func attachVisit() {
        for (index, page) in pages {
            page.analyticsSource = analyticsSource
            page.analyticsVisit = index == currentIndex ? visit : nil
        }
    }

    private func trackOpenedIfNeeded() {
        guard presentation != .mainTab, !didTrackOpened else { return }
        didTrackOpened = true
        Analytics.track(.clipFeedOpened, ["source": analyticsSource])
    }

    /// The clip's options menu lives in the feed's navigation bar (on the main tab, the
    /// main screen's bar reads `currentClipMenu` instead).
    private func syncNavigationItem() {
        guard presentation == .pushed else { return }
        navigationItem.rightBarButtonItems = [
            pages[currentIndex]?.navigationMenuItem,
            allowsExploring ? ClipExplorerViewController.searchBarItem(pushingFrom: self) : nil,
        ].compactMap { $0 }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pages[currentIndex]?.pausePlayback()
        // Leaving the screen (a breakdown, Settings) drops the current stretch, same as
        // cancelling the seen timer. It is not a swipe.
        visit?.closeWatchWindow()
        watchTimer?.cancel()
        watchTimer = nil
    }

    /// Main tab: back from a pushed screen (Settings) with the feed still on screen.
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        trackOpenedIfNeeded()
        if presentation == .mainTab, isActive { pages[currentIndex]?.startPlayback() }
        restartWatchTimer()
    }

    // MARK: - Scroll forwarding (the coordinator is every transcript's delegate)

    private func page(owning scrollView: UIScrollView) -> ClipPlayerViewController? {
        pages.values.first { $0.transcriptScrollView === scrollView }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        page(owning: scrollView)?.scrollViewWillBeginDragging(scrollView)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        page(owning: scrollView)?.scrollViewDidScroll(scrollView)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        page(owning: scrollView)?.scrollViewDidEndDragging(scrollView, willDecelerate: decelerate)
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        page(owning: scrollView)?.scrollViewDidEndDecelerating(scrollView)
    }
}

/// The page after the last clip: says the feed is finished and offers a way on.
/// A scroll view, so the feed's handoff treats it like a clip's transcript: pull it
/// down to go back to the last clip.
private final class ClipFeedEndPage: UIScrollView {
    var onStartOver: (() -> Void)?
    var onExplore: (() -> Void)?

    /// `offersExplore`: false drops the Explore Clips button (a feed reached from Explore).
    init(isFixedList: Bool, offersExplore: Bool) {
        super.init(frame: .zero)
        alwaysBounceVertical = true
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never

        let icon = UIImageView(image: UIImage(
            systemName: "checkmark.circle",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 44, weight: .light)
        ))
        icon.tintColor = .secondaryLabel
        icon.contentMode = .scaleAspectFit

        let title = UILabel()
        title.text = isFixedList ? "That’s Every Clip" : "You’re All Caught Up"
        let titleStyle = UIFont.preferredFont(forTextStyle: .title2).fontDescriptor
        title.font = UIFont(descriptor: titleStyle.withSymbolicTraits(.traitBold) ?? titleStyle, size: 0)
        title.textAlignment = .center
        title.numberOfLines = 0
        title.accessibilityTraits = .header

        let message = UILabel()
        message.text = isFixedList
            ? "You’ve reached the end of this list."
            : "You’ve watched every clip in the feed for now. New clips are added often. Until then, explore clips by level and tag."
        message.font = .preferredFont(forTextStyle: .body)
        message.adjustsFontForContentSizeCategory = true
        message.textColor = .secondaryLabel
        message.textAlignment = .center
        message.numberOfLines = 0

        let explore = Self.makeButton(
            title: "Explore Clips",
            systemImage: "magnifyingglass",
            prominent: !isFixedList
        ) { [weak self] in self?.onExplore?() }
        let startOver = Self.makeButton(
            title: isFixedList ? "Watch Again" : "Back to First Clip",
            systemImage: isFixedList ? "arrow.counterclockwise" : "arrow.up",
            prominent: isFixedList
        ) { [weak self] in self?.onStartOver?() }
        let buttons = UIStackView(arrangedSubviews: !offersExplore ? [startOver] : isFixedList ? [startOver, explore] : [explore, startOver])
        buttons.axis = .vertical
        buttons.spacing = 12
        buttons.alignment = .fill

        let stack = UIStackView(arrangedSubviews: [icon, title, message, buttons])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        stack.setCustomSpacing(16, after: icon)
        stack.setCustomSpacing(28, after: message)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            // One screen tall, so it never scrolls on its own: any drag is a handoff.
            contentLayoutGuide.widthAnchor.constraint(equalTo: frameLayoutGuide.widthAnchor),
            contentLayoutGuide.heightAnchor.constraint(equalTo: frameLayoutGuide.heightAnchor),
            stack.centerYAnchor.constraint(equalTo: contentLayoutGuide.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: contentLayoutGuide.leadingAnchor, constant: 40),
            stack.trailingAnchor.constraint(equalTo: contentLayoutGuide.trailingAnchor, constant: -40),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
            title.widthAnchor.constraint(equalTo: stack.widthAnchor),
            message.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func makeButton(
        title: String,
        systemImage: String,
        prominent: Bool,
        action: @escaping () -> Void
    ) -> UIButton {
        var config: UIButton.Configuration = prominent ? .prominentGlass() : .glass()
        config.title = title
        config.image = UIImage(systemName: systemImage)
        config.imagePadding = 8
        config.buttonSize = .large
        config.cornerStyle = .capsule
        return UIButton(configuration: config, primaryAction: UIAction { _ in action() })
    }
}
