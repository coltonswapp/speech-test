//
//  ImmersionLessonPreviewViewController.swift
//  shizen
//
//  The lesson player as the immersion flow's Method 1 screen shows it: the scene's image over
//  its transcript (English under each line), with the play bar. No overflow menu, metadata
//  line, inline questions, or swipe-to-breakdown, and nothing is recorded (no completion,
//  stars, or grammar encounters).
//

import UIKit

final class ImmersionLessonPreviewViewController: DialogueExperimentViewController {

    /// `.nestedPagingHost` for a vertical pager (the swipe-up onboarding): the transcript runs
    /// edge to edge under the host's top inset, and the host carries the transport bar.
    init(scene: ImmersionContent.PreviewScene, presentationContext: DialoguePresentationContext = .standalone) {
        let scenario = scene.scenario
        super.init(
            pointTitle: scene.lessonTitle,
            example: Self.withoutInlineQuestions(scenario.example),
            presentationContext: presentationContext,
            scenarioID: scenario.id
        )
        recordsCompletionOnPlaybackFinish = false
        // A bundled thumbnail shows at once; otherwise it downloads.
        if let assetName = scene.thumbnailAssetName {
            sceneImageName = assetName
        } else {
            sceneImageURL = scene.thumbnailURL
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // The onboarding page (and its grid) shows through.
        view.backgroundColor = .clear
    }

    override func dialogueShowsOverflowButton() -> Bool { false }

    override func dialogueShowsMetadataHeader() -> Bool { false }

    /// No swipe-to-breakdown on a line: tapping words is the one thing to try here.
    override func dialogueShouldInstallBubbleSwipe(isRevealMode: Bool, isListeningLineMeterRow: Bool) -> Bool {
        false
    }

    /// English shows under every line from the start (no swipe to reveal it).
    override func dialogueHidesEnglishUntilSwipe() -> Bool { false }

    /// Smaller than the lesson's, so more of the transcript fits on the page.
    override func dialogueSceneImageWidthFraction() -> CGFloat { 0.66 }

    /// The time shows in a pager too (the lesson pager hides it).
    override func dialogueShowsElapsedTime() -> Bool { true }

    /// "0:42", like the clips player (the lesson shows hundredths).
    override func dialogueElapsedText(_ time: TimeInterval) -> String {
        let total = Int(max(0, time))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// A preview plays straight through: inline questions are for the real lesson.
    private static func withoutInlineQuestions(_ example: GrammarExample) -> GrammarExample {
        guard let scenario = example.scenario,
              scenario.lines.contains(where: \.isInlineQuestion) else { return example }
        return GrammarExample(
            japanese: example.japanese,
            romaji: example.romaji,
            english: example.english,
            targetSubstring: example.targetSubstring,
            audioKey: example.audioKey,
            publishedAudioUrl: example.publishedAudioUrl,
            publishedVariantId: example.publishedVariantId,
            publishedContentHash: example.publishedContentHash,
            publishedAt: example.publishedAt,
            scenario: GrammarScenario(
                setting: scenario.setting,
                lines: scenario.lines.filter { !$0.isInlineQuestion }
            ),
            sourceScenarioId: example.sourceScenarioId,
            tokenSync: example.tokenSync,
            ambience: example.ambience
        )
    }
}
