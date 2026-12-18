//
//  SettingsViewController.swift
//  shizen
//
//  Settings menu. Debug tools live behind their own list screens.
//

import CSFeedbackKitUI
import StoreKit
import UIKit

final class SettingsViewController: UIViewController {

    private static let websiteURL = URL(string: "https://shizenapp.com")!

    private var progressiveContainerCoordinator: ProgressiveContainerCoordinator?

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!

    private nonisolated enum Section: String, Hashable, Sendable, CaseIterable {
        case account = "Account"
        case progress = "Progress"
        case general = "General"
        case learning = "Learning"
        case support = "Support"
        case debug = "Debug"
    }

    private nonisolated enum LearningRow: Int, CaseIterable, Hashable, Sendable {
        case kana
        case grammar

        var title: String {
            switch self {
            case .kana: return "Kana"
            case .grammar: return "Grammar"
            }
        }

        var subtitle: String {
            switch self {
            case .kana: return "Hiragana and katakana charts, lessons"
            case .grammar: return "Grammar points and checkpoints"
            }
        }

        var symbolName: String {
            switch self {
            case .kana: return "textformat.characters"
            case .grammar: return "text.book.closed"
            }
        }
    }

    private nonisolated enum DebugLink: Int, CaseIterable, Hashable, Sendable {
        case aiUsage
        case feedbackQueue
        case tokenization
        case kana
        case lessons
        case dialogue
        case clips
        case speaking
        case study
        case playground

        var title: String {
            switch self {
            case .aiUsage: return "AI usage"
            case .feedbackQueue: return "Feedback queue"
            case .tokenization: return "Tokenization"
            case .kana: return "Kana"
            case .lessons: return "Lessons"
            case .dialogue: return "Dialogue"
            case .clips: return "Clips"
            case .speaking: return "Speaking"
            case .study: return "Study"
            case .playground: return "Playground"
            }
        }

        var symbolName: String {
            switch self {
            case .aiUsage: return "chart.bar.doc.horizontal"
            case .feedbackQueue: return "tray.full"
            case .tokenization: return "character.book.closed"
            case .kana: return "textformat.characters"
            case .lessons: return "rectangle.grid.2x2"
            case .dialogue: return "bubble.left.and.bubble.right"
            case .clips: return "play.rectangle"
            case .speaking: return "waveform"
            case .study: return "books.vertical"
            case .playground: return "sparkles"
            }
        }
    }

    private nonisolated enum Item: Hashable, Sendable {
        case account(title: String, subtitle: String, isSignedIn: Bool)
        /// Shizen Pro: the paywall without a plan, the membership screen with one.
        case membership(isEntitled: Bool, isTrial: Bool)
        /// Profile's stat tiles. Taps through to Profile for the per-level breakdown.
        case progressStats(stars: Int, scenes: Int, days: Int?)
        case feedLevel(Int?)
        case savedClips(count: Int)
        case newCardsPerDay(Int)
        /// Saved words out to Anki, Quizlet, Bunpro or Renshuu. Only with saved words.
        case exportFlashcards(count: Int)
        case sounds
        case permissions
        case clearAudioCache(subtitle: String)
        /// The current version's changelog. Only when whats_new.json has items for it.
        case whatsNew(version: String)
        case gestureGuide
        /// Kana and Grammar: Debug builds only until they ship.
        case learning(LearningRow)
        case rateApp
        case website
        case debugUnlockLessons
        /// Clears every seen one-time feature tip so they show again.
        case debugResetTips
        case debugLink(DebugLink, subtitle: String)
    }

    private nonisolated enum DebugDestination: Int, CaseIterable, Hashable, Sendable {
        case onboarding
        case immersionOnboarding
        case immersionV2
        case textToSpeech
        case kanaLearningFlow
        case kanaProgressPath
        case kanaProgressGrid
        case lessonWaterfallGrid
        case languageProgressSnake
        case languageProgressSnakeLeft
        case hiraganaChart
        case katakanaChart
        case flashcards
        case savedVocabulary
        case flashcardCreateFlow
        case lemmaResolution
        case kanaSpelling
        case kanaListenSpelling
        case kanaSoundMatch
        case kanaPairMatch
        case kanaLessonComplete
        case kanaLessonEncouragementBreak
        case emojiStickers
        case explosions
        case feedbackSounds
        case vocabSpeaking
        case realtimeTutor
        case tutorConversations
        case characterSpeaking
        case speechProfileOverlay
        case glassProgressVoiceOverlay
        case dialogueExperimentHarness
        case kanjiDecomposition
        case kanjiSpotlight
        case registerLadder
        case verbCombo
        case slideComponents
        case wordSlideshows
        case dialogueContentRecording
        case dialogueLessonWrapUp
        case stageLayouts
        case pillField
        case spanHighlight
        case mascot
        case paywalls
        case teamNote
        case teamNoteHana
        case sentenceScrub
        case whatsNew
        case gestureCoach
        case verticalOnboarding
        case japaneseTTS
        case fetchRing

        var title: String {
            switch self {
            case .onboarding: return "Auth + onboarding"
            case .immersionOnboarding: return "Immersion-first onboarding"
            case .immersionV2: return "Immersion-first onboarding v2"
            case .verticalOnboarding: return "Immersion · Swipe-up methods"
            case .textToSpeech: return "Text to Speech"
            case .japaneseTTS: return "Japanese TTS"
            case .fetchRing: return "Fetch ring"
            case .kanaLearningFlow: return "Kana learning flow"
            case .kanaProgressPath: return "Kana progress path"
            case .kanaProgressGrid: return "Kana progress grid"
            case .lessonWaterfallGrid: return "Lesson waterfall grid"
            case .languageProgressSnake: return "Lesson path (sine)"
            case .languageProgressSnakeLeft: return "Lesson path (sine left)"
            case .hiraganaChart: return "Hiragana chart"
            case .katakanaChart: return "Katakana chart"
            case .flashcards: return "Flashcards"
            case .savedVocabulary: return "Saved vocabulary"
            case .flashcardCreateFlow: return "Create flashcard flow"
            case .lemmaResolution: return "Lemma resolution"
            case .kanaSpelling: return "Kana spelling"
            case .kanaListenSpelling: return "Listen & spell"
            case .kanaSoundMatch: return "Kana → sound"
            case .kanaPairMatch: return "Kana pair match"
            case .kanaLessonComplete: return "Lesson complete"
            case .kanaLessonEncouragementBreak: return "Streak break screen"
            case .emojiStickers: return "Emoji stickers"
            case .explosions: return "Explosions"
            case .feedbackSounds: return "Feedback sounds"
            case .vocabSpeaking: return "Vocab speaking"
            case .realtimeTutor: return "Realtime tutor"
            case .tutorConversations: return "Tutor conversations"
            case .characterSpeaking: return "Speaking meters"
            case .speechProfileOverlay: return "Speech profile overlay"
            case .glassProgressVoiceOverlay: return "Glass progress + voice"
            case .dialogueExperimentHarness: return "Dialogue lyrics harness"
            case .kanjiDecomposition: return "Kanji decomposition"
            case .kanjiSpotlight: return "Kanji spotlight"
            case .registerLadder: return "Register ladder"
            case .verbCombo: return "Verb combinations"
            case .slideComponents: return "Slide components"
            case .wordSlideshows: return "Word slideshows"
            case .dialogueContentRecording: return "Dialogue Replay"
            case .dialogueLessonWrapUp: return "Lesson wrap-up"
            case .stageLayouts: return "Stage layouts"
            case .pillField: return "Pill field"
            case .spanHighlight: return "Multi-select highlight"
            case .mascot: return "Mascot"
            case .paywalls: return "Paywalls"
            case .teamNote: return "Team note"
            case .teamNoteHana: return "Team note · Hana"
            case .sentenceScrub: return "Breakdown"
            case .whatsNew: return "What's New"
            case .gestureCoach: return "Gesture coach"
        }
        }

        var subtitle: String {
            switch self {
            case .onboarding: return "Landing stubs · survey / slider / listening quiz · placeholder demos"
            case .immersionOnboarding: return "Krashen pitch · lessons + clips · daily minutes · promise · paywall · welcome"
            case .immersionV2: return "Your why · hear it in context · stories + clips · a year of listening"
            case .verticalOnboarding: return "Your goal · scroll down to a story · scroll down to a clip · promise + reminder"
            case .textToSpeech: return "Stream OpenAI TTS · sentence chunks · lyrics"
            case .japaneseTTS: return "Chirp voices · dictionary playback · latency and cost"
            case .fetchRing: return "Speaker-button download ring · speed, curve, delay"
            case .kanaLearningFlow: return "Progress tiles · hiragana & katakana lessons · SRS"
            case .kanaProgressPath: return "Row-by-row hiragana lessons · SRS · chart"
            case .kanaProgressGrid: return "Hiragana & katakana heatmaps · 92 squares · size slider"
            case .lessonWaterfallGrid: return "Testing waterfall grid style lesson screen"
            case .languageProgressSnake: return "Glass stepping stones · sine-wave path · live tuner"
            case .languageProgressSnakeLeft: return "Stones in the left 40% · titles on the right · card covers on select"
            case .hiraganaChart: return "Manual-layout gojūon reference"
            case .katakanaChart: return "Manual-layout gojūon reference"
            case .flashcards: return "Swipe right · know it / left · review"
            case .savedVocabulary: return "Words saved from Breakdown and the dictionary"
            case .flashcardCreateFlow: return "Card preview · pick a form · fly to the island"
            case .lemmaResolution: return "Verb forms → dictionary headword · romaji · regression check"
            case .kanaSpelling: return "Tap tiles to spell the target word"
            case .kanaListenSpelling: return "Hear the word, then spell it in kana"
            case .kanaSoundMatch: return "6 steps · hiragana ↔ romaji matching"
            case .kanaPairMatch: return "Tap to match · 4 pairs · kana ↔ romaji"
            case .kanaLessonComplete: return "Preview summary · entry animation & encouragement"
            case .kanaLessonEncouragementBreak: return "Mid-lesson combo break · notch audio · header slides away"
            case .emojiStickers: return "Die-cut white halo · pick preset or type"
            case .explosions: return "Tap to burst · emojis or mascots · size presets"
            case .feedbackSounds: return "Play success chimes and incorrect dong"
            case .vocabSpeaking: return "3 steps · speak the word with the mic"
            case .realtimeTutor: return "Speech-to-speech Japanese tutor · gpt-realtime-2"
            case .tutorConversations: return "Saved tutor transcripts"
            case .characterSpeaking: return "Live meters · encouragement clips"
            case .speechProfileOverlay: return "Liquid-glass capsule · drops in while audio plays"
            case .glassProgressVoiceOverlay: return "Progress chrome in glass container · toggle voice overlay"
            case .dialogueExperimentHarness: return "Scenario audio · UIMenu clip switch · alignment QA"
            case .kanjiDecomposition: return "Full or 3-slide compound breakdown · export cards"
            case .kanjiSpotlight: return "One kanji · curated compounds & verbs · export cards"
            case .registerLadder: return "One sentence, 3 registers · Gemini · export cards"
            case .verbCombo: return "5 stills · hook, rule, 3 examples · Gemini · export cards"
            case .slideComponents: return "Every slideshow card & building block · sample data · export"
            case .wordSlideshows: return "Prompt → word list or pairs · Apple Intelligence · review · export"
            case .dialogueContentRecording: return "TikTok stage · conversation, two-pass, or quiz"
            case .dialogueLessonWrapUp: return "End-lesson sheet · thumbnail · per-scene scores"
            case .stageLayouts: return "Defined onboarding layouts · title rises in · assets shift"
            case .pillField: return "Study-method capsules · size, depth, blur, haptics"
            case .spanHighlight: return "Fill, band color, height, and corner radius"
            case .mascot: return "Flower character · expressions, eyes, spring tuner"
            case .paywalls: return "Custom paywall variants · mock offering · trial states"
            case .teamNote: return "Pre-paywall letter from the team · Continue opens the paywalls"
            case .teamNoteHana: return "Same note told by Hana in chat bubbles · Continue opens the paywalls"
            case .sentenceScrub: return "Sentence view · この桜は何色ですか？"
            case .whatsNew: return "Feature changelog sheet, then review invite"
            case .gestureCoach: return "Sheet that teaches line swipes, then hold-and-drag multi-select"
        }
        }

        var symbolName: String {
            switch self {
            case .onboarding: return "person.crop.circle.badge.checkmark"
            case .immersionOnboarding: return "play.rectangle.on.rectangle"
            case .immersionV2: return "heart.text.square"
            case .verticalOnboarding: return "arrow.up.square"
            case .textToSpeech: return "waveform"
            case .japaneseTTS: return "speaker.wave.2"
            case .fetchRing: return "circle.dashed"
            case .kanaLearningFlow: return "square.grid.2x2"
            case .kanaProgressPath: return "point.topleft.down.curvedto.point.bottomright.up"
            case .kanaProgressGrid: return "square.grid.3x3.fill"
            case .lessonWaterfallGrid: return "rectangle.grid.2x2.fill"
            case .languageProgressSnake: return "point.3.connected.trianglepath.dotted"
            case .languageProgressSnakeLeft: return "text.alignleft"
            case .hiraganaChart: return "textformat.characters"
            case .katakanaChart: return "textformat.characters.dottedunderline"
            case .flashcards: return "rectangle.stack"
            case .savedVocabulary: return "folder.badge.plus"
            case .flashcardCreateFlow: return "rectangle.stack.badge.plus"
            case .lemmaResolution: return "text.badge.checkmark"
            case .kanaSpelling: return "character.cursor.ibeam"
            case .kanaListenSpelling: return "ear"
            case .kanaSoundMatch: return "speaker.wave.2"
            case .kanaPairMatch: return "square.on.square"
            case .kanaLessonComplete: return "checkmark.seal"
            case .kanaLessonEncouragementBreak: return "flame"
            case .emojiStickers: return "face.smiling"
            case .explosions: return "sparkles"
            case .feedbackSounds: return "speaker.wave.3"
            case .vocabSpeaking: return "mic"
            case .realtimeTutor: return "person.wave.2"
            case .tutorConversations: return "bubble.left.and.bubble.right"
            case .characterSpeaking: return "person.bust"
            case .speechProfileOverlay: return "capsule.portrait"
            case .glassProgressVoiceOverlay: return "chart.bar.doc.horizontal"
            case .dialogueExperimentHarness: return "waveform.path"
            case .kanjiDecomposition: return "puzzlepiece.extension"
            case .kanjiSpotlight: return "lightbulb"
            case .registerLadder: return "text.badge.star"
            case .verbCombo: return "plus.forwardslash.minus"
            case .slideComponents: return "square.grid.2x2"
            case .wordSlideshows: return "apple.intelligence"
            case .dialogueContentRecording: return "video"
            case .dialogueLessonWrapUp: return "flag.checkered"
            case .stageLayouts: return "square.stack.3d.up"
            case .pillField: return "capsule"
            case .spanHighlight: return "highlighter"
            case .mascot: return "camera.macro"
            case .paywalls: return "creditcard"
            case .teamNote: return "envelope.open"
            case .teamNoteHana: return "bubble.left.and.text.bubble.right"
            case .sentenceScrub: return "text.magnifyingglass"
            case .whatsNew: return "sparkle"
            case .gestureCoach: return "hand.draw"
        }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Settings"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemGroupedBackground
        configureCollectionView()
        configureDataSource()
        applySnapshot()

        // The login sheet can sign in or out while Settings stays on screen.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(authUserDidChange),
            name: AuthService.userDidChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(membershipDidChange),
            name: ProMembership.didChangeNotification,
            object: nil
        )
        // Progress and the Learning rows can change from other tabs while Settings is open.
        for name in [
            DialogueProgressStore.didChange,
            SavedClipStore.didChangeNotification,
            ClipFeedLevel.didChange,
            VocabReviewSettings.didChange,
            SavedVocabularyStore.didChangeNotification,
        ] {
            NotificationCenter.default.addObserver(self, selector: #selector(learningDataDidChange), name: name, object: nil)
        }
    }

    @objc private func learningDataDidChange() {
        applySnapshot()
    }

    @objc private func authUserDidChange() {
        applySnapshot()
    }

    @objc private func membershipDidChange() {
        applySnapshot()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applySnapshot()
    }

    // MARK: - Collection view

    private func configureCollectionView() {
        let layout = UICollectionViewCompositionalLayout { [weak self] index, environment in
            self?.listSection(environment: environment, section: self?.dataSource?.sectionIdentifier(for: index))
                ?? Self.plainListSection(environment: environment)
        }

        let footerSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0),
            heightDimension: .estimated(44)
        )
        let footer = NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: footerSize,
            elementKind: UICollectionView.elementKindSectionFooter,
            alignment: .bottom
        )
        let config = UICollectionViewCompositionalLayoutConfiguration()
        config.boundarySupplementaryItems = [footer]
        layout.configuration = config

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .systemGroupedBackground
        collectionView.delegate = self
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func listSection(environment: NSCollectionLayoutEnvironment, section: Section?) -> NSCollectionLayoutSection {
        var listConfiguration = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        listConfiguration.headerMode = .supplementary
        if section == .progress {
            // The stat tiles bring their own backgrounds, as in Profile.
            listConfiguration.backgroundColor = .clear
            listConfiguration.showsSeparators = false
        }
        let section = NSCollectionLayoutSection.list(
            using: listConfiguration,
            layoutEnvironment: environment
        )
        let headerSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0),
            heightDimension: .absolute(32)
        )
        let header = NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: headerSize,
            elementKind: UICollectionView.elementKindSectionHeader,
            alignment: .top
        )
        section.boundarySupplementaryItems = [header]
        return section
    }

    private static func plainListSection(environment: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection {
        let listConfiguration = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        return NSCollectionLayoutSection.list(using: listConfiguration, layoutEnvironment: environment)
    }

    private func configureDataSource() {
        let cellRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, Item> {
            [weak self] cell, _, item in
            self?.configure(cell: cell, for: item)
        }

        let headerRegistration = UICollectionView.SupplementaryRegistration<SettingsSectionHeaderView>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] header, _, indexPath in
            guard let section = self?.dataSource.sectionIdentifier(for: indexPath.section) else { return }
            header.configure(title: section.rawValue)
        }

        let footerRegistration = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionFooter
        ) { footer, _, _ in
            var content = footer.defaultContentConfiguration()
            content.text = Self.versionFooterText()
            content.textProperties.alignment = .center
            content.textProperties.font = .preferredFont(forTextStyle: .footnote)
            content.textProperties.color = .secondaryLabel
            content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 24, trailing: 16)
            footer.contentConfiguration = content
            footer.backgroundConfiguration = .clear()
        }

        dataSource = UICollectionViewDiffableDataSource<Section, Item>(
            collectionView: collectionView
        ) { collectionView, indexPath, item in
            collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: item)
        }

        dataSource.supplementaryViewProvider = { collectionView, kind, indexPath in
            switch kind {
            case UICollectionView.elementKindSectionHeader:
                return collectionView.dequeueConfiguredReusableSupplementary(
                    using: headerRegistration,
                    for: indexPath
                )
            case UICollectionView.elementKindSectionFooter:
                return collectionView.dequeueConfiguredReusableSupplementary(
                    using: footerRegistration,
                    for: indexPath
                )
            default:
                return nil
            }
        }
    }

    private func configure(cell: UICollectionViewListCell, for item: Item) {
        switch item {
        case .account(let title, let subtitle, _):
            SettingsMenuStyle.apply(
                to: cell,
                title: title,
                subtitle: subtitle,
                symbolName: "person.crop.circle",
                accessories: [.disclosureIndicator()]
            )

        case .membership(let isEntitled, let isTrial):
            SettingsMenuStyle.apply(
                to: cell,
                title: "Shizen Pro",
                subtitle: isEntitled ? "Thanks for subscribing" : "Unlock every lesson and clip",
                symbolName: "crown",
                accessories: [
                    .label(text: isEntitled ? (isTrial ? "Trial" : "Active") : "Upgrade"),
                    .disclosureIndicator(),
                ]
            )

        case .progressStats(let stars, let scenes, let days):
            cell.contentConfiguration = ProfileStatsContentConfiguration(
                stars: stars,
                scenesCompleted: scenes,
                daysSinceJoining: days
            )
            cell.accessories = []
            cell.backgroundConfiguration = .clear()
            cell.accessibilityTraits = .button
            cell.accessibilityHint = "Opens your profile"

        case .feedLevel(let level):
            SettingsMenuStyle.apply(
                to: cell,
                title: "Clip Level",
                subtitle: nil,
                symbolName: "chart.bar",
                accessories: [.label(text: ClipFeedLevel.title(for: level)), .disclosureIndicator()]
            )

        case .savedClips(let count):
            SettingsMenuStyle.apply(
                to: cell,
                title: "Saved Clips",
                subtitle: nil,
                symbolName: "bookmark",
                accessories: [.label(text: "\(count)"), .disclosureIndicator()]
            )

        case .newCardsPerDay(let count):
            SettingsMenuStyle.apply(
                to: cell,
                title: "New Cards per Day",
                subtitle: nil,
                symbolName: "rectangle.stack.badge.plus",
                accessories: [.label(text: "\(count)"), .disclosureIndicator()]
            )

        case .exportFlashcards(let count):
            SettingsMenuStyle.apply(
                to: cell,
                title: "Export Flashcards",
                subtitle: "Anki, Quizlet, Bunpro or Renshuu",
                symbolName: "square.and.arrow.up",
                accessories: [.label(text: "\(count)"), .disclosureIndicator()]
            )

        case .sounds:
            SettingsMenuStyle.apply(
                to: cell,
                title: "Sounds",
                subtitle: "Success chimes and incorrect feedback",
                symbolName: "speaker.wave.2",
                accessories: [soundsSwitchAccessory()]
            )

        case .permissions:
            SettingsMenuStyle.apply(
                to: cell,
                title: "Permissions",
                subtitle: "Microphone and speech recognition",
                symbolName: "hand.raised",
                accessories: [.disclosureIndicator()]
            )

        case .clearAudioCache(let subtitle):
            SettingsMenuStyle.apply(
                to: cell,
                title: "Clear Audio Cache",
                subtitle: subtitle,
                symbolName: "arrow.clockwise",
                accessories: [.disclosureIndicator()]
            )

        case .whatsNew(let version):
            SettingsMenuStyle.apply(
                to: cell,
                title: "What's New",
                subtitle: "Highlights in version \(version)",
                symbolName: "sparkles",
                accessories: [.disclosureIndicator()]
            )

        case .gestureGuide:
            SettingsMenuStyle.apply(
                to: cell,
                title: "Gesture Guide",
                subtitle: "Tap, swipe, and break down lines with Hana",
                symbolName: "hand.draw",
                accessories: [.disclosureIndicator()]
            )

        case .learning(let row):
            SettingsMenuStyle.apply(
                to: cell,
                title: row.title,
                subtitle: row.subtitle,
                symbolName: row.symbolName,
                accessories: [.disclosureIndicator()]
            )

        case .rateApp:
            SettingsMenuStyle.apply(
                to: cell,
                title: "Rate App",
                subtitle: nil,
                symbolName: "star",
                accessories: [.disclosureIndicator()]
            )

        case .website:
            SettingsMenuStyle.apply(
                to: cell,
                title: "Website",
                subtitle: "shizenapp.com",
                symbolName: "safari",
                accessories: [.disclosureIndicator()]
            )

        case .debugUnlockLessons:
            SettingsMenuStyle.apply(
                to: cell,
                title: "Unlock all lessons",
                subtitle: "Lesson path and scenes ignore locks",
                symbolName: "lock.open",
                accessories: [debugUnlockSwitchAccessory()]
            )

        case .debugResetTips:
            SettingsMenuStyle.apply(
                to: cell,
                title: "Reset tips",
                subtitle: "Show the one-time feature tips again",
                symbolName: "lightbulb",
                accessories: []
            )

        case .debugLink(let link, let subtitle):
            SettingsMenuStyle.apply(
                to: cell,
                title: link.title,
                subtitle: subtitle,
                symbolName: link.symbolName,
                accessories: [.disclosureIndicator()]
            )
        }
    }

    private func debugUnlockSwitchAccessory() -> UICellAccessory {
        let toggle = UISwitch()
        toggle.onTintColor = Colors.brandYellow
        toggle.isOn = ExperimentSettings.debugUnlockAllLessons
        toggle.addAction(UIAction { action in
            guard let toggle = action.sender as? UISwitch else { return }
            ExperimentSettings.debugUnlockAllLessons = toggle.isOn
        }, for: .valueChanged)
        return .customView(configuration: .init(customView: toggle, placement: .trailing()))
    }

    private func soundsSwitchAccessory() -> UICellAccessory {
        let toggle = UISwitch()
        toggle.onTintColor = Colors.brandYellow
        toggle.isOn = ExperimentSettings.soundsEnabled
        toggle.addAction(UIAction { action in
            guard let toggle = action.sender as? UISwitch else { return }
            ExperimentSettings.soundsEnabled = toggle.isOn
        }, for: .valueChanged)
        return .customView(configuration: .init(customView: toggle, placement: .trailing()))
    }

    private func applySnapshot() {
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        let account = AuthService.shared.account
        var sections: [Section] = [.account]
        if account.isSignedIn { sections.append(.progress) }
        sections += [.learning, .general, .support]
        #if DEBUG
        sections.append(.debug)
        #endif
        snapshot.appendSections(sections)

        snapshot.appendItems(
            [
                .account(
                    title: account.title,
                    subtitle: account.subtitle,
                    isSignedIn: account.isSignedIn
                ),
            ],
            toSection: .account
        )
        if account.isSignedIn {
            snapshot.appendItems(
                [.membership(isEntitled: ProMembership.isEntitled, isTrial: ProMembership.state == .trial)],
                toSection: .account
            )
        }
        var generalItems: [Item] = []
        if let (_, version) = WhatsNewFlowPresenter.currentRelease() {
            generalItems.append(.whatsNew(version: version.featureKey))
        }
        generalItems += [
            .gestureGuide,
            .sounds,
            .permissions,
            .clearAudioCache(subtitle: audioCacheSubtitle()),
        ]
        snapshot.appendItems(generalItems, toSection: .general)
        if account.isSignedIn {
            let stats = ProfileProgressSummary.stats()
            snapshot.appendItems(
                [.progressStats(stars: stats.stars, scenes: stats.scenesCompleted, days: stats.daysSinceJoining)],
                toSection: .progress
            )
        }
        var learningItems: [Item] = [.feedLevel(ClipFeedLevel.level)]
        let savedClips = SavedClipStore.shared
        if savedClips.isAvailable { learningItems.append(.savedClips(count: savedClips.count)) }
        learningItems.append(.newCardsPerDay(VocabReviewSettings.newCardsPerDay))
        let savedWordCount = Self.allSavedWords().count
        if savedWordCount > 0 { learningItems.append(.exportFlashcards(count: savedWordCount)) }
        #if DEBUG
        learningItems += LearningRow.allCases.map(Item.learning)
        #endif
        snapshot.appendItems(learningItems, toSection: .learning)
        snapshot.appendItems([.rateApp, .website], toSection: .support)

        #if DEBUG
        snapshot.appendItems([.debugUnlockLessons, .debugResetTips], toSection: .debug)
        snapshot.appendItems(
            DebugLink.allCases.map { link in
                Item.debugLink(link, subtitle: debugLinkSubtitle(link))
            },
            toSection: .debug
        )
        #endif

        dataSource.apply(snapshot, animatingDifferences: view.window != nil)
    }

    private func debugLinkSubtitle(_ link: DebugLink) -> String {
        switch link {
        case .aiUsage:
            return aiUsageSubtitle()
        case .feedbackQueue:
            return "QA notes waiting, failed, or sent; resend by hand"
        case .tokenization:
            return tokenizerSubtitle()
        case .kana:
            return "Charts, lessons, and drills"
        case .lessons:
            return "CMS lessons and path layouts"
        case .dialogue:
            return "Replay, harness, and register"
        case .clips:
            return "YouTube clips with word-synced transcripts"
        case .speaking:
            return "Tutor, meters, and speech"
        case .study:
            return "Flashcards, vocab, and kanji"
        case .playground:
            return "Onboarding, stage layouts, and effects"
        }
    }

    private func tokenizerSubtitle() -> String {
        let currentBackend = JapaneseTokenizerBackend.preferred
        if currentBackend == .foundationModel, !FoundationModelJapaneseTokenizer.isAvailable {
            return "\(currentBackend.displayName) · unavailable, falls back to MeCab"
        }
        if currentBackend.geminiModel != nil, !GeminiJapaneseTokenizer.isConfigured {
            return "\(currentBackend.displayName) · no API key, falls back to MeCab"
        }
        return "Breakdown · \(currentBackend.displayName)"
    }

    private func contextualGlossBackendSubtitle() -> String {
        let current = ContextualGlossBackend.preferred
        if current == .onDevice, !FoundationModelContextualGloss.isAvailable {
            return "\(current.displayName) · unavailable, insights hidden"
        }
        if current == .gemini, !GeminiContextualGloss.isConfigured {
            return "\(current.displayName) · sign in required, insights hidden"
        }
        return current.displayName
    }

    private func aiUsageSubtitle() -> String {
        let summary = GeminiUsageTracker.shared.summary()
        guard summary.requestCount > 0 else { return "No requests yet" }
        var text = "\(summary.requestCount) requests · \(summary.totalTokens) tokens"
        if let cost = summary.totalCostUSD {
            text += " · \(GeminiCostFormatter.string(from: cost))\(summary.hasUnpricedRecords ? "+" : "")"
        }
        return text
    }

    private func audioCacheSubtitle() -> String {
        let count = RemoteAudioCache.cachedFileCount()
        if count == 0 {
            return "No cached lesson audio"
        }
        let clipLabel = count == 1 ? "clip" : "clips"
        return "\(count) cached \(clipLabel) · re-downloads on next play"
    }

    private static func versionFooterText() -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        if version.isEmpty, build.isEmpty { return "Shizen" }
        if build.isEmpty { return "Shizen \(version)" }
        return "Shizen \(version) (\(build))"
    }

    // MARK: - Debug lists

    private func pushDetailList(title: String, makeItems: @escaping () -> [SettingsMenuItem]) {
        let list = SettingsDetailListViewController(title: title, makeItems: makeItems)
        list.onSelect = { [weak self] item, source in
            self?.handleMenuItem(item, sourceView: source)
        }
        navigationController?.pushViewController(list, animated: true)
    }

    private func openDebugLink(_ link: DebugLink) {
        switch link {
        case .aiUsage:
            navigationController?.pushViewController(GeminiUsageHistoryViewController(), animated: true)
        case .feedbackQueue:
            navigationController?.pushViewController(Feedback.makeQueueViewController(), animated: true)
        case .tokenization:
            pushDetailList(title: link.title) { [weak self] in
                self?.tokenizationItems() ?? []
            }
        case .kana:
            pushDetailList(title: link.title) { [weak self] in
                self?.debugItems([
                    .kanaLearningFlow,
                    .kanaProgressPath,
                    .kanaProgressGrid,
                    .hiraganaChart,
                    .katakanaChart,
                    .kanaSpelling,
                    .kanaListenSpelling,
                    .kanaSoundMatch,
                    .kanaPairMatch,
                    .kanaLessonComplete,
                    .kanaLessonEncouragementBreak,
                ]) ?? []
            }
        case .lessons:
            pushDetailList(title: link.title) { [weak self] in
                guard let self else { return [] }
                return [self.cmsLessonsItem()] + self.debugItems([
                    .lessonWaterfallGrid,
                    .languageProgressSnake,
                    .languageProgressSnakeLeft,
                ])
            }
        case .dialogue:
            pushDetailList(title: link.title) { [weak self] in
                self?.debugItems([
                    .dialogueContentRecording,
                    .dialogueLessonWrapUp,
                    .dialogueExperimentHarness,
                    .registerLadder,
                ]) ?? []
            }
        case .clips:
            pushDetailList(title: link.title) {
                [
                    SettingsMenuItem(
                        id: "clip-list",
                        title: "Clip list",
                        subtitle: "Every aligned clip · level filter · feed",
                        symbolName: "list.bullet.rectangle"
                    ),
                    SettingsMenuItem(
                        id: "clip-link",
                        title: "Open clip link",
                        subtitle: "Paste a Studio / YouTube URL, clip id, or search · recents",
                        symbolName: "link"
                    ),
                    SettingsMenuItem(
                        id: "clip-explorer",
                        title: "Explore clips",
                        subtitle: "Search · filter by tag · play results as a feed",
                        symbolName: "number"
                    ),
                    SettingsMenuItem(
                        id: "clip-replay",
                        title: "Clip Replay",
                        subtitle: "TikTok stage · bubbles or clip player · record mode",
                        symbolName: "video"
                    ),
                ]
            }
        case .speaking:
            pushDetailList(title: link.title) { [weak self] in
                self?.debugItems([
                    .textToSpeech,
                    .vocabSpeaking,
                    .realtimeTutor,
                    .tutorConversations,
                    .characterSpeaking,
                    .speechProfileOverlay,
                    .glassProgressVoiceOverlay,
                ]) ?? []
            }
        case .study:
            pushDetailList(title: link.title) { [weak self] in
                self?.debugItems([
                    .flashcards,
                    .savedVocabulary,
                    .flashcardCreateFlow,
                    .lemmaResolution,
                    .sentenceScrub,
                    .kanjiDecomposition,
                    .verbCombo,
                    .slideComponents,
                    .wordSlideshows,
                    .kanjiSpotlight,
                ]) ?? []
            }
        case .playground:
            pushDetailList(title: link.title) { [weak self] in
                self?.debugItems([
                    .japaneseTTS,
                    .fetchRing,
                    .gestureCoach,
                    .whatsNew,
                    .onboarding,
                    .immersionOnboarding,
                    .immersionV2,
                    .verticalOnboarding,
                    .stageLayouts,
                    .pillField,
                    .spanHighlight,
                    .mascot,
                    .paywalls,
                    .teamNote,
                    .teamNoteHana,
                    .emojiStickers,
                    .explosions,
                    .feedbackSounds,
                    .dialogueLessonWrapUp,
                ]) ?? []
            }
        }
    }

    private func tokenizationItems() -> [SettingsMenuItem] {
        [
            SettingsMenuItem(
                id: "app-tokenizer",
                title: "App tokenizer",
                subtitle: tokenizerSubtitle(),
                symbolName: "character.book.closed"
            ),
            SettingsMenuItem(
                id: "tokenizer-lab",
                title: "Tokenizer Lab",
                subtitle: "NL · MeCab · Foundation model · Gemini Flash · Gemini Flash Lite",
                symbolName: "flask"
            ),
            SettingsMenuItem(
                id: "dictionary-coverage",
                title: "Dictionary coverage",
                subtitle: "Lesson words with no callout · export for jmdict_supplement.tsv",
                symbolName: "text.magnifyingglass"
            ),
            SettingsMenuItem(
                id: "dictionary-checks",
                title: "Dictionary checks",
                subtitle: dictionaryChecksSubtitle(),
                symbolName: "checklist"
            ),
            SettingsMenuItem(
                id: "contextual-gloss",
                title: "Contextual insights",
                subtitle: contextualGlossBackendSubtitle(),
                symbolName: "sparkles"
            ),
        ]
    }

    private func dictionaryChecksSubtitle() -> String {
        let flagged = DictionaryFlagStore.shared.flags.count
        let base = "Must-define words · flagged callouts (press and hold)"
        return flagged == 0 ? base : "\(flagged) flagged · \(base)"
    }

    private func cmsLessonsItem() -> SettingsMenuItem {
        SettingsMenuItem(
            id: "cms-lessons",
            title: "CMS lessons",
            subtitle: "Waterfall grid · fetch published dialogue lessons",
            symbolName: "rectangle.grid.2x2"
        )
    }

    private func debugItems(_ rows: [DebugDestination]) -> [SettingsMenuItem] {
        rows.map { row in
            SettingsMenuItem(
                id: "debug-\(row.rawValue)",
                title: row.title,
                subtitle: row.subtitle,
                symbolName: row.symbolName
            )
        }
    }

    private func refreshAfterPreferenceChange() {
        applySnapshot()
        if let detail = navigationController?.topViewController as? SettingsDetailListViewController {
            detail.reload()
        }
    }

    // MARK: - Selection

    private func handleSelection(_ item: Item, sourceView: UIView?) {
        switch item {
        case .progressStats:
            navigationController?.pushViewController(UserProfileViewController(), animated: true)
        case .feedLevel:
            chooseFeedLevel(sourceView: sourceView)
        case .savedClips:
            navigationController?.pushViewController(ClipQueryListViewController(query: .saved), animated: true)
        case .newCardsPerDay:
            chooseNewCardsPerDay(sourceView: sourceView)
        case .exportFlashcards:
            chooseExportFolder(sourceView: sourceView)
        case .account(_, _, let isSignedIn):
            if isSignedIn {
                navigationController?.pushViewController(UserProfileViewController(), animated: true)
            } else {
                let presenter = navigationController ?? self
                let sheet = AuthLandingViewController.makeLoginSheet { [weak self] in
                    // Return to Main so the same sign-up gate runs as on first launch.
                    self?.navigationController?.popToRootViewController(animated: false)
                }
                presenter.present(sheet, animated: true)
            }
        case .membership(let isEntitled, _):
            let presenter = navigationController ?? self
            if isEntitled {
                presenter.present(ProMembershipViewController(), animated: true)
            } else {
                ProGate.presentUpgrade(from: presenter, placement: .settings)
            }
        case .sounds, .debugUnlockLessons:
            break
        case .debugResetTips:
            FeatureTips.resetAll()
            ToastManager.shared.showBanner(symbol: "lightbulb", text: "Tips reset")
        case .permissions:
            openSystemSettings()
        case .clearAudioCache:
            presentClearAudioCacheConfirmation()
        case .whatsNew:
            WhatsNewFlowPresenter.presentFromSettings(from: navigationController ?? self)
        case .gestureGuide:
            (navigationController ?? self).present(GestureCoachViewController.makeSheet(), animated: true)
        case .learning(let row):
            openLearning(row)
        case .rateApp:
            requestAppReview()
        case .website:
            UIApplication.shared.open(Self.websiteURL)
        case .debugLink(let link, _):
            openDebugLink(link)
        }
    }

    private func handleMenuItem(_ item: SettingsMenuItem, sourceView: UIView) {
        switch item.id {
        case "app-tokenizer":
            presentAppTokenizerPicker(sourceView: sourceView)
        case "tokenizer-lab":
            navigationController?.pushViewController(TokenizerLabViewController(), animated: true)
        case "dictionary-coverage":
            navigationController?.pushViewController(DictionaryCoverageViewController(), animated: true)
        case "dictionary-checks":
            navigationController?.pushViewController(DictionaryChecksViewController(), animated: true)
        case "contextual-gloss":
            presentContextualGlossBackendPicker(sourceView: sourceView)
        case "cms-lessons":
            navigationController?.pushViewController(CMSLessonsViewController(), animated: true)
        case "clip-list":
            navigationController?.pushViewController(ClipListViewController(), animated: true)
        case "clip-explorer":
            navigationController?.pushViewController(ClipExplorerViewController(), animated: true)
        case "clip-link":
            navigationController?.pushViewController(ClipLinkViewController(), animated: true)
        case "clip-replay":
            navigationController?.pushViewController(ClipRecordingListViewController.make(), animated: true)
        default:
            guard item.id.hasPrefix("debug-"),
                  let raw = Int(item.id.dropFirst("debug-".count)),
                  let row = DebugDestination(rawValue: raw) else { return }
            handleDebugSelection(row)
        }
    }

    // MARK: - Learning preferences (moved from Profile)

    private func chooseFeedLevel(sourceView: UIView?) {
        let current = ClipFeedLevel.level
        let sheet = UIAlertController(
            title: "Clip Level",
            message: "Your clip feed shows clips at this level first. Once you’ve watched them all, it moves on to the next level up.",
            preferredStyle: .actionSheet
        )
        let choices: [Int?] = ClipFeedLevel.options + [nil]
        for option in choices {
            let name = ClipFeedLevel.title(for: option)
            sheet.addAction(UIAlertAction(title: option == current ? "\(name) ✓" : name, style: .default) { _ in
                // `ClipFeedLevel.didChange` refreshes the row.
                ClipFeedLevel.setLevel(option, reason: "settings")
            })
        }
        presentActionSheet(sheet, from: sourceView)
    }

    private func chooseNewCardsPerDay(sourceView: UIView?) {
        let current = VocabReviewSettings.newCardsPerDay
        let sheet = UIAlertController(
            title: "New Cards per Day",
            message: "How many saved words enter review each day. Due reviews always come first.",
            preferredStyle: .actionSheet
        )
        for option in VocabReviewSettings.newCardsPerDayOptions {
            sheet.addAction(UIAlertAction(title: option == current ? "\(option) ✓" : "\(option)", style: .default) { _ in
                // `VocabReviewSettings.didChange` refreshes the row.
                VocabReviewSettings.newCardsPerDay = option
            })
        }
        presentActionSheet(sheet, from: sourceView)
    }

    // MARK: - Export flashcards (moved from the saved folder screen)

    /// Every saved word once, newest first. A word saved to two folders exports once.
    private static func allSavedWords() -> [SavedVocabularyItem] {
        var seen = Set<String>()
        return SavedVocabularyStore.shared.folders()
            .flatMap(\.items)
            .sorted { $0.createdAt > $1.createdAt }
            .filter { seen.insert("\($0.surface)\u{1F}\($0.reading ?? "")").inserted }
    }

    /// All saved words, or one folder, then the export sheet.
    private func chooseExportFolder(sourceView: UIView?) {
        let all = Self.allSavedWords()
        let folders = SavedVocabularyStore.shared.folders().filter { !$0.items.isEmpty }
        // One folder holds everything: skip the question.
        guard folders.count > 1 else {
            presentExport(folder: folders.first?.name ?? "Saved vocabulary", items: all)
            return
        }
        let sheet = UIAlertController(title: "Export Flashcards", message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "All Flashcards (\(all.count))", style: .default) { [weak self] _ in
            self?.presentExport(folder: "All flashcards", items: all)
        })
        for folder in folders {
            sheet.addAction(UIAlertAction(title: "\(folder.name) (\(folder.items.count))", style: .default) { [weak self] _ in
                self?.presentExport(folder: folder.name, items: folder.items)
            })
        }
        presentActionSheet(sheet, from: sourceView)
    }

    private func presentExport(folder: String, items: [SavedVocabularyItem]) {
        guard !items.isEmpty else { return }
        let export = VocabularyExportViewController(folder: folder, items: items)
        let sheet = UINavigationController(rootViewController: export)
        sheet.modalPresentationStyle = .pageSheet
        sheet.sheetPresentationController?.prefersGrabberVisible = true
        present(sheet, animated: true)
    }

    private func presentActionSheet(_ sheet: UIAlertController, from sourceView: UIView?) {
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if let popover = sheet.popoverPresentationController, let sourceView {
            popover.sourceView = sourceView
            popover.sourceRect = sourceView.bounds
        }
        present(sheet, animated: true)
    }

    private func openLearning(_ row: LearningRow) {
        switch row {
        case .kana:
            let kana = KanaLearningFlowExperimentViewController()
            kana.title = row.title
            navigationController?.pushViewController(kana, animated: true)
        case .grammar:
            let grammar = GrammarLearningFlowViewController()
            grammar.title = row.title
            navigationController?.pushViewController(grammar, animated: true)
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private func requestAppReview() {
        guard let scene = view.window?.windowScene else { return }
        AppStore.requestReview(in: scene)
    }

    private func presentClearAudioCacheConfirmation() {
        let count = RemoteAudioCache.cachedFileCount()
        let message: String
        if count == 0 {
            message = "There is no cached lesson audio on disk."
        } else {
            let clipLabel = count == 1 ? "clip" : "clips"
            message = "Remove \(count) cached \(clipLabel)? Lesson audio will be re-downloaded from the CDN the next time you play a scenario. Dialogue progress is not affected."
        }

        let alert = UIAlertController(
            title: "Clear audio cache?",
            message: message,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if count > 0 {
            alert.addAction(UIAlertAction(title: "Clear", style: .destructive) { [weak self] _ in
                self?.performClearAudioCache()
            })
        }
        present(alert, animated: true)
    }

    private func performClearAudioCache() {
        do {
            let removed = try RemoteAudioCache.clearAllCachedFiles()
            applySnapshot()
            let clipLabel = removed == 1 ? "clip" : "clips"
            let alert = UIAlertController(
                title: "Audio cache cleared",
                message: removed == 0
                    ? "There was nothing to remove."
                    : "Removed \(removed) cached \(clipLabel).",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        } catch {
            let alert = UIAlertController(
                title: "Couldn’t clear cache",
                message: error.localizedDescription,
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        }
    }

    private func pushLessonPath(style: LanguageProgressSnakeExperimentViewController.Style) {
        let snake = LanguageProgressSnakeExperimentViewController(style: style)
        snake.onStartLesson = { [weak self] lesson in
            guard lesson.state != .locked, let id = lesson.id else { return }
            let picker = LessonScenarioPickerViewController(
                collectionID: id,
                fallbackTitle: lesson.title
            )
            self?.navigationController?.pushViewController(picker, animated: true)
        }
        navigationController?.pushViewController(snake, animated: true)
    }

    private func handleDebugSelection(_ row: DebugDestination) {
        switch row {
        case .onboarding:
            presentOnboardingPlayground()
        case .immersionOnboarding:
            present(ImmersionOnboardingHostController(), animated: true)
        case .immersionV2:
            present(ImmersionOnboardingHostController(previewSteps: { ImmersionV2.makeSteps(session: $0) }), animated: true)
        case .verticalOnboarding:
            present(ImmersionOnboardingHostController(previewSteps: { ImmersionVerticalOnboarding.makeSteps(session: $0) }), animated: true)
        case .textToSpeech:
            navigationController?.pushViewController(
                TextToSpeechExperimentViewController(),
                animated: true
            )
        case .kanaLearningFlow:
            navigationController?.pushViewController(
                KanaLearningFlowExperimentViewController(),
                animated: true
            )
        case .kanaProgressPath:
            navigationController?.pushViewController(KanaProgressPathViewController(), animated: true)
        case .kanaProgressGrid:
            navigationController?.pushViewController(KanaProgressGridExperimentViewController(), animated: true)
        case .lessonWaterfallGrid:
            navigationController?.pushViewController(
                LessonWaterfallGridExperimentViewController(),
                animated: true
            )
        case .languageProgressSnake:
            pushLessonPath(style: .sine)
        case .languageProgressSnakeLeft:
            pushLessonPath(style: .sineLeftAligned)
        case .hiraganaChart:
            navigationController?.pushViewController(HiraganaChartViewController(), animated: true)
        case .katakanaChart:
            navigationController?.pushViewController(KatakanaChartViewController(), animated: true)
        case .flashcards:
            navigationController?.pushViewController(FlashcardExperimentViewController(), animated: true)
        case .savedVocabulary:
            navigationController?.pushViewController(
                SavedVocabularyListViewController(folderID: SavedVocabularyStore.inboxID),
                animated: true
            )
        case .flashcardCreateFlow:
            navigationController?.pushViewController(
                FlashcardCreateFlowExperimentViewController(),
                animated: true
            )
        case .lemmaResolution:
            navigationController?.pushViewController(
                LemmaResolutionExperimentViewController(),
                animated: true
            )
        case .kanaSpelling:
            presentKanaSpellingFlow()
        case .kanaListenSpelling:
            presentKanaListenSpellingFlow()
        case .kanaSoundMatch:
            presentKanaSoundMatchFlow()
        case .kanaPairMatch:
            navigationController?.pushViewController(
                KanaPairMatchExperimentViewController(),
                animated: true
            )
        case .kanaLessonComplete:
            navigationController?.pushViewController(
                KanaLessonCompleteExperimentViewController(),
                animated: true
            )
        case .kanaLessonEncouragementBreak:
            presentKanaLessonEncouragementBreakFlow()
        case .emojiStickers:
            navigationController?.pushViewController(
                EmojiStickerExperimentViewController(),
                animated: true
            )
        case .explosions:
            navigationController?.pushViewController(
                ExplosionExperimentViewController(),
                animated: true
            )
        case .feedbackSounds:
            navigationController?.pushViewController(
                ExperimentFeedbackSoundDebugViewController(),
                animated: true
            )
        case .vocabSpeaking:
            presentVocabSpeakingFlow()
        case .realtimeTutor:
            navigationController?.pushViewController(RealtimeTutorViewController(), animated: true)
        case .tutorConversations:
            navigationController?.pushViewController(TutorConversationsViewController(), animated: true)
        case .characterSpeaking:
            navigationController?.pushViewController(
                CharacterSpeakingExperimentViewController(),
                animated: true
            )
        case .speechProfileOverlay:
            navigationController?.pushViewController(
                SpeechProfileOverlayExperimentViewController(),
                animated: true
            )
        case .glassProgressVoiceOverlay:
            navigationController?.pushViewController(
                GlassProgressVoiceOverlayExperimentViewController(),
                animated: true
            )
        case .dialogueExperimentHarness:
            navigationController?.pushViewController(
                DialogueExperimentHarnessViewController(),
                animated: true
            )
        case .kanjiDecomposition:
            navigationController?.pushViewController(
                KanjiDecompositionListViewController(),
                animated: true
            )
        case .kanjiSpotlight:
            navigationController?.pushViewController(
                KanjiSpotlightListViewController(),
                animated: true
            )
        case .dialogueContentRecording:
            navigationController?.pushViewController(
                DialogueContentListViewController(),
                animated: true
            )
        case .dialogueLessonWrapUp:
            navigationController?.pushViewController(
                DialogueLessonWrapUpExperimentViewController(),
                animated: true
            )
        case .registerLadder:
            navigationController?.pushViewController(
                RegisterLadderPromptViewController(),
                animated: true
            )
        case .verbCombo:
            navigationController?.pushViewController(
                VerbComboPromptViewController(),
                animated: true
            )
        case .slideComponents:
            navigationController?.pushViewController(
                SlideComponentShowcaseViewController(),
                animated: true
            )
        case .wordSlideshows:
            navigationController?.pushViewController(
                WordSlideshowPromptViewController(),
                animated: true
            )
        case .stageLayouts:
            let page = OnboardingStageLayoutExperimentViewController()
            page.modalPresentationStyle = .fullScreen
            present(page, animated: true)
        case .pillField:
            let page = StudyMethodFieldExperimentViewController()
            page.modalPresentationStyle = .fullScreen
            present(page, animated: true)
        case .spanHighlight:
            navigationController?.pushViewController(
                MultiSelectHighlightExperimentViewController(),
                animated: true
            )
        case .japaneseTTS:
            #if DEBUG
            navigationController?.pushViewController(JapaneseTTSPlaygroundViewController(), animated: true)
            #endif
        case .fetchRing:
            #if DEBUG
            navigationController?.pushViewController(FetchRingPlaygroundViewController(), animated: true)
            #endif
        case .mascot:
            navigationController?.pushViewController(
                MascotPlaygroundViewController(),
                animated: true
            )
        case .paywalls:
            navigationController?.pushViewController(
                PaywallExperimentViewController(),
                animated: true
            )
        case .teamNote:
            present(NaturalTeamNotePlaygroundController(), animated: true)
        case .teamNoteHana:
            present(NaturalTeamNotePlaygroundController(variant: .hana), animated: true)
        case .sentenceScrub:
            navigationController?.pushViewController(
                SentenceScrubExperimentViewController(
                    sentence: "この桜は何色ですか？",
                    englishTranslation: "What color are these cherry blossoms?"
                ),
                animated: true
            )
        case .whatsNew:
            #if DEBUG
            WhatsNewFlowPresenter.presentPreview(from: navigationController ?? self)
            #endif
        case .gestureCoach:
            (navigationController ?? self).present(GestureCoachViewController.makeSheet(), animated: true)
        }
    }

    private func presentOnboardingPlayground() {
        let landing = AuthLandingViewController()
        landing.isPreviewMode = true
        let nav = UINavigationController(rootViewController: landing)
        nav.setNavigationBarHidden(true, animated: false)
        nav.modalPresentationStyle = .fullScreen
        present(nav, animated: true)
    }

    private func presentKanaSpellingFlow() {
        presentProgressiveFlow(
            ProgressiveContainerCoordinator(kanaSpellingWords: KanaSpellingWordBank.words)
        )
    }

    private func presentKanaListenSpellingFlow() {
        presentProgressiveFlow(
            ProgressiveContainerCoordinator(kanaListenSpellingWords: KanaSpellingWordBank.words)
        )
    }

    private func presentKanaSoundMatchFlow() {
        presentProgressiveFlow(
            ProgressiveContainerCoordinator(kanaSoundMatchRounds: KanaSoundMatchRoundBank.rounds)
        )
    }

    private func presentVocabSpeakingFlow() {
        presentProgressiveFlow(
            ProgressiveContainerCoordinator(vocabSpeakingPrompts: VocabSpeakingBank.prompts)
        )
    }

    private func presentKanaLessonEncouragementBreakFlow() {
        let coordinator = ProgressiveContainerCoordinator(
            steps: [KanaLessonEncouragementExperimentPreview.makeStep()]
        )
        coordinator.setLivesVisible(true)
        coordinator.updateLives(KanaLessonSessionMetrics.maxLives)
        presentProgressiveFlow(coordinator)
    }

    private func presentProgressiveFlow(_ coordinator: ProgressiveContainerCoordinator) {
        coordinator.delegate = self
        progressiveContainerCoordinator = coordinator

        let container = coordinator.start()
        container.modalPresentationStyle = .fullScreen
        (navigationController ?? self).present(container, animated: true)
    }

    private func presentAppTokenizerPicker(sourceView: UIView) {
        let sheet = UIAlertController(
            title: "App tokenizer",
            message: "Used for Breakdown and other tokenized Japanese UI.",
            preferredStyle: .actionSheet
        )
        let current = JapaneseTokenizerBackend.preferred
        for backend in JapaneseTokenizerBackend.allCases {
            let title = backend == current ? "✓ \(backend.displayName)" : backend.displayName
            sheet.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                JapaneseTokenizerBackend.preferred = backend
                self?.refreshAfterPreferenceChange()
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = sourceView
            popover.sourceRect = sourceView.bounds
        }
        let presenter = navigationController?.topViewController ?? self
        presenter.present(sheet, animated: true)
    }

    private func presentContextualGlossBackendPicker(sourceView: UIView) {
        let sheet = UIAlertController(
            title: "Contextual insights",
            message: "How \"in this sentence\" explanations are generated when scrubbing or looking up a word.",
            preferredStyle: .actionSheet
        )
        let current = ContextualGlossBackend.preferred
        for backend in ContextualGlossBackend.allCases {
            let title = backend == current ? "✓ \(backend.displayName)" : backend.displayName
            sheet.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                ContextualGlossBackend.preferred = backend
                self?.refreshAfterPreferenceChange()
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = sourceView
            popover.sourceRect = sourceView.bounds
        }
        let presenter = navigationController?.topViewController ?? self
        presenter.present(sheet, animated: true)
    }
}

extension SettingsViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        handleSelection(item, sourceView: collectionView.cellForItem(at: indexPath))
    }
}

extension SettingsViewController: ProgressiveContainerCoordinatorDelegate {
    func progressiveContainerCoordinatorDidFinish(_ coordinator: ProgressiveContainerCoordinator) {
        (navigationController ?? self).dismiss(animated: true)
        progressiveContainerCoordinator = nil
    }

    func progressiveContainerCoordinatorDidCancel(_ coordinator: ProgressiveContainerCoordinator) {
        (navigationController ?? self).dismiss(animated: true)
        progressiveContainerCoordinator = nil
    }
}
