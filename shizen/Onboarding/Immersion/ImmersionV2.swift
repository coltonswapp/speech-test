import UIKit
import NNKit

struct ImmersionGoal {
    let choice: String
    let wish: String
    let moment: String
    /// The kind of clips the plan says it leans toward, as a modifier: "anime and casual-speech".
    let clipKind: String
    /// A ballpark of those clips at their level, for the plan. Not a live count.
    let clipBallpark: Int

    static let options = [
        ImmersionGoal(choice: "✈️  Travel around Japan", wish: "travel around Japan confidently",
                      moment: "catching a platform change before you even look up at the board",
                      clipKind: "travel and everyday", clipBallpark: 350),
        ImmersionGoal(choice: "📺  Watch anime without subtitles", wish: "watch anime without subtitles",
                      moment: "laughing at a joke before you read the subtitles",
                      clipKind: "anime and casual-speech", clipBallpark: 400),
        ImmersionGoal(choice: "💬  Have real conversations", wish: "keep up in conversations",
                      moment: "hearing a question and answering without translating it first",
                      clipKind: "real conversation", clipBallpark: 450),
        ImmersionGoal(choice: "🏡  Live or work in Japan", wish: "feel at home in Japan",
                      moment: "following the lunch plans your coworkers are making",
                      clipKind: "work and daily-life", clipBallpark: 350),
        ImmersionGoal(choice: "❤️  Connect with people I love", wish: "feel closer to the people you love",
                      moment: "following a whole story someone you love is telling",
                      clipKind: "family and everyday", clipBallpark: 300),
        ImmersionGoal(choice: "🌸  Learn for the joy of it", wish: "enjoy learning Japanese",
                      moment: "hearing a familiar line in a song and finally getting it",
                      clipKind: "fun, everyday", clipBallpark: 500),
    ]
}

enum ImmersionV2 {
    static func makeSteps(session: ImmersionSession) -> [OnboardingViewController] {
        session.usesStoryDemo = true
        let clips = ImmersionClipsStepViewController(session: session)
        clips.clipsTitle = "Japanese as it’s spoken"
        var note = NaturalTeamNoteCopy.current
        note.hanaIntro = "One little note from the people who made Shizen."
        note.teamLines = [
            "We built Shizen for the moment you hear something in Japanese and think, “Wait, I got that.”",
            "Your subscription helps our small team make more stories and find more clips. Thanks for giving us a listen.",
        ]
        let paywall = ImmersionPaywallStepViewController()
        paywall.continuesToNextStep = true
        paywall.personalizedSubtitle = {
            guard let goal = session.listeningGoal else { return nil }
            return "You want to \(goal.wish). Keep listening with \(session.minutesPerDay) minutes of stories and clips a day."
        }
        let steps: [OnboardingViewController] = [
            ImmersionGoalIntroStepViewController(session: session).withStepId("intro"),
            ContextDemo(session: session).withStepId("context"),
            ImmersionLessonsStepViewController(session: session).withStepId("lessons"),
            clips.withStepId("clips"),
            GoalPlan(session: session).withStepId("plan"),
            GoalCommit(session: session).withStepId("commit"),
            NaturalTeamNoteHanaStepViewController(session: session, note: note).withStepId(NaturalOnboardingFlow.teamNoteStepId),
            paywall.withStepId("paywall"),
            GoalWelcome(session: session).withStepId("welcome"),
        ]
        steps.forEach { $0.showsGridUnderlay = true }
        return steps
    }

    /// Pin the recording used in the demo and its follow-up. Keep the original
    /// CMS preview path available if the lesson is ever removed from the bundle.
    static func storyScenes() -> [ImmersionContent.PreviewScene]? {
        guard let lesson = DialogueScenarioCollectionCatalog.bundledCollection(id: "train-station") else { return nil }
        let scenes = ["asking-the-price", "which-platform"].compactMap { key -> ImmersionContent.PreviewScene? in
            guard let scene = lesson.scenarios.first(where: { $0.id == "\(lesson.id)/\(key)" }),
                  let audio = scene.example.audioKey, GrammarAudioCatalog.bundledURL(for: audio) != nil else { return nil }
            return .init(lessonTitle: lesson.title, scenario: scene, thumbnailURL: nil)
        }
        return scenes.count == 2 ? scenes : nil
    }

    /// Prefer the most specific shared phrase. Never promise a match when the
    /// three pinned clips for this level have none.
    static func match(in clips: [ImmersionContent.TasteClip]) -> (index: Int, phrase: String)? {
        guard let scenes = storyScenes() else { return nil }
        // Only the first scene is guaranteed to be presented before Next.
        let lines = scenes.first?.scenario.lines.map(\.japanese) ?? []
        for phrase in ["いくらですか", "お願いします", "すみません", "ありがとうございます", "東京"] {
            guard lines.contains(where: { $0.contains(phrase) }) else { continue }
            if let index = clips.firstIndex(where: { $0.payload.sentences.contains { $0.textJP.contains(phrase) } }) {
                return (index, phrase)
            }
        }
        return nil
    }
}

/// Intro chat that asks the listening goal and stores it on the session. After the level pick
/// Hana recaps it, asks the reason, and once "That's my goal" is tapped the other reasons fold
/// away and she pictures the moment it's for before the CTA moves on.
final class ImmersionGoalIntroStepViewController: ImmersionIntroStepViewController {
    private var choices: [OnboardingSummaryCard] = []
    private weak var goalChat: TutorChatView?
    /// "That's my goal" was tapped and Hana has answered; the CTA now moves on.
    private var hasConfirmedGoal = false

    /// Hana's nod to the level they picked, before she asks why.
    private var levelRecap: String {
        switch natural.level {
        case .brandNew: return "Starting from zero? Perfect. Everything's built so you can follow from day one."
        case .kana, .someKanji: return "Bits and pieces, got it. Let's turn those into whole sentences."
        case .conversational: return "You can already chat, nice. Let's get your ear up to full speed."
        }
    }

    override func buildStage() {
        super.buildStage()
        choices = []
        hasConfirmedGoal = false
    }

    override func playAfterLevel(in chat: TutorChatView) {
        goalChat = chat
        chat.play([.tutorText(levelRecap)]) { [weak self, weak chat] in
            guard let self, let chat else { return }
            transitionHeader(title: "What’s your reason?", subtitle: "Choose the one that matters most to you.")
            chat.play([.tutorText("What would you love to do in Japanese, \(natural.displayName)?")]) { [weak self, weak chat] in
                self?.showGoalChoices(in: chat)
            }
        }
    }

    private func showGoalChoices(in chat: TutorChatView?) {
        guard let chat, let session = natural as? ImmersionSession else { return }
        choices = ImmersionGoal.options.map { goal in
            let card = OnboardingSummaryCard()
            card.text = goal.choice
            card.addAction(UIAction { [weak self, weak card] _ in
                guard let self, let card, !hasConfirmedGoal else { return }
                session.listeningGoal = goal
                choices.forEach { $0.isChosen = $0 === card }
                playSelectionHaptic()
                revealCTA("That’s my goal")
            }, for: .touchUpInside)
            return card
        }
        chat.appendCustom(choices, stagger: 0.05, scrollDuration: 0.4)
    }

    override func ctaTapped() {
        guard !hasConfirmedGoal,
              let goal = (natural as? ImmersionSession)?.listeningGoal,
              let chat = goalChat else {
            coordinator?.next()
            return
        }
        hasConfirmedGoal = true
        hideCTA(animated: true)
        HapticsHelper.lightHaptic()
        // The other reasons fold away; the chosen one stays as their answer.
        choices.forEach { $0.isUserInteractionEnabled = false }
        let others = choices.filter { !$0.isChosen }
        UIView.animate(withDuration: 0.35, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
            others.forEach {
                $0.alpha = 0
                $0.isHidden = true
            }
            chat.layoutIfNeeded()
        }
        timeline.after(0.45) { [weak self, weak chat] in
            chat?.play([
                .tutorJapanese(TutorLine("いいね！", "Love it!")),
                .tutorText("Picture this: **\(goal.moment)**."),
                .tutorText("Let's get you there."),
            ]) { [weak self] in
                self?.revealCTA("Show me how")
            }
        }
    }
}

private final class ContextDemo: ImmersionStepViewController {
    private let voice = NaturalVoicePlayer()
    private let question = NaturalClip(text: "すみません、いくらですか。", voice: 0,
                                       audioName: "asking-the-price", segment: 0)
    private var chat: TutorChatView?
    private var revealed = false
    override var progressBeatCount: Int { 2 }

    override func buildStage() {
        revealed = false
        NaturalVoicePlayer.prewarm(question)
        setupOnboarding(title: "Ever missed a whole sentence?", subtitle: "Even when you know some of the words?")
        chat = installChat()
    }

    override func play() {
        chat?.play([
            .tutorText("It’s hard to keep up when you’re translating every word in your head."),
            .tutorText("Try listening for the whole idea. What do you hear?"),
        ]) { [weak self] in
            guard let self else { return }
            var config = UIButton.Configuration.tinted()
            config.title = "Play again"
            config.image = UIImage(systemName: "speaker.wave.2.fill")
            config.imagePadding = 8
            config.cornerStyle = .capsule
            let replay = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.listen() })
            replay.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
            chat?.appendInBubbleColumn(replay)
            listen()
            revealCTA("Give me a hint")
        }
    }

    private func listen() { voice.play(question) }

    override func ctaTapped() {
        guard !revealed else { super.ctaTapped(); return }
        revealed = true
        hideCTA(animated: false)
        advanceProgressBeat(to: 1)
        transitionHeader(title: "Now picture the scene", subtitle: "You’re buying a train ticket in Japan.")
        chat?.play([.tutorText("The ticket agent shows you the route. You take out your wallet and ask…")]) { [weak self] in
            guard let self else { return }
            listen()
            chat?.append(.tutorJapanese(TutorLine(question.text, "Excuse me, how much is it?")))
            timeline.after(2.6) { [weak self] in
                self?.chat?.play([
                    .tutorText("The words stayed the same. The situation gave you a way in."),
                    .tutorText("That’s **comprehensible input**. You can follow the message while some words are still new."),
                ]) { [weak self] in self?.revealCTA("Hear the whole story") }
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        voice.stop()
    }
}

private final class GoalPlan: ImmersionPlanStepViewController {
    private var goal: ImmersionGoal? { (natural as? ImmersionSession)?.listeningGoal }

    override var progressBeatCount: Int { 3 }

    override var planPicker: (title: String, subtitle: String, options: [(minutes: Int, text: String)]) {
        ("How much time can you give Japanese each day?", "Pick a pace that works even on a busy day.", super.planPicker.options)
    }

    override func listeningChart(minutes: Int) -> (view: UIView, play: () -> Void) {
        let chart = UIStackView()
        chart.axis = .vertical
        chart.spacing = 14
        chart.backgroundColor = ExperimentPalette.cardSurface
        chart.layer.cornerRadius = 22
        chart.isLayoutMarginsRelativeArrangement = true
        chart.directionalLayoutMargins = .init(top: 20, leading: 20, bottom: 20, trailing: 20)
        let milestones = [("1 week", 7), ("1 month", 30), ("6 months", 180), ("1 year", 365)]
        var bars: [UIProgressView] = []
        for (label, days) in milestones {
            let period = UILabel()
            period.text = label
            period.font = .preferredFont(forTextStyle: .subheadline)
            let total = UILabel()
            total.text = days == 7 ? "\(days * minutes) min" : NaturalListeningStatView.duration(minutes: days * minutes)
            total.font = .monospacedDigitSystemFont(ofSize: 17, weight: .bold)
            total.textAlignment = .right
            let row = UIStackView(arrangedSubviews: [period, total])
            let bar = UIProgressView(progressViewStyle: .default)
            bar.progressTintColor = days == 365 ? TutorPalette.sakura : .systemIndigo
            bar.trackTintColor = ExperimentPalette.progressBarTrack
            bar.heightAnchor.constraint(equalToConstant: 8).isActive = true
            chart.addArrangedSubview(row)
            chart.setCustomSpacing(6, after: row)
            chart.addArrangedSubview(bar)
            bars.append(bar)
        }
        let note = UILabel()
        note.font = .preferredFont(forTextStyle: .caption1)
        note.textColor = .secondaryLabel
        note.numberOfLines = 0
        note.text = "Listening every day, using 30-day months and a 365-day year."
        chart.addArrangedSubview(note)
        return (chart, { [timeline] in
            for (index, bar) in bars.enumerated() {
                timeline.after(Double(index) * 0.25) {
                    bar.setProgress(Float(milestones[index].1) / 365, animated: !UIAccessibility.isReduceMotionEnabled)
                }
            }
        })
    }

    override var listeningMessages: [TutorChatView.Message] {
        guard let goal else { return super.listeningMessages }
        return [.tutorText("Imagine \(goal.moment). That’s what you’re listening for, \(natural.displayName).")]
    }

    override func willGeneratePlan() {
        advanceProgressBeat(to: 2)
        super.willGeneratePlan()
    }

    override var planChecklist: [String] {
        guard let goal else { return super.planChecklist }
        let mix = ImmersionContent.DailyMix(minutes: natural.minutesPerDay)
        return [
            "Your goal is to \(goal.wish)",
            "Matching stories to your \(natural.track) listening level",
            "Balancing \(mix.summary)",
            "Fitting it into \(mix.minutes) minutes a day",
        ]
    }

    override var planSummary: String {
        guard let goal else { return super.planSummary }
        return "You want to \(goal.wish). Start with a story, then listen for familiar words in real clips."
    }
}

private final class GoalCommit: ImmersionCommitStepViewController {
    override var holdsToCommit: Bool { true }
    override var promiseCaption: String { "I’ll listen for \(natural.minutesPerDay) minutes a day." }

    override func buildStage() {
        super.buildStage()
        let goal = (natural as? ImmersionSession)?.listeningGoal
        setupOnboarding(title: "A promise to yourself", subtitle: goal.map { "I want to \($0.wish)." })
    }

    override var askLines: [TutorLine] {
        [TutorLine("一日\(natural.minutesPerDay)分、一緒に聞こう！", "Let’s listen together for \(natural.minutesPerDay) minutes a day!")]
    }
}

private final class GoalWelcome: ImmersionWelcomeStepViewController {
    override var readySubtitle: String { "You’ve already taken your first step." }
    override var readyCapsules: [String] {
        ["🎧  Story lessons", "📱  Clips at your level", "⏱️  \(session.minutesPerDay) min a day"]
    }
}
