//
//  ImmersionSteps.swift
//  shizen
//
//  The immersion flow's own screens. Intro, plan, commit, team note, and paywall build on
//  the Natural / listen-first steps; see `ImmersionOnboardingFlow` for the order.
//
//  Hana's Japanese lines need native-speaker review before they ship, like all content.
//

import InteractionKit
import NNKit
import UIKit

/// Base for the immersion screens; keeps a typed handle on the session.
class ImmersionStepViewController: TutorStepViewController {

    let immersion: ImmersionSession

    init(session: ImmersionSession) {
        immersion = session
        super.init(session: session)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// A chat filling the stage that scrolls up under the header.
    func installChat() -> TutorChatView {
        let chat = makeChat()
        stage.addSubview(chat)
        NSLayoutConstraint.activate([
            chat.topAnchor.constraint(equalTo: stage.topAnchor),
            chat.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            chat.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            chat.bottomAnchor.constraint(equalTo: stage.bottomAnchor),
        ])
        scrollUnderHeader(chat, scrollView: chat.scrollContainer)
        return chat
    }
}

// MARK: - Start · Hello

/// The Natural hello (name, level) with three plain-language levels, leading into why immersion works.
class ImmersionIntroStepViewController: NaturalIntroStepViewController {

    override var levelOptions: [(level: TutorLevel, title: String)] {
        [
            (.brandNew, "🌱  Brand new"),
            (.kana, "🧩  I understand bits and pieces"),
            (.conversational, "💬  I can hold a conversation"),
        ]
    }

    override var ideaLines: [String] {
        [
            "Got it. Before we start, let me tell you how Shizen actually works.",
            "It's not flashcards, and it's not grammar drills.",
        ]
    }

    override var ideaCTA: String { "Tell me" }
}

// MARK: - Start · Why immersion

/// Comprehensible input in Hana's words, then as a picture (`ImmersionSweetSpotView`): too easy,
/// too hard, just right. Immersion is lots of the just-right kind, and the two methods keep you
/// there, which sets up the two demos.
final class ImmersionWhyStepViewController: ImmersionStepViewController {

    override var progressBeatCount: Int { 2 }

    private var chat: TutorChatView?

    override func buildStage() {
        setupOnboarding(title: "How languages stick", subtitle: "Hint: it's not memorizing.")
        chat = installChat()
    }

    override func play() {
        timeline.after(0.35) { [weak self] in
            self?.chat?.play([
                .tutorText("Linguist Stephen Krashen calls it **comprehensible input**."),
                .tutorText("You pick up a language by understanding real messages, just a little above your level. The rules sink in on their own."),
                .tutorText("So the trick is simple: hear a lot of Japanese you can **almost** understand."),
            ]) { [weak self] in
                self?.showSweetSpot()
            }
        }
    }

    private func showSweetSpot() {
        guard let chat else { return }
        advanceProgressBeat(to: 1)
        let sweetSpot = ImmersionSweetSpotView()
        chat.appendInBubbleColumn(sweetSpot)
        timeline.after(0.45) { [weak self] in
            guard let self else { return }
            sweetSpot.play(on: self.timeline) { [weak self] in
                self?.chat?.play([
                    .tutorText("That's immersion: lots of Japanese in the **just right** zone, every day."),
                    .tutorText("Shizen keeps you there with **two methods**. Let me show you."),
                ]) { [weak self] in
                    self?.revealCTA("Show me")
                }
            }
        }
    }
}

// MARK: - Two methods · Story lessons

/// Method 1: two real lesson scenes at their level, picked at random, swiped sideways. Each is
/// the app's own lesson player (`ImmersionLessonPreviewViewController`): the scene's image over
/// its transcript, with the play bar. The scene at rest plays. Hana gives directions along the
/// bottom, as on the clips screen; her Next button shows after a swipe or a short listen.
///
/// Also starts loading the clips screen (`ImmersionClipPreloader`) so its first clip is ready.
final class ImmersionLessonsStepViewController: ImmersionStepViewController {

    /// Seconds before Next shows without a swipe.
    private static let ctaDelay: TimeInterval = 8

    private var scenes: [ImmersionContent.PreviewScene] = []
    private var players: [ImmersionLessonPreviewViewController] = []
    private var pager: ImmersionPagerView?
    private var currentPage = 0
    /// A swipe paused the scene at rest; play again wherever it settles.
    private var pausedForSwipe = false
    private var guide: ImmersionHanaGuideView?
    private let spinner = UIActivityIndicatorView(style: .large)
    private let statusLabel = UILabel()
    private var loadTask: Task<Void, Never>?
    private var isRevealed = false
    private var hasRevealedCTA = false
    private var hasPlayedIn = false
    private var hasSwiped = false

    private var currentPlayer: ImmersionLessonPreviewViewController? {
        players.indices.contains(currentPage) ? players[currentPage] : nil
    }

    private var isOnScreen: Bool { view.window != nil && presentedViewController == nil }

    /// The stage runs down to the safe area: the CTA stays hidden for good on this screen.
    override func viewDidLoad() {
        super.viewDidLoad()
        ctaButton?.isHidden = true
        let ctaPins = view.constraints.filter { constraint in
            constraint.firstItem === stage && constraint.firstAttribute == .bottom
        }
        NSLayoutConstraint.deactivate(ctaPins)
        stage.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8).isActive = true
    }

    override func buildStage() {
        if immersion.usesStoryDemo {
            setupOnboarding(title: "Japanese you can follow", subtitle: "Short stories with help whenever you need it.")
        } else {
            setupOnboarding(title: "Method 1 · Story lessons", subtitle: "Hand-crafted audio, made for listening.")
        }
        removePlayers()
        loadTask?.cancel()
        isRevealed = false
        hasRevealedCTA = false
        hasPlayedIn = false
        hasSwiped = false

        let guide = ImmersionHanaGuideView()
        guide.onNext = { [weak self] in self?.ctaTapped() }
        stage.addSubview(guide)
        NSLayoutConstraint.activate([
            guide.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            guide.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            guide.bottomAnchor.constraint(equalTo: stage.bottomAnchor),
        ])
        self.guide = guide

        spinner.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.text = nil
        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        stage.addSubview(spinner)
        stage.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: stage.centerYAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: stage.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: stage.leadingAnchor, constant: 32),
            statusLabel.trailingAnchor.constraint(equalTo: stage.trailingAnchor, constant: -32),
        ])
        spinner.startAnimating()

        let level = immersion.jlptLevel
        // The clips screen is next: get its clips and first player loading now.
        immersion.clipPreloader.start(level: level)
        if immersion.usesStoryDemo, let scenes = ImmersionV2.storyScenes() {
            spinner.stopAnimating()
            installScenes(scenes)
            return
        }
        loadTask = Task { [weak self] in
            let scenes = await ImmersionContent.previewScenes(level: level)
            guard !Task.isCancelled, let self else { return }
            self.spinner.stopAnimating()
            if scenes.isEmpty {
                self.statusLabel.text = "Couldn't load lessons right now."
                self.guide?.say("No worries, they'll be waiting for you in the app.")
                self.showCTA()
            } else {
                self.installScenes(scenes)
            }
        }
    }

    override func play() {
        hasPlayedIn = true
        reveal()
        timeline.after(Self.ctaDelay) { [weak self] in self?.showCTA() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Back from a word's sheet or a later step: pick up again once revealed.
        if isRevealed { currentPlayer?.playFromHost() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        players.forEach { $0.pauseFromHost() }
    }

    /// Swipes and taps on a scene or a definition are theirs, never tap-to-skip.
    override func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let pager, let touched = touch.view, touched.isDescendant(of: pager) { return false }
        if DefinitionCalloutPresenter.shared.isShowingCallout(at: touch.location(in: view), in: view) {
            return false
        }
        return super.gestureRecognizer(gestureRecognizer, shouldReceive: touch)
    }

    override func ctaTapped() {
        players.forEach { $0.pauseFromHost() }
        super.ctaTapped()
    }

    // MARK: Layout

    /// The pager (dots on top) down to just above Hana at her shortest. Lesson audio is a
    /// small file, so every scene's player is made up front.
    private func installScenes(_ scenes: [ImmersionContent.PreviewScene]) {
        self.scenes = scenes
        currentPage = 0

        let pager = ImmersionPagerView(pageCount: scenes.count)
        pager.onFocusChanged = { [weak self] _ in
            // Mid-swipe, the next scene took the center: stop the one leaving.
            guard let self else { return }
            self.currentPlayer?.pauseFromHost()
            self.pausedForSwipe = true
        }
        pager.onSettled = { [weak self] page in self?.settle(on: page) }
        stage.addSubview(pager)
        if let guide { stage.bringSubviewToFront(guide) }
        NSLayoutConstraint.activate([
            pager.topAnchor.constraint(equalTo: stage.topAnchor),
            pager.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            pager.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            pager.bottomAnchor.constraint(
                equalTo: stage.bottomAnchor,
                constant: -(ImmersionHanaGuideView.minimumHeight + 8)
            ),
        ])
        self.pager = pager

        players = scenes.enumerated().map { index, scene in
            let player = ImmersionLessonPreviewViewController(scene: scene)
            if immersion.usesStoryDemo, scene.scenario.id.hasPrefix("train-station/") {
                player.sceneImageName = "train-station"
            }
            pager.host(player, at: index, in: self)
            return player
        }

        pager.alpha = 0
        // Loaded after the step played in: slide in now. Before: `play()` does it.
        if hasPlayedIn { reveal() }
    }

    private func reveal() {
        guard !isRevealed, let pager else { return }
        isRevealed = true
        slideIn([pager], initialDelay: 0.1)
        HapticsHelper.lightHaptic()
        currentPlayer?.playFromHost()
        timeline.after(0.7) { [weak self] in
            guard let self else { return }
            self.guide?.say(!self.immersion.usesStoryDemo || self.scenes.first?.scenario.id != "train-station/asking-the-price"
                ? "Every lesson is a story told in short scenes."
                : "Listen for the price question again. This time you’ll hear the answer.")
            self.timeline.after(3.2) { [weak self] in
                guard let self, !self.hasSwiped else { return }
                self.guide?.say("Listen along, and **tap any word** to see what it means.")
                self.timeline.after(5) { [weak self] in
                    guard let self, self.scenes.count > 1, !self.hasSwiped else { return }
                    self.guide?.say("**Swipe** for another scene.")
                }
            }
        }
    }

    private func removePlayers() {
        for player in players {
            player.pauseFromHost()
            player.willMove(toParent: nil)
            player.view.removeFromSuperview()
            player.removeFromParent()
        }
        players = []
        scenes = []
        pager?.removeFromSuperview()
        pager = nil
    }

    /// A scene came to rest: play it (a drag that settles back without leaving the scene
    /// keeps a scene they paused paused).
    private func settle(on page: Int) {
        let isNewPage = page != currentPage
        currentPage = page
        if isNewPage || pausedForSwipe, isOnScreen { currentPlayer?.playFromHost() }
        pausedForSwipe = false
        guard isNewPage, !hasSwiped else { return }
        hasSwiped = true
        guide?.say("Each lesson is a few scenes like these. **Tap Next** when you're ready.")
        showCTA()
    }

    /// Hana's Next button, in place of the full-width CTA.
    private func showCTA() {
        guard !hasRevealedCTA else { return }
        hasRevealedCTA = true
        guide?.showNext()
    }
}

// MARK: - Two methods · Real clips

/// Method 2: the level's hand-picked clips, swiped sideways, each in the app's own clip player
/// (`ClipPlayerViewController` in its onboarding stage): the video on top and the full,
/// word-synced transcript under it. Only the clip at rest plays. Tap the video to pause; tap a
/// word for its meaning. Hana gives directions one bubble at a time along the bottom. There's
/// no full-width CTA, so the clips get its height: her Next button shows after a swipe, a word
/// tap, or a short watch, whichever comes first.
///
/// Clips and the first player come from the session's `ImmersionClipPreloader` (started on the
/// lessons screen). The next clip's player is made once its neighbor is on screen, so at most
/// two YouTube embeds load ahead of the swipe.
final class ImmersionClipsStepViewController: ImmersionStepViewController {

    var clipsTitle = "Method 2 · Real clips"

    /// Seconds before Next shows without a swipe or a word tap.
    private static let ctaDelay: TimeInterval = 8

    private var clips: [ImmersionContent.TasteClip] = []
    /// By page; nil until that page's player is made.
    private var players: [ClipPlayerViewController?] = []
    private var pager: ImmersionPagerView?
    /// The page at rest (the one playing, or paused by a word tap).
    private var currentPage = 0
    /// A swipe paused the clip at rest; play again wherever it settles.
    private var pausedForSwipe = false
    private var guide: ImmersionHanaGuideView?
    private let spinner = UIActivityIndicatorView(style: .large)
    private let statusLabel = UILabel()
    private var loadTask: Task<Void, Never>?
    private var isRevealed = false
    private var hasRevealedCTA = false
    private var hasPlayedIn = false
    private var sharedPhrase: String?
    private var hasTappedWord = false
    private var hasSwiped = false

    private var currentPlayer: ClipPlayerViewController? {
        players.indices.contains(currentPage) ? players[currentPage] : nil
    }

    /// The stage runs down to the safe area: the CTA stays hidden for good on this screen.
    override func viewDidLoad() {
        super.viewDidLoad()
        ctaButton?.isHidden = true
        let ctaPins = view.constraints.filter { constraint in
            constraint.firstItem === stage && constraint.firstAttribute == .bottom
        }
        NSLayoutConstraint.deactivate(ctaPins)
        stage.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8).isActive = true
    }

    override func buildStage() {
        setupOnboarding(title: clipsTitle, subtitle: !immersion.usesStoryDemo
            ? "Real Japanese, picked for your level."
            : "Real voices, with the same help a tap away.")
        removePlayers()
        loadTask?.cancel()
        isRevealed = false
        hasRevealedCTA = false
        hasPlayedIn = false
        hasTappedWord = false
        hasSwiped = false

        let guide = ImmersionHanaGuideView()
        guide.onNext = { [weak self] in self?.ctaTapped() }
        stage.addSubview(guide)
        NSLayoutConstraint.activate([
            guide.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            guide.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            guide.bottomAnchor.constraint(equalTo: stage.bottomAnchor),
        ])
        self.guide = guide

        spinner.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.text = nil
        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        stage.addSubview(spinner)
        stage.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: stage.centerYAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: stage.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: stage.leadingAnchor, constant: 32),
            statusLabel.trailingAnchor.constraint(equalTo: stage.trailingAnchor, constant: -32),
        ])
        spinner.startAnimating()

        let level = immersion.jlptLevel
        let preloader = immersion.clipPreloader
        loadTask = Task { [weak self] in
            let clips = await preloader.clips(level: level)
            guard !Task.isCancelled, let self else { return }
            self.spinner.stopAnimating()
            if clips.isEmpty {
                self.statusLabel.text = "Couldn't load clips right now."
                self.guide?.say("No worries, they'll be waiting for you in the app.")
                self.showCTA()
            } else {
                self.installClips(clips)
            }
        }
    }

    override func play() {
        hasPlayedIn = true
        reveal()
        timeline.after(Self.ctaDelay) { [weak self] in self?.showCTA() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Back from a word's sheet or a later step: pick up again once revealed.
        if isRevealed { currentPlayer?.startPlayback() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        players.forEach { $0?.pausePlayback() }
    }

    /// Swipes, taps on a clip, or on a definition are theirs, never tap-to-skip.
    override func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let pager, let touched = touch.view, touched.isDescendant(of: pager) { return false }
        if DefinitionCalloutPresenter.shared.isShowingCallout(at: touch.location(in: view), in: view) {
            return false
        }
        return super.gestureRecognizer(gestureRecognizer, shouldReceive: touch)
    }

    override func ctaTapped() {
        players.forEach { $0?.pausePlayback() }
        super.ctaTapped()
    }

    // MARK: Layout

    /// The pager (dots on top) down to just above Hana at her shortest: a longer line grows
    /// over the transcript's end instead of resizing the players.
    private func installClips(_ clips: [ImmersionContent.TasteClip]) {
        self.clips = clips
        if immersion.usesStoryDemo, let match = ImmersionV2.match(in: clips) {
            let first = self.clips.remove(at: match.index)
            self.clips.insert(first, at: 0)
            sharedPhrase = match.phrase
        } else {
            sharedPhrase = nil
        }
        players = Array(repeating: nil, count: clips.count)
        currentPage = 0

        let pager = ImmersionPagerView(pageCount: clips.count)
        pager.onFocusChanged = { [weak self] _ in
            // Mid-swipe, the next clip took the center: stop the one leaving.
            guard let self else { return }
            self.currentPlayer?.pausePlayback()
            self.pausedForSwipe = true
        }
        pager.onSettled = { [weak self] page in self?.settle(on: page) }
        stage.addSubview(pager)
        if let guide { stage.bringSubviewToFront(guide) }
        NSLayoutConstraint.activate([
            pager.topAnchor.constraint(equalTo: stage.topAnchor),
            pager.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            pager.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            pager.bottomAnchor.constraint(
                equalTo: stage.bottomAnchor,
                constant: -(ImmersionHanaGuideView.minimumHeight + 8)
            ),
        ])
        self.pager = pager

        // The first clip's player (likely made on the lessons screen), and the next one's.
        ensurePlayer(at: 0)
        ensurePlayer(at: 1)

        pager.alpha = 0
        // Loaded after the step played in: slide in now. Before: `play()` does it.
        if hasPlayedIn { reveal() }
    }

    /// Makes page `index`'s player if it isn't there yet (its embed starts loading).
    private func ensurePlayer(at index: Int) {
        guard let pager, clips.indices.contains(index), players[index] == nil else { return }
        let player = immersion.clipPreloader.player(for: clips[index])
        player.onWordTapped = { [weak self] in self?.wordTapped() }
        pager.host(player, at: index, in: self)
        players[index] = player
    }

    private func reveal() {
        guard !isRevealed, !clips.isEmpty else { return }
        isRevealed = true
        if let pager { slideIn([pager], initialDelay: 0.1) }
        HapticsHelper.lightHaptic()
        currentPlayer?.startPlayback()
        timeline.after(0.7) { [weak self] in
            guard let self else { return }
            if let phrase = self.sharedPhrase, self.currentPage == 0 {
                self.guide?.say("Listen for **\(phrase)** from the station story.")
            } else {
                self.guide?.say(self.clips.count > 1
                    ? "These are real clips, picked for **your level**."
                    : "This is a real clip, picked for **your level**.")
            }
            self.timeline.after(3.2) { [weak self] in
                guard let self, !self.hasTappedWord, !self.hasSwiped else { return }
                self.guide?.say("**Tap any word** to see what it means.")
                self.timeline.after(5) { [weak self] in
                    guard let self, self.clips.count > 1, !self.hasTappedWord, !self.hasSwiped else { return }
                    self.guide?.say("Not your thing? **Swipe** for another.")
                }
            }
        }
    }

    private func removePlayers() {
        for player in players.compactMap({ $0 }) {
            player.pausePlayback()
            player.willMove(toParent: nil)
            player.view.removeFromSuperview()
            player.removeFromParent()
        }
        players = []
        clips = []
        pager?.removeFromSuperview()
        pager = nil
    }

    // MARK: Swiping

    /// A clip came to rest: play it, and get the one after it loading. A drag that settles
    /// back without leaving the clip keeps a clip they paused paused.
    private func settle(on page: Int) {
        ensurePlayer(at: page)
        ensurePlayer(at: page + 1)
        let isNewPage = page != currentPage
        currentPage = page
        if isNewPage || pausedForSwipe, isOnScreen { currentPlayer?.startPlayback() }
        pausedForSwipe = false
        if isNewPage { swiped() }
    }

    private var isOnScreen: Bool { view.window != nil && presentedViewController == nil }

    // MARK: Next

    private func wordTapped() {
        guard !hasTappedWord else { return }
        hasTappedWord = true
        guide?.say(hasSwiped || clips.count < 2
            ? "Nice! **Tap Next** when you're ready."
            : "Nice! **Swipe** for another, or **tap Next**.")
        showCTA()
    }

    private func swiped() {
        guard !hasSwiped else { return }
        hasSwiped = true
        guide?.say(hasTappedWord
            ? "You'll get a few of these daily. **Tap Next!**"
            : "You'll get a few of these daily. **Tap a word!**")
        showCTA()
    }

    /// Hana's Next button, in place of the full-width CTA.
    private func showCTA() {
        guard !hasRevealedCTA else { return }
        hasRevealedCTA = true
        guide?.showNext()
    }
}

// MARK: - Commitment · Plan

/// Daily minutes, each shown as the lessons and clips it holds; the eight-week stat; a faux
/// "building your plan" checklist; then the day's mix.
class ImmersionPlanStepViewController: NaturalPlanStepViewController {

    private var immersion: ImmersionSession { natural as! ImmersionSession }

    override var planPicker: (title: String, subtitle: String, options: [(minutes: Int, text: String)]) {
        let icons = ["☕️", "🍵", "🔥"]
        return (
            "How long do you want to learn each day?",
            "A scene takes about three minutes. Most clips, about one.",
            ImmersionContent.minuteOptions.enumerated().map { index, minutes in
                let icon = icons.indices.contains(index) ? icons[index] : "🎧"
                return (minutes, "\(icon)  \(minutes) min a day")
            }
        )
    }

    /// What the minutes hold, so "10 min" reads as something concrete.
    override func planOptionDetail(minutes: Int) -> String? {
        "That's \(ImmersionContent.DailyMix(minutes: minutes).summary)"
    }

    override var planGeneratingTitle: String { "Building your plan…" }
    override var planGeneratingSubtitle: String { "Hana is lining up what you'll hear." }

    /// Six rows so the build reads as real work; each is from the answers or the day's mix.
    override var planChecklist: [String] {
        let mix = immersion.dailyMix
        return [
            "Matching lessons and clips to \(natural.track) Japanese",
            "Setting transcripts to “\(natural.level.title)”",
            "Starting you on \(immersion.firstLesson.title)",
            "Picking \(mix.scenes) story \(mix.scenes == 1 ? "scene" : "scenes") a day",
            "Lining up \(mix.clips) \(mix.clips == 1 ? "clip" : "clips") a day at your level",
            "Fitting it all into \(natural.minutesPerDay) min a day",
        ]
    }

    /// Where Hana works while the plan builds: the empty CTA area, under the checklist.
    private let hanaSpot = UIView()
    private static let hanaSize: CGFloat = 120

    override func buildStage() {
        super.buildStage()
        // On `view`, below the clipped stage. Re-added each build so constraints don't pile up.
        hanaSpot.removeFromSuperview()
        hanaSpot.translatesAutoresizingMaskIntoConstraints = false
        hanaSpot.isUserInteractionEnabled = false
        view.addSubview(hanaSpot)
        NSLayoutConstraint.activate([
            hanaSpot.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hanaSpot.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
            hanaSpot.widthAnchor.constraint(equalToConstant: Self.hanaSize),
            hanaSpot.heightAnchor.constraint(equalToConstant: Self.hanaSize),
        ])
    }

    /// She steps out of the stat chat and gets to work at the bottom while the checklist runs;
    /// the plan's chat flies her back in once it's built.
    override func willGeneratePlan() {
        guard let hanaStage else { return }
        if let frame = interludeChat?.detachMascot() {
            hanaStage.appear(at: frame)
        }
        hanaStage.dock(at: hanaSpot, expression: MascotPreset.working.expression)
    }

    override var statUnit: String { "listens" }

    override var statFootnote: String? {
        "Total listening at \(natural.minutesPerDay) min a day, every day."
    }

    override var statReactions: [TutorLine] {
        [TutorLine("毎日ちょっとずつで大丈夫。", "A little every day is all it takes.")]
    }

    override var planReadyHeader: (title: String, subtitle: String) {
        ("Your plan is ready.", "Set up for \(natural.displayName) · \(natural.minutesPerDay) min a day")
    }

    /// The immersion plan has its own card (`ImmersionDailyMixCard`); the rest of the reveal
    /// matches the shared one: summary streams in, rows follow, then Hana chimes in.
    override func showPlan(done: @escaping () -> Void) {
        let mix = immersion.dailyMix
        let card = ImmersionDailyMixCard(
            eyebrow: "\(natural.track.uppercased()) · DAILY MIX",
            minutes: natural.minutesPerDay,
            rows: [
                ImmersionDailyMixCard.Row(
                    symbol: "headphones",
                    tint: TutorPalette.sakura,
                    title: "\(mix.scenes) story \(mix.scenes == 1 ? "scene" : "scenes")",
                    detail: !immersion.usesStoryDemo ? "From \(immersion.firstLesson.title)" : "Follow the dialogue line by line",
                    weight: CGFloat(mix.scenes * 3)
                ),
                ImmersionDailyMixCard.Row(
                    symbol: "play.rectangle.fill",
                    tint: .systemIndigo,
                    title: "\(mix.clips) real \(mix.clips == 1 ? "clip" : "clips")",
                    detail: "Picked for your level",
                    weight: CGFloat(mix.clips)
                ),
            ]
        )
        stage.addSubview(card)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: stage.topAnchor, constant: 16),
            card.leadingAnchor.constraint(equalTo: stage.leadingAnchor, constant: 20),
            card.trailingAnchor.constraint(equalTo: stage.trailingAnchor, constant: -20),
            card.bottomAnchor.constraint(lessThanOrEqualTo: stage.bottomAnchor),
        ])
        slideIn([card], initialDelay: 0.15)
        HapticsHelper.successHaptic()

        let summary = planSummary
        timeline.after(0.55) { [weak self] in
            self?.stream(summary, into: card.summaryLabel, completion: { [weak self] in
                guard let self else { return }
                card.fillSplitBar()
                self.slideIn(card.rowViews, stagger: 0.08)
                self.timeline.after(0.6) { [weak self] in
                    self?.playAfterPlan(below: card, done: done)
                }
            })
        }
    }

    override var planSummary: String {
        "Lessons build your ear. Clips put it to work. Both are immersion."
    }

    /// One line: the header already says the plan is ready.
    override var pathReadyLines: [TutorLine] {
        [TutorLine("頑張ろうね！", "Let's do this!")]
    }
}

/// The finished plan on the immersion flow: what a day holds, as a split bar (scenes run about
/// three minutes, clips about one) over a row per kind with a tinted symbol tile.
final class ImmersionDailyMixCard: UIView {

    struct Row {
        /// SF Symbol name.
        let symbol: String
        let tint: UIColor
        let title: String
        let detail: String
        /// Share of the day, for the split bar.
        let weight: CGFloat
    }

    let summaryLabel = UILabel()
    private(set) var rowViews: [UIView] = []
    private let bar: SplitBar

    init(eyebrow: String, minutes: Int, rows: [Row]) {
        bar = SplitBar(segments: rows.map { ($0.tint, $0.weight) })
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = ExperimentPalette.cardSurface
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous
        layer.borderWidth = ExperimentCardStroke.normalWidth
        layer.borderColor = ExperimentPalette.cardBorder.cgColor

        let eyebrowLabel = UILabel()
        eyebrowLabel.text = eyebrow
        eyebrowLabel.font = .systemFont(ofSize: 12, weight: .bold)
        eyebrowLabel.textColor = .secondaryLabel
        eyebrowLabel.adjustsFontSizeToFitWidth = true
        eyebrowLabel.minimumScaleFactor = 0.8

        let minutesLabel = UILabel()
        minutesLabel.attributedText = Self.minutesText(minutes)
        minutesLabel.setContentHuggingPriority(.required, for: .horizontal)
        minutesLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let title = UILabel()
        title.text = "Every day"
        title.font = .systemFont(ofSize: 22, weight: .bold)
        title.textColor = .label

        let titleColumn = UIStackView(arrangedSubviews: [eyebrowLabel, title])
        titleColumn.axis = .vertical
        titleColumn.spacing = 2

        let header = UIStackView(arrangedSubviews: [titleColumn, minutesLabel])
        header.alignment = .lastBaseline
        header.spacing = 12

        summaryLabel.font = .preferredFont(forTextStyle: .subheadline)
        summaryLabel.textColor = .secondaryLabel
        summaryLabel.numberOfLines = 0


        rowViews = rows.enumerated().map { index, row in
            let view = Self.rowView(row, showsDivider: index > 0)
            view.alpha = 0
            return view
        }
        let rowStack = UIStackView(arrangedSubviews: rowViews)
        rowStack.axis = .vertical
        rowStack.spacing = 0

        let stack = UIStackView(arrangedSubviews: [header, summaryLabel, bar, rowStack])
        stack.axis = .vertical
        stack.spacing = 12
        stack.setCustomSpacing(16, after: summaryLabel)
        stack.setCustomSpacing(8, after: bar)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ImmersionDailyMixCard, _) in
            view.layer.borderColor = ExperimentPalette.cardBorder.cgColor
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Grows the split bar's segments in from the left, one after another.
    func fillSplitBar() {
        bar.fill()
    }

    /// Colored segments side by side by weight, on a track, with a small gap between them.
    /// Each starts collapsed against its left edge until `fill()`.
    private final class SplitBar: UIView {

        private static let gap: CGFloat = 2
        private var segments: [(view: UIView, weight: CGFloat)] = []
        private var isFilled = false

        init(segments: [(color: UIColor, weight: CGFloat)]) {
            super.init(frame: .zero)
            backgroundColor = ExperimentPalette.progressBarTrack
            layer.cornerRadius = 4
            layer.cornerCurve = .continuous
            clipsToBounds = true
            translatesAutoresizingMaskIntoConstraints = false
            heightAnchor.constraint(equalToConstant: 8).isActive = true
            isAccessibilityElement = false
            self.segments = segments.map { segment in
                let view = UIView()
                view.backgroundColor = segment.color
                // Grows from its left edge.
                view.layer.anchorPoint = CGPoint(x: 0, y: 0.5)
                view.transform = CGAffineTransform(scaleX: 0.001, y: 1)
                addSubview(view)
                return (view, segment.weight)
            }
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        /// Bounds and center only, so an in-flight scale isn't disturbed.
        override func layoutSubviews() {
            super.layoutSubviews()
            let total = segments.reduce(0) { $0 + $1.weight }
            guard total > 0 else { return }
            let usable = bounds.width - Self.gap * CGFloat(max(0, segments.count - 1))
            var x: CGFloat = 0
            for (view, weight) in segments {
                let width = max(0, usable * weight / total)
                view.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height)
                view.center = CGPoint(x: x, y: bounds.midY)
                x += width + Self.gap
            }
        }

        func fill() {
            guard !isFilled else { return }
            isFilled = true
            for (index, segment) in segments.enumerated() {
                let view = segment.view
                guard !TutorStepViewController.reducesMotion else {
                    view.transform = .identity
                    continue
                }
                UIView.animate(
                    withDuration: 0.5,
                    delay: 0.12 * Double(index),
                    options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
                ) {
                    view.transform = .identity
                }
            }
        }
    }

    /// "10 min" with the number large and the unit small.
    private static func minutesText(_ minutes: Int) -> NSAttributedString {
        let text = NSMutableAttributedString(string: "\(minutes)", attributes: [
            .font: roundedBoldFont(ofSize: 28),
            .foregroundColor: UIColor.label,
        ])
        text.append(NSAttributedString(string: " min", attributes: [
            .font: UIFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: UIColor.secondaryLabel,
        ]))
        return text
    }

    private static func roundedBoldFont(ofSize size: CGFloat) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: .bold)
        guard let descriptor = base.fontDescriptor.withDesign(.rounded) else { return base }
        return UIFont(descriptor: descriptor, size: size)
    }

    private static func rowView(_ row: Row, showsDivider: Bool) -> UIView {
        let tile = UIView()
        tile.backgroundColor = row.tint.withAlphaComponent(0.14)
        tile.layer.cornerRadius = 12
        tile.layer.cornerCurve = .continuous
        tile.translatesAutoresizingMaskIntoConstraints = false
        let icon = UIImageView(image: UIImage(
            systemName: row.symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        ))
        icon.tintColor = row.tint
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
        title.text = row.title
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.textColor = .label

        let detail = UILabel()
        detail.text = row.detail
        detail.font = .preferredFont(forTextStyle: .subheadline)
        detail.textColor = .secondaryLabel
        detail.numberOfLines = 2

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
            content.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            content.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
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
        container.accessibilityLabel = "\(row.title), \(row.detail)"
        return container
    }
}

// MARK: - Commitment · Promise

/// Slide to promise the daily minutes they just picked on the plan step.
class ImmersionCommitStepViewController: NaturalCommitStepViewController {

    private var minutes: Int { natural.minutesPerDay }

    override var promiseCaption: String { "I'll immerse for \(minutes) minutes a day." }

    override var askLines: [TutorLine] {
        [
            TutorLine("ちょっと待って。", "Hold on a sec."),
            TutorLine("正直に言うね。一番大事なのは、毎日聞くこと。", "I'll be honest: what matters most is listening every day."),
            TutorLine("毎日\(minutes)分、日本語を聞くって約束できる？", "Can you promise \(minutes) minutes of Japanese a day?"),
        ]
    }

    override var dealSubtitle: String { "\(minutes) minutes a day of real Japanese." }

    override var dealLines: [TutorLine] {
        [
            TutorLine("約束だよ！", "It's a promise!"),
            TutorLine("毎日ちょっとずつ、一緒に頑張ろう！", "A little every day. Let's do this together!"),
        ]
    }
}

// MARK: - Commitment · Promise + reminder (swipe-up flow)

/// The swipe-up flow's promise and reminder on one screen: once Hana says 約束だよ！ she asks to
/// nudge them each day, steps aside, and the time picker slides in where the slider was.
final class ImmersionCommitReminderStepViewController: ImmersionCommitStepViewController {

    private let reminder = ImmersionReminderAsk()
    private var chatAbovePicker: NSLayoutConstraint?
    /// Hana has said the reminders stop if they stop opening the app; the CTA now moves on.
    private var isReassured = false

    private var isPreviewMode: Bool { coordinator?.isPreviewMode != false }

    override var progressBeatCount: Int { 3 }

    /// Right after the pace: following the plan is how they reach their goal, so make it a promise.
    override var commitHeader: (title: String, subtitle: String) {
        ("Make it a promise.", "Reaching your goal starts with showing up.")
    }

    /// Short and mostly English for pace; Japanese only on lines that read at a glance.
    override var askMessages: [TutorChatView.Message] {
        let goal = (natural as? ImmersionSession)?.listeningGoal
        return [
            .tutorJapanese(TutorLine("よし！", "Alright!")),
            .tutorText(goal.map { "To **\($0.wish)**, we'll follow this plan together." }
                ?? "To reach your goal, we'll follow this plan together."),
            .tutorText("It works when you show up, so let's make it official. Can you promise me **\(natural.minutesPerDay) minutes** a day?"),
        ]
    }

    override var dealMessages: [TutorChatView.Message] {
        [
            .tutorJapanese(TutorLine("約束だよ！", "It's a promise!")),
            .tutorText("Want me to give you a **nudge** each day, so you keep it?"),
            // Before the choice, so it can count toward it.
            ImmersionReminderAsk.stopsOnTheirOwnMessage,
        ]
    }

    override func buildStage() {
        super.buildStage()
        isReassured = false
        reminder.reset(isPreviewMode: isPreviewMode) { [weak self] in self?.notNowTapped() }
        reminder.install(in: stage)
        // Only once the picker is in; until then the chat keeps the room above Hana and the slider.
        chatAbovePicker = chat?.bottomAnchor.constraint(lessThanOrEqualTo: reminder.pickerCard.topAnchor, constant: -16)
    }

    override func dealDidFinish() {
        advanceProgressBeat(to: 2)
        transitionHeader(title: "When should Hana remind you?", subtitle: "One nudge a day, only if you haven't listened yet.")
        if let hana {
            UIView.animate(withDuration: AnimationDefaults.fastDuration) { hana.alpha = 0 }
        }
        chatAbovePicker?.isActive = true
        UIView.animate(withDuration: AnimationDefaults.fastDuration) { self.view.layoutIfNeeded() }
        slideIn([reminder.pickerCard])
        reminder.revealNotNow()
        revealCTA("Remind me")
    }

    override func ctaTapped() {
        if isReassured {
            coordinator?.next()
            return
        }
        reminder.remind(minutesPerDay: natural.minutesPerDay, isPreviewMode: isPreviewMode) { [weak self] remindersOn in
            self?.answered(remindersOn: remindersOn)
        }
    }

    private func notNowTapped() {
        reminder.skip(isPreviewMode: isPreviewMode) { [weak self] in
            self?.answered(remindersOn: false)
        }
    }

    /// Either answer: the picker steps aside, Hana comes back to her spot, and she has a word
    /// before the CTA moves on. With reminders on, that they stop if the learner does.
    private func answered(remindersOn: Bool) {
        hideCTA(animated: true)
        reminder.settle { [weak self] in
            // Its pin above the picker went with the picker; the chat fills down to Hana again.
            self?.chatAbovePicker = nil
            UIView.animate(withDuration: AnimationDefaults.fastDuration) { self?.view.layoutIfNeeded() }
        }
        bringBackHana(cheering: remindersOn)
        let lines = remindersOn ? reminder.reassuranceMessages(includesStopNote: false) : reminder.noRemindersMessages()
        chat?.play(lines) { [weak self] in
            self?.isReassured = true
            self?.revealCTA(remindersOn ? "Sounds good" : "Continue")
        }
    }

    /// She stepped aside for the picker (`dealDidFinish`); pop her back in, reacting to the
    /// answer (a spin for reminders on, a curious tilt for not now), then idling between lines.
    private func bringBackHana(cheering: Bool) {
        guard let hana else { return }
        if hana.alpha < 1 {
            hana.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
            UIView.animate(springDuration: 0.5, bounce: 0.35) {
                hana.alpha = 1
                hana.transform = .identity
            }
        }
        hanaReact(cheering: cheering)
    }
}

// MARK: - Commitment · Reminder

/// Right after the promise: when Hana should nudge them each day. This screen is the soft ask,
/// so "Not now" never spends the one-time system prompt; "Remind me" brings it up. Either answer
/// moves on, and a declined prompt just means no reminders (`StudyReminders`).
class ImmersionReminderStepViewController: ImmersionStepViewController {

    private var chat: TutorChatView?
    private let reminder = ImmersionReminderAsk()
    /// Hana has said the reminders stop if they stop opening the app; the CTA now moves on.
    private var isReassured = false

    private var isPreviewMode: Bool { coordinator?.isPreviewMode != false }

    override func buildStage() {
        isReassured = false
        setupOnboarding(
            title: "When should Hana remind you?",
            subtitle: "One nudge a day, only if you haven't listened yet."
        )

        let chat = makeChat()
        self.chat = chat
        reminder.reset(isPreviewMode: isPreviewMode) { [weak self] in self?.notNowTapped() }

        stage.addSubview(chat)
        reminder.install(in: stage)
        let chatFillsStage = chat.bottomAnchor.constraint(equalTo: reminder.pickerCard.topAnchor, constant: -16)
        chatFillsStage.priority = .defaultHigh
        NSLayoutConstraint.activate([
            chat.topAnchor.constraint(equalTo: stage.topAnchor),
            chat.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            chat.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            chat.bottomAnchor.constraint(lessThanOrEqualTo: reminder.pickerCard.topAnchor, constant: -16),
            chatFillsStage,
        ])
        scrollUnderHeader(chat, scrollView: chat.scrollContainer)
    }

    override func play() {
        let lines = [
            TutorLine("約束、一緒に守ろうね。", "Let's keep that promise together."),
            TutorLine("毎日、声をかけてもいい？", "Can I give you a nudge each day?"),
        ].map { TutorChatView.Message.tutorJapanese($0) }
        timeline.after(0.35) { [weak self] in
            self?.chat?.play(lines) { [weak self] in
                guard let self else { return }
                self.slideIn([self.reminder.pickerCard])
                self.reminder.revealNotNow()
                self.revealCTA("Remind me")
            }
        }
    }

    override func ctaTapped() {
        if isReassured {
            coordinator?.next()
            return
        }
        reminder.remind(minutesPerDay: immersion.minutesPerDay, isPreviewMode: isPreviewMode) { [weak self] remindersOn in
            guard let self else { return }
            guard remindersOn else {
                self.coordinator?.next()
                return
            }
            self.reassure()
        }
    }

    private func notNowTapped() {
        reminder.skip(isPreviewMode: isPreviewMode) { [weak self] in
            self?.coordinator?.next()
        }
    }

    /// Reminders are on: before moving on, Hana says they'll stop if the learner does.
    private func reassure() {
        hideCTA(animated: true)
        reminder.settle { [weak self] in
            guard let self, let chat = self.chat else { return }
            // Its only bottom pins were to the picker: down to the stage's bottom (above the CTA).
            chat.bottomAnchor.constraint(equalTo: self.stage.bottomAnchor).isActive = true
            UIView.animate(withDuration: AnimationDefaults.fastDuration) { self.view.layoutIfNeeded() }
        }
        chat?.play(reminder.reassuranceMessages()) { [weak self] in
            self?.isReassured = true
            self?.revealCTA("Sounds good")
        }
    }
}

/// The reminder soft ask's controls: a time wheel in a card above a "Not now" link, pinned to the
/// bottom of the stage. The screen supplies the "Remind me" CTA and calls `remind` or `skip`.
@MainActor
final class ImmersionReminderAsk {

    let pickerCard = UIView()
    private let timePicker = UIDatePicker()
    private let notNowButton = UIButton(type: .system)
    private var isFinishing = false

    /// Hidden and ready to reveal; call from `buildStage`.
    func reset(isPreviewMode: Bool, onNotNow: @escaping () -> Void) {
        isFinishing = false

        timePicker.datePickerMode = .time
        timePicker.preferredDatePickerStyle = .wheels
        timePicker.minuteInterval = 5
        // The playground is intentionally side-effect free: don't even read a real learner's
        // reminder preference while rendering the preview.
        let initialTime = isPreviewMode ? StudyReminders.defaultTime : StudyReminders.time
        timePicker.date = Calendar.current.date(from: initialTime) ?? Date()
        timePicker.translatesAutoresizingMaskIntoConstraints = false

        pickerCard.subviews.forEach { $0.removeFromSuperview() }
        pickerCard.removeFromSuperview()
        pickerCard.backgroundColor = ExperimentPalette.cardSurface
        pickerCard.layer.cornerRadius = 24
        pickerCard.layer.cornerCurve = .continuous
        pickerCard.layer.borderWidth = ExperimentCardStroke.normalWidth
        pickerCard.layer.borderColor = ExperimentPalette.cardBorder.cgColor
        pickerCard.translatesAutoresizingMaskIntoConstraints = false
        pickerCard.alpha = 0
        pickerCard.addSubview(timePicker)

        var notNow = UIButton.Configuration.plain()
        notNow.title = "Not now"
        notNow.baseForegroundColor = .secondaryLabel
        notNowButton.configuration = notNow
        notNowButton.removeFromSuperview()
        // Same identifier, so a rebuilt stage replaces the action instead of stacking another.
        notNowButton.addAction(UIAction(identifier: UIAction.Identifier("reminderNotNow")) { _ in onNotNow() }, for: .touchUpInside)
        notNowButton.translatesAutoresizingMaskIntoConstraints = false
        notNowButton.alpha = 0
        notNowButton.isUserInteractionEnabled = false
    }

    /// Pins the card and "Not now" to the bottom of `stage`.
    func install(in stage: UIView) {
        stage.addSubview(pickerCard)
        stage.addSubview(notNowButton)
        NSLayoutConstraint.activate([
            pickerCard.leadingAnchor.constraint(equalTo: stage.leadingAnchor, constant: 24),
            pickerCard.trailingAnchor.constraint(equalTo: stage.trailingAnchor, constant: -24),
            pickerCard.bottomAnchor.constraint(equalTo: notNowButton.topAnchor, constant: -8),

            timePicker.topAnchor.constraint(equalTo: pickerCard.topAnchor, constant: 4),
            timePicker.bottomAnchor.constraint(equalTo: pickerCard.bottomAnchor, constant: -4),
            timePicker.centerXAnchor.constraint(equalTo: pickerCard.centerXAnchor),
            timePicker.leadingAnchor.constraint(greaterThanOrEqualTo: pickerCard.leadingAnchor, constant: 8),

            notNowButton.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            notNowButton.bottomAnchor.constraint(equalTo: stage.bottomAnchor),
        ])
    }

    /// Fades in "Not now" just after the card slides in (the screen calls `slideIn` on the card).
    func revealNotNow() {
        notNowButton.isUserInteractionEnabled = true
        UIView.animate(withDuration: AnimationDefaults.fastDuration, delay: 0.3) {
            self.notNowButton.alpha = 1
        }
    }

    /// "Remind me": saves the time and shows the system prompt the first time. `next` gets
    /// whether reminders ended up on; a "Don't Allow" still moves on. The playground can't ask,
    /// so it reports on, to show what follows.
    func remind(minutesPerDay: Int, isPreviewMode: Bool, then next: @escaping (_ remindersOn: Bool) -> Void) {
        guard !isFinishing else { return }
        isFinishing = true
        HapticsHelper.lightHaptic()
        if isPreviewMode {
            next(true)
            return
        }
        guard let uid = AuthService.shared.userId else {
            next(false)
            return
        }
        let time = Calendar.current.dateComponents([.hour, .minute], from: timePicker.date)
        Task { @MainActor in
            guard AuthService.shared.userId == uid else { return }
            let remindersOn = await StudyReminders.enable(at: time, minutesPerDay: minutesPerDay)
            guard AuthService.shared.userId == uid else { return }
            next(remindersOn)
        }
    }

    /// Once reminders are on: the picker and "Not now" step aside for Hana's reassurance. They
    /// fade, then leave the layout (taking the chat's pins to them along), so the chat can use
    /// their room; `then` runs once they're gone, for the screen to re-pin its chat.
    func settle(then gone: @escaping () -> Void) {
        timePicker.isEnabled = false
        notNowButton.isUserInteractionEnabled = false
        UIView.animate(withDuration: AnimationDefaults.fastDuration, animations: {
            self.pickerCard.alpha = 0
            self.notNowButton.alpha = 0
        }, completion: { _ in
            self.pickerCard.removeFromSuperview()
            self.notNowButton.removeFromSuperview()
            gone()
        })
    }

    /// No reminders ("Not now", or "Don't Allow" in the system prompt): no pressure. There's no
    /// reminder setting elsewhere in the app yet, so don't point to one.
    func noRemindersMessages() -> [TutorChatView.Message] {
        [.tutorText("No problem! I'll be right here whenever you want to **listen**.")]
    }

    /// The promise that reminders won't outstay their welcome. True to `StudyReminders`: only
    /// the next week is ever queued, and only opening the app tops it up, so a learner who stops
    /// opening it stops hearing from us within a week.
    static let stopsOnTheirOwnMessage = TutorChatView.Message.tutorText(
        "And if you stop opening Shizen, they **stop on their own**. No guilt trips."
    )

    /// Hana confirms the time. With `includesStopNote`, the stop-on-their-own promise follows;
    /// flows that say it before the choice (so it can count) leave it out.
    func reassuranceMessages(includesStopNote: Bool = true) -> [TutorChatView.Message] {
        let time = timePicker.date.formatted(date: .omitted, time: .shortened)
        var messages: [TutorChatView.Message] = [.tutorText("Done! I'll check in around **\(time)**.")]
        if includesStopNote {
            messages.append(Self.stopsOnTheirOwnMessage)
        }
        return messages
    }

    /// "Not now": no system prompt, so it's still unspent for later.
    func skip(isPreviewMode: Bool, then next: @escaping () -> Void) {
        guard !isFinishing else { return }
        isFinishing = true
        if !isPreviewMode {
            Analytics.track(.studyReminderPermission, ["granted": false, "skipped": true])
        }
        next()
    }
}

// MARK: - Hard sell · Welcome

/// The last screen, after the paywall: a warm welcome and what's waiting. The CTA closes the flow.
class ImmersionWelcomeStepViewController: TutorReadyStepViewController {

    override var locksOnboardingBack: Bool { true }
    override var hidesOnboardingProgress: Bool { true }

    private let immersion: ImmersionSession

    init(session: ImmersionSession) {
        immersion = session
        super.init(session: session)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func buildStage() {
        super.buildStage()
        setupOnboarding(title: "We're so glad you're here, \(immersion.displayName).", subtitle: readySubtitle)
    }

    override var readySubtitle: String { "Your first lesson and clips are ready." }
    override var readyBadge: String { "ようこそ！" }
    override var readyBadgeEnglish: String { "Welcome!" }
    override var readyCapsules: [String] {
        [
            // The lesson titles carry their own emoji.
            immersion.firstLesson.title,
            "📱  Clips at your level",
            "⏱️  \(immersion.minutesPerDay) min a day",
        ]
    }
    /// Two of Hana's lines at most: a third runs under the CTA on a 6.1" screen.
    override var readyLeadLines: [TutorLine] {
        [TutorLine("仲間になってくれて、ありがとう！", "Thank you for joining me!")]
    }
    override var readyFarewell: TutorLine { TutorLine("一緒にいっぱい聞こうね！", "Let's listen to lots together!") }
    override var readyCTA: String { "Let's go" }
}
