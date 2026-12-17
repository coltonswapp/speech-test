import UIKit

/// One-time feature explainers shown through `TipManager.showTipOnce`.
enum FeatureTips {

    static let listen = TipModel(
        id: "feature.lesson.listen",
        title: "Listen all the way through",
        message: "Tap Play and hear the whole scene to unlock the quiz.",
        systemImageName: "headphones"
    )

    static let pageDown = TipModel(
        id: "feature.lesson.pageDown",
        title: "There's more below",
        message: "Tap the arrow or scroll down for the next part of the lesson.",
        systemImageName: "chevron.down.circle"
    )

    static let swipeToInspect = TipModel(
        id: "feature.lesson.swipeToInspect",
        title: "Swipe right to inspect",
        message: "Swipe a line to the right to break it down word by word.",
        systemImageName: "hand.draw"
    )

    static let holdToMultiSelect = TipModel(
        id: "feature.scrub.holdToMultiSelect",
        title: "Hold and drag to select a phrase",
        message: "Press and hold a word, then drag across the sentence to look up the whole phrase.",
        systemImageName: "hand.tap"
    )

    /// Screen-visit key for sentence scrub, counted once per open.
    static let sentenceScrubScreen = "SentenceScrub"

    /// Opens of sentence scrub before the multi-select tip can show (on the 3rd open).
    private static let multiSelectMinimumVisits = 3

    // MARK: Gesture coach

    /// The coach opens on its own once, after the first full listen of a lesson. Closing it
    /// early still counts. Kept with the tips so "Reset tips" brings it back too.
    private static let gestureCoachID = "feature.lesson.gestureCoach"

    static var shouldAutoOpenGestureCoach: Bool {
        !TipManager.shared.hasSeen(id: gestureCoachID)
    }

    static func markGestureCoachSeen() {
        TipManager.shared.markSeen(id: gestureCoachID)
    }

    /// The learner did this gesture in the coach, so its reminder tip isn't needed.
    /// Steps they skipped keep their tip as a later reminder.
    static func markLearned(_ tip: TipModel) {
        TipManager.shared.markSeen(id: tip.id)
    }

    /// Registers display rules once. Call before checking or showing a tip.
    static func registerRules() { _ = rulesRegistered }

    private static let rulesRegistered: Void = {
        TipManager.shared.addRule(
            VisitCountRule(screenName: sentenceScrubScreen, minimumVisits: multiSelectMinimumVisits),
            for: holdToMultiSelect.id
        )
    }()

    /// Never inside an onboarding flow, including its example scene and anything it
    /// pushes or presents. Onboarding is always presented over Main, so walking up the
    /// parent / presenting chain finds it.
    static func isEligible(in viewController: UIViewController) -> Bool {
        !isInsideOnboarding(viewController)
    }

    private static func isInsideOnboarding(_ viewController: UIViewController) -> Bool {
        var visited = Set<ObjectIdentifier>()
        var queue: [UIViewController] = [viewController]
        while let vc = queue.popLast() {
            guard visited.insert(ObjectIdentifier(vc)).inserted else { continue }
            if isOnboardingController(vc) { return true }
            if let parent = vc.parent { queue.append(parent) }
            if let presenting = vc.presentingViewController { queue.append(presenting) }
            if let nav = vc as? UINavigationController { queue.append(contentsOf: nav.viewControllers) }
        }
        return false
    }

    private static func isOnboardingController(_ vc: UIViewController) -> Bool {
        vc is OnboardingViewController
            || vc is OnboardingNavigationController
            || vc is OnboardingContainerViewController
            || vc is ImmersionOnboardingHostController
            || vc is ImmersionLessonPreviewViewController
    }

    /// Debug: clears every seen tip so they all show again.
    static func resetAll() {
        TipManager.shared.dismissAllActiveTips()
        TipManager.shared.resetAllTips()
    }
}
