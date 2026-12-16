//
//  FlashcardExperimentViewController.swift
//  shizen
//
//  Swipeable vocab flashcard session (right = know, left = see it again).
//  Saved-word sessions grade into `VocabReviewStore`; missed cards return at the
//  end of the session, and grades are written once when the session ends.
//

import InteractionKit
import NNKit
import UIKit

enum FlashcardSessionMode {
    /// Due cards from every folder plus today's new-card allowance.
    case daily
    /// One folder, studied on demand.
    case folder(id: String)
    /// Ungraded practice, so the schedule doesn't move. With no folder: learned words after
    /// the daily review is done. With a folder: that folder's words, seen or not.
    case practice(folderID: String? = nil)
    /// Fixed cards, nothing recorded (debug starter deck).
    case preview([VocabFlashcard])

    var analyticsName: String {
        switch self {
        case .daily: return "daily"
        case .folder: return "folder"
        case .practice: return "practice"
        case .preview: return "preview"
        }
    }

    /// Swipes grade into the SRS schedule.
    var records: Bool {
        switch self {
        case .daily, .folder: return true
        case .practice, .preview: return false
        }
    }

    var isPractice: Bool {
        if case .practice = self { return true }
        return false
    }

    /// Cards are the user's saved words, so long-press removal and session analytics apply.
    var usesSavedWords: Bool {
        if case .preview = self { return false }
        return true
    }
}

/// Practice-only card direction. Recall (meaning → say the Japanese) is an experiment.
enum FlashcardPracticeDirection: String {
    case recognise
    case recall

    private static let defaultsKey = "flashcards.practiceDirection"

    static var saved: FlashcardPracticeDirection {
        get {
            UserDefaults.standard.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? .recognise
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }

    var title: String {
        switch self {
        case .recognise: return "Recognise"
        case .recall: return "Recall"
        }
    }

    var subtitle: String {
        switch self {
        case .recognise: return "See the Japanese, know the meaning"
        case .recall: return "See the meaning, say the Japanese"
        }
    }
}

final class FlashcardExperimentViewController: UIViewController {

    private let stackView = FlashcardStackView()
    private let instructionsLabel = UILabel()
    private let finishView = FlashcardSessionFinishView()
    private var mode: FlashcardSessionMode
    private let screenTitle: String
    /// What the finish screen's primary button starts; nil repeats the current mode.
    private var keepGoingMode: FlashcardSessionMode?
    private let store = VocabReviewStore.shared

    /// Cards in play order; missed cards are appended again.
    private var queue: [VocabReviewEntry] = []
    /// First grade per key this session.
    private var firstGrades: [String: VocabReviewGrade] = [:]
    private var swipeCount = 0
    /// Words removed from saved vocabulary mid-session; later copies are skipped.
    private var removedKeys: Set<String> = []
    private var didTrackSession = false
    private var furiganaToggleButton: UIBarButtonItem?
    private var directionButton: UIBarButtonItem?
    /// Practice sessions only; graded sessions always recognise.
    private var practiceDirection = FlashcardPracticeDirection.saved

    private var usesRecallCards: Bool {
        mode.isPractice && practiceDirection == .recall
    }

    /// `practiceDirection` overrides the saved Recognise / Recall choice for this session
    /// (e.g. a folder's "Practice recall" button).
    init(
        title: String = "Flashcards",
        mode: FlashcardSessionMode,
        practiceDirection: FlashcardPracticeDirection? = nil
    ) {
        screenTitle = title
        self.mode = mode
        self.practiceDirection = practiceDirection ?? .saved
        super.init(nibName: nil, bundle: nil)
    }

    convenience init(title: String = "Flashcards", cards: [VocabFlashcard] = VocabFlashcardBank.starter) {
        self.init(title: title, mode: .preview(cards))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = screenTitle
        navigationItem.largeTitleDisplayMode = .never
        configureNavigationItems()
        view.backgroundColor = ExperimentPalette.pageBackground

        instructionsLabel.translatesAutoresizingMaskIntoConstraints = false
        instructionsLabel.font = .preferredFont(forTextStyle: .footnote)
        instructionsLabel.textColor = .tertiaryLabel
        instructionsLabel.textAlignment = .center
        instructionsLabel.numberOfLines = 0

        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.delegate = self
        stackView.showsEmptyState = false

        finishView.translatesAutoresizingMaskIntoConstraints = false
        finishView.isHidden = true
        finishView.onDone = { [weak self] in
            self?.navigationController?.popViewController(animated: true)
        }
        finishView.onKeepGoing = { [weak self] in
            guard let self else { return }
            if let next = keepGoingMode {
                mode = next
            }
            startSession()
        }

        view.addSubview(stackView)
        view.addSubview(instructionsLabel)
        view.addSubview(finishView)

        let inset: CGFloat = 24
        NSLayoutConstraint.activate([
            stackView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            stackView.bottomAnchor.constraint(equalTo: instructionsLabel.topAnchor, constant: -16),
            instructionsLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            finishView.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
        ] + ContentColumn.horizontalConstraints(for: stackView, in: view, inset: inset)
          + ContentColumn.horizontalConstraints(for: instructionsLabel, in: view, inset: inset)
          + ContentColumn.horizontalConstraints(for: finishView, in: view, inset: inset))

        startSession()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        guard isMovingFromParent || isBeingDismissed else { return }
        trackSession(completed: false)
        store.flush()
    }

    // MARK: - Session

    private func startSession() {
        if case .practice(folderID: .none) = mode {
            title = "Practice"
        }
        updateDirectionButton()
        if usesRecallCards {
            instructionsLabel.text = "Say it, tap to check · right if you got it · left to see it again"
        } else {
            instructionsLabel.text = mode.usesSavedWords
                ? "Swipe right if you know it · left to see it again · hold to remove"
                : "Swipe right if you know it · left to see it again · tap to reveal"
        }
        keepGoingMode = nil
        queue = buildQueue()
        firstGrades.removeAll()
        swipeCount = 0
        removedKeys.removeAll()
        didTrackSession = false

        guard !queue.isEmpty else {
            showFinish()
            return
        }
        finishView.isHidden = true
        stackView.isHidden = false
        instructionsLabel.isHidden = false
        let recall = usesRecallCards
        stackView.setDeck(count: queue.count) { [weak self] index in
            let entry = self?.queue[index]
            if recall {
                let card = RecallFlashcardView()
                if let entry { card.configure(with: entry.card) }
                return card
            }
            let card = VocabFlashcardView()
            if let entry { card.configure(with: entry.card) }
            return card
        }
    }

    private func buildQueue() -> [VocabReviewEntry] {
        switch mode {
        case .daily:
            return store.dailySession()
        case .folder(let id):
            return store.folderSession(items: SavedVocabularyStore.shared.items(inFolderID: id))
        case .practice(let folderID):
            if let folderID {
                return store.practiceSession(items: SavedVocabularyStore.shared.items(inFolderID: folderID))
            }
            return store.practiceSession()
        case .preview(let cards):
            return cards.map { VocabReviewEntry(key: VocabReviewScheduler.key(for: $0.japanese), card: $0) }
        }
    }

    private func showFinish() {
        // Count the session before flushing so it rides in the same write.
        trackSession(completed: true)
        store.flush()

        let known = firstGrades.values.filter { $0 == .known }.count
        let missed = firstGrades.count - known
        var keepGoingTitle: String?
        var nextReview: String?
        keepGoingMode = nil
        switch mode {
        case .daily:
            let summary = store.summary()
            if summary.total > 0 {
                keepGoingTitle = "Keep going · \(summary.total)"
            } else {
                if let next = summary.nextDue {
                    nextReview = Self.relativeDay(next)
                }
                if !store.practiceSession().isEmpty {
                    keepGoingTitle = "Practice"
                    keepGoingMode = .practice()
                }
            }
        case .practice:
            // Same mode (and folder) again; the deck reshuffles.
            if !buildQueue().isEmpty {
                keepGoingTitle = "Practice again"
            }
        case .folder, .preview:
            break
        }
        finishView.configure(
            reviewed: firstGrades.count,
            known: known,
            missed: missed,
            nextReview: nextReview,
            keepGoingTitle: keepGoingTitle,
            isPractice: mode.isPractice
        )
        stackView.isHidden = true
        instructionsLabel.isHidden = true
        finishView.alpha = 0
        finishView.isHidden = false
        UIView.animate(withDuration: 0.3) { self.finishView.alpha = 1 }
        finishView.playMood()
    }

    // MARK: - Removing words

    private func confirmRemoval(at index: Int) {
        guard mode.usesSavedWords, queue.indices.contains(index) else { return }
        let entry = queue[index]
        let matches = Self.savedItems(forKey: entry.key)
        guard !matches.isEmpty else { return }

        let message = matches.count > 1
            ? "It's saved in \(matches.count) folders and will be removed from all of them."
            : "It will be removed from your saved words."
        let sheet = UIAlertController(title: entry.card.japanese, message: message, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "Remove from Saved Words", style: .destructive) { [weak self] _ in
            self?.remove(entry, matches: matches, at: index)
        })
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = stackView
            popover.sourceRect = CGRect(x: stackView.bounds.midX, y: stackView.bounds.midY, width: 1, height: 1)
        }
        present(sheet, animated: true)
    }

    private func remove(_ entry: VocabReviewEntry, matches: [(itemID: String, folderID: String)], at index: Int) {
        // The sheet can outlive a swipe; only discard if this card is still on top.
        guard stackView.frontIndex == index else { return }
        for match in matches {
            SavedVocabularyStore.shared.remove(id: match.itemID, fromFolderID: match.folderID)
        }
        removedKeys.insert(entry.key)
        firstGrades[entry.key] = nil
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        stackView.discardFrontCard()
    }

    /// A removed word can still be queued again (missed earlier). Skip those copies.
    private func skipRemovedFrontCard() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let front = self.stackView.frontIndex,
                  self.queue.indices.contains(front),
                  self.removedKeys.contains(self.queue[front].key)
            else { return }
            self.stackView.discardFrontCard()
        }
    }

    private static func savedItems(forKey key: String) -> [(itemID: String, folderID: String)] {
        SavedVocabularyStore.shared.folders().flatMap { folder in
            folder.items
                .filter { !$0.isDeleted && VocabReviewScheduler.key(for: $0.surface) == key }
                .map { (itemID: $0.id, folderID: folder.id) }
        }
    }

    private func trackSession(completed: Bool) {
        guard mode.usesSavedWords, !didTrackSession, !firstGrades.isEmpty else { return }
        didTrackSession = true
        store.recordSession()
        let known = firstGrades.values.filter { $0 == .known }.count
        var properties: [String: Any] = [
            "mode": mode.analyticsName,
            "completed": completed,
            "cards": firstGrades.count,
            "known": known,
            "missed": firstGrades.count - known,
            "swipes": swipeCount,
        ]
        if mode.isPractice {
            properties["direction"] = practiceDirection.rawValue
        }
        Analytics.track(.flashcardSessionCompleted, properties)
    }

    private static func relativeDay(_ date: Date) -> String {
        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: Date()),
            to: calendar.startOfDay(for: date)
        ).day ?? 1
        switch days {
        case ...1: return "tomorrow"
        default: return "in \(days) days"
        }
    }

    // MARK: - Furigana

    private func configureNavigationItems() {
        let furiganaToggle = UIBarButtonItem(
            title: "あ",
            style: .plain,
            target: self,
            action: #selector(toggleFuriganaTapped)
        )
        furiganaToggleButton = furiganaToggle
        updateFuriganaToggleAppearance()
        navigationItem.rightBarButtonItem = furiganaToggle
    }

    // MARK: - Practice direction

    /// Practice sessions get a Recognise / Recall menu next to the furigana toggle.
    private func updateDirectionButton() {
        var items: [UIBarButtonItem] = furiganaToggleButton.map { [$0] } ?? []
        if mode.isPractice {
            let button = directionButton ?? UIBarButtonItem(title: nil, image: nil, primaryAction: nil, menu: nil)
            directionButton = button
            button.title = practiceDirection.title
            button.menu = directionMenu()
            items.append(button)
        }
        navigationItem.rightBarButtonItems = items
    }

    private func directionMenu() -> UIMenu {
        let actions = [FlashcardPracticeDirection.recognise, .recall].map { direction in
            UIAction(
                title: direction.title,
                subtitle: direction.subtitle,
                state: direction == practiceDirection ? .on : .off
            ) { [weak self] _ in
                self?.switchDirection(to: direction)
            }
        }
        return UIMenu(title: "Card direction", children: actions)
    }

    /// Restarts practice with the other card type; any swipes so far count as a session.
    private func switchDirection(to direction: FlashcardPracticeDirection) {
        guard direction != practiceDirection else { return }
        trackSession(completed: false)
        store.flush()
        practiceDirection = direction
        FlashcardPracticeDirection.saved = direction
        startSession()
    }

    @objc private func toggleFuriganaTapped() {
        JapaneseFuriganaSettings.showOnFlashcards.toggle()
        updateFuriganaToggleAppearance()
        stackView.refreshFuriganaDisplay()
    }

    private func updateFuriganaToggleAppearance() {
        let on = JapaneseFuriganaSettings.showOnFlashcards
        furiganaToggleButton?.title = on ? "あ" : "文"
        furiganaToggleButton?.tintColor = on ? view.tintColor : .secondaryLabel
    }
}

extension FlashcardExperimentViewController: FlashcardStackViewDelegate {
    func flashcardStack(_ stack: FlashcardStackView, didTapCardAt index: Int) {}

    func flashcardStack(_ stack: FlashcardStackView, didSwipeCardAt index: Int, direction: FlashcardSwipeDirection) {
        guard queue.indices.contains(index) else { return }
        let entry = queue[index]
        let grade: VocabReviewGrade = direction == .right ? .known : .missed
        swipeCount += 1
        if firstGrades[entry.key] == nil {
            firstGrades[entry.key] = grade
        }
        if mode.records {
            // The scheduler ignores repeat grades on the same day, so only the
            // first swipe on a card moves its schedule.
            store.record(grade, forKey: entry.key)
        }
        if grade == .missed {
            queue.append(entry)
            stack.appendCards(count: 1)
        }
        skipRemovedFrontCard()
    }

    func flashcardStack(_ stack: FlashcardStackView, didLongPressCardAt index: Int) {
        confirmRemoval(at: index)
    }

    func flashcardStack(_ stack: FlashcardStackView, didDiscardCardAt index: Int) {
        skipRemovedFrontCard()
    }

    func flashcardStack(_ stack: FlashcardStackView, didSwipeUpCardAt index: Int) {
        guard let card = stack.frontCard as? DetailsPresentingFlashcard else {
            stack.lowerFrontCard()
            return
        }
        card.openDetails(fullSheet: false) { [weak stack] in
            stack?.lowerFrontCard()
        }
    }

    func flashcardStackDidFinish(_ stack: FlashcardStackView) {
        showFinish()
    }
}

// MARK: - Finish view

private final class FlashcardSessionFinishView: UIView {

    var onDone: (() -> Void)?
    var onKeepGoing: (() -> Void)?

    private let mascot = MascotView(frame: CGRect(x: 0, y: 0, width: 120, height: 120))
    private var mood: MascotPreset = .happy
    /// Set when the session graded cards; nil for an empty "All caught up" finish.
    private var celebrationBurst: ExplosionPreset?
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let keepGoingButton = PrimaryButton()
    private let doneButton = PrimaryButton()

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        reviewed: Int,
        known: Int,
        missed: Int,
        nextReview: String?,
        keepGoingTitle: String?,
        isPractice: Bool
    ) {
        if reviewed == 0 {
            titleLabel.text = "All caught up"
            mood = .pleased
            celebrationBurst = nil
        } else {
            titleLabel.text = isPractice ? "Practice complete" : "Session complete"
            mood = missed == 0 ? .excited : .happy
            // A clean sweep gets the bigger burst.
            celebrationBurst = missed == 0 ? .large : .medium
        }
        mascot.set(MascotPreset.calm.expression, animated: false)
        mascot.accessibilityLabel = "Hana, \(mood.title.lowercased())"

        var lines: [String] = []
        if reviewed > 0 {
            let cards = reviewed == 1 ? "1 card" : "\(reviewed) cards"
            lines.append(missed == 0 ? "\(cards), all known" : "\(cards) · \(known) known · \(missed) to practice")
        }
        if let nextReview {
            lines.append("Next review \(nextReview)")
        } else if reviewed == 0, keepGoingTitle == nil {
            lines.append("Save words from lessons and clips to build your deck.")
        }
        if isPractice, reviewed > 0 {
            lines.append("Practice doesn't change your review schedule.")
        }
        detailLabel.text = lines.joined(separator: "\n")
        detailLabel.isHidden = lines.isEmpty

        keepGoingButton.isHidden = keepGoingTitle == nil
        keepGoingButton.setTitle(keepGoingTitle, for: .normal)
    }

    /// Hana reacts once the finish screen is on screen. After a real session she hops,
    /// spins her petals and an emoji burst fires from her; "All caught up" stays calm.
    func playMood() {
        mascot.play(mood)
        guard let burst = celebrationBurst else { return }
        // Let the finish screen's fade-in land first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.celebrate(burst)
        }
    }

    private func celebrate(_ burst: ExplosionPreset) {
        guard window != nil else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        // Reduce Motion: the burst becomes a soft pulse on Hana, and she doesn't hop.
        OnboardingCelebration.burst(burst, from: mascot)
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        if mood.flourish != .spin {
            mascot.spinPetals()
        }
        hop()
    }

    /// Crouch, leap with a stretch, land with a squash, settle.
    private func hop() {
        mascot.transform = .identity
        UIView.animateKeyframes(withDuration: 0.75, delay: 0, options: [.calculationModeCubic]) {
            UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.15) {
                self.mascot.transform = CGAffineTransform(translationX: 0, y: 6).scaledBy(x: 1.08, y: 0.92)
            }
            UIView.addKeyframe(withRelativeStartTime: 0.15, relativeDuration: 0.3) {
                self.mascot.transform = CGAffineTransform(translationX: 0, y: -28).scaledBy(x: 0.95, y: 1.06)
            }
            UIView.addKeyframe(withRelativeStartTime: 0.45, relativeDuration: 0.25) {
                self.mascot.transform = CGAffineTransform(translationX: 0, y: 4).scaledBy(x: 1.06, y: 0.94)
            }
            UIView.addKeyframe(withRelativeStartTime: 0.7, relativeDuration: 0.3) {
                self.mascot.transform = .identity
            }
        }
    }

    private func configure() {
        mascot.setTheme(.pink, animated: false)
        mascot.hapticsEnabled = false
        mascot.isUserInteractionEnabled = false
        mascot.isAccessibilityElement = true
        mascot.translatesAutoresizingMaskIntoConstraints = false
        let mascotRow = UIView()
        mascotRow.addSubview(mascot)
        NSLayoutConstraint.activate([
            mascot.topAnchor.constraint(equalTo: mascotRow.topAnchor),
            mascot.bottomAnchor.constraint(equalTo: mascotRow.bottomAnchor),
            mascot.centerXAnchor.constraint(equalTo: mascotRow.centerXAnchor),
            mascot.widthAnchor.constraint(equalToConstant: 120),
            mascot.heightAnchor.constraint(equalToConstant: 120),
        ])

        titleLabel.font = .systemFont(ofSize: 28, weight: .bold)
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center

        detailLabel.font = .preferredFont(forTextStyle: .body)
        detailLabel.textColor = .secondaryLabel
        detailLabel.textAlignment = .center
        detailLabel.numberOfLines = 0

        // App-standard CTA pair: solid blue primary, blue-tinted secondary. Both share
        // PrimaryButton's height, radius, font, press animation and haptics.
        keepGoingButton.primaryStyle = .blue
        keepGoingButton.addAction(UIAction { [weak self] _ in self?.onKeepGoing?() }, for: .touchUpInside)

        doneButton.primaryStyle = .blueTinted
        doneButton.setTitle("Done", for: .normal)
        doneButton.addAction(UIAction { [weak self] _ in self?.onDone?() }, for: .touchUpInside)

        NSLayoutConstraint.activate([
            keepGoingButton.heightAnchor.constraint(equalToConstant: PrimaryButton.preferredHeight),
            doneButton.heightAnchor.constraint(equalToConstant: PrimaryButton.preferredHeight),
        ])

        let buttons = UIStackView(arrangedSubviews: [keepGoingButton, doneButton])
        buttons.axis = .vertical
        buttons.spacing = 10
        buttons.alignment = .fill

        let stack = UIStackView(arrangedSubviews: [mascotRow, titleLabel, detailLabel, buttons])
        stack.axis = .vertical
        stack.spacing = 12
        stack.setCustomSpacing(16, after: mascotRow)
        stack.setCustomSpacing(28, after: detailLabel)
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
}
