//
//  ImmersionOnboardingFlow.swift
//  shizen
//
//  Immersion-first onboarding. The pitch is "hear a lot of real Japanese you can understand",
//  and Shizen does it with two methods, both for everyone: hand-crafted story lessons and
//  curated real clips. The step list below is the original playground variant; the production
//  gate runs the swipe-up variant (`ImmersionVerticalOnboarding`) in the same host.
//
//    Start:       hello (name, level) → why immersion (comprehensible input)
//    Two methods: story lessons (2 random scenes in the lesson player) → real clips (3 hand-picked
//                 clips in the clip player), each swiped sideways
//    Commitment:  daily minutes + plan (the one faux "building your plan" checklist) → promise the minutes
//                 → daily reminder time (soft ask before the notification prompt)
//    Hard sell:   team note → paywall → welcome → done
//
//  Nothing is persisted; every visit starts at screen 1.
//

import UIKit

enum ImmersionOnboardingFlow {
    static func makeSteps(session: ImmersionSession = ImmersionSession()) -> [OnboardingViewController] {
        let paywall = ImmersionPaywallStepViewController()
        paywall.continuesToNextStep = true
        // Step ids are the analytics `step_name`s; keep them stable once shipped.
        let steps: [OnboardingViewController] = [
            ImmersionIntroStepViewController(session: session).withStepId("intro"),
            ImmersionWhyStepViewController(session: session).withStepId("why"),
            ImmersionLessonsStepViewController(session: session).withStepId("lessons"),
            ImmersionClipsStepViewController(session: session).withStepId("clips"),
            ImmersionPlanStepViewController(session: session).withStepId("plan"),
            ImmersionCommitStepViewController(session: session).withStepId("commit"),
            ImmersionReminderStepViewController(session: session).withStepId("reminder"),
            NaturalTeamNoteHanaStepViewController(session: session).withStepId(NaturalOnboardingFlow.teamNoteStepId),
            paywall.withStepId("paywall"),
            ImmersionWelcomeStepViewController(session: session).withStepId("welcome"),
        ]
        steps.forEach { $0.showsGridUnderlay = true }
        return steps
    }
}

/// Full-screen modal that owns the coordinator and the floating Hana. As the production gate
/// (`MainViewController`) it runs the swipe-up flow; the playground also opens the older
/// immersion flows in it.
final class ImmersionOnboardingHostController: UINavigationController, AuthenticationDelegate {

    enum Mode {
        /// Playground: writes nothing and isn't the gate.
        case preview
        /// The production gate, from the intro.
        case fullFlow
        /// The production gate once this uid's lesson steps are done: just the paywall.
        case paywallOnly
    }

    private let session = ImmersionSession()
    private let coordinator = OnboardingCoordinator(flow: .immersion)
    private let mode: Mode

    /// The production gate: the swipe-up flow (`ImmersionVerticalOnboarding`), or its paywall alone.
    convenience init(gate mode: Mode) {
        self.init(mode: mode) { session in
            mode == .paywallOnly
                ? [ImmersionVerticalOnboarding.makePaywallStep(session: session, continuesToWelcome: false)]
                : ImmersionVerticalOnboarding.makeSteps(session: session)
        }
    }

    /// Playground: the original immersion flow.
    convenience init() {
        self.init(mode: .preview) { ImmersionOnboardingFlow.makeSteps(session: $0) }
    }

    /// Playground: any immersion variant.
    convenience init(previewSteps: @MainActor (ImmersionSession) -> [OnboardingViewController]) {
        self.init(mode: .preview, makeSteps: previewSteps)
    }

    private init(mode: Mode, makeSteps: @MainActor (ImmersionSession) -> [OnboardingViewController]) {
        self.mode = mode
        super.init(nibName: nil, bundle: nil)
        if mode == .preview {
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
        if mode != .preview {
            NotificationCenter.default.addObserver(self, selector: #selector(checkReturningCustomer),
                name: ProMembership.didChangeNotification, object: nil)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        checkReturningCustomer()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        session.hanaStage?.bringToFront()
    }

    /// Access can arrive from outside the flow while the gate is up (a returning subscriber's
    /// login or restore): let them straight in. Access from this flow's own paywall is left to
    /// it, so the welcome after it still shows and setup finishes. A lapsed plan on the paywall
    /// also gets in, to the gated app.
    @objc private func checkReturningCustomer() {
        guard mode != .preview, viewIfLoaded?.window != nil, !isBeingPresented,
              !isBeingDismissed, ProMembership.canEnterApp else { return }
        if !coordinator.hasReachedPaywall || (coordinator.isOnPaywall && ProMembership.state == .expired) {
            dismiss(animated: false)
        }
    }

    func signUpComplete() {
        dismiss(animated: true)
    }
}

/// Name, level, and daily minutes (from the tutor session), plus what those minutes hold.
final class ImmersionSession: NaturalOnboardingSession {

    override var showsMascot: Bool { true }

    private let stage = OnboardingHanaStage()
    override var hanaStage: OnboardingHanaStage? { stage }

    /// Set only by the motivation-led playground variant.
    var listeningGoal: ImmersionGoal?

    /// Set only by the ImmersionV2 playground: its lessons/clips/plan screens use the bundled train-station story instead of the level's content.
    var usesStoryDemo = false

    /// The clips screen's clips and first player, loaded while the lessons screen is up.
    let clipPreloader = ImmersionClipPreloader()

    /// The story scene the lesson demo played, for the plan's "already started" stop.
    var heardScene: ImmersionContent.PreviewScene?

    /// The plan's real lessons, once loaded (`startLoadingPathLessons`); nil until then or offline.
    private(set) var pathLessons: ImmersionContent.PathLessons?
    private var pathLessonsLevel: Int?
    private var pathLessonsTask: Task<Void, Never>?

    /// Starts loading the plan's lessons for the current level (once per level; again after a
    /// failed load). The lessons screen starts it so it's ready by the plan.
    func startLoadingPathLessons() {
        let level = jlptLevel
        guard pathLessonsLevel != level else { return }
        pathLessonsLevel = level
        pathLessons = nil
        pathLessonsTask?.cancel()
        pathLessonsTask = Task { [weak self] in
            let lessons = await ImmersionContent.pathLessons(level: level)
            guard !Task.isCancelled, let self else { return }
            pathLessons = lessons
            if lessons == nil { pathLessonsLevel = nil }
        }
    }

    /// 5 = N5 … 1 = N1, for the clip API.
    var jlptLevel: Int {
        switch level {
        case .brandNew, .kana: return 5
        case .someKanji: return 4
        case .conversational: return 3
        }
    }

    /// The real first lesson for this level (the beginner track, or Kaito & Mika).
    var firstLesson: (title: String, scenes: [String]) {
        switch level {
        case .brandNew, .kana:
            // Unit A, Lesson 1. PLACEHOLDER scene titles until the real ones are written.
            return ("🏡 Emi arrives", ["At the door", "Saying hello", "Settling in"])
        case .someKanji, .conversational:
            return ("🍵 First Hello", ["Shizuoka tea", "Nine o'clock", "Which mailbox"])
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
        // The swipe-up demo plays the first; the rest stand in if it fails to load.
        5: ["short-vws3dplpexo", "short-qmdpnl--h6g", "short-hbmrd0bnrwm"],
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
        /// A thumbnail in the asset catalog, used instead of `thumbnailURL` (the bundled scene).
        var thumbnailAssetName: String? = nil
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

    /// The swipe-up onboarding's story scene, for every level, by scenario id (`"collection/scene"`).
    /// Studio: Content → Dialogues → onboarding-sample → caught-in-the-rain.
    static let pinnedPreviewSceneID: String? = "onboarding-sample/caught-in-the-rain"

    /// The pinned scene ships with the app so the demo opens instantly, offline too:
    /// `Resources/Dialogue/onboarding-sample.json` (the CMS export, `tokenSync` included),
    /// its published audio at `Resources/Dialogue/Audio/onboarding-sample/caught-in-the-rain.m4a`,
    /// and this thumbnail in `lesson-thumbnails`. Re-export all three if the scene is edited
    /// in Studio; the bundled copy wins over the CMS.
    static let pinnedPreviewSceneThumbnail = "onboarding-caught-in-the-rain"

    /// The single scene the swipe-up onboarding plays: the bundled pinned scene, else the pinned
    /// scene from the CMS, else (unpinned, or the pin isn't published with audio) the first
    /// scene with published audio in the level's lessons, in curriculum order. A level with no
    /// lessons yet borrows the nearest easier level's. Nil when none of that can be had.
    static func previewScene(level: Int) async -> PreviewScene? {
        if let bundled = bundledPinnedPreviewScene() {
            return bundled
        }
        if let pinned = pinnedPreviewSceneID,
           let collectionID = pinned.split(separator: "/").first.map(String.init),
           let collection = await collection(id: collectionID),
           let scenario = collection.scenarios.first(where: { $0.id == pinned && $0.example.publishedAudioUrl != nil }) {
            return PreviewScene(
                lessonTitle: collection.title,
                scenario: scenario,
                thumbnailURL: collection.thumbnailURL(for: scenario)
            )
        }
        guard let index = await lessonIndex() else { return nil }
        let unitLevels = Dictionary(index.units.map { ($0.id, $0.jlptLevel) }, uniquingKeysWith: { first, _ in first })
        for candidateLevel in min(max(level, 1), 5) ... 5 {
            let lessons = index.lessons.filter { lesson in
                lesson.scenarioCount > 0 && lesson.unitId.flatMap { unitLevels[$0] } == candidateLevel
            }
            for lesson in lessons {
                guard let collection = await collection(id: lesson.id),
                      let scenario = collection.scenarios.first(where: { $0.example.publishedAudioUrl != nil })
                else { continue }
                return PreviewScene(
                    lessonTitle: collection.title,
                    scenario: scenario,
                    thumbnailURL: collection.thumbnailURL(for: scenario)
                )
            }
        }
        return nil
    }

    /// The pinned scene from the app bundle, with its audio and thumbnail. Nil when it isn't
    /// bundled (or its audio is missing).
    private static func bundledPinnedPreviewScene() -> PreviewScene? {
        guard let pinned = pinnedPreviewSceneID,
              let collectionID = pinned.split(separator: "/").first.map(String.init),
              let collection = DialogueScenarioCollectionCatalog.bundledCollection(id: collectionID),
              let scenario = collection.scenarios.first(where: { $0.id == pinned }),
              let audioKey = scenario.example.audioKey,
              GrammarAudioCatalog.bundledURL(for: audioKey) != nil
        else { return nil }
        return PreviewScene(
            lessonTitle: collection.title,
            scenario: scenario,
            thumbnailURL: collection.thumbnailURL(for: scenario),
            thumbnailAssetName: UIImage(named: pinnedPreviewSceneThumbnail) != nil ? pinnedPreviewSceneThumbnail : nil
        )
    }

    /// The plan's real lessons: the first unit with lessons at the level, its first few lessons
    /// in order, and how many lessons the level has in all.
    struct PathLessons {
        struct Lesson {
            let title: String
            let thumbnailURL: URL?
        }
        let unitTitle: String
        let firstLessons: [Lesson]
        let levelLessonCount: Int
    }

    /// Lessons shown on the plan's stories stop.
    static let pathLessonPreviewCount = 3

    /// `PathLessons` for `level` (5 = N5 … 1 = N1). A level with no lessons yet borrows the
    /// nearest easier level's. Nil when the server can't be reached.
    static func pathLessons(level: Int) async -> PathLessons? {
        guard let index = await lessonIndex() else { return nil }
        for candidateLevel in min(max(level, 1), 5) ... 5 {
            let units = index.units
                .filter { $0.jlptLevel == candidateLevel }
                .sorted { $0.orderIndex < $1.orderIndex }
            let unitIDs = Set(units.map(\.id))
            let levelLessons = index.lessons.filter { lesson in
                lesson.scenarioCount > 0 && lesson.unitId.map { unitIDs.contains($0) } == true
            }
            for unit in units {
                let lessons = levelLessons
                    .filter { $0.unitId == unit.id }
                    .sorted { $0.orderIndex < $1.orderIndex }
                guard !lessons.isEmpty else { continue }
                return PathLessons(
                    unitTitle: unit.title,
                    firstLessons: lessons.prefix(pathLessonPreviewCount).map { lesson in
                        PathLessons.Lesson(
                            title: lesson.title,
                            thumbnailURL: (lesson.thumbnailSmallUrl ?? lesson.thumbnailUrl).flatMap(URL.init(string:))
                        )
                    },
                    levelLessonCount: levelLessons.count
                )
            }
        }
        return nil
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
