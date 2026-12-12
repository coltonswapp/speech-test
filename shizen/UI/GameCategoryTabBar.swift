//
//  GameCategoryTabBar.swift
//  shizen
//
//  Category tabs synced to a paging content scroll view. The strip itself doesn't
//  swipe: tap a tab, or grab the selected pill and drag it across the tabs like a
//  segmented control's thumb. On release the pill snaps to the nearest tab and the
//  strip re-centers on it.
//  Press and hold, then slide sideways, to scrub the configured hold options.
//

import InteractionKit
import UIKit

protocol GameCategoryTabBarDelegate: AnyObject {
    func tabBar(_ tabBar: GameCategoryTabBar, didSelectTabAt index: Int)
    func tabBar(_ tabBar: GameCategoryTabBar, didScrollToPageProgress progress: CGFloat)
    func tabBarDidEndScrolling(_ tabBar: GameCategoryTabBar)
    /// A long-press scrub committed a new hold option. Index matches `setHoldOptions`.
    func tabBar(_ tabBar: GameCategoryTabBar, didSelectHoldOptionAt index: Int)
}

final class GameCategoryTabBar: UIView {

    /// Fixed height from Auto Layout; pair with the host safe-area top inset for scroll underlap.
    static let layoutHeight: CGFloat = 44

    weak var delegate: GameCategoryTabBarDelegate?

    /// Long-press presents this menu. Return nil to leave the press unused.
    var contextMenuProvider: (() -> UIMenu?)?

    private(set) var selectedIndex: Int = 0
    private(set) var showsInactiveTabs = true
    private var titles: [String] = []
    private var badges: [String?] = []
    private var restingTitles: [String] = []
    private var restingBadges: [String?] = []
    private var restingSelectedIndex: Int = 0
    private var showsInactiveTabsBeforeHold = true
    private var holdTitles: [String] = []
    private var holdSelectedIndex: Int = 0
    private var holdBadgeTabIndex: Int?
    private var isHoldMode = false
    private var suppressTabSelection = false
    private var holdOriginX: CGFloat = 0
    private var holdOriginIndex: Int = 0
    private var isProgrammaticScroll = false
    private var suspendSelectionSyncFromScroll = false
    private var pageProgressTracking: CGFloat = 0
    /// The pill is being dragged, or springing back after one: it no longer sits at the
    /// bar's center, so scroll and layout callbacks must leave it alone.
    private var isLensActive = false
    /// Bumped per drag so a stale settle completion can't end a newer drag.
    private var lensGeneration = 0
    /// Content-space x of the pill's center when the drag began.
    private var lensStartContentX: CGFloat = 0
    private var lensHapticIndex = 0
    /// Screen-space x (in the strip's bounds) of the pill's center when the drag began.
    private var lensStartScreenX: CGFloat = 0
    private var lensTranslationX: CGFloat = 0
    private var lensDisplayLink: CADisplayLink?
    private var lensLastTick: CFTimeInterval = 0
    private let lensHaptic = UISelectionFeedbackGenerator()

    private static let pillHeight: CGFloat = 36
    private static let snapAnimationDuration: TimeInterval = 0.22
    private static let itemSpacing: CGFloat = 8
    /// The pill grows slightly while held, like a lifted tab bar lens.
    private static let lensLiftScale: CGFloat = 1.1
    /// Fraction of drag past the first or last tab the pill follows.
    private static let lensRubberBand: CGFloat = 0.25
    /// Distance from either bar edge where a held pill starts nudging the strip along.
    private static let lensEdgeZone: CGFloat = 72
    /// Strip scroll speed (pt/s) when the pill is pushed fully into an edge zone.
    private static let lensEdgeMaxSpeed: CGFloat = 520
    /// Horizontal travel that advances one hold option while the finger is down.
    private static let holdStepWidth: CGFloat = 56

    private let scrollEdgeInteraction: UIScrollEdgeElementContainerInteraction = {
        let interaction = UIScrollEdgeElementContainerInteraction()
        interaction.edge = .top
        return interaction
    }()

    private let pillGlass: UIVisualEffectView = {
        let glass = LiquidGlassEffectView.makeContainer()
        glass.isUserInteractionEnabled = false
        LiquidGlassEffectView.applyCapsuleStyle(to: glass, cornerRadius: pillHeight / 2)
        return glass
    }()

    private lazy var collectionView: UICollectionView = {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumInteritemSpacing = Self.itemSpacing
        layout.minimumLineSpacing = Self.itemSpacing
        let cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        cv.translatesAutoresizingMaskIntoConstraints = false
        cv.backgroundColor = .clear
        cv.showsHorizontalScrollIndicator = false
        // Only moved programmatically: the pill drag, taps, and the pager drive it.
        cv.isScrollEnabled = false
        cv.delegate = self
        cv.dataSource = self
        cv.register(TabCell.self, forCellWithReuseIdentifier: TabCell.reuseID)
        return cv
    }()

    private lazy var holdGesture: UILongPressGestureRecognizer = {
        let gesture = UILongPressGestureRecognizer(target: self, action: #selector(handleHold(_:)))
        gesture.minimumPressDuration = 0.42
        gesture.allowableMovement = 14
        gesture.isEnabled = false
        return gesture
    }()

    private lazy var lensPanGesture: UIPanGestureRecognizer = {
        let gesture = UIPanGestureRecognizer(target: self, action: #selector(handleLensPan(_:)))
        gesture.maximumNumberOfTouches = 1
        return gesture
    }()

    init(titles: [String], initialSelectedIndex: Int = 0) {
        self.titles = titles
        self.restingTitles = titles
        let clampedInitial = max(0, min(initialSelectedIndex, max(titles.count - 1, 0)))
        self.selectedIndex = clampedInitial
        self.restingSelectedIndex = clampedInitial
        self.pageProgressTracking = CGFloat(clampedInitial)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(pillGlass)
        addSubview(collectionView)
        collectionView.addInteraction(UIContextMenuInteraction(delegate: self))
        addGestureRecognizer(holdGesture)
        addGestureRecognizer(lensPanGesture)
        addInteraction(scrollEdgeInteraction)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomAnchor),
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            heightAnchor.constraint(equalToConstant: Self.layoutHeight),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The section insets (which center the first and last tabs) and every offset come
        // from the strip's width, but a flow layout doesn't re-ask for insets when only its
        // bounds change: after a rotation or window resize, rebuild it before re-centering.
        let width = collectionView.bounds.width
        if abs(width - lastLayoutWidth) > 0.5 {
            lastLayoutWidth = width
            collectionView.collectionViewLayout.invalidateLayout()
            collectionView.layoutIfNeeded()
        }
        guard !isHoldMode, !isLensActive else { return }
        syncScrollPositionToSelection(animated: false)
    }
    private var lastLayoutWidth: CGFloat = 0

    func selectTab(at index: Int, animated: Bool, playHaptic: Bool = true) {
        guard index >= 0, index < titles.count, !isLensActive else { return }
        let indexChanged = index != selectedIndex
        selectedIndex = index
        pageProgressTracking = CGFloat(index)
        if indexChanged, playHaptic {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        if animated {
            suspendSelectionSyncFromScroll = true
        }
        scrollToPageProgress(CGFloat(index), animated: animated)
        if !animated {
            suspendSelectionSyncFromScroll = false
            updatePillAndLabels(progress: CGFloat(index))
        }
    }

    /// Keeps the collection view centered on the selected tab once layout metrics are valid.
    func syncScrollPositionToSelection(animated: Bool) {
        guard collectionView.numberOfItems(inSection: 0) > 0, !titles.isEmpty else { return }
        collectionView.layoutIfNeeded()
        let progress = max(0, min(pageProgressTracking, CGFloat(titles.count - 1)))
        selectedIndex = max(0, min(Int(round(progress)), titles.count - 1))
        scrollToPageProgress(progress, animated: animated)
        updatePillAndLabels(progress: progress)
    }

    /// Collapses unselected tabs while reading; expand again via vertical scroll-up or horizontal interaction.
    func setShowsInactiveTabs(_ shows: Bool, animated: Bool) {
        guard showsInactiveTabs != shows else { return }
        showsInactiveTabs = shows

        let apply = { self.applyInactiveTabVisibility() }

        if animated {
            UIView.animate(
                withDuration: 0.32,
                delay: 0,
                options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState],
                animations: apply
            )
        } else {
            apply()
        }

        if !shows {
            setPageProgress(CGFloat(selectedIndex), animated: animated)
        }
    }

    /// Connects the tab bar to the active page scroll view for the system scroll-edge expansion effect.
    func setScrollEdgeScrollView(_ scrollView: UIScrollView?) {
        scrollEdgeInteraction.scrollView = scrollView
    }

    func setTitle(_ title: String, at index: Int) {
        guard titles.indices.contains(index), titles[index] != title else { return }
        titles[index] = title
        collectionView.reloadData()
        collectionView.collectionViewLayout.invalidateLayout()
        syncScrollPositionToSelection(animated: false)
    }

    /// Long-press the bar, then slide sideways, to scrub between these options.
    /// The committed option is shown as a badge on `badgeTabIndex`.
    func setHoldOptions(_ titles: [String], selectedIndex: Int, badgeTabIndex: Int) {
        holdTitles = titles
        holdSelectedIndex = max(0, min(selectedIndex, max(titles.count - 1, 0)))
        holdBadgeTabIndex = badgeTabIndex
        holdGesture.isEnabled = titles.count > 1
        applyHoldBadgeToResting()
        guard !isHoldMode else { return }
        badges = restingBadges
        collectionView.reloadData()
        collectionView.collectionViewLayout.invalidateLayout()
    }

    func setPageProgress(_ progress: CGFloat, animated: Bool) {
        guard !titles.isEmpty, !isLensActive else { return }
        let clamped = max(0, min(progress, CGFloat(titles.count - 1)))
        pageProgressTracking = clamped
        scrollToPageProgress(clamped, animated: animated)
    }

    private func scrollToPageProgress(_ progress: CGFloat, animated: Bool) {
        guard let offsetX = contentOffsetX(forPageProgress: progress) else { return }
        let cv = collectionView
        isProgrammaticScroll = true
        let offsetChanged = abs(cv.contentOffset.x - offsetX) > 0.5
        let actuallyAnimate = animated && offsetChanged
        if actuallyAnimate {
            animateContentOffset(to: CGPoint(x: offsetX, y: 0))
        } else {
            cv.contentOffset.x = offsetX
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isProgrammaticScroll = false
                self.suspendSelectionSyncFromScroll = false
            }
        }
    }

    private func animateContentOffset(to offset: CGPoint) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(Self.snapAnimationDuration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        collectionView.setContentOffset(offset, animated: true)
        CATransaction.commit()
    }

    private func contentOffsetX(forPageProgress progress: CGFloat) -> CGFloat? {
        guard let range = contentOffsetRangeX() else { return nil }
        let centerX = centerXInContent(forPageProgress: progress)
        let offsetX = centerX - collectionView.bounds.width / 2
        return min(max(range.min, offsetX), range.max)
    }

    private func centerXInContent(forPageProgress progress: CGFloat) -> CGFloat {
        let count = titles.count
        guard count > 0 else { return 0 }
        let widths = itemWidths()
        let leftInset = collectionView.bounds.width / 2 - widths[0] / 2
        let spacing = Self.itemSpacing
        func centerOfItem(_ i: Int) -> CGFloat {
            var x = leftInset
            for j in 0..<i { x += widths[j] + spacing }
            return x + widths[i] / 2
        }
        let idx = min(Int(progress), count - 1)
        let t = progress - CGFloat(idx)
        if idx >= count - 1 || t <= 0 {
            return centerOfItem(idx)
        }
        let c0 = centerOfItem(idx)
        let c1 = centerOfItem(idx + 1)
        return c0 + t * (c1 - c0)
    }

    private func cellWidth(at index: Int) -> CGFloat {
        cellWidth(for: titles[index], badge: badgeText(at: index))
    }

    private func itemWidths() -> [CGFloat] {
        titles.indices.map { cellWidth(at: $0) }
    }

    private func badgeText(at index: Int) -> String? {
        guard badges.indices.contains(index) else { return nil }
        guard let badge = badges[index], !badge.isEmpty else { return nil }
        return badge
    }

    private func cellWidth(for title: String, badge: String?) -> CGFloat {
        let titleWidth = (title as NSString).size(withAttributes: [.font: TabCell.selectedFont]).width
        let badgeWidth: CGFloat
        if let badge, !badge.isEmpty {
            badgeWidth = 6 + (badge as NSString).size(withAttributes: [.font: TabCell.badgeFont]).width
        } else {
            badgeWidth = 0
        }
        return titleWidth + badgeWidth + 32
    }

    private func applyHoldBadgeToResting() {
        if restingBadges.count != restingTitles.count {
            restingBadges = Array(repeating: nil, count: restingTitles.count)
        }
        guard let tab = holdBadgeTabIndex,
              restingBadges.indices.contains(tab),
              holdTitles.indices.contains(holdSelectedIndex)
        else { return }
        restingBadges[tab] = holdTitles[holdSelectedIndex]
    }

    @objc private func handleHold(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            beginHold(at: gesture.location(in: self))
        case .changed:
            updateHold(at: gesture.location(in: self))
        case .ended:
            endHold(commit: true)
        case .cancelled, .failed:
            endHold(commit: false)
        default:
            break
        }
    }

    private func beginHold(at location: CGPoint) {
        guard !isHoldMode, holdTitles.count > 1 else { return }
        restingSelectedIndex = selectedIndex
        showsInactiveTabsBeforeHold = showsInactiveTabs
        holdOriginX = location.x
        holdOriginIndex = holdSelectedIndex
        isHoldMode = true
        suppressTabSelection = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        showsInactiveTabs = true
        replaceDisplayedItems(
            titles: holdTitles,
            badges: Array(repeating: nil, count: holdTitles.count),
            selectedIndex: holdSelectedIndex,
            animated: true
        )
    }

    private func updateHold(at location: CGPoint) {
        guard isHoldMode, !holdTitles.isEmpty else { return }
        let steps = Int((location.x - holdOriginX) / Self.holdStepWidth)
        let index = max(0, min(holdOriginIndex + steps, holdTitles.count - 1))
        guard index != holdSelectedIndex else { return }
        holdSelectedIndex = index
        selectTab(at: index, animated: true)
    }

    private func endHold(commit: Bool) {
        guard isHoldMode else { return }
        let committedIndex = commit ? holdSelectedIndex : holdOriginIndex
        let changed = commit && committedIndex != holdOriginIndex
        holdSelectedIndex = committedIndex
        applyHoldBadgeToResting()
        replaceDisplayedItems(
            titles: restingTitles,
            badges: restingBadges,
            selectedIndex: restingSelectedIndex,
            animated: true
        )
        if showsInactiveTabs != showsInactiveTabsBeforeHold {
            setShowsInactiveTabs(showsInactiveTabsBeforeHold, animated: true)
        }
        isHoldMode = false
        DispatchQueue.main.async { [weak self] in
            self?.suppressTabSelection = false
        }
        if changed {
            delegate?.tabBar(self, didSelectHoldOptionAt: committedIndex)
        }
    }

    private func selectHoldOptionFromAccessibility(_ index: Int) {
        guard holdTitles.indices.contains(index), index != holdSelectedIndex else { return }
        holdSelectedIndex = index
        applyHoldBadgeToResting()
        badges = restingBadges
        collectionView.reloadData()
        collectionView.collectionViewLayout.invalidateLayout()
        collectionView.layoutIfNeeded()
        syncScrollPositionToSelection(animated: false)
        delegate?.tabBar(self, didSelectHoldOptionAt: index)
    }

    private func replaceDisplayedItems(
        titles: [String],
        badges: [String?],
        selectedIndex: Int,
        animated: Bool
    ) {
        self.titles = titles
        self.badges = badges
        let clamped = max(0, min(selectedIndex, max(titles.count - 1, 0)))
        self.selectedIndex = clamped
        pageProgressTracking = CGFloat(clamped)
        let apply = {
            self.collectionView.reloadData()
            self.collectionView.collectionViewLayout.invalidateLayout()
            self.collectionView.layoutIfNeeded()
            self.scrollToPageProgress(CGFloat(clamped), animated: false)
            self.updatePillAndLabels(progress: CGFloat(clamped))
        }
        if animated {
            UIView.transition(
                with: collectionView,
                duration: 0.18,
                options: [.transitionCrossDissolve, .allowUserInteraction],
                animations: apply
            )
        } else {
            apply()
        }
    }

    private func contentOffsetRangeX() -> (min: CGFloat, max: CGFloat)? {
        let cv = collectionView
        guard !titles.isEmpty, cv.bounds.width > 0 else { return nil }
        let contentWidth = max(cv.contentSize.width, estimatedContentWidth())
        let maxOffset = max(0, contentWidth - cv.bounds.width)
        return (0, maxOffset)
    }

    private func estimatedContentWidth() -> CGFloat {
        guard !titles.isEmpty, collectionView.bounds.width > 0 else { return 0 }
        let widths = itemWidths()
        let spacing = Self.itemSpacing
        let leftInset = collectionView.bounds.width / 2 - widths[0] / 2
        let rightInset = collectionView.bounds.width / 2 - widths[widths.count - 1] / 2
        let cellsWidth = widths.reduce(0, +) + spacing * CGFloat(max(widths.count - 1, 0))
        return leftInset + cellsWidth + rightInset
    }

    /// Pill width at `progress`, interpolated between neighboring tabs.
    private func pillWidth(forProgress progress: CGFloat) -> CGFloat {
        let count = titles.count
        guard count > 0 else { return 0 }
        let clamped = max(0, min(progress, CGFloat(count - 1)))
        let widths = itemWidths()
        let i = min(Int(clamped), count - 1)
        let t = clamped - CGFloat(i)
        if i >= count - 1 || t <= 0 { return widths[i] }
        return widths[i] + t * (widths[i + 1] - widths[i])
    }

    /// `lensCenterX` (in this view's space) places the pill off-center during a drag;
    /// nil keeps it at the bar's center, where the selected tab rests.
    private func updatePillAndLabels(progress: CGFloat, lensCenterX: CGFloat? = nil) {
        guard !titles.isEmpty, bounds.width > 0 else { return }
        let count = titles.count
        let clamped = max(0, min(progress, CGFloat(count - 1)))
        let height = Self.pillHeight
        pillGlass.bounds = CGRect(x: 0, y: 0, width: pillWidth(forProgress: clamped), height: height)
        pillGlass.center = CGPoint(x: lensCenterX ?? bounds.midX, y: bounds.midY)
        pillGlass.layer.cornerRadius = height / 2
        for cell in collectionView.visibleCells {
            guard
                let tabCell = cell as? TabCell,
                let indexPath = collectionView.indexPath(for: cell)
            else { continue }
            tabCell.setSelectedness(selectedness(forItem: indexPath.item, progress: clamped))
        }
        applyInactiveTabVisibility()
    }

    private func applyInactiveTabVisibility() {
        let inactiveAlpha: CGFloat = showsInactiveTabs ? 1 : 0
        for cell in collectionView.visibleCells {
            guard let indexPath = collectionView.indexPath(for: cell) else { continue }
            let isActive = indexPath.item == selectedIndex
            cell.alpha = isActive ? 1 : inactiveAlpha
            cell.isUserInteractionEnabled = showsInactiveTabs || isActive
        }
    }

    // MARK: Pill drag

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === lensPanGesture else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        guard !isHoldMode, titles.count > 1 else { return false }
        let translation = lensPanGesture.translation(in: self)
        guard abs(translation.x) > abs(translation.y) else { return false }
        // Only a drag that starts on the selected pill moves it, as with a segmented control.
        let start = CGPoint(
            x: lensPanGesture.location(in: self).x - translation.x,
            y: lensPanGesture.location(in: self).y - translation.y
        )
        return pillGlass.frame.insetBy(dx: -10, dy: -6).contains(start)
    }

    @objc private func handleLensPan(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            beginLensDrag()
            updateLensDrag(translationX: gesture.translation(in: self).x)
        case .changed:
            updateLensDrag(translationX: gesture.translation(in: self).x)
        case .ended, .cancelled, .failed:
            endLensDrag()
        default:
            break
        }
    }

    private func beginLensDrag() {
        lensGeneration += 1
        isLensActive = true
        // Stop any in-flight animated scroll so it doesn't fight the drag.
        collectionView.setContentOffset(collectionView.contentOffset, animated: false)
        isProgrammaticScroll = false
        suspendSelectionSyncFromScroll = false
        lensStartContentX = centerXInContent(forPageProgress: pageProgressTracking)
        lensStartScreenX = lensStartContentX - collectionView.contentOffset.x
        lensTranslationX = 0
        startLensDisplayLink()
        lensHapticIndex = selectedIndex
        lensHaptic.prepare()
        setShowsInactiveTabs(true, animated: true)
        UIView.animate(
            withDuration: 0.3,
            delay: 0,
            usingSpringWithDamping: 0.7,
            initialSpringVelocity: 0,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.pillGlass.transform = CGAffineTransform(scaleX: Self.lensLiftScale, y: Self.lensLiftScale)
        }
    }

    private func updateLensDrag(translationX: CGFloat) {
        lensTranslationX = translationX
        applyLensPosition()
    }

    private func startLensDisplayLink() {
        lensDisplayLink?.invalidate()
        lensLastTick = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(lensDisplayLinkTick(_:)))
        link.add(to: .main, forMode: .common)
        lensDisplayLink = link
    }

    private func stopLensDisplayLink() {
        lensDisplayLink?.invalidate()
        lensDisplayLink = nil
    }

    /// While the pill sits near an edge the strip keeps scrolling that way, faster the
    /// deeper into the edge zone it is, so far-away tabs come into reach without letting go.
    @objc private func lensDisplayLinkTick(_ link: CADisplayLink) {
        guard isLensActive else { return stopLensDisplayLink() }
        let dt = min(link.timestamp - lensLastTick, 1.0 / 20.0)
        lensLastTick = link.timestamp
        guard dt > 0, let range = contentOffsetRangeX() else { return }
        let cv = collectionView
        let rawScreenX = lensStartScreenX + lensTranslationX
        let zone = Self.lensEdgeZone
        let leftDepth = max(0, min(1, (zone - rawScreenX) / zone))
        let rightDepth = max(0, min(1, (rawScreenX - (cv.bounds.width - zone)) / zone))
        let depth = rightDepth - leftDepth
        guard depth != 0 else { return }
        let eased = depth * abs(depth)
        let newOffset = min(max(cv.contentOffset.x + eased * Self.lensEdgeMaxSpeed * CGFloat(dt), range.min), range.max)
        guard abs(newOffset - cv.contentOffset.x) > 0.01 else { return }
        cv.contentOffset.x = newOffset
        applyLensPosition()
    }

    /// Places the pill under the finger (in screen space) and reads the tab progress from
    /// where that lands in the scrolled content.
    private func applyLensPosition() {
        guard isLensActive, !titles.isEmpty else { return }
        let cv = collectionView
        let first = centerXInContent(forPageProgress: 0)
        let last = centerXInContent(forPageProgress: CGFloat(titles.count - 1))
        let margin = pillWidth(forProgress: pageProgressTracking) / 2 + 4
        let screenX = min(max(lensStartScreenX + lensTranslationX, margin), max(margin, cv.bounds.width - margin))
        var lensX = screenX + cv.contentOffset.x
        if lensX < first {
            lensX = first - (first - lensX) * Self.lensRubberBand
        } else if lensX > last {
            lensX = last + (lensX - last) * Self.lensRubberBand
        }
        let clampedX = min(max(lensX, first), last)
        let progress = pageProgress(forContentOffsetX: clampedX - cv.bounds.width / 2)

        pageProgressTracking = progress
        let nearest = max(0, min(Int(round(progress)), titles.count - 1))
        selectedIndex = nearest
        updatePillAndLabels(progress: progress, lensCenterX: cv.frame.minX + lensX - cv.contentOffset.x)
        if nearest != lensHapticIndex {
            lensHapticIndex = nearest
            lensHaptic.selectionChanged()
            lensHaptic.prepare()
        }
        delegate?.tabBar(self, didScrollToPageProgress: progress)
    }

    private func endLensDrag() {
        guard isLensActive, !titles.isEmpty else { return }
        stopLensDisplayLink()
        let index = max(0, min(Int(round(pageProgressTracking)), titles.count - 1))
        selectedIndex = index
        pageProgressTracking = CGFloat(index)
        let targetOffsetX = contentOffsetX(forPageProgress: CGFloat(index)) ?? collectionView.contentOffset.x
        let generation = lensGeneration
        // The pages followed the drag; snap them to the tab the pill landed on.
        delegate?.tabBar(self, didSelectTabAt: index)
        UIView.animate(
            withDuration: 0.4,
            delay: 0,
            usingSpringWithDamping: 0.82,
            initialSpringVelocity: 0,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.collectionView.contentOffset.x = targetOffsetX
            self.pillGlass.transform = .identity
            self.updatePillAndLabels(progress: CGFloat(index))
        } completion: { [weak self] _ in
            guard let self, self.lensGeneration == generation else { return }
            self.isLensActive = false
            self.delegate?.tabBarDidEndScrolling(self)
        }
    }

    private func selectedness(forItem item: Int, progress: CGFloat) -> CGFloat {
        let distance = abs(CGFloat(item) - progress)
        return max(0, min(1, 1 - distance))
    }

    private func pageProgressFromContentOffset() -> CGFloat {
        pageProgress(forContentOffsetX: collectionView.contentOffset.x)
    }

    private func pageProgress(forContentOffsetX offsetX: CGFloat) -> CGFloat {
        let cv = collectionView
        let centerX = offsetX + cv.bounds.width / 2
        let widths = itemWidths()
        guard !widths.isEmpty else { return 0 }
        let leftInset = cv.bounds.width / 2 - widths[0] / 2
        let spacing = Self.itemSpacing
        func centerOfItem(_ i: Int) -> CGFloat {
            var x = leftInset
            for j in 0..<i { x += widths[j] + spacing }
            return x + widths[i] / 2
        }
        if centerX <= centerOfItem(0) { return 0 }
        for i in 0..<(widths.count - 1) {
            let c0 = centerOfItem(i)
            let c1 = centerOfItem(i + 1)
            if centerX <= c1 {
                let t = (centerX - c0) / (c1 - c0)
                return CGFloat(i) + max(0, min(1, t))
            }
        }
        return CGFloat(widths.count - 1)
    }
}

// MARK: - Context menu

extension GameCategoryTabBar: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let menu = contextMenuProvider?() else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            menu
        }
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        pillMenuPreview()
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        pillMenuPreview()
    }

    private func pillMenuPreview() -> UITargetedPreview? {
        guard pillGlass.frame.width > 0, pillGlass.frame.height > 0 else { return nil }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(
            roundedRect: pillGlass.frame,
            cornerRadius: pillGlass.bounds.height / 2
        )
        return UITargetedPreview(view: self, parameters: parameters)
    }
}

// MARK: - UICollectionViewDataSource

extension GameCategoryTabBar: UICollectionViewDataSource {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        titles.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: TabCell.reuseID, for: indexPath) as! TabCell
        let badge = badgeText(at: indexPath.item)
        cell.configure(title: titles[indexPath.item], badge: badge)
        let progress = pageProgressFromContentOffset()
        cell.setSelectedness(selectedness(forItem: indexPath.item, progress: progress))
        let isActive = indexPath.item == selectedIndex
        cell.alpha = showsInactiveTabs || isActive ? 1 : 0
        cell.isUserInteractionEnabled = showsInactiveTabs || isActive
        if indexPath.item == holdBadgeTabIndex, !holdTitles.isEmpty, !isHoldMode {
            cell.accessibilityHint = "Hold and slide sideways to switch lesson level"
            cell.accessibilityCustomActions = holdTitles.enumerated().map { index, title in
                UIAccessibilityCustomAction(name: "\(title) lessons") { [weak self] _ in
                    self?.selectHoldOptionFromAccessibility(index)
                    return true
                }
            }
        } else {
            cell.accessibilityHint = nil
            cell.accessibilityCustomActions = nil
        }
        return cell
    }
}

// MARK: - UICollectionViewDelegate

extension GameCategoryTabBar: UICollectionViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // During a pill drag the drag handler places the pill and reports progress itself.
        guard scrollView === collectionView, !isLensActive else { return }
        let progress = pageProgressFromContentOffset()
        let clampedProgress = max(0, min(progress, CGFloat(titles.count - 1)))
        if !isHoldMode {
            pageProgressTracking = clampedProgress
        }
        updatePillAndLabels(progress: clampedProgress)
        let newIndex = Int(round(clampedProgress))
        let clamped = max(0, min(newIndex, titles.count - 1))
        if !isHoldMode, !suspendSelectionSyncFromScroll, clamped != selectedIndex {
            selectedIndex = clamped
        }
        if !isProgrammaticScroll, !isHoldMode {
            delegate?.tabBar(self, didScrollToPageProgress: clampedProgress)
        }
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        if scrollView === collectionView, !isLensActive {
            isProgrammaticScroll = false
            suspendSelectionSyncFromScroll = false
            delegate?.tabBarDidEndScrolling(self)
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard !isHoldMode, !suppressTabSelection, !isLensActive else { return }
        guard indexPath.item != selectedIndex else { return }
        selectedIndex = indexPath.item
        pageProgressTracking = CGFloat(indexPath.item)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        isProgrammaticScroll = true
        suspendSelectionSyncFromScroll = true
        scrollToPageProgress(CGFloat(indexPath.item), animated: true)
        delegate?.tabBar(self, didSelectTabAt: indexPath.item)
    }
}

// MARK: - UICollectionViewDelegateFlowLayout

extension GameCategoryTabBar: UICollectionViewDelegateFlowLayout {
    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        return CGSize(width: cellWidth(at: indexPath.item), height: 36)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        insetForSectionAt section: Int
    ) -> UIEdgeInsets {
        guard !titles.isEmpty, collectionView.bounds.width > 0 else {
            return UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        }
        let w0 = cellWidth(at: 0)
        let wLast = cellWidth(at: titles.count - 1)
        let half = collectionView.bounds.width / 2
        let leftInset = half - w0 / 2
        let rightInset = half - wLast / 2
        return UIEdgeInsets(top: 4, left: leftInset, bottom: 4, right: rightInset)
    }
}

// MARK: - Tab Cell

private final class TabCell: UICollectionViewCell {
    static let reuseID = "GameCategoryTabCell"
    private static let fontSize: CGFloat = 14
    private static let minWeight = UIFont.Weight.regular.rawValue
    private static let maxWeight = UIFont.Weight.bold.rawValue
    /// Widest tab label metric (bold) for cell sizing.
    static let selectedFont = UIFont.systemFont(ofSize: fontSize, weight: .bold)
    static let badgeFont = UIFont.systemFont(ofSize: 12, weight: .semibold)

    private let titleLabel: UILabel = {
        let label = UILabel()
        label.font = TabCell.font(forSelectedness: 0)
        label.textAlignment = .center
        return label
    }()

    private let badgeLabel: UILabel = {
        let label = UILabel()
        label.font = TabCell.badgeFont
        label.textColor = .tertiaryLabel
        label.isHidden = true
        return label
    }()

    private lazy var row: UIStackView = {
        let stack = UIStackView(arrangedSubviews: [titleLabel, badgeLabel])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    static func font(forSelectedness amount: CGFloat) -> UIFont {
        let clamped = max(0, min(1, amount))
        let weightValue = minWeight + (maxWeight - minWeight) * clamped
        return UIFont.systemFont(ofSize: fontSize, weight: UIFont.Weight(weightValue))
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            row.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String, badge: String?) {
        titleLabel.text = title
        badgeLabel.text = badge
        badgeLabel.isHidden = badge == nil
        if let badge {
            accessibilityLabel = "\(title), \(badge)"
        } else {
            accessibilityLabel = title
        }
    }

    func setSelectedness(_ amount: CGFloat) {
        let clamped = max(0, min(1, amount))
        titleLabel.textColor = TabCell.blend(from: .secondaryLabel, to: .label, t: clamped)
        badgeLabel.textColor = TabCell.blend(from: .tertiaryLabel, to: .secondaryLabel, t: clamped)
        titleLabel.font = Self.font(forSelectedness: clamped)
    }

    private static func blend(from a: UIColor, to b: UIColor, t: CGFloat) -> UIColor {
        var ar: CGFloat = 0, ag: CGFloat = 0, ab: CGFloat = 0, aa: CGFloat = 0
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        a.getRed(&ar, green: &ag, blue: &ab, alpha: &aa)
        b.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        return UIColor(
            red: ar + (br - ar) * t,
            green: ag + (bg - ag) * t,
            blue: ab + (bb - ab) * t,
            alpha: aa + (ba - aa) * t
        )
    }
}
