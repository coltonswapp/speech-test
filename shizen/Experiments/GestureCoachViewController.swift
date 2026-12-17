//
//  GestureCoachViewController.swift
//  shizen
//
//  Playground draft: teaches the transcript gestures one at a time by having the
//  learner do them on real bubbles, with Hana cheering each one.
//  Step 1 (full sheet): swipe a line left for English. Then swipe right, which does
//  what it does in a lesson and opens the line's breakdown.
//  Step 2 (full sheet over step 1): tap a word, then press, hold, and drag a phrase.
//

import InteractionKit
import NNKit
import UIKit

final class GestureCoachViewController: UIViewController {

    /// The coach in a full-height sheet. No navigation bar: the coach draws its own header.
    static func makeSheet(onFinish: (() -> Void)? = nil) -> UIViewController {
        let coach = GestureCoachViewController()
        coach.onFinish = onFinish
        GestureCoachText.configureFullSheet(coach)
        return coach
    }

    /// Called once when the coach closes, by finishing, its X, or a swipe down.
    var onFinish: (() -> Void)?

    private func notifyClosed() {
        guard let onFinish else { return }
        self.onFinish = nil
        onFinish()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed { notifyClosed() }
    }

    fileprivate struct Line {
        let speaker: String
        let side: DialogueSpeakerSide
        let japanese: String
        let english: String
        /// The phrase step 2 asks them to select, about three tokens long.
        var targetPhrase: String?
        /// The word step 2 asks them to tap.
        var targetWord: String?
        /// Hand-written words and glosses, so the breakdown looks live without the gateway.
        var script: SentenceScrubScript?
        /// Glosses for multi-word selections the script's word-by-word join reads badly for.
        var phraseGlosses: [String: ContextualGlossResult] = [:]
    }

    private static let lines: [Line] = [
        Line(
            speaker: "Kenji", side: .leading,
            japanese: "あ、もう次の授業の時間ですね。", english: "Oh, it's already time for the next class.",
            targetPhrase: "次の授業", targetWord: "授業",
            script: SentenceScrubScript(
                words: [
                    .init("あ", "oh", note: "A small sound for suddenly noticing something."),
                    .init("もう", "already"),
                    .init("次", "next"),
                    .init("の", "('s)", note: "Links 次 to 授業: \"next\" describes \"class\"."),
                    .init("授業", "class, lesson"),
                    .init("の", "of", note: "Links 授業 to 時間: the class's time."),
                    .init("時間", "time"),
                    .init("です", "it is", note: "Polite \"is\"."),
                    .init("ね", "isn't it?", note: "Looks for agreement, like \"right?\""),
                ],
                nuance: .init(
                    naturalMeaning: "Oh, it's already time for our next class.",
                    impliedMeaning: "Kenji just noticed the clock and is nudging Yui to get going.",
                    notes: ""
                )
            ),
            phraseGlosses: [
                "次の授業": ContextualGlossResult(
                    meaning: "the next class",
                    grammarNote: "次 (next) + の + 授業 (class). の lets 次 describe 授業.",
                    relatedWords: []
                ),
            ]
        ),
        Line(
            speaker: "Yui", side: .trailing,
            japanese: "本当だ。急ごう！", english: "You're right. Let's hurry!",
            targetPhrase: "本当だ", targetWord: "本当",
            script: SentenceScrubScript(
                words: [
                    .init("本当", "true, real"),
                    .init("だ", "it is", note: "Casual \"is\", the everyday form of です."),
                    .init("急ごう", "let's hurry", note: "The \"let's\" form of 急ぐ (to hurry)."),
                ],
                nuance: .init(
                    naturalMeaning: "Oh, you're right. Let's hurry!",
                    impliedMeaning: "Yui checks the time too, agrees, and is already getting up.",
                    notes: ""
                )
            ),
            phraseGlosses: [
                "本当だ": ContextualGlossResult(
                    meaning: "you're right, that's true",
                    grammarNote: "本当 (true) + だ (is). Said when you realize someone has a point.",
                    relatedWords: []
                ),
            ]
        ),
        // A third line, so there's more than one bubble to try things on.
        Line(
            speaker: "Kenji", side: .leading,
            japanese: "先生はもう教室にいるかな。", english: "I wonder if the teacher's already in the classroom.",
            targetPhrase: "教室にいる", targetWord: "教室",
            script: SentenceScrubScript(
                words: [
                    .init("先生", "teacher"),
                    .init("は", "(topic)", note: "Marks the teacher as what the line is about."),
                    .init("もう", "already"),
                    .init("教室", "classroom"),
                    .init("に", "in", note: "Marks where someone or something is."),
                    .init("いる", "is (there)", note: "\"To be\" for people and animals."),
                    .init("かな", "I wonder", note: "Casual wondering, often said half to yourself."),
                ],
                nuance: .init(
                    naturalMeaning: "I wonder if the teacher's already in the classroom.",
                    impliedMeaning: "Kenji's a little worried they'll walk in late.",
                    notes: ""
                )
            ),
            phraseGlosses: [
                "教室にいる": ContextualGlossResult(
                    meaning: "is in the classroom",
                    grammarNote: "教室 (classroom) + に (in) + いる (is there). に marks where the teacher is.",
                    relatedWords: []
                ),
            ]
        ),
    ]

    /// Swipe left is shown on Yui's line: it has room to move left.
    private static let swipeLeftHintLineIndex = 1

    private static let japaneseBubbleFont: UIFont = {
        let base = UIFont.preferredFont(forTextStyle: .title2)
        return .systemFont(ofSize: base.pointSize, weight: .medium)
    }()

    /// One gesture is taught at a time; `praising` is the pause while Hana celebrates.
    /// Hana's hello, then tap a word, then swipe left, then swipe right.
    private enum Phase { case intro, tapWord, praising, swipeLeft, swipeRight }

    // MARK: State

    private var phase: Phase = .intro
    /// Where the swipe-right and tap hints play. Every line opens its own breakdown.
    private static let breakdownLineIndex = 0
    private var hintTimer: Timer?

    // MARK: Views

    private let stageView = UIView()
    private let hana = GestureCoachHanaSays(mascotSize: 132)
    private let scrim = GestureCoachBottomScrim()
    private var didGreet = false
    private let handView = GestureCoachHandView()

    private var swipeContainers: [DialogueBubbleSwipeRevealContainer] = []
    private var englishWrappers: [UIView] = []
    private var japaneseLabels: [FuriganaTranscriptLabel] = []
    /// Underlined words per line, in the label's display text.
    private var lineTokens: [[(range: NSRange, surface: String)]] = []
    /// The word whose quick look-up is open.
    private var openCallout: (line: Int, token: Int)?
    private lazy var tokenizer = JapaneseTokenizer()

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ExperimentPalette.pageBackground
        configureLayout()
        buildSwipeStage()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !didGreet {
            didGreet = true
            hana.say("Let's get you acquainted with a few **tips and tricks** for the app.") { [weak self] in
                self?.beginTapWord()
            }
        }
        restartHints(after: 1.6)
    }

    private func beginTapWord() {
        guard phase == .intro else { return }
        phase = .tapWord
        hana.say("Tap any **underlined word** for a quick look-up.")
        restartHints(after: 1.6)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopHints()
        dismissCallout(animated: false)
    }

    // MARK: Layout

    private func configureLayout() {
        let header = GestureCoachHeader(step: "STEP 1 OF 2", title: "Tap and swipe") { [weak self] in
            self?.finish()
        }

        stageView.translatesAutoresizingMaskIntoConstraints = false
        stageView.clipsToBounds = false


        hana.rubyContext = Self.lines[Self.breakdownLineIndex].japanese

        view.addSubview(header)
        view.addSubview(stageView)
        // Hana floats over the lines with a blur under her, rather than taking space from them.
        view.addSubview(scrim)
        view.addSubview(hana)
        view.addSubview(handView)

        let guide = view.safeAreaLayoutGuide
        let inset: CGFloat = 20
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: guide.topAnchor, constant: GestureCoachHeader.topInset),
            header.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: inset),
            header.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),

            stageView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 28),
            stageView.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: inset),
            stageView.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -inset),

            // Hana sits at the bottom over everything and talks, like the onboarding tutor.
            scrim.topAnchor.constraint(equalTo: hana.topAnchor, constant: -GestureCoachText.scrimLeadIn),
            scrim.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrim.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrim.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            hana.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: inset),
            hana.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -inset),
            hana.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -16),
        ])
    }

    private func buildSwipeStage() {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = DialogueBubbleLayout.spacingAfterSpokenLine(previousSpeaker: "a", nextSpeaker: "b")
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (index, line) in Self.lines.enumerated() {
            stack.addArrangedSubview(makeLineRow(line, index: index))
        }
        stageView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: stageView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: stageView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: stageView.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: stageView.bottomAnchor),
        ])
    }

    private func makeLineRow(_ line: Line, index: Int) -> UIView {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.clipsToBounds = false

        let column = UIStackView()
        column.axis = .vertical
        column.alignment = line.side == .leading ? .leading : .trailing
        column.spacing = 6
        column.translatesAutoresizingMaskIntoConstraints = false

        let speakerLabel = UILabel()
        speakerLabel.font = GrammarJapaneseTypography.scenarioSpeakerFont
        speakerLabel.textColor = .secondaryLabel
        speakerLabel.textAlignment = line.side == .trailing ? .right : .left
        speakerLabel.adjustsFontForContentSizeCategory = true
        speakerLabel.text = "\(line.speaker):"
        let speakerWrapper = DialogueBubbleLayout.insetMetadataWrapper(around: speakerLabel, side: line.side)
        column.addArrangedSubview(speakerWrapper)
        column.setCustomSpacing(4, after: speakerWrapper)

        let japaneseLabel = FuriganaTranscriptLabel()
        japaneseLabel.translatesAutoresizingMaskIntoConstraints = false
        japaneseLabel.clipsToBounds = false
        japaneseLabel.numberOfLines = 0
        japaneseLabel.lineBreakMode = .byWordWrapping
        japaneseLabel.textAlignment = .natural
        japaneseLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        japaneseLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        japaneseLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        JapaneseFuriganaBuilder.applyDialogueBubbleDisplay(
            to: japaneseLabel,
            text: line.japanese,
            font: Self.japaneseBubbleFont,
            textColor: .label
        )
        installUnderlines(on: japaneseLabel, text: line.japanese)
        japaneseLabel.tag = index
        japaneseLabel.isUserInteractionEnabled = true
        japaneseLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleWordTap(_:))))
        japaneseLabels.append(japaneseLabel)

        let bubble = DialogueJapaneseBubbleView(label: japaneseLabel)
        bubble.setBackgroundStyle(.glass)
        bubble.setUnderglowConfiguration(.forSpeaker(line.side))
        // Full emphasis keeps the glass and speaker-colored glow on at rest, as in onboarding.
        // At 0 they only show mid-swipe.
        bubble.setEmphasis(1)
        bubble.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        bubble.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let container = DialogueBubbleSwipeRevealContainer(bubbleView: bubble)
        container.chromeEdge = line.side == .leading ? .trailing : .leading
        // Swipe right unlocks once swipe left has been learned.
        container.allowsExpand = false
        container.expandResetsAfterCommit = true
        container.expandAccessibilityHint = "swipe right to break the line down"
        // Swipes unlock one at a time, after the word tap.
        container.allowsProgressiveReveal = false
        container.progressiveRevealAccessibilityHint = "swipe left to show or hide English"
        container.onCommit = { [weak self] in
            self?.handleSwipeRight(lineIndex: index)
        }
        container.onProgressiveRevealCommit = { [weak self] in
            self?.handleSwipeLeft(lineIndex: index)
        }
        swipeContainers.append(container)
        column.addArrangedSubview(container)
        container.alignChromeBottom(to: speakerLabel)

        let englishLabel = UILabel()
        englishLabel.font = .preferredFont(forTextStyle: .subheadline)
        englishLabel.textColor = .secondaryLabel
        englishLabel.textAlignment = line.side == .trailing ? .right : .left
        englishLabel.numberOfLines = 0
        englishLabel.adjustsFontForContentSizeCategory = true
        englishLabel.text = line.english
        let englishWrapper = DialogueBubbleLayout.insetMetadataWrapper(around: englishLabel, side: line.side)
        englishWrapper.isHidden = true
        englishWrapper.alpha = 0
        englishWrappers.append(englishWrapper)
        column.addArrangedSubview(englishWrapper)

        row.addSubview(column)
        DialogueBubbleLayout.pinMessageColumn(column, to: row, side: line.side)
        return row
    }

    // MARK: Word taps

    /// Underlines each word, as the lesson transcript does, keeping words whole across wraps.
    private func installUnderlines(on label: FuriganaTranscriptLabel, text: String) {
        var tokens: [(range: NSRange, surface: String)] = []
        if let display = label.attributedText?.string, !display.isEmpty {
            let skip = CharacterSet.punctuationCharacters.union(.symbols).union(.whitespacesAndNewlines)
            for token in tokenizer.tokenize(text) {
                guard !token.text.unicodeScalars.allSatisfy({ skip.contains($0) }),
                      let range = DialogueContentLineWrap.mapOriginalUTF16Range(NSRange(token.range, in: text), onto: display),
                      range.length > 0 else { continue }
                tokens.append((range, token.text))
            }
        }
        if !tokens.isEmpty, let attributed = label.attributedText {
            let glued = DialogueContentLineWrap.gluingTokens(in: attributed, ranges: tokens.map(\.range))
            label.attributedText = glued.attributed
            tokens = zip(tokens, glued.ranges).map { ($1, $0.surface) }
            label.underlinedRanges = tokens.map(\.range)
        }
        lineTokens.append(tokens)
    }

    @objc private func handleWordTap(_ gesture: UITapGestureRecognizer) {
        guard let label = gesture.view as? FuriganaTranscriptLabel else { return }
        let lineIndex = label.tag
        guard let tokenIndex = label.underlinedRangeIndex(at: gesture.location(in: label)) else {
            dismissCallout(animated: true)
            return
        }
        showCallout(line: lineIndex, token: tokenIndex)
    }

    /// The lesson's quick look-up: the word marked and a definition callout over it.
    private func showCallout(line lineIndex: Int, token tokenIndex: Int) {
        guard japaneseLabels.indices.contains(lineIndex), lineTokens[lineIndex].indices.contains(tokenIndex) else { return }
        if let open = openCallout, open.line == lineIndex, open.token == tokenIndex {
            dismissCallout(animated: true)
            return
        }
        if let open = openCallout, open.line != lineIndex {
            japaneseLabels[open.line].selectedUnderlineIndex = nil
        }
        let label = japaneseLabels[lineIndex]
        let surface = lineTokens[lineIndex][tokenIndex].surface
        let fragments = label.underlinedRangeFragments(at: tokenIndex)
        guard !fragments.isEmpty else { return }
        openCallout = (lineIndex, tokenIndex)
        label.selectedUnderlineIndex = tokenIndex
        UISelectionFeedbackGenerator().selectionChanged()
        DefinitionCalloutPresenter.shared.presentOrUpdate(
            content: .jmdict(surface: surface, sentence: Self.lines[lineIndex].japanese),
            surface: surface,
            lineFragments: fragments,
            in: label,
            gap: 6,
            onOutsideTap: { [weak self] in self?.dismissCallout(animated: true) }
        ) { [weak self] _ in
            self?.dismissCallout(animated: true)
        }
        handleWordLookedUp()
    }

    private func dismissCallout(animated: Bool) {
        guard let open = openCallout else { return }
        openCallout = nil
        japaneseLabels[open.line].selectedUnderlineIndex = nil
        DefinitionCalloutPresenter.shared.dismiss(animated: animated)
    }

    private func handleWordLookedUp() {
        // A word tapped while Hana is still saying hello counts too.
        guard phase == .tapWord || phase == .intro else { return }
        phase = .praising
        stopHints()
        hana.cheer("Nice! That's a quick look-up.") { [weak self] in
            self?.beginSwipeLeft()
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private func beginSwipeLeft() {
        dismissCallout(animated: true)
        phase = .swipeLeft
        swipeContainers.forEach { $0.allowsProgressiveReveal = true }
        hana.say("Every line can be swiped too. Swipe one **left** to see the English.")
        restartHints(after: 1.6)
    }

    // MARK: Swipes

    private func handleSwipeLeft(lineIndex: Int) {
        dismissCallout(animated: true)
        guard englishWrappers.indices.contains(lineIndex) else { return }
        let wrapper = englishWrappers[lineIndex]
        let show = wrapper.isHidden
        UIView.animate(withDuration: 0.3, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            wrapper.isHidden = !show
            wrapper.alpha = show ? 1 : 0
            self.view.layoutIfNeeded()
        }
        guard show, phase == .swipeLeft else { return }

        // Celebrate, then move on to swipe right.
        phase = .praising
        stopHints()
        hana.cheer("Nice! That's the English.") { [weak self] in
            self?.beginSwipeRight()
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private func beginSwipeRight() {
        phase = .swipeRight
        swipeContainers.forEach { $0.allowsExpand = true }
        hana.say("Now swipe any line **right** to break it down.")
        restartHints(after: 1.4)
        prepareBreakdowns()
    }

    /// Does what a lesson does: the bubble snaps back and the line's breakdown opens.
    private func handleSwipeRight(lineIndex: Int) {
        dismissCallout(animated: false)
        guard phase == .swipeRight, Self.lines.indices.contains(lineIndex), presentedViewController == nil else { return }
        stopHints()
        FeatureTips.markLearned(FeatureTips.swipeToInspect)
        hana.cheer("Here's the breakdown!")
        UISelectionFeedbackGenerator().selectionChanged()
        // Just long enough for the bubble to start snapping back; Hana's cheer keeps
        // playing behind the sheet as it rises.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.presentBreakdown(lineIndex: lineIndex)
        }
    }

    /// Built and loaded ahead of the swipe, so its word panel, tokens, and furigana
    /// aren't set up while the sheet should already be rising.
    private var preparedBreakdowns: [Int: GestureCoachBreakdownSheetController] = [:]

    /// Builds each line's breakdown sheet, one per run loop pass so no single frame stalls.
    /// The hinted line goes first.
    private func prepareBreakdowns() {
        let order = [Self.breakdownLineIndex] + Self.lines.indices.filter { $0 != Self.breakdownLineIndex }
        for (step, index) in order.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05 * Double(step)) { [weak self] in
                guard let self, self.preparedBreakdowns[index] == nil else { return }
                let breakdown = GestureCoachBreakdownSheetController(line: Self.lines[index])
                breakdown.loadViewIfNeeded()
                self.preparedBreakdowns[index] = breakdown
            }
        }
    }

    private func presentBreakdown(lineIndex: Int) {
        guard presentedViewController == nil, view.window != nil else { return }
        stopHints()
        let breakdown = preparedBreakdowns[lineIndex]
            ?? GestureCoachBreakdownSheetController(line: Self.lines[lineIndex])
        // Each opening starts fresh, so a reopened sheet greets and coaches again.
        preparedBreakdowns[lineIndex] = nil
        breakdown.onFinish = { [weak self] in self?.finish() }
        breakdown.onDismissedEarly = { [weak self] in
            // Dragged down before finishing: back to the lines to open it again.
            guard let self else { return }
            self.hana.say("Swipe any line **right** to open a breakdown again.")
            self.restartHints(after: 1.8)
            self.prepareBreakdowns()
        }
        present(breakdown, animated: true)
    }

    /// Dismisses the coach and the breakdown sheet above it, if any.
    private func finish() {
        stopHints()
        let presenter = presentingViewController ?? self
        presenter.dismiss(animated: true) { [weak self] in self?.notifyClosed() }
    }

    // MARK: Ghost-hand hints

    private func stopHints() {
        hintTimer?.invalidate()
        hintTimer = nil
        handView.stop()
    }

    /// Repeats the current gesture as a ghost hand until it's done.
    private func restartHints(after delay: TimeInterval) {
        hintTimer?.invalidate()
        guard phase != .praising, phase != .intro else { return }
        hintTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.playHint()
                self.hintTimer = Timer.scheduledTimer(withTimeInterval: 3.6, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.playHint() }
                }
            }
        }
    }

    private func playHint() {
        guard view.window != nil, presentedViewController == nil else { return }
        let container: DialogueBubbleSwipeRevealContainer?
        let right: Bool
        switch phase {
        case .tapWord:
            playTapHint()
            return
        case .swipeLeft: (container, right) = (swipeContainers[Self.swipeLeftHintLineIndex], false)
        case .swipeRight: (container, right) = (swipeContainers[Self.breakdownLineIndex], true)
        case .praising, .intro: return
        }
        guard let container else { return }
        view.bringSubviewToFront(handView)
        let frame = container.convert(container.bounds, to: view)
        let start = CGPoint(x: frame.midX, y: frame.midY)
        hana.watch(start, in: view)
        handView.playDrag(from: start, to: CGPoint(x: start.x + (right ? 70 : -70), y: start.y), holdFirst: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            if right {
                container.playExpandHint()
            } else {
                container.playProgressiveRevealHint()
            }
        }
    }

    /// Taps the target word (授業) on Kenji's line, or its first underlined word.
    private func playTapHint() {
        let lineIndex = Self.breakdownLineIndex
        guard japaneseLabels.indices.contains(lineIndex), !lineTokens[lineIndex].isEmpty else { return }
        let target = Self.lines[lineIndex].targetWord
        let tokenIndex = lineTokens[lineIndex].firstIndex { $0.surface == target } ?? 0
        let label = japaneseLabels[lineIndex]
        guard let fragment = label.underlinedRangeFragments(at: tokenIndex).first else { return }
        let rect = label.convert(fragment, to: view)
        let point = CGPoint(x: rect.midX, y: rect.maxY - rect.height * 0.3)
        view.bringSubviewToFront(handView)
        hana.watch(point, in: view)
        handView.playDrag(from: point, to: point, holdFirst: false)
    }
}

// MARK: - Step 2: breakdown sheet

/// What swiping right opens, as a full sheet built from the real breakdown parts: the
/// scrubbable sentence and the word detail panel (lookup, contextual gloss, definitions).
/// Glosses come from the line's script after a fake load, so nothing calls the gateway.
/// Hana sits at the bottom and asks for a specific word, then a specific phrase, outlined.
private final class GestureCoachBreakdownSheetController: UIViewController, UIScrollViewDelegate {

    var onFinish: (() -> Void)?
    /// Dragged down without finishing.
    var onDismissedEarly: (() -> Void)?

    private enum Phase { case tapWord, praising, selectSpan, done }

    private static let contentInset: CGFloat = 20

    private static let sentenceFont: UIFont = {
        let base = UIFont.preferredFont(forTextStyle: .title1)
        if let bold = base.fontDescriptor.withSymbolicTraits(.traitBold) {
            return UIFont(descriptor: bold, size: 0)
        }
        return base
    }()

    private let line: GestureCoachViewController.Line
    private var phase: Phase = .tapWord
    private var didFinish = false
    private var didGreet = false
    private var hintTimer: Timer?
    /// Token ranges of the line's target word and phrase, once tokens land.
    private var targetWordRange: ClosedRange<Int>?
    private var targetPhraseRange: ClosedRange<Int>?

    private lazy var header = GestureCoachHeader(step: "STEP 2 OF 2", title: "Break it down") { [weak self] in
        self?.finishFlow()
    }
    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let sentenceView = ScrubbableSentenceView(engine: JapaneseScrubSentenceEngine.shared)
    private let englishLabel = UILabel()
    private let emptyStateLabel = UILabel()
    private let detailView: WordDictionaryDetailView = {
        let view = WordDictionaryDetailView()
        view.showsCompounds = false
        view.showsSenseSuggestion = false
        // No flashcards in the coach for now.
        view.showsSaveButton = false
        view.allowsCommonUses = false
        return view
    }()
    private let hana = GestureCoachHanaSays(mascotSize: 132)
    private let scrim = GestureCoachBottomScrim()
    private let targetOutline = GestureCoachTargetOutline()
    private let handView = GestureCoachHandView()

    fileprivate init(line: GestureCoachViewController.Line) {
        self.line = line
        super.init(nibName: nil, bundle: nil)
        GestureCoachText.configureFullSheet(self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ExperimentPalette.pageBackground
        configureSentence()
        configureDetail()
        configureLayout()
    }

    private func configureSentence() {
        sentenceView.translatesAutoresizingMaskIntoConstraints = false
        sentenceView.showCalloutOnScrub = false
        sentenceView.sentenceLineView.textAlignment = .natural
        sentenceView.onSelectionChanged = { [weak self] index, surface in
            guard index != nil, let surface, !surface.isEmpty else { return }
            self?.handleWordSelected(surface)
        }
        sentenceView.onSpanSelected = { [weak self] range, surface in
            self?.handleSpanSelected(range: range, surface: surface)
        }
        sentenceView.onTokensApplied = { [weak self] _ in
            guard let self else { return }
            self.findTargets()
            self.view.setNeedsLayout()
        }
        // Scripted tokens keep 次の授業 to exactly three tokens, as the instructions say.
        if let tokens = line.script?.tokens(in: line.japanese), !tokens.isEmpty {
            sentenceView.configureWithTokens(
                sentence: line.japanese,
                font: Self.sentenceFont,
                tokens: tokens.map(\.asScrubToken),
                showsFurigana: true,
                clearInteraction: true,
                preservesTokenBoundaries: true
            )
        } else {
            sentenceView.configure(sentence: line.japanese, font: Self.sentenceFont, showsFurigana: true)
        }
        sentenceView.bindDismissOnScroll(scrollView)

        englishLabel.font = .preferredFont(forTextStyle: .body)
        englishLabel.textColor = .secondaryLabel
        englishLabel.numberOfLines = 0
        englishLabel.adjustsFontForContentSizeCategory = true
        englishLabel.text = line.english
    }

    /// The real word panel, with every tap-through that would leave the coach turned off.
    private func configureDetail() {
        detailView.onSelectRelatedWord = nil
        detailView.onSelectCommonUsesExample = nil
        detailView.onSelectKanji = nil
        detailView.onSelectCompound = nil
        if let script = line.script {
            detailView.contextualGlossProvider = GestureCoachGlossProvider(script: script, phrases: line.phraseGlosses)
        }
        detailView.isHidden = true

        emptyStateLabel.font = .preferredFont(forTextStyle: .subheadline)
        emptyStateLabel.textColor = .tertiaryLabel
        emptyStateLabel.textAlignment = .center
        emptyStateLabel.numberOfLines = 0
        emptyStateLabel.adjustsFontForContentSizeCategory = true
        emptyStateLabel.text = "Pick a word to see what it means here."
    }

    private func configureLayout() {
        let divider = UIView()
        divider.backgroundColor = .separator
        divider.heightAnchor.constraint(equalToConstant: 1 / max(1, traitCollection.displayScale)).isActive = true

        contentStack.axis = .vertical
        contentStack.spacing = 10
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        [sentenceView, englishLabel, divider, emptyStateLabel, detailView].forEach {
            contentStack.addArrangedSubview($0)
        }
        contentStack.setCustomSpacing(18, after: englishLabel)
        contentStack.setCustomSpacing(18, after: divider)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.showsVerticalScrollIndicator = false
        scrollView.delegate = self
        scrollView.addSubview(contentStack)

        hana.rubyContext = line.japanese

        view.addSubview(header)
        view.addSubview(scrollView)
        // Hana floats over the content with a blur under her; the scroll view runs to the
        // bottom and insets its content so the last of it can scroll clear of her.
        view.addSubview(scrim)
        view.addSubview(hana)
        // Over the sentence, under the touch dot; neither takes touches.
        view.addSubview(targetOutline)
        view.addSubview(handView)

        let guide = view.safeAreaLayoutGuide
        let content = scrollView.contentLayoutGuide
        let frame = scrollView.frameLayoutGuide
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: guide.topAnchor, constant: GestureCoachHeader.topInset),
            header.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: Self.contentInset),
            header.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),

            scrollView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 16),
            scrollView.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            scrim.topAnchor.constraint(equalTo: hana.topAnchor, constant: -GestureCoachText.scrimLeadIn),
            scrim.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrim.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrim.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            contentStack.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            contentStack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            contentStack.leadingAnchor.constraint(equalTo: frame.leadingAnchor, constant: Self.contentInset),
            contentStack.trailingAnchor.constraint(equalTo: frame.trailingAnchor, constant: -Self.contentInset),

            // Hana at the bottom, as in step 1.
            hana.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: Self.contentInset),
            hana.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -Self.contentInset),
            hana.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -16),
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Room to scroll the end of the word panel up past Hana.
        let clearance = max(0, scrollView.frame.maxY - hana.frame.minY) + 16
        if abs(scrollView.contentInset.bottom - clearance) > 0.5 {
            scrollView.contentInset.bottom = clearance
            scrollView.verticalScrollIndicatorInsets.bottom = clearance
        }
        positionTargetOutline()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        positionTargetOutline()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !didGreet {
            didGreet = true
            hana.say(tapInstruction)
        }
        restartHints(after: 1.5)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        hintTimer?.invalidate()
        hintTimer = nil
        handView.stop()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if !didFinish { onDismissedEarly?() }
    }

    // MARK: Targets

    private var tapInstruction: String {
        if let word = line.targetWord {
            return "Tap **\(word)** to look it up."
        }
        return "Tap any **word** to look it up."
    }

    private var spanInstruction: String {
        if let phrase = line.targetPhrase, let range = targetPhraseRange,
           let first = sentenceView.sentenceLineView.surface(covering: range.lowerBound...range.lowerBound),
           let last = sentenceView.sentenceLineView.surface(covering: range.upperBound...range.upperBound) {
            return "Now press and hold **\(first)**, then drag to **\(last)** to select \(phrase)."
        }
        return "Now press and hold a word, then **drag** across a phrase."
    }

    /// Finds the shortest run of tokens whose text is exactly `text`.
    private func tokenRange(matching text: String?) -> ClosedRange<Int>? {
        guard let text, !text.isEmpty else { return nil }
        let lineView = sentenceView.sentenceLineView
        let count = lineView.tokenCount
        guard count > 0 else { return nil }
        for length in 1...min(5, count) {
            for start in 0...(count - length) {
                let range = start...(start + length - 1)
                if lineView.surface(covering: range) == text { return range }
            }
        }
        return nil
    }

    private func findTargets() {
        targetWordRange = tokenRange(matching: line.targetWord)
        targetPhraseRange = tokenRange(matching: line.targetPhrase)
        positionTargetOutline()
    }

    /// The tokens Hana is asking about, in this view's coordinates.
    private func targetRect(for range: ClosedRange<Int>?) -> CGRect? {
        guard let range else { return nil }
        let lineView = sentenceView.sentenceLineView
        let rects = range.compactMap { lineView.wordBoundsInTextView(forTokenIndex: $0) }
        guard let first = rects.first else { return nil }
        let union = rects.dropFirst().reduce(first) { $0.union($1) }
        return lineView.convert(union, to: view)
    }

    private var currentTarget: ClosedRange<Int>? {
        switch phase {
        case .tapWord: return targetWordRange
        case .praising, .selectSpan: return targetPhraseRange
        case .done: return nil
        }
    }

    private func positionTargetOutline() {
        guard phase != .praising else { return }
        guard let rect = targetRect(for: currentTarget) else {
            targetOutline.setVisible(false)
            return
        }
        targetOutline.frame = rect.insetBy(dx: -6, dy: -4)
        // Hidden once the sentence scrolls up under the header.
        targetOutline.setVisible(rect.minY >= scrollView.frame.minY)
    }

    // MARK: Gesture results

    private func showDetail(for surface: String) {
        detailView.configure(
            surface: surface,
            sentence: line.japanese,
            showsCommonUses: false,
            lineEnglish: line.english,
            allowsSavedEntryContext: false
        )
        detailView.isHidden = false
        emptyStateLabel.isHidden = true
    }

    private func handleWordSelected(_ surface: String) {
        showDetail(for: surface)
        guard phase == .tapWord else { return }
        phase = .praising
        stopHints()
        targetOutline.setVisible(false)
        hana.cheer("Nice! There's what it means here, plus the dictionary.") { [weak self] in
            guard let self, self.phase == .praising else { return }
            self.phase = .selectSpan
            self.positionTargetOutline()
            self.hana.say(self.spanInstruction)
            self.restartHints(after: 1.6)
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private func handleSpanSelected(range: ClosedRange<Int>, surface: String) {
        sentenceView.showSpanHighlight(range)
        showDetail(for: surface)
        guard phase == .selectSpan || phase == .praising else { return }
        // With a known target, only that phrase counts; a near miss gets a nudge.
        if let target = targetPhraseRange, range != target, let phrase = line.targetPhrase {
            hana.say("Close! Try selecting just **\(phrase)**.")
            restartHints(after: 2.0)
            return
        }
        phase = .done
        stopHints()
        FeatureTips.markLearned(FeatureTips.holdToMultiSelect)
        targetOutline.setVisible(false)
        // Then why it matters, while the phrase's gloss is on screen.
        hana.cheer("You've got it! That's a whole phrase.", burst: .medium) { [weak self] in
            guard let self else { return }
            self.hana.say(self.phraseExplanation, nextTitle: "Got it") { [weak self] in
                self?.finishFlow()
            }
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        header.showDone { [weak self] in self?.finishFlow() }
    }

    /// Words make sense alone, but some only mean what they mean together.
    private var phraseExplanation: String {
        if let phrase = line.targetPhrase, let meaning = line.phraseGlosses[phrase]?.meaning {
            return "Words are handy on their own, but **together** they can mean more: \(phrase) is \"\(meaning).\" Select a phrase anytime to see what it means as a whole. And that's every gesture!"
        }
        return "Words are handy on their own, but **together** they can mean more. Select a phrase anytime to see what it means as a whole. And that's every gesture!"
    }

    private func finishFlow() {
        didFinish = true
        stopHints()
        onFinish?()
    }

    // MARK: Hints

    private func stopHints() {
        hintTimer?.invalidate()
        hintTimer = nil
        handView.stop()
    }

    private func restartHints(after delay: TimeInterval) {
        hintTimer?.invalidate()
        guard phase == .tapWord || phase == .selectSpan else { return }
        hintTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.playHint()
                self.hintTimer = Timer.scheduledTimer(withTimeInterval: 3.6, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.playHint() }
                }
            }
        }
    }

    /// Taps the target word, then presses and drags across the target phrase.
    private func playHint() {
        guard view.window != nil, sentenceView.tokenCount > 1 else { return }
        // The sentence has to be on screen for the dot to point at it.
        if scrollView.contentOffset.y > 1 {
            scrollView.setContentOffset(.zero, animated: true)
            return
        }
        view.bringSubviewToFront(handView)
        let lineView = sentenceView.sentenceLineView
        let lineFrame = lineView.convert(lineView.bounds, to: view)
        // Lower half of the kana, below the furigana.
        func touchPoint(_ index: Int) -> CGPoint? {
            guard let rect = lineView.wordBoundsInTextView(forTokenIndex: index) else { return nil }
            let r = lineView.convert(rect, to: view)
            return CGPoint(x: r.midX, y: r.maxY - r.height * 0.3)
        }
        let fallbackY = min(lineFrame.maxY, lineFrame.minY + 44) - 4
        switch phase {
        case .tapWord:
            let point = targetWordRange.flatMap { touchPoint($0.lowerBound) }
                ?? CGPoint(x: lineFrame.minX + lineFrame.width * 0.3, y: fallbackY)
            hana.watch(point, in: view)
            handView.playDrag(from: point, to: point, holdFirst: false)
        case .selectSpan:
            let start = targetPhraseRange.flatMap { touchPoint($0.lowerBound) }
                ?? CGPoint(x: lineFrame.minX + 18, y: fallbackY)
            let end = targetPhraseRange.flatMap { touchPoint($0.upperBound) }
                ?? CGPoint(x: min(lineFrame.maxX - 18, lineFrame.minX + lineFrame.width * 0.55), y: fallbackY)
            hana.watch(start, in: view)
            handView.playDrag(from: start, to: end, holdFirst: true)
        case .praising, .done:
            return
        }
    }
}

// MARK: - Scripted glosses

/// The line's script, plus hand-written glosses for phrases, after the script's fake load.
/// Anything unscripted fails, and the detail panel falls back to the bundled dictionary.
private struct GestureCoachGlossProvider: ContextualGlossProviding {
    let script: SentenceScrubScript
    let phrases: [String: ContextualGlossResult]

    var isAvailable: Bool { true }

    func cachedResult(for request: ContextualGlossRequest) async -> ContextualGlossResult? {
        nil
    }

    func explain(_ request: ContextualGlossRequest) async throws -> ContextualGlossResult {
        try await Task.sleep(for: SentenceScrubScript.glossDelay)
        let surface = request.surface.trimmingCharacters(in: .whitespacesAndNewlines)
        if let phrase = phrases[surface] { return phrase }
        guard let gloss = script.gloss(for: surface) else { throw ScriptedContextualGlossProvider.Unscripted() }
        return gloss
    }
}

// MARK: - Header

/// The coach's own title view, in place of a navigation bar: step and title on the
/// left, a glass close X on the right that can turn into a prominent Done.
private final class GestureCoachHeader: UIView {

    /// Below the sheet's grabber.
    static let topInset: CGFloat = 20

    private let closeButton = UIButton(type: .system)
    private var action: () -> Void

    init(step: String, title: String, onClose: @escaping () -> Void) {
        action = onClose
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let stepLabel = UILabel()
        GestureCoachText.styleStep(stepLabel, text: step)
        let titleLabel = UILabel()
        GestureCoachText.styleTitle(titleLabel, text: title)
        let titles = UIStackView(arrangedSubviews: [stepLabel, titleLabel])
        titles.axis = .vertical
        titles.spacing = 6
        titles.translatesAutoresizingMaskIntoConstraints = false

        var config = UIButton.Configuration.glass()
        config.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        config.baseForegroundColor = .label
        config.cornerStyle = .capsule
        closeButton.configuration = config
        closeButton.accessibilityLabel = "Close"
        closeButton.addAction(UIAction { [weak self] _ in self?.action() }, for: .primaryActionTriggered)
        closeButton.translatesAutoresizingMaskIntoConstraints = false

        addSubview(titles)
        addSubview(closeButton)
        NSLayoutConstraint.activate([
            titles.topAnchor.constraint(equalTo: topAnchor),
            titles.leadingAnchor.constraint(equalTo: leadingAnchor),
            titles.bottomAnchor.constraint(equalTo: bottomAnchor),
            titles.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -12),

            closeButton.topAnchor.constraint(equalTo: topAnchor, constant: -4),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
            closeButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Swaps the X for a blue Done that runs `action`.
    func showDone(action: @escaping () -> Void) {
        self.action = action
        var config = UIButton.Configuration.prominentGlass()
        config.title = "Done"
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 18)
        closeButton.accessibilityLabel = "Done"
        UIView.transition(with: closeButton, duration: 0.25, options: .transitionCrossDissolve) {
            self.closeButton.configuration = config
        }
    }
}

// MARK: - Target outline

/// A dashed blue outline around the tokens Hana is asking about, gently breathing.
private final class GestureCoachTargetOutline: UIView {
    private let shape = CAShapeLayer()

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        alpha = 0
        shape.fillColor = UIColor.systemBlue.withAlphaComponent(0.08).cgColor
        shape.strokeColor = UIColor.systemBlue.withAlphaComponent(0.7).cgColor
        shape.lineWidth = 1.5
        shape.lineDashPattern = [5, 4]
        layer.addSublayer(shape)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        shape.frame = bounds
        shape.path = UIBezierPath(roundedRect: bounds, cornerRadius: 10).cgPath
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        shape.fillColor = UIColor.systemBlue.withAlphaComponent(0.08).resolvedColor(with: traitCollection).cgColor
        shape.strokeColor = UIColor.systemBlue.withAlphaComponent(0.7).resolvedColor(with: traitCollection).cgColor
    }

    func setVisible(_ visible: Bool) {
        let target: CGFloat = visible ? 1 : 0
        guard alpha != target else { return }
        UIView.animate(withDuration: 0.25) { self.alpha = target }
        if visible, !UIAccessibility.isReduceMotionEnabled {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.45
            pulse.duration = 0.9
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            shape.add(pulse, forKey: "pulse")
        } else if !visible {
            shape.removeAnimation(forKey: "pulse")
        }
    }
}

// MARK: - Hana

/// Hana big at the bottom left, giving the instructions in a chat bubble up and to her right.
/// She floats over the screen: only her Next button takes touches, so whatever is behind
/// her stays usable. Bubble and typing dots are the onboarding tutor's. `**word**` gets the
/// blue highlighter. Her eyes stay open; the smiling presets close them.
private final class GestureCoachHanaSays: UIView {

    /// Looking over at her bubble, as in the onboarding chat.
    private static let saidExpression = MascotExpression([.lookX: 0.55, .lookY: 0.1])
    private static let typingExpression = MascotPreset.thinking.expression
    /// Wide eyes and sparks, no smile, so the eyes stay open.
    private static let cheerExpression = MascotExpression([.eyeSize: 1.15, .sparks: 1, .lookX: 0.4, .lookY: -0.25, .tilt: -0.1])
    /// The onboarding tutor's bubble font, so reference ruby matches it.
    private static let bubbleFont = UIFont.systemFont(ofSize: 16, weight: .regular)

    /// Japanese Hana quotes (次, 授業) is read the way it's read in this line. On its own
    /// among English, MeCab can pick another reading (次 → じ instead of つぎ).
    var rubyContext: String?

    private let mascotSize: CGFloat
    private let mascot: MascotView
    private let bubbleSlot = UIView()
    /// A soft tap as the thinking dots become words. Kept around and prepared, or it's too late to feel.
    private let materializeHaptic = UIImpactFeedbackGenerator(style: .soft)
    private var currentContent: UIView?
    private weak var currentBubble: DialogueJapaneseBubbleView?
    private weak var nextButton: UIButton?
    private var pendingWork: DispatchWorkItem?

    init(mascotSize: CGFloat) {
        self.mascotSize = mascotSize
        mascot = MascotView(frame: CGRect(x: 0, y: 0, width: mascotSize, height: mascotSize))
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        mascot.setTheme(.pink, animated: false)
        mascot.hapticsEnabled = false
        mascot.isUserInteractionEnabled = false
        mascot.translatesAutoresizingMaskIntoConstraints = false
        mascot.set(Self.saidExpression, animated: false)
        mascot.isAccessibilityElement = false
        bubbleSlot.translatesAutoresizingMaskIntoConstraints = false
        addSubview(mascot)
        // Over her petals, so the bubble's tail reads.
        addSubview(bubbleSlot)

        NSLayoutConstraint.activate([
            mascot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -mascotSize * 0.14),
            mascot.bottomAnchor.constraint(equalTo: bottomAnchor),
            mascot.widthAnchor.constraint(equalToConstant: mascotSize),
            mascot.heightAnchor.constraint(equalToConstant: mascotSize),
            mascot.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),

            // To her right, tail just touching her right petal so nothing covers her face.
            // Everything right of her is the bubble's, so lines stay two or three rows.
            bubbleSlot.leadingAnchor.constraint(equalTo: mascot.trailingAnchor, constant: -mascotSize * 0.1),
            bubbleSlot.trailingAnchor.constraint(equalTo: trailingAnchor),
            bubbleSlot.topAnchor.constraint(equalTo: topAnchor),
            // The column inside is placed against her vertical center; see `present`.
            bubbleSlot.bottomAnchor.constraint(equalTo: mascot.bottomAnchor),
        ])
        // Hug: as short as Hana plus her bubble, so nothing leaves her height open-ended.
        let hug = heightAnchor.constraint(equalToConstant: 0)
        hug.priority = .defaultLow
        hug.isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Touches pass through Hana and her bubble to the screen behind; only Next is hers.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event), let nextButton,
              hit === nextButton || hit.isDescendant(of: nextButton) else { return nil }
        return hit
    }

    /// Types for a beat, then says `text`. With `next`, a Next button under the bubble runs it.
    func say(_ text: String, nextTitle: String = "Next", next: (() -> Void)? = nil) {
        pendingWork?.cancel()
        show(TutorTypingIndicatorView(), nextTitle: nil, next: nil)
        mascot.set(Self.typingExpression)
        let typing = min(1.1, 0.5 + Double(text.count) * 0.008)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.show(self.makeBubble(text), nextTitle: nextTitle, next: next)
            self.mascot.set(Self.saidExpression)
            UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.5)
            self.announce(text)
        }
        pendingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + typing, execute: work)
    }

    /// Says `text` right away while she gets excited: wide eyes, a petal spin, a hop, and an
    /// emoji burst. Nothing moves on until Next is tapped, when there is a `next`.
    func cheer(_ text: String, burst: ExplosionPreset = .small, nextTitle: String = "Next", next: (() -> Void)? = nil) {
        pendingWork?.cancel()
        OnboardingCelebration.burst(burst, from: mascot)
        show(makeBubble(text), nextTitle: nextTitle, next: next)
        announce(text)
        mascot.set(Self.cheerExpression)
        mascot.spinPetals()
        if !UIAccessibility.isReduceMotionEnabled {
            hop()
        }
        let settle = DispatchWorkItem { [weak self] in
            self?.mascot.set(Self.saidExpression)
        }
        pendingWork = settle
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: settle)
    }

    /// Eyes follow the ghost hand. `point` is in `view`'s coordinates.
    func watch(_ point: CGPoint, in view: UIView) {
        mascot.look(at: mascot.convert(point, from: view))
    }

    private func announce(_ text: String) {
        guard UIAccessibility.isVoiceOverRunning else { return }
        UIAccessibility.post(notification: .announcement, argument: BubbleHighlightMarkup.plain(text))
    }

    // MARK: Bubble

    private func makeBubble(_ text: String) -> DialogueJapaneseBubbleView {
        let bubble = TutorChatView.textBubble(text, side: .leading)
        if let context = rubyContext, let attributed = bubble.label.attributedText {
            bubble.label.attributedText = Self.borrowingRuby(in: attributed, from: context)
        }
        return bubble
    }

    private static let wordJoiner: unichar = 0x2060

    /// For each Japanese run in `attributed` that also appears in `context`, replaces its ruby
    /// with the ruby that run has in `context`, as a bubble of the same font would draw it.
    /// Word joiners (inserted for line wrapping) are skipped when lining the two up.
    private static func borrowingRuby(in attributed: NSAttributedString, from context: String) -> NSAttributedString {
        let rubyKey = NSAttributedString.Key(kCTRubyAnnotationAttributeName as String)
        let reference = JapaneseFuriganaBuilder.dialogueBubbleAttributedString(
            for: context,
            font: bubbleFont,
            textColor: .label
        )
        let referenceText = reference.string as NSString
        let referencePlain = referenceText.removingJoiners
        let display = attributed.string as NSString
        let displayPlain = display.removingJoiners
        guard let regex = try? NSRegularExpression(pattern: "[\\p{Han}\\p{Hiragana}\\p{Katakana}ー々]+") else {
            return attributed
        }
        let result = NSMutableAttributedString(attributedString: attributed)
        let plainNS = displayPlain.text as NSString
        for match in regex.matches(in: displayPlain.text, range: NSRange(location: 0, length: plainNS.length)) {
            let word = plainNS.substring(with: match.range)
            let found = (referencePlain.text as NSString).range(of: word)
            guard found.location != NSNotFound else { continue }
            // Units of the word in each string, in order, joiners skipped.
            let target = (0..<match.range.length).map { displayPlain.units[match.range.location + $0] }
            let source = (0..<found.length).map { referencePlain.units[found.location + $0] }
            guard let first = target.first, let last = target.last else { continue }
            result.removeAttribute(rubyKey, range: NSRange(location: first, length: last - first + 1))
            var previous: (index: Int, ruby: Any?)?
            for (t, s) in zip(target, source) {
                let ruby = reference.attribute(rubyKey, at: s, effectiveRange: nil)
                if let ruby {
                    result.addAttribute(rubyKey, value: ruby, range: NSRange(location: t, length: 1))
                }
                // A joiner between two units under the same ruby joins that ruby too.
                if let previous, let ruby, let before = previous.ruby, t - previous.index > 1,
                   CFEqual(before as CFTypeRef, ruby as CFTypeRef) {
                    let gap = NSRange(location: previous.index + 1, length: t - previous.index - 1)
                    result.addAttribute(rubyKey, value: ruby, range: gap)
                }
                previous = (t, ruby)
            }
        }
        return result
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        applyBubbleWidthLimit()
    }

    /// The bubble's label only wraps to the right height once it knows its width;
    /// outside onboarding's chat nothing tells it, so it measured one long line and
    /// clipped the rest. Caps it at what's right of Hana.
    private func applyBubbleWidthLimit() {
        guard let bubble = currentBubble, bubbleSlot.bounds.width > 0 else { return }
        let insets = bubble.labelHorizontalInsets
        let limit = max(1, bubbleSlot.bounds.width - insets.leading - insets.trailing)
        guard abs(bubble.label.preferredMaxLayoutWidth - limit) > 0.5 else { return }
        bubble.label.preferredMaxLayoutWidth = limit
        bubble.label.invalidateIntrinsicContentSize()
        bubble.invalidateIntrinsicContentSize()
        setNeedsLayout()
        superview?.setNeedsLayout()
    }

    /// Fade-out for the outgoing bubble, then the pause before the next one comes in.
    private static let fadeOutDuration: TimeInterval = 0.15
    private static let gapBeforeNext: TimeInterval = 0.15

    /// Bumped by every `show`, so a delayed entrance from an older `show` is dropped.
    private var showGeneration = 0

    /// The typing dots on screen, if that's what Hana is showing.
    private weak var currentTyping: TutorTypingIndicatorView?
    /// The typing glass while it stretches into a bubble; cleared if anything interrupts.
    private weak var morphGhost: UIView?

    /// Swaps the bubble. Typing dots turn into the bubble they were typing (see `morph`).
    /// Anything else fades out, a short beat, then the new one pops in from Hana's side,
    /// with a CTA under it if given.
    private func show(_ bubble: UIView, nextTitle: String?, next: (() -> Void)?) {
        showGeneration += 1
        let generation = showGeneration
        // The outgoing CTA stops taking taps right away.
        nextButton = nil
        currentBubble = nil
        morphGhost?.removeFromSuperview()

        if let typing = currentTyping, let outgoing = currentContent,
           let newBubble = bubble as? DialogueJapaneseBubbleView {
            morph(from: typing, column: outgoing, into: newBubble, nextTitle: nextTitle, next: next)
            return
        }
        currentTyping = nil

        guard let outgoing = currentContent else {
            present(bubble, nextTitle: nextTitle, next: next)
            return
        }
        currentContent = nil
        outgoing.isUserInteractionEnabled = false
        UIView.animate(withDuration: Self.fadeOutDuration, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) {
            outgoing.alpha = 0
            outgoing.transform = CGAffineTransform(scaleX: 0.96, y: 0.96)
        } completion: { _ in
            outgoing.removeFromSuperview()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.fadeOutDuration + Self.gapBeforeNext) { [weak self] in
            guard let self, self.showGeneration == generation else { return }
            self.present(bubble, nextTitle: nextTitle, next: next)
        }
    }

    /// One bubble filling in rather than two items: the dots fade, the typing glass stretches
    /// to the finished bubble's frame (laid out, invisible, underneath), and the bubble with
    /// its words fades in as the glass lands. The CTA follows.
    private func morph(
        from typing: TutorTypingIndicatorView,
        column outgoing: UIView,
        into bubble: DialogueJapaneseBubbleView,
        nextTitle: String?,
        next: (() -> Void)?
    ) {
        let start = typing.convert(typing.bounds, to: bubbleSlot)
        materializeHaptic.prepare()
        currentTyping = nil
        currentContent = nil
        // Lift the typing glass out of its column so it can be resized freely.
        typing.removeFromSuperview()
        outgoing.removeFromSuperview()
        typing.translatesAutoresizingMaskIntoConstraints = true
        typing.frame = start
        bubbleSlot.addSubview(typing)
        morphGhost = typing

        present(bubble, nextTitle: nextTitle, next: next, entrance: .morph)
        let end = bubble.convert(bubble.bounds, to: bubbleSlot)
        let cta = nextButton
        bubbleSlot.bringSubviewToFront(typing)

        // Dots first: they're pinned to the glass's edges and can't stretch with it.
        let dots = typing.subviews.filter { $0 is UIStackView }
        UIView.animate(withDuration: 0.06, delay: 0, options: [.curveEaseIn]) {
            dots.forEach { $0.alpha = 0 }
        } completion: { _ in
            dots.forEach { $0.removeFromSuperview() }
            UIView.animate(springDuration: 0.21, bounce: 0.18, initialSpringVelocity: 0, delay: 0, options: [.allowUserInteraction]) {
                typing.frame = end
                typing.layoutIfNeeded()
            }
            UIView.animate(withDuration: 0.11, delay: 0.1, options: [.curveEaseOut, .allowUserInteraction]) {
                bubble.alpha = 1
            }
            // Lands as the words fade in, when the glass has nearly reached the bubble's size.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak bubble] in
                guard let self, bubble?.window != nil else { return }
                self.materializeHaptic.impactOccurred(intensity: 0.6)
            }
            UIView.animate(withDuration: 0.1, delay: 0.15, options: [.curveEaseIn]) {
                typing.alpha = 0
            } completion: { _ in
                typing.removeFromSuperview()
            }
            if let cta {
                cta.transform = CGAffineTransform(translationX: 0, y: -6)
                UIView.animate(springDuration: 0.2, bounce: 0.25, initialSpringVelocity: 0, delay: 0.19, options: [.allowUserInteraction]) {
                    cta.alpha = 1
                    cta.transform = .identity
                }
            }
        }
    }

    private enum Entrance {
        /// The whole column pops in from Hana's side.
        case pop
        /// The column is in place, but the bubble and CTA start invisible for `morph`.
        case morph
    }

    private func present(_ bubble: UIView, nextTitle: String?, next: (() -> Void)?, entrance: Entrance = .pop) {
        currentBubble = bubble as? DialogueJapaneseBubbleView
        currentTyping = bubble as? TutorTypingIndicatorView

        let column = UIStackView(arrangedSubviews: [bubble])
        column.axis = .vertical
        column.alignment = .leading
        column.spacing = 10
        if let next {
            let button = Self.makeNextButton(title: nextTitle ?? "Next") { [weak self] in
                self?.nextButton?.isEnabled = false
                next()
            }
            nextButton = button
            column.addArrangedSubview(button)
        } else {
            nextButton = nil
        }
        // The bubble fills the column so its width cap applies; the CTA keeps its own width.
        bubble.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor).isActive = true

        currentContent = column
        column.translatesAutoresizingMaskIntoConstraints = false
        bubbleSlot.addSubview(column)
        // Against Hana's vertical center: a lone bubble ends at it; with a CTA, the CTA
        // starts 8pt below it and the bubble sits above.
        let anchor: NSLayoutConstraint
        if let button = nextButton {
            anchor = button.topAnchor.constraint(equalTo: mascot.centerYAnchor, constant: 8)
        } else {
            anchor = bubble.bottomAnchor.constraint(equalTo: mascot.centerYAnchor)
        }
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: bubbleSlot.leadingAnchor),
            column.trailingAnchor.constraint(lessThanOrEqualTo: bubbleSlot.trailingAnchor),
            column.bottomAnchor.constraint(lessThanOrEqualTo: bubbleSlot.bottomAnchor),
            column.topAnchor.constraint(greaterThanOrEqualTo: bubbleSlot.topAnchor),
            anchor,
        ])
        applyBubbleWidthLimit()
        // From the top so Hana's height change reaches the screen in this pass.
        (superview ?? self).layoutIfNeeded()
        if entrance == .morph {
            bubble.alpha = 0
            nextButton?.alpha = 0
            return
        }
        column.alpha = 0
        column.transform = CGAffineTransform(translationX: -10, y: 6).scaledBy(x: 0.94, y: 0.94)
        UIView.animate(springDuration: 0.45, bounce: 0.3, initialSpringVelocity: 0, delay: 0, options: [.allowUserInteraction]) {
            column.alpha = 1
            column.transform = .identity
        }
    }

    /// "Next" gets a trailing arrow; a closing CTA like "Got it" stands on its own.
    /// Semibold title, and a super-light tap the moment a finger lands on it.
    private static func makeNextButton(title: String, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.prominentGlass()
        config.title = title
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFont.preferredFont(forTextStyle: .body).withWeight(.semibold)
            return attributes
        }
        if title == "Next" {
            config.image = UIImage(systemName: "arrow.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))
            config.imagePlacement = .trailing
            config.imagePadding = 6
        }
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 18, bottom: 10, trailing: 16)
        let button = GestureCoachCTAButton(ctaConfiguration: config, action: action)
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }

    /// Crouch, leap with a stretch, land with a squash, settle.
    private func hop() {
        mascot.transform = .identity
        UIView.animateKeyframes(withDuration: 0.75, delay: 0, options: [.calculationModeCubic, .allowUserInteraction]) {
            UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.15) {
                self.mascot.transform = CGAffineTransform(translationX: 0, y: 4).scaledBy(x: 1.08, y: 0.92)
            }
            UIView.addKeyframe(withRelativeStartTime: 0.15, relativeDuration: 0.3) {
                self.mascot.transform = CGAffineTransform(translationX: 0, y: -self.mascotSize * 0.18).scaledBy(x: 0.95, y: 1.06)
            }
            UIView.addKeyframe(withRelativeStartTime: 0.45, relativeDuration: 0.25) {
                self.mascot.transform = CGAffineTransform(translationX: 0, y: 3).scaledBy(x: 1.06, y: 0.94)
            }
            UIView.addKeyframe(withRelativeStartTime: 0.7, relativeDuration: 0.3) {
                self.mascot.transform = .identity
            }
        }
    }
}

/// Hana's CTA. Same touch feel as `PrimaryButton`: a soft tap on touch down from a generator
/// that's kept alive and prepared ahead (a throwaway one often fires late or not at all),
/// and a light tap on release after a longer press.
private final class GestureCoachCTAButton: UIButton {
    private let pressHaptic = UIImpactFeedbackGenerator(style: .soft)
    private let releaseHaptic = UIImpactFeedbackGenerator(style: .light)
    private var touchDownTime: CFTimeInterval?

    convenience init(ctaConfiguration: UIButton.Configuration, action: @escaping () -> Void) {
        self.init(type: .system)
        configuration = ctaConfiguration
        addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
        addAction(UIAction { [weak self] _ in self?.pressed() }, for: .touchDown)
        addAction(UIAction { [weak self] _ in self?.released() }, for: .touchUpInside)
        for event: UIControl.Event in [.touchUpOutside, .touchCancel, .touchDragExit] {
            addAction(UIAction { [weak self] _ in self?.touchDownTime = nil }, for: event)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        pressHaptic.prepare()
        releaseHaptic.prepare()
    }

    private func pressed() {
        guard isEnabled else { return }
        touchDownTime = CACurrentMediaTime()
        pressHaptic.impactOccurred()
        pressHaptic.prepare()
    }

    private func released() {
        defer { touchDownTime = nil }
        guard let start = touchDownTime, CACurrentMediaTime() - start > 0.15 else { return }
        releaseHaptic.impactOccurred()
    }
}

private extension NSString {
    /// The string without word joiners, and for each of its UTF-16 units the unit's index here.
    var removingJoiners: (text: String, units: [Int]) {
        var units: [Int] = []
        var chars: [unichar] = []
        for i in 0..<length {
            let c = character(at: i)
            guard c != 0x2060 else { continue }
            units.append(i)
            chars.append(c)
        }
        return (String(utf16CodeUnits: chars, count: chars.count), units)
    }
}

// MARK: - Bottom scrim

/// A blur that fades in from clear, behind Hana, so her bubble reads over whatever scrolls
/// or sits under her. Never takes touches.
private final class GestureCoachBottomScrim: UIView {

    private final class GradientMaskView: UIView {
        override class var layerClass: AnyClass { CAGradientLayer.self }
    }

    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
    private let fade = GradientMaskView()

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        blur.frame = bounds
        blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(blur)
        if let gradient = fade.layer as? CAGradientLayer {
            gradient.colors = [UIColor.clear.cgColor, UIColor.black.cgColor, UIColor.black.cgColor]
            gradient.locations = [0, 0.35, 1]
        }
        blur.mask = fade
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        fade.frame = blur.bounds
    }
}

// MARK: - Shared text styles

private enum GestureCoachText {
    /// How far above Hana's top the blur under her starts fading in.
    static let scrimLeadIn: CGFloat = 48

    /// Full-height page sheet with a grabber.
    static func configureFullSheet(_ viewController: UIViewController) {
        viewController.modalPresentationStyle = .pageSheet
        if let sheet = viewController.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
    }

    static func styleStep(_ label: UILabel, text: String) {
        label.font = .preferredFont(forTextStyle: .footnote).withWeight(.semibold)
        label.textColor = .systemBlue
        label.adjustsFontForContentSizeCategory = true
        label.text = text
    }

    static func styleTitle(_ label: UILabel, text: String) {
        label.font = .preferredFont(forTextStyle: .title1).withWeight(.bold)
        label.textColor = .label
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        label.text = text
    }

}

// MARK: - Touch dot

/// A translucent blue fingertip that acts out a gesture: presses in with a ripple,
/// optionally holds (the ripple repeats), drags, and lifts.
private final class GestureCoachHandView: UIView {

    private static let diameter: CGFloat = 44
    private let ring = UIView()
    /// Bumped by every play and stop, so a delayed ripple from an old play is dropped.
    private var playID = 0

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.diameter, height: Self.diameter))
        isUserInteractionEnabled = false
        alpha = 0

        backgroundColor = UIColor.systemBlue.withAlphaComponent(0.28)
        layer.cornerRadius = Self.diameter / 2
        layer.borderWidth = 2.5
        layer.borderColor = UIColor.white.withAlphaComponent(0.95).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.18
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 3)

        ring.frame = bounds
        ring.layer.cornerRadius = Self.diameter / 2
        ring.layer.borderWidth = 2
        ring.layer.borderColor = UIColor.systemBlue.withAlphaComponent(0.55).cgColor
        ring.alpha = 0
        addSubview(ring)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func stop() {
        playID += 1
        layer.removeAllAnimations()
        ring.layer.removeAllAnimations()
        alpha = 0
        transform = .identity
        ring.alpha = 0
        ring.transform = .identity
    }

    /// The dot's center is the fingertip; it travels from `start` to `end` (equal for a tap).
    func playDrag(from start: CGPoint, to end: CGPoint, holdFirst: Bool) {
        stop()
        center = start
        let isTap = start == end
        let duration: TimeInterval = holdFirst ? 2.3 : (isTap ? 1.1 : 1.4)
        let hold: Double = holdFirst ? 0.25 : 0
        let moved = CGAffineTransform(translationX: end.x - start.x, y: end.y - start.y)
        transform = CGAffineTransform(scaleX: 1.35, y: 1.35)

        UIView.animateKeyframes(
            withDuration: duration, delay: 0,
            options: [.calculationModeCubic, .allowUserInteraction]
        ) {
            // Touch down.
            UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.14) {
                self.alpha = 1
                self.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
            }
            UIView.addKeyframe(withRelativeStartTime: 0.2 + hold, relativeDuration: 0.45 - hold) {
                self.transform = moved.scaledBy(x: 0.9, y: 0.9)
            }
            // Lift.
            UIView.addKeyframe(withRelativeStartTime: 0.72, relativeDuration: 0.28) {
                self.alpha = 0
                self.transform = moved.scaledBy(x: 1.25, y: 1.25)
            }
        }

        // Ripple on touch down; a long press ripples twice while it holds.
        rippleRing(after: duration * 0.12)
        if holdFirst {
            rippleRing(after: duration * 0.12 + 0.45)
        }
    }

    private func rippleRing(after delay: TimeInterval) {
        let id = playID
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.playID == id else { return }
            self.ring.alpha = 0.9
            self.ring.transform = .identity
            UIView.animate(withDuration: 0.55, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                self.ring.alpha = 0
                self.ring.transform = CGAffineTransform(scaleX: 1.9, y: 1.9)
            }
        }
    }
}

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        let descriptor = fontDescriptor.addingAttributes([
            .traits: [UIFontDescriptor.TraitKey.weight: weight],
        ])
        return UIFont(descriptor: descriptor, size: 0)
    }
}
