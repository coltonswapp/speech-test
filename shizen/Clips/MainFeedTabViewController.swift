//
//  MainFeedTabViewController.swift
//  shizen
//
//  The clip feed as a main-screen tab. It starts as a page like the others, under the
//  category tab bar, playing the current clip. After a few seconds of the clip actually
//  playing (or right away, from the expand button in the main navigation bar) it fades
//  into the full feed:
//  the tab bar fades out, side-swiping between tabs turns off, and settings swaps for the
//  clip menu. The collapse button comes back out.
//
//  The feed is built the first time the tab becomes active, so launch loads no players.
//  It serves the learner's level (`ClipFeedLevel`) and is rebuilt when that changes.
//

import UIKit

final class MainFeedTabViewController: UIViewController {

    /// How long a clip has to play before the feed goes immersive. The countdown starts
    /// only once the video is playing: a clip still loading never locks side-swiping.
    static let immersiveDelay: TimeInterval = 2.5
    static let immersiveFadeDuration: TimeInterval = 0.6
    /// Extra room under the navigation bar when immersive, before the clip's info line.
    static let immersiveTopPadding: CGFloat = 8

    /// Height of the floating category tab bar the feed sits under when not immersive.
    var topOverlayHeight: CGFloat = 0 {
        didSet { applySafeArea() }
    }
    /// Asks the main screen to switch its chrome to the immersive feed (true) or back
    /// (false). Called inside the fade's animation block.
    var onImmersiveChange: ((Bool) -> Void)?

    /// The current clip's options, for the main navigation bar while immersive. Built when
    /// opened, so it always follows the clip on screen.
    var currentClipMenu: UIMenu? { feed?.currentClipMenu }
    /// The clip on screen changed, so `currentClipMenu` did too.
    var onClipMenuChanged: (() -> Void)?

    private var feed: ClipFeedViewController?
    private(set) var isActive = false
    private(set) var isImmersive = false
    private var immersiveTimer: Timer?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ExperimentPalette.pageBackground
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(feedLevelDidChange),
            name: ClipFeedLevel.didChange,
            object: nil
        )
    }

    /// Called by `MainViewController` when this page becomes (or stops being) the nearest page.
    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active, feed == nil { installFeed() }
        if active { Analytics.track(.clipFeedOpened, ["source": ClipAnalytics.mainTab]) }
        feed?.setActive(active)
        if active {
            scheduleImmersive()
        } else {
            cancelImmersiveTimer()
            if isImmersive { setImmersive(false, animated: false) }
        }
    }

    // MARK: - Immersive

    /// The expand / collapse button in the main navigation bar.
    func toggleImmersive() {
        cancelImmersiveTimer()
        setImmersive(!isImmersive, animated: true)
    }

    /// Starts the countdown if the clip on screen is playing; otherwise waits for
    /// `onCurrentClipPlaying` to call this again.
    private func scheduleImmersive() {
        cancelImmersiveTimer()
        guard isActive, !isImmersive, feed?.isCurrentClipPlaying == true else { return }
        immersiveTimer = Timer.scheduledTimer(withTimeInterval: Self.immersiveDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.immersiveTimerFired() }
        }
    }

    private func cancelImmersiveTimer() {
        immersiveTimer?.invalidate()
        immersiveTimer = nil
    }

    private func immersiveTimerFired() {
        immersiveTimer = nil
        // Paused or buffering since: the next `onCurrentClipPlaying` starts over.
        guard isActive, !isImmersive, view.window != nil, presentedViewController == nil,
              feed?.isCurrentClipPlaying == true else { return }
        setImmersive(true, animated: true)
    }

    private func setImmersive(_ immersive: Bool, animated: Bool) {
        guard immersive != isImmersive else { return }
        isImmersive = immersive
        let changes = { [self] in
            onImmersiveChange?(immersive)
            applySafeArea()
            view.window?.layoutIfNeeded()
        }
        if animated {
            UIView.animate(
                withDuration: Self.immersiveFadeDuration,
                delay: 0,
                options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction],
                animations: changes
            )
        } else {
            changes()
        }
    }

    /// Under the tab bar normally; straight under the navigation bar when immersive.
    private func applySafeArea() {
        feed?.additionalSafeAreaInsets.top = isImmersive ? Self.immersiveTopPadding : topOverlayHeight
    }

    // MARK: - Feed

    private func installFeed() {
        let feed = ClipFeedViewController(
            learnerLevel: nil,
            feedLevel: ClipFeedLevel.level,
            presentation: .mainTab
        )
        feed.analyticsSource = ClipAnalytics.mainTab
        feed.onClipChanged = { [weak self] in
            // A new clip restarts the countdown once it plays (e.g. after collapsing back to the tabs).
            self?.scheduleImmersive()
            self?.onClipMenuChanged?()
        }
        feed.onCurrentClipPlaying = { [weak self] in
            self?.scheduleImmersive()
        }
        self.feed = feed
        applySafeArea()
        addChild(feed)
        feed.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(feed.view)
        NSLayoutConstraint.activate([
            feed.view.topAnchor.constraint(equalTo: view.topAnchor),
            feed.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            feed.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            feed.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        feed.didMove(toParent: self)
    }

    /// Drops the feed so the next one starts at the new level: now if the tab is
    /// showing, else when it next becomes active.
    @objc private func feedLevelDidChange() {
        guard let feed else { return }
        feed.setActive(false)
        feed.willMove(toParent: nil)
        feed.view.removeFromSuperview()
        feed.removeFromParent()
        self.feed = nil
        if isImmersive { setImmersive(false, animated: false) }
        if isActive {
            installFeed()
            self.feed?.setActive(true)
            scheduleImmersive()
        }
        onClipMenuChanged?()
    }
}
