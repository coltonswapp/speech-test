//
//  ClipRecordingViewController.swift
//  shizen
//
//  Clip Replay: a 9:16 stage for screen recording a clip (Instagram / TikTok),
//  like Dialogue Replay. Record mode hides the status bar, navigation bar, and
//  home indicator. Two stages:
//
//  - Bubbles: the video on top and the transcript rolling in under it as glass
//    bubbles with word karaoke, over the clip's blurred thumbnail.
//  - Player: the real clip screen (`ClipPlayerViewController`) with its
//    transport, info row, and grabber hidden.
//
//  While recording, a tap plays / pauses and a long press leaves record mode.
//  YouTube's controls are off; its overlays are expected to be covered in post
//  with the downloaded video.
//

import QuartzCore
import UIKit

enum ClipRecordingStageStyle: String, CaseIterable {
    case bubbles
    case player

    var title: String {
        switch self {
        case .bubbles: return "Bubbles"
        case .player: return "Clip player"
        }
    }

    var subtitle: String {
        switch self {
        case .bubbles: return "Lines roll in under the video"
        case .player: return "The real clip screen, chrome hidden"
        }
    }

    var symbolName: String {
        switch self {
        case .bubbles: return "bubble.left.and.bubble.right"
        case .player: return "play.rectangle"
        }
    }

    private static let key = "clipRecording.stageStyle"

    static var saved: ClipRecordingStageStyle {
        get { UserDefaults.standard.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .bubbles }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}

/// Clip list in picker mode; a row opens the recording stage.
enum ClipRecordingListViewController {
    static func make() -> UIViewController {
        let list = ClipListViewController()
        list.title = "Clip Replay"
        list.onSelectClip = { [weak list] clip in
            list?.navigationController?.pushViewController(
                ClipRecordingViewController(clip: clip),
                animated: true
            )
        }
        return list
    }
}

final class ClipRecordingViewController: UIViewController {

    private enum Phase {
        case idle
        /// Record mode is on and playback starts after the lead-in.
        case armed
        case playing
        case paused
        case finished
    }

    private let clip: ClipSummary
    private var payload: ClipPayload?
    private var stageStyle = ClipRecordingStageStyle.saved
    private var phase: Phase = .idle {
        didSet { updatePlayButton() }
    }

    private var isRecordMode = false {
        didSet {
            guard isRecordMode != oldValue else { return }
            setNeedsStatusBarAppearanceUpdate()
            setNeedsUpdateOfHomeIndicatorAutoHidden()
            navigationController?.setNavigationBarHidden(isRecordMode, animated: true)
            playerStage?.setRecordingStage(isRecordMode, animated: true)
        }
    }

    private var playButton: UIBarButtonItem?
    private var overflowButton: UIBarButtonItem?
    private var armGeneration = 0

    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let watermarkLabel = UILabel()

    // Bubbles stage
    private var bubbleStage: ClipBubbleStageView?
    // Player stage
    private var playerStage: ClipPlayerViewController?

    private var displayLink: CADisplayLink?

    init(clip: ClipSummary) {
        self.clip = clip
        super.init(nibName: nil, bundle: nil)
        title = clip.title ?? clip.clipID
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var prefersStatusBarHidden: Bool { isRecordMode }
    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }
    override var prefersHomeIndicatorAutoHidden: Bool { isRecordMode }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = ExperimentPalette.pageBackground
        configureNavigation()
        configureStatus()
        configureWatermark()

        let tap = UITapGestureRecognizer(target: self, action: #selector(stageTapped))
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(stageLongPressed(_:)))
        longPress.minimumPressDuration = 0.6
        view.addGestureRecognizer(longPress)

        installStage()
        load()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if isRecordMode { navigationController?.setNavigationBarHidden(true, animated: animated) }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        startDisplayLink()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopDisplayLink()
        pause()
        if isMovingFromParent || isBeingDismissed {
            armGeneration += 1
            isRecordMode = false
        }
    }

    // MARK: - Chrome

    private func configureNavigation() {
        let play = UIBarButtonItem(
            image: UIImage(systemName: "play.fill"),
            primaryAction: UIAction { [weak self] _ in self?.playTapped() }
        )
        play.accessibilityLabel = "Play"
        playButton = play

        let record = UIBarButtonItem(
            title: "Record",
            primaryAction: UIAction { [weak self] _ in self?.recordTapped() }
        )

        let overflow = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: makeOverflowMenu())
        overflow.accessibilityLabel = "More"
        overflowButton = overflow
        navigationItem.rightBarButtonItems = [overflow, record, play]
    }

    private func makeOverflowMenu() -> UIMenu {
        let stages = ClipRecordingStageStyle.allCases.map { style in
            UIAction(
                title: style.title,
                subtitle: style.subtitle,
                image: UIImage(systemName: style.symbolName),
                state: style == stageStyle ? .on : .off
            ) { [weak self] _ in self?.setStageStyle(style) }
        }
        var children: [UIMenuElement] = [
            UIMenu(title: "Stage", options: .displayInline, children: stages),
        ]
        if stageStyle == .bubbles {
            children.append(UIMenu(options: .displayInline, children: [
                UIAction(
                    title: "English Under Lines",
                    image: UIImage(systemName: "character.bubble"),
                    state: ClipBubbleStageView.showsEnglish ? .on : .off
                ) { [weak self] _ in
                    ClipBubbleStageView.showsEnglish.toggle()
                    self?.bubbleStage?.rebuild(at: self?.bubbleStage?.currentTime ?? 0)
                    self?.refreshOverflowMenu()
                },
            ]))
        }
        children.append(UIMenu(options: .displayInline, children: [
            UIAction(title: "Restart", image: UIImage(systemName: "arrow.counterclockwise")) { [weak self] _ in
                self?.restart(play: false)
            },
        ]))
        return UIMenu(children: children)
    }

    private func refreshOverflowMenu() {
        overflowButton?.menu = makeOverflowMenu()
    }

    private func updatePlayButton() {
        let playing = phase == .playing
        playButton?.image = UIImage(systemName: playing ? "pause.fill" : "play.fill")
        playButton?.accessibilityLabel = playing ? "Pause" : "Play"
    }

    private func configureStatus() {
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.textColor = .secondaryLabel
        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = true
        view.addSubview(statusLabel)
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
        ])
    }

    private func configureWatermark() {
        watermarkLabel.text = "shizenapp.com"
        watermarkLabel.font = .systemFont(ofSize: 11, weight: .medium)
        watermarkLabel.textColor = .secondaryLabel
        watermarkLabel.alpha = 0.65
        watermarkLabel.textAlignment = .center
        watermarkLabel.isUserInteractionEnabled = false
        watermarkLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(watermarkLabel)
        NSLayoutConstraint.activate([
            watermarkLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            watermarkLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
        ])
    }

    private func bringOverlaysToFront() {
        view.bringSubviewToFront(spinner)
        view.bringSubviewToFront(statusLabel)
        view.bringSubviewToFront(watermarkLabel)
    }

    // MARK: - Stage

    private func setStageStyle(_ style: ClipRecordingStageStyle) {
        guard style != stageStyle else { return }
        pause()
        armGeneration += 1
        isRecordMode = false
        phase = .idle
        stageStyle = style
        ClipRecordingStageStyle.saved = style
        installStage()
        refreshOverflowMenu()
    }

    private func installStage() {
        bubbleStage?.tearDown()
        bubbleStage?.removeFromSuperview()
        bubbleStage = nil
        if let playerStage {
            playerStage.pausePlayback()
            playerStage.willMove(toParent: nil)
            playerStage.view.removeFromSuperview()
            playerStage.removeFromParent()
            self.playerStage = nil
        }

        switch stageStyle {
        case .bubbles:
            let stage = ClipBubbleStageView(clip: clip)
            stage.translatesAutoresizingMaskIntoConstraints = false
            view.insertSubview(stage, at: 0)
            NSLayoutConstraint.activate([
                stage.topAnchor.constraint(equalTo: view.topAnchor),
                stage.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                stage.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                stage.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
            stage.onStateChange = { [weak self] in self?.syncPhaseWithPlayer() }
            if let payload { stage.apply(payload) }
            bubbleStage = stage
        case .player:
            let player = ClipPlayerViewController(clipID: clip.clipID, preview: clip)
            player.analyticsSource = "clipReplay"
            player.allowsExploring = false
            player.presentsBreakdownAsSheet = true
            addChild(player)
            player.view.translatesAutoresizingMaskIntoConstraints = false
            view.insertSubview(player.view, at: 0)
            NSLayoutConstraint.activate([
                player.view.topAnchor.constraint(equalTo: view.topAnchor),
                player.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                player.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                player.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
            player.didMove(toParent: self)
            playerStage = player
        }
        bringOverlaysToFront()
    }

    private func load() {
        spinner.startAnimating()
        Task { [weak self] in
            guard let self else { return }
            do {
                let payload = try await ContentCMSClient.fetchClip(id: self.clip.clipID)
                self.spinner.stopAnimating()
                self.payload = payload
                if payload.isDeprecated {
                    self.statusLabel.text = "This video is no longer available."
                    return
                }
                self.bubbleStage?.apply(payload)
            } catch {
                self.spinner.stopAnimating()
                self.statusLabel.text = "Couldn’t load this clip.\n\(error.localizedDescription)"
            }
        }
    }

    // MARK: - Playback

    private var isPlaying: Bool {
        switch stageStyle {
        case .bubbles: return bubbleStage?.isPlaying ?? false
        case .player: return playerStage?.isPlaybackActive ?? false
        }
    }

    private func play() {
        switch stageStyle {
        case .bubbles: bubbleStage?.play()
        case .player: playerStage?.startPlayback()
        }
        phase = .playing
    }

    private func pause() {
        switch stageStyle {
        case .bubbles: bubbleStage?.pause()
        case .player: playerStage?.pausePlayback()
        }
        if phase == .playing || phase == .armed { phase = .paused }
    }

    private func restart(play: Bool) {
        switch stageStyle {
        case .bubbles: bubbleStage?.restart(play: play)
        case .player: playerStage?.restartFromBeginning(play: play)
        }
        phase = play ? .playing : .idle
    }

    /// The Player stage's video can be tapped directly (and the Bubbles stage
    /// stops itself at the clip's end), so follow the player rather than assume.
    private func syncPhaseWithPlayer() {
        if stageStyle == .bubbles, bubbleStage?.hasFinished == true {
            phase = .finished
            return
        }
        switch phase {
        case .armed, .finished:
            break
        case .playing where !isPlaying:
            phase = .paused
        case .idle where isPlaying, .paused where isPlaying:
            phase = .playing
        default:
            break
        }
    }

    // MARK: - Actions

    private func playTapped() {
        switch phase {
        case .playing:
            pause()
        case .finished:
            restart(play: true)
        case .idle, .paused, .armed:
            armGeneration += 1
            play()
        }
    }

    /// Record mode on, back to the first line, then plays after a short beat so
    /// the recording starts on a clean frame.
    private func recordTapped() {
        guard payload?.isDeprecated == false else { return }
        restart(play: false)
        isRecordMode = true
        phase = .armed
        armGeneration += 1
        let generation = armGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + DialogueContentPlaybackTiming.recordStartDelay) { [weak self] in
            guard let self, self.armGeneration == generation, self.isRecordMode else { return }
            self.play()
        }
    }

    /// Bubbles stage: a tap anywhere plays / pauses. The Player stage handles taps
    /// itself (the video toggles playback, words open callouts).
    @objc private func stageTapped() {
        guard stageStyle == .bubbles else { return }
        switch phase {
        case .armed:
            armGeneration += 1
            play()
        case .playing:
            pause()
        case .paused, .idle:
            play()
        case .finished:
            if isRecordMode {
                isRecordMode = false
            } else {
                restart(play: true)
            }
        }
    }

    @objc private func stageLongPressed(_ press: UILongPressGestureRecognizer) {
        guard press.state == .began, isRecordMode else { return }
        armGeneration += 1
        pause()
        isRecordMode = false
    }

    // MARK: - Display link

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func tick() {
        bubbleStage?.tick()
        if stageStyle == .player { syncPhaseWithPlayer() }
    }
}

// MARK: - Bubbles stage

/// Video card on top, transcript bubbles rolling in below it (newest at the
/// bottom, older ones pushed up under a fade), over the clip's blurred thumbnail.
private final class ClipBubbleStageView: UIView {

    private static let showsEnglishKey = "clipRecording.showsEnglish"
    static var showsEnglish: Bool {
        get { UserDefaults.standard.object(forKey: showsEnglishKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: showsEnglishKey) }
    }

    private static let sideInset: CGFloat = 16
    private static let playerCornerRadius: CGFloat = 20
    /// Shorts are capped at this share of the stage height.
    private static let portraitHeightFraction: CGFloat = 0.46
    /// A line's bubble appears this long before its audio starts.
    private static let lineLeadIn: TimeInterval = 0.12
    private static let japaneseFont = UIFont.systemFont(ofSize: 22, weight: .medium)
    private static let rowSpacing: CGFloat = 26
    /// Room on each side of the bubbles inside the full-width roll area, so a long
    /// line's focus scale and glow aren't clipped at the screen edges.
    private static let rollSideInset: CGFloat = 20
    /// Space kept under the newest line (above the watermark).
    private static let rollBottomInset: CGFloat = 36
    private static let topFadeHeight: CGFloat = 56

    var onStateChange: (() -> Void)?

    private let clip: ClipSummary
    private var payload: ClipPayload?
    private var tokensBySentence: [Int: [ClipPayload.Token]] = [:]
    private var sentences: [ClipPayload.Sentence] = []

    private let backdrop = ClipAmbientBackdropView()
    private let playerView = YouTubeClipPlayerView()
    private let rollView = UIView()
    private let rollFade = CAGradientLayer()
    private let bubbleStack = UIStackView()
    private var rows: [ClipRecordingBubbleRow] = []
    /// Sentences shown so far (rows may have dropped the oldest off the top).
    private var shownCount = 0
    private var playerConstraints: [NSLayoutConstraint] = []
    private(set) var hasFinished = false

    var isPlaying: Bool { playerView.isPlaying }
    var currentTime: TimeInterval { playerView.currentTime }

    init(clip: ClipSummary) {
        self.clip = clip
        super.init(frame: .zero)
        backgroundColor = ExperimentPalette.pageBackground

        backdrop.translatesAutoresizingMaskIntoConstraints = false
        addSubview(backdrop)

        playerView.translatesAutoresizingMaskIntoConstraints = false
        playerView.layer.cornerRadius = Self.playerCornerRadius
        playerView.layer.cornerCurve = .continuous
        playerView.clipsToBounds = true
        playerView.onStateChange = { [weak self] _ in self?.onStateChange?() }
        // The stage's own tap plays / pauses; the embed's tap would toggle a second time.
        playerView.isUserInteractionEnabled = false
        addSubview(playerView)

        rollView.translatesAutoresizingMaskIntoConstraints = false
        rollView.clipsToBounds = true
        rollView.isUserInteractionEnabled = false
        rollFade.colors = [UIColor.clear.cgColor, UIColor.black.cgColor, UIColor.black.cgColor]
        rollView.layer.mask = rollFade
        addSubview(rollView)

        bubbleStack.axis = .vertical
        bubbleStack.alignment = .fill
        bubbleStack.spacing = Self.rowSpacing
        bubbleStack.translatesAutoresizingMaskIntoConstraints = false
        rollView.addSubview(bubbleStack)

        // Lines start under the video; once they overflow, the newest stays at the
        // bottom and older ones slide up under the fade.
        let stackTop = bubbleStack.topAnchor.constraint(equalTo: rollView.topAnchor, constant: Self.topFadeHeight / 2)
        stackTop.priority = .defaultLow
        NSLayoutConstraint.activate([
            backdrop.topAnchor.constraint(equalTo: topAnchor),
            backdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),

            rollView.topAnchor.constraint(equalTo: playerView.bottomAnchor, constant: 4),
            rollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            rollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            rollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            stackTop,
            bubbleStack.bottomAnchor.constraint(
                lessThanOrEqualTo: safeAreaLayoutGuide.bottomAnchor,
                constant: -Self.rollBottomInset
            ),
            bubbleStack.leadingAnchor.constraint(equalTo: rollView.leadingAnchor, constant: Self.rollSideInset),
            bubbleStack.trailingAnchor.constraint(equalTo: rollView.trailingAnchor, constant: -Self.rollSideInset),
        ])
        applyPlayerShape(portrait: clip.isPortrait)
        backdrop.loadThumbnail(videoID: clip.videoID)
        playerView.load(videoID: clip.videoID, startSeconds: clip.startSec, showsControls: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func tearDown() {
        playerView.pause()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rollFade.frame = rollView.bounds
        let fade = rollView.bounds.height > 0 ? Self.topFadeHeight / rollView.bounds.height : 0
        rollFade.locations = [0, NSNumber(value: Double(min(fade, 1))), 1]
        CATransaction.commit()
        backdrop.track(sourceFrame: playerView.frame)
        let width = rowMaxWidth
        if width > 0 { rows.forEach { $0.setMaxWidth(width) } }
    }

    /// Widest a bubble may be: the stack's width, less room for the focused line's 4% scale.
    private var rowMaxWidth: CGFloat {
        let rollWidth = rollView.bounds.width > 0 ? rollView.bounds.width : bounds.width
        return floor((rollWidth - Self.rollSideInset * 2) / 1.04)
    }

    private func applyPlayerShape(portrait: Bool) {
        NSLayoutConstraint.deactivate(playerConstraints)
        let top = playerView.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 12)
        if portrait {
            let height = playerView.heightAnchor.constraint(
                equalTo: heightAnchor,
                multiplier: Self.portraitHeightFraction
            )
            height.priority = .defaultHigh
            playerConstraints = [
                top,
                playerView.centerXAnchor.constraint(equalTo: centerXAnchor),
                height,
                playerView.widthAnchor.constraint(equalTo: playerView.heightAnchor, multiplier: 9.0 / 16.0),
                playerView.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -Self.sideInset * 2),
            ]
        } else {
            playerConstraints = [
                top,
                playerView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.sideInset),
                playerView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.sideInset),
                playerView.heightAnchor.constraint(equalTo: playerView.widthAnchor, multiplier: 9.0 / 16.0),
            ]
        }
        NSLayoutConstraint.activate(playerConstraints)
    }

    func apply(_ payload: ClipPayload) {
        self.payload = payload
        sentences = payload.sentences.sorted { $0.startSec < $1.startSec }
        tokensBySentence = Dictionary(grouping: payload.tokens.sorted { $0.position < $1.position }, by: \.sentenceIndex)
        if payload.media.isPortrait != clip.isPortrait { applyPlayerShape(portrait: payload.media.isPortrait) }
        if payload.media.videoID != clip.videoID || payload.media.startSec != clip.startSec {
            backdrop.loadThumbnail(videoID: payload.media.videoID)
            playerView.load(videoID: payload.media.videoID, startSeconds: payload.media.startSec, showsControls: false)
        }
        rebuild(at: playerView.currentTime)
    }

    // MARK: Playback

    func play() {
        guard let payload else { return }
        if hasFinished || playerView.currentTime >= payload.media.endSec - 0.05 {
            restart(play: true)
            return
        }
        playerView.play()
    }

    func pause() {
        playerView.pause()
    }

    func restart(play: Bool) {
        guard let payload else { return }
        hasFinished = false
        playerView.seek(to: payload.media.startSec)
        rebuild(at: payload.media.startSec)
        if play { playerView.play() } else { playerView.pause() }
        onStateChange?()
    }

    func tick() {
        guard let payload else { return }
        let time = playerView.currentTime
        if playerView.state == .playing, time >= payload.media.endSec {
            playerView.pause()
            hasFinished = true
            onStateChange?()
        }
        let target = visibleCount(at: time)
        if target < shownCount {
            // Seeked back: lay the lines out again without animation.
            rebuild(at: time)
        } else if target > shownCount {
            // One line per frame keeps the roll animation readable after a seek ahead.
            appendRow(for: shownCount, animated: target - shownCount == 1)
        }
        for row in rows {
            row.applyKaraoke(time: time, isActive: row === rows.last)
        }
    }

    private func visibleCount(at time: TimeInterval) -> Int {
        sentences.filter { $0.startSec - Self.lineLeadIn <= time }.count
    }

    // MARK: Rows

    func rebuild(at time: TimeInterval) {
        rows.forEach { $0.removeFromSuperview() }
        rows = []
        shownCount = 0
        let target = visibleCount(at: time)
        while shownCount < target { appendRow(for: shownCount, animated: false) }
        layoutIfNeeded()
    }

    private func appendRow(for index: Int, animated: Bool) {
        guard sentences.indices.contains(index) else { return }
        let sentence = sentences[index]
        let row = ClipRecordingBubbleRow(
            sentence: sentence,
            tokens: tokensBySentence[sentence.index] ?? [],
            font: Self.japaneseFont,
            showsEnglish: Self.showsEnglish
        )
        row.setMaxWidth(rowMaxWidth)
        shownCount = index + 1
        let previous = rows.last
        // Where the stack sat before this line, so the earlier lines' slide up animates.
        rollView.layoutIfNeeded()
        let stackTopBefore = bubbleStack.frame.minY
        rows.append(row)
        bubbleStack.addArrangedSubview(row)
        rollView.layoutIfNeeded()

        guard animated else {
            previous?.setFocus(0)
            row.setFocus(1)
            dropRowsAboveTop()
            return
        }
        // Once the lines overflow, the stack's top moves up by the new line's height:
        // hold it where it was, start the new line just below the screen's bottom
        // edge, then let both settle together.
        bubbleStack.transform = CGAffineTransform(translationX: 0, y: stackTopBefore - bubbleStack.frame.minY)
        let rowTopOnScreen = row.convert(row.bounds, to: self).minY
        row.transform = CGAffineTransform(translationX: 0, y: max(0, bounds.maxY - rowTopOnScreen))
        UIView.animate(
            withDuration: 0.6,
            delay: 0,
            usingSpringWithDamping: 0.88,
            initialSpringVelocity: 0,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            self.bubbleStack.transform = .identity
            row.transform = .identity
            row.setFocus(1)
            previous?.setFocus(0)
        } completion: { _ in
            self.dropRowsAboveTop()
        }
    }

    /// Rows that slid entirely above the roll area are gone for good (a seek back rebuilds).
    private func dropRowsAboveTop() {
        while rows.count > 1, let first = rows.first,
              first.convert(first.bounds, to: rollView).maxY < -40 {
            first.removeFromSuperview()
            rows.removeFirst()
        }
    }
}

/// One transcript line: a glass bubble with furigana and word karaoke, English below.
private final class ClipRecordingBubbleRow: UIView {

    private struct TimedRange {
        let start: TimeInterval
        let end: TimeInterval
        let range: NSRange
    }

    private let bubble: DialogueJapaneseBubbleView
    private let englishLabel: UILabel?
    private let sentenceEnd: TimeInterval
    private var timedRanges: [TimedRange] = []
    private var appliedKey: Int = -2

    init(sentence: ClipPayload.Sentence, tokens: [ClipPayload.Token], font: UIFont, showsEnglish: Bool) {
        sentenceEnd = sentence.endSec
        let label = FuriganaTranscriptLabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.clipsToBounds = false
        label.numberOfLines = 0
        JapaneseFuriganaBuilder.applyDialogueBubbleDisplay(
            to: label,
            text: sentence.textJP,
            font: font,
            textColor: .label
        )
        bubble = DialogueJapaneseBubbleView(label: label)
        bubble.setBackgroundStyle(.glass)
        bubble.setTailEdge(.none)
        bubble.setUnderglowConfiguration(.forSpeaker(.leading))

        let english = sentence.textEN?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if showsEnglish, !english.isEmpty {
            let caption = UILabel()
            caption.font = .systemFont(ofSize: 15, weight: .regular)
            caption.textColor = .secondaryLabel
            caption.numberOfLines = 0
            caption.text = english
            caption.translatesAutoresizingMaskIntoConstraints = false
            englishLabel = caption
        } else {
            englishLabel = nil
        }
        super.init(frame: .zero)

        let column = UIStackView(arrangedSubviews: [bubble])
        column.axis = .vertical
        column.alignment = .leading
        column.spacing = 6
        column.translatesAutoresizingMaskIntoConstraints = false
        if let englishLabel {
            let wrap = UIView()
            wrap.translatesAutoresizingMaskIntoConstraints = false
            wrap.addSubview(englishLabel)
            NSLayoutConstraint.activate([
                englishLabel.topAnchor.constraint(equalTo: wrap.topAnchor),
                englishLabel.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
                englishLabel.leadingAnchor.constraint(
                    equalTo: wrap.leadingAnchor,
                    constant: DialogueJapaneseBubbleView.horizontalContentPadding / 2
                ),
                englishLabel.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            ])
            column.addArrangedSubview(wrap)
        }
        addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor),
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        installTokens(tokens, text: sentence.textJP, on: label)
        setFocus(0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Finds each token in the line, maps it onto the displayed string (which carries
    /// glue characters for wrapping), keeps words whole across line wraps, and draws the
    /// clips transcript's word underlines. The same ranges drive the karaoke. A surface
    /// that isn't found in order is skipped.
    private func installTokens(_ tokens: [ClipPayload.Token], text: String, on label: FuriganaTranscriptLabel) {
        guard let attributed = label.attributedText, attributed.length > 0 else { return }
        let display = attributed.string
        let original = text as NSString
        var cursor = 0
        var found: [(token: ClipPayload.Token, range: NSRange)] = []
        for token in tokens where !token.surface.isEmpty {
            let search = NSRange(location: cursor, length: max(0, original.length - cursor))
            let range = original.range(of: token.surface, options: [], range: search)
            guard range.location != NSNotFound else { continue }
            cursor = NSMaxRange(range)
            guard let mapped = DialogueContentLineWrap.mapOriginalUTF16Range(range, onto: display),
                  mapped.length > 0 else { continue }
            found.append((token, mapped))
        }
        guard !found.isEmpty else { return }

        let glued = DialogueContentLineWrap.gluingTokens(in: attributed, ranges: found.map(\.range))
        label.attributedText = glued.attributed
        timedRanges = zip(found, glued.ranges).map { item, range in
            TimedRange(start: item.token.startSec, end: item.token.endSec, range: range)
        }
        label.underlinedRanges = zip(found, glued.ranges)
            .filter { !Self.isPunctuationOnly($0.0.token.surface) }
            .map(\.1)
    }

    private static func isPunctuationOnly(_ surface: String) -> Bool {
        let skip = CharacterSet.punctuationCharacters
            .union(.symbols)
            .union(.whitespacesAndNewlines)
        return surface.unicodeScalars.allSatisfy { skip.contains($0) }
    }

    func setMaxWidth(_ width: CGFloat) {
        let textWidth = max(0, width - bubble.layoutHorizontalContentPadding)
        guard abs(bubble.label.preferredMaxLayoutWidth - textWidth) > 0.5 else { return }
        bubble.label.preferredMaxLayoutWidth = textWidth
        bubble.label.setNeedsLayout()
        bubble.invalidateIntrinsicContentSize()
        englishLabel?.preferredMaxLayoutWidth = textWidth
        englishLabel?.invalidateIntrinsicContentSize()
        invalidateIntrinsicContentSize()
    }

    /// 1 = the line being spoken (lit glass, slightly larger); 0 = an earlier line.
    func setFocus(_ amount: CGFloat) {
        let clamped = max(0, min(1, amount))
        bubble.setEmphasis(clamped)
        let scale = 1 + 0.04 * clamped
        bubble.transform = CGAffineTransform(scaleX: scale, y: scale)
        alpha = 0.55 + 0.45 * clamped
    }

    /// Highlights the word under the playhead; between words the last one stays lit
    /// until the line ends.
    func applyKaraoke(time: TimeInterval, isActive: Bool) {
        var index: Int?
        if isActive, time < sentenceEnd {
            index = timedRanges.lastIndex { $0.start <= time }
        }
        let fullHeight = ExperimentSettings.dialogueTokenSyncHighlightStyle == .full
        let key = (index ?? -1) + (fullHeight ? 10_000 : 0)
        guard key != appliedKey else { return }
        appliedKey = key
        if let index {
            bubble.label.setTokenHighlightPreservingLayout(
                foregroundColor: .label,
                highlightedRange: timedRanges[index].range,
                fullHeight: fullHeight,
                highlightColor: bubble.tokenHighlightColor
            )
        } else {
            bubble.label.setForegroundColorPreservingLayout(.label)
        }
    }
}
