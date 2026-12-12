//
//  ImmersionOnboardingFlow.swift
//  shizen
//
//  Immersion-first onboarding (playground only for now). The pitch is "hear a lot of
//  real Japanese you can understand", and Shizen does it with two methods, both for everyone:
//  hand-crafted story lessons and curated real clips. Listen-first v2's teaching beats
//  (gap slider, unsquash, practice) aren't in this flow; they stay in `ListenFirstOnboardingFlow`.
//
//    Start:       hello (name, level) → why immersion (comprehensible input)
//    Two methods: story lessons (2 random scenes in the lesson player) → real clips (3 hand-picked
//                 clips in the clip player), each swiped sideways
//    Commitment:  daily minutes + plan (the one faux "building your plan" checklist) → promise the minutes
//    Hard sell:   team note → paywall → welcome → done
//
//  Nothing is persisted; every visit starts at screen 1.
//

import UIKit

enum ImmersionOnboardingFlow {
    static func makeSteps(session: ImmersionSession = ImmersionSession()) -> [OnboardingViewController] {
        let paywall = ListenFirstPaywallStepViewController()
        paywall.continuesToNextStep = true
        // Step ids are the analytics `step_name`s; keep them stable once shipped.
        let steps: [OnboardingViewController] = [
            ImmersionIntroStepViewController(session: session).withStepId("intro"),
            ImmersionWhyStepViewController(session: session).withStepId("why"),
            ImmersionLessonsStepViewController(session: session).withStepId("lessons"),
            ImmersionClipsStepViewController(session: session).withStepId("clips"),
            ImmersionPlanStepViewController(session: session).withStepId("plan"),
            ImmersionCommitStepViewController(session: session).withStepId("commit"),
            NaturalTeamNoteHanaStepViewController(session: session).withStepId(NaturalOnboardingFlow.teamNoteStepId),
            paywall.withStepId("paywall"),
            ImmersionWelcomeStepViewController(session: session).withStepId("welcome"),
        ]
        steps.forEach { $0.showsGridUnderlay = true }
        return steps
    }
}

/// Full-screen modal that owns the coordinator and the floating Hana.
final class ImmersionOnboardingHostController: UINavigationController, AuthenticationDelegate {

    private let session = ImmersionSession()
    private let coordinator = OnboardingCoordinator(flow: .immersion)

    /// `preview`: the playground; writes nothing and isn't the gate.
    convenience init(preview: Bool = true) {
        self.init(preview: preview) { ImmersionOnboardingFlow.makeSteps(session: $0) }
    }

    convenience init(previewSteps: @MainActor (ImmersionSession) -> [OnboardingViewController]) {
        self.init(preview: true, makeSteps: previewSteps)
    }

    private init(preview: Bool, makeSteps: @MainActor (ImmersionSession) -> [OnboardingViewController]) {
        super.init(nibName: nil, bundle: nil)
        if preview {
            coordinator.enablePreviewMode()
        }
        coordinator.authenticationDelegate = self
        coordinator.injectedSteps = makeSteps(session)
        setViewControllers([coordinator.start()], animated: false)
        setNavigationBarHidden(true, animated: false)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        session.hanaStage?.install(in: view)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        session.hanaStage?.bringToFront()
    }

    func signUpComplete() {
        dismiss(animated: true)
    }
}

/// Settings → Playground → Immersion · Real clips: the Method 2 screen on its own, without
/// the rest of the flow. The level menu reloads it with that level's clips; Next and ✕ close.
final class ImmersionClipsPlaygroundController: UINavigationController {

    private static let levels: [(title: String, level: TutorLevel)] = [
        ("N5 · Brand new", .brandNew),
        ("N4 · Some kanji", .someKanji),
        ("N3 · Conversational", .conversational),
    ]

    private var session = ImmersionSession()

    init() {
        super.init(nibName: nil, bundle: nil)
        setNavigationBarHidden(true, animated: false)
        modalPresentationStyle = .fullScreen
        showStep(level: .brandNew)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        session.hanaStage?.install(in: view)
    }

    private func showStep(level: TutorLevel) {
        session.level = level
        let step = ImmersionClipsStepViewController(session: session)
        step.showsGridUnderlay = true
        step.continueHandler = { [weak self] in self?.dismiss(animated: true) }
        setViewControllers([step], animated: false)
        step.loadViewIfNeeded()

        let closeButton = OnboardingChrome.makeCircularIconButton(symbolName: "xmark")
        closeButton.accessibilityLabel = "Close"
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)

        let levelButton = UIButton(configuration: .gray())
        levelButton.configuration?.cornerStyle = .capsule
        levelButton.configuration?.title = Self.levels.first { $0.level == level }?.title ?? "Level"
        levelButton.showsMenuAsPrimaryAction = true
        levelButton.menu = UIMenu(children: Self.levels.map { option in
            UIAction(title: option.title, state: option.level == level ? .on : .off) { [weak self] _ in
                self?.showStep(level: option.level)
            }
        })
        levelButton.translatesAutoresizingMaskIntoConstraints = false

        step.view.addSubview(closeButton)
        step.view.addSubview(levelButton)
        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: step.view.safeAreaLayoutGuide.topAnchor, constant: 8),
            closeButton.leadingAnchor.constraint(equalTo: step.view.leadingAnchor, constant: 20),
            levelButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            levelButton.trailingAnchor.constraint(equalTo: step.view.trailingAnchor, constant: -20),
        ])
    }
}

/// Name, level, and daily minutes (from the tutor session), plus what those minutes hold.
final class ImmersionSession: NaturalOnboardingSession {

    override var showsMascot: Bool { true }

    private let stage = OnboardingHanaStage()
    override var hanaStage: OnboardingHanaStage? { stage }

    /// Set only by the motivation-led playground variant.
    var listeningGoal: ImmersionGoal?

    /// The clips screen's clips and first player, loaded while the lessons screen is up.
    let clipPreloader = ImmersionClipPreloader()

    /// 5 = N5 … 1 = N1, for the clip API.
    var jlptLevel: Int {
        switch level {
        case .brandNew, .kana: return 5
        case .someKanji: return 4
        case .conversational: return 3
        }
    }

    /// The real first lesson for this level, as on listen-first v2's path card.
    var firstLesson: (title: String, scenes: [String]) {
        switch level {
        case .brandNew, .kana: return ListenFirstContent.firstLesson(for: .beginner)
        case .someKanji, .conversational: return ListenFirstContent.firstLesson(for: .kaitoAndMika)
        }
    }

    var dailyMix: ImmersionContent.DailyMix { ImmersionContent.DailyMix(minutes: minutesPerDay) }
}

// MARK: - Content

enum ImmersionContent {

    /// What a day's minutes hold: a scene is about three minutes, a clip about one.
    struct DailyMix {
        let minutes: Int
        let scenes: Int
        let clips: Int

        init(minutes: Int) {
            self.minutes = minutes
            switch minutes {
            case ..<10:
                scenes = 1
                clips = 2
            case 10:
                scenes = 2
                clips = 3
            default:
                scenes = max(1, minutes / 5)
                clips = max(1, minutes * 3 / 10)
            }
        }

        /// "2 scenes + 3 clips"
        var summary: String {
            "\(scenes) \(scenes == 1 ? "scene" : "scenes") + \(clips) \(clips == 1 ? "clip" : "clips")"
        }
    }

    /// The daily-minutes picks on the plan step.
    static let minuteOptions = [5, 10, 20]

    /// A clip for the clips screen, with its transcript already fetched.
    struct TasteClip {
        let summary: ClipSummary
        let payload: ClipPayload
    }

    /// Hand-picked clips for the clips screen, by the learner's JLPT level (5 = N5 … 1 = N1),
    /// in the order they're shown. Picked for a first impression, so a pinned clip shows
    /// whatever its own rating or feed status. Curate in Studio, then pin here.
    static let pinnedTasteClipIDs: [Int: [String]] = [
        5: ["short-qmdpnl--h6g", "short-hbmrd0bnrwm", "short-ioiz9ndpbzu"],
        4: ["short-l1jhsntdy8a", "short-u7q-4wbl-m4", "short-gvh7cqrjkrw"],
        3: ["short-qceplhbrqla", "short-qxxvzutbhrk", "short-wmdw-rrthhw"],
    ]

    /// Most clips the clips screen shows.
    static let tasteClipLimit = 3

    /// The clips screen's clips: the level's pinned clips, in order. Pinned clips that fail
    /// to load or are retired are left out (the rest still show). A level with no pins gets
    /// the newest feed clips rated at it (Shorts when there are any). Empty when the server
    /// can't be reached.
    static func tasteClips(level: Int) async -> [TasteClip] {
        let pinnedIDs = pinnedTasteClipIDs[level] ?? []
        if !pinnedIDs.isEmpty {
            return await fetchTasteClips(ids: Array(pinnedIDs.prefix(tasteClipLimit)))
        }
        var clips = (try? await ContentCMSClient.fetchClipList(jlptLevel: level, feedOnly: true)) ?? []
        // Servers that predate `jlpt` ignore it.
        clips = clips.filter { $0.jlptLevel == level && $0.isInFeed }
        if clips.contains(where: \.isPortrait) {
            clips = clips.filter(\.isPortrait)
        }
        return await fetchTasteClips(ids: clips.prefix(tasteClipLimit).map(\.clipID))
    }

    /// Transcripts for `ids`, fetched together, kept in order.
    private static func fetchTasteClips(ids: [String]) async -> [TasteClip] {
        let payloads = await withTaskGroup(of: (Int, ClipPayload?).self) { group in
            for (index, id) in ids.enumerated() {
                group.addTask { (index, try? await ContentCMSClient.fetchClip(id: id)) }
            }
            var results: [Int: ClipPayload] = [:]
            for await (index, payload) in group {
                if let payload { results[index] = payload }
            }
            return results
        }
        return ids.indices.compactMap { index in
            guard let payload = payloads[index], !payload.isDeprecated, !payload.sentences.isEmpty else { return nil }
            return TasteClip(summary: ClipSummary(payload: payload), payload: payload)
        }
    }
}

// MARK: - Clip preloading

/// Gets the clips screen ready before it's shown: the level's clips with their transcripts,
/// then the first clip's player, whose YouTube embed starts loading as soon as its view
/// loads. The lessons screen starts it; the clips screen takes the clips and players from here.
final class ImmersionClipPreloader {

    private var level: Int?
    private var task: Task<[ImmersionContent.TasteClip], Never>?
    /// Players made so far, by clip id. Kept so a player made early is the one shown.
    private var players: [String: ClipPlayerViewController] = [:]

    /// Starts loading `level`'s clips (once per level) and the first clip's player.
    func start(level: Int) {
        guard self.level != level || task == nil else { return }
        self.level = level
        task?.cancel()
        players = [:]
        task = Task { [weak self] in
            let clips = await ImmersionContent.tasteClips(level: level)
            if !Task.isCancelled, let first = clips.first {
                _ = self?.player(for: first)
            }
            return clips
        }
    }

    /// `level`'s clips, from the load already under way or a new one.
    func clips(level: Int) async -> [ImmersionContent.TasteClip] {
        start(level: level)
        return await task?.value ?? []
    }

    /// The onboarding player for `clip`: the one made earlier, or a new one. Its view is
    /// loaded either way, so the embed is already loading when the clips screen adds it.
    func player(for clip: ImmersionContent.TasteClip) -> ClipPlayerViewController {
        if let player = players[clip.summary.clipID] { return player }
        let player = ClipPlayerViewController(clipID: clip.summary.clipID, preview: clip.summary)
        player.isOnboardingStage = true
        player.preloadedPayload = clip.payload
        player.analyticsSource = ClipAnalytics.onboarding
        player.allowsExploring = false
        player.presentsBreakdownAsSheet = true
        player.loadViewIfNeeded()
        players[clip.summary.clipID] = player
        return player
    }
}

// MARK: - Lesson preview scenes

extension ImmersionContent {

    /// A real lesson scene for the lessons screen's preview.
    struct PreviewScene {
        let lessonTitle: String
        let scenario: DialogueScenarioCollection.Scenario
        /// The scene's own thumbnail, else its lesson's.
        let thumbnailURL: URL?
    }

    /// Scenes the lessons screen shows.
    static let previewSceneCount = 2

    /// `previewSceneCount` scenes picked at random from the lessons in the level's units
    /// (5 = N5 … 1 = N1), from different lessons when there's more than one, and only scenes
    /// with published audio. A level with no lessons yet borrows the nearest easier level's.
    /// Empty when the server can't be reached.
    static func previewScenes(level: Int) async -> [PreviewScene] {
        guard let index = await lessonIndex() else { return [] }
        let unitLevels = Dictionary(index.units.map { ($0.id, $0.jlptLevel) }, uniquingKeysWith: { first, _ in first })
        var lessons: [CMSDialogueLessonSummary] = []
        for candidateLevel in min(max(level, 1), 5) ... 5 where lessons.isEmpty {
            lessons = index.lessons.filter { lesson in
                lesson.scenarioCount > 0 && lesson.unitId.flatMap { unitLevels[$0] } == candidateLevel
            }
        }
        // One scene per lesson, unless there's only one lesson to pick from.
        let scenesPerLesson = lessons.count == 1 ? previewSceneCount : 1
        var scenes: [PreviewScene] = []
        for lesson in lessons.shuffled() where scenes.count < previewSceneCount {
            guard let collection = await collection(id: lesson.id) else { continue }
            let playable = collection.scenarios.filter { $0.example.publishedAudioUrl != nil }
            scenes += playable.shuffled().prefix(scenesPerLesson).map { scenario in
                PreviewScene(
                    lessonTitle: collection.title,
                    scenario: scenario,
                    thumbnailURL: collection.thumbnailURL(for: scenario)
                )
            }
        }
        return Array(scenes.prefix(previewSceneCount))
    }

    private static func lessonIndex() async -> CMSDialogueLessonIndex? {
        await withCheckedContinuation { continuation in
            ContentCMSClient.fetchDialogueLessonIndex { result in
                continuation.resume(returning: try? result.get())
            }
        }
    }

    private static func collection(id: String) async -> DialogueScenarioCollection? {
        await withCheckedContinuation { continuation in
            DialogueScenarioCollectionCatalog.fetchCollection(id: id) { collection in
                continuation.resume(returning: collection)
            }
        }
    }
}
