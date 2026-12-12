import UIKit

/// Playground only. Start inside a real lesson, then use the learner's reaction
/// to choose the level of the clip feed.
enum TokyoOnboarding {
    static func makeSteps(session: ImmersionSession) -> [OnboardingViewController] {
        let clips = ImmersionClipsStepViewController(session: session)
        clips.clipsTitle = "Now try a real clip"
        let paywall = ListenFirstPaywallStepViewController()
        paywall.continuesToNextStep = true
        let steps: [OnboardingViewController] = [
            TokyoTicketStep(session: session).withStepId("tokyo_ticket"),
            TokyoLevelStep(session: session).withStepId("tokyo_level"),
            clips.withStepId("tokyo_clips"),
            TokyoPlan(session: session).withStepId("tokyo_plan"),
            paywall.withStepId("paywall"),
            TokyoWelcome(session: session).withStepId("welcome"),
        ]
        steps.forEach { $0.showsGridUnderlay = true }
        return steps
    }
}

/// Keep the lesson's inline question, word taps and sentence swipes. Only the
/// surrounding navigation and progress recording differ from a standalone lesson.
private final class TokyoLessonPlayer: DialogueExperimentViewController {
    override func dialogueShowsOverflowButton() -> Bool { false }
    override func dialogueShowsMetadataHeader() -> Bool { false }
    override func dialogueHidesEnglishUntilSwipe() -> Bool { false }
    override func dialogueSceneImageWidthFraction() -> CGFloat { 0.66 }
}

private final class TokyoTicketStep: ImmersionStepViewController {
    private var player: TokyoLessonPlayer?

    override func buildStage() {
        guard let lesson = DialogueScenarioCollectionCatalog.bundledCollection(id: "train-station"),
              let scene = lesson.scenarios.first(where: { $0.id == "train-station/buying-a-ticket" })
        else {
            setupOnboarding(title: "Let’s try a clip", subtitle: "This lesson is unavailable.")
            revealCTA("Choose my level")
            return
        }

        setupOnboarding(title: "One ticket to Tokyo", subtitle: "Follow along. Tap any word or swipe a line to explore it.")
        let player = TokyoLessonPlayer(pointTitle: lesson.title, example: scene.example, scenarioID: scene.id)
        player.recordsCompletionOnPlaybackFinish = false
        player.sceneImageName = lesson.sceneImageName
        player.onPlaybackFinished = { [weak self] in self?.revealCTA("Keep going") }
        addChild(player)
        player.view.backgroundColor = .clear
        player.view.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(player.view)
        NSLayoutConstraint.activate([
            player.view.topAnchor.constraint(equalTo: stage.topAnchor),
            player.view.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            player.view.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            player.view.bottomAnchor.constraint(equalTo: stage.bottomAnchor),
        ])
        player.didMove(toParent: self)
        self.player = player
    }

    override func play() {
        guard let player else { return }
        player.playFromHost()
        // Allow moving on if audio is unavailable or the learner pauses to explore.
        timeline.after(16) { [weak self] in self?.revealCTA("Keep going") }
    }

    override func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if touch.view?.isDescendant(of: stage) == true { return false }
        return super.gestureRecognizer(gestureRecognizer, shouldReceive: touch)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        player?.pauseFromHost()
    }
}

private final class TokyoLevelStep: ImmersionStepViewController {
    private var chat: TutorChatView?

    override func buildStage() {
        setupOnboarding(title: "How did that feel?", subtitle: "Let’s find your listening level.")
        chat = installChat()
    }

    override func play() {
        chat?.play([
            .tutorText("I’m Hana. I’ll help pick your next listen."),
            .tutorText("How much could you follow **without the English**?"),
        ]) { [weak self] in
            self?.showChoices()
        }
    }

    private func showChoices() {
        let options: [(String, TutorLevel)] = [
            ("I’m just getting started", .brandNew),
            ("I caught a few phrases", .someKanji),
            ("I followed the conversation", .conversational),
        ]
        let cards = options.map { title, level in
            let card = OnboardingSummaryCard()
            card.text = title
            card.addAction(UIAction { [weak self, weak card] _ in
                guard let self else { return }
                playSelectionHaptic()
                immersion.level = level
                immersion.clipPreloader.start(level: immersion.jlptLevel)
                revealCTA("Try a clip")
                self.cards.forEach { $0.isChosen = $0 === card }
            }, for: .touchUpInside)
            return card
        }
        self.cards = cards
        chat?.appendCustom(cards, stagger: 0.07, scrollDuration: 0.4)
    }

    private var cards: [OnboardingSummaryCard] = []
}

private final class TokyoPlan: ImmersionStepViewController {
    private var mixCard: ImmersionDailyMixCard?
    let column = UIStackView()

    override func buildStage() {
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        column.axis = .vertical
        column.spacing = 12
        column.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(scroll)
        scroll.addSubview(column)
        let content = scroll.contentLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: stage.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: stage.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            column.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            column.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            column.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            column.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            column.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40),
        ])
        setupOnboarding(title: "Make it a daily habit",
                        subtitle: "How much time can you make for stories and clips?")
        let minutes = ImmersionContent.minuteOptions
        let pace = UISegmentedControl(items: minutes.map { "\($0) min" })
        pace.selectedSegmentIndex = minutes.firstIndex(of: immersion.minutesPerDay) ?? 1
        pace.addAction(UIAction { [weak self, weak pace] _ in
            guard let self, let pace else { return }
            immersion.minutesPerDay = minutes[pace.selectedSegmentIndex]
            updateMix()
        }, for: .valueChanged)
        column.addArrangedSubview(pace)
        column.setCustomSpacing(22, after: pace)
        updateMix()
    }

    override func play() {
        slideIn(column.arrangedSubviews)
        mixCard?.fillSplitBar()
    }

    private func updateMix() {
        mixCard?.removeFromSuperview()
        let mix = immersion.dailyMix
        let card = ImmersionDailyMixCard(
            eyebrow: "\(immersion.track) · DAILY MIX",
            minutes: mix.minutes,
            rows: [
                .init(symbol: "headphones", tint: TutorPalette.sakura,
                      title: "\(mix.scenes) story \(mix.scenes == 1 ? "scene" : "scenes")",
                      detail: "Listen, tap words and answer questions", weight: CGFloat(mix.scenes * 3)),
                .init(symbol: "play.rectangle.fill", tint: .systemIndigo,
                      title: "\(mix.clips) real clips", detail: "At your level", weight: CGFloat(mix.clips)),
            ])
        card.summaryLabel.text = "Leave a little time to replay your favorite lines."
        card.rowViews.forEach { $0.alpha = 1 }
        column.addArrangedSubview(card)
        mixCard = card
        if view.window != nil { card.fillSplitBar() }
        revealCTA("I’ll listen \(mix.minutes) minutes a day")
    }
}

private final class TokyoWelcome: TutorReadyStepViewController {
    override var locksOnboardingBack: Bool { true }
    override var hidesOnboardingProgress: Bool { true }
    override var readyBadge: String { "ようこそ！" }
    override var readyBadgeEnglish: String { "Welcome!" }
    override var readyFarewell: TutorLine {
        TutorLine("明日はどこに行こうか？", "Where should we go tomorrow?")
    }
    override var readyCTA: String { "Finish preview" }

    override func buildStage() {
        super.buildStage()
        setupOnboarding(title: "Welcome to Shizen",
                        subtitle: "See you tomorrow for \(session.minutesPerDay) minutes.")
    }
}
