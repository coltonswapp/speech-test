//
//  ClipPlayerViewController.swift
//  shizen
//
//  Experiment: a YouTube clip with a word-synced transcript (payload from
//  Studio → Experiments → Clip transcripts). The highlighted word follows the
//  player. Tapping a word pauses and shows its definition callout; tapping it
//  opens the dictionary sheet. Each line's chevron opens the sentence
//  breakdown. A vertical pager (same nested scroll handoff and seam chevron as
//  the dialogue lesson screen) holds two pages: player + transport + transcript,
//  then the clip's highlights when it has any. Paging away pauses the video.
//

import CSFeedbackKitUI
import InteractionKit
import NNKit
import QuartzCore
import StringTools
import UIKit

final class ClipPlayerViewController: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {

    private struct TokenRef: Equatable {
        let sentence: Int
        let token: Int
    }

    private struct TimedToken {
        let ref: TokenRef
        let start: TimeInterval
        let end: TimeInterval
    }

    private struct Row {
        let sentence: ClipPayload.Sentence
        let container: UIView
        let textView: LyricsInsetUnderlineTextView
        /// Pulls the text view left by its own leading inset so the glyphs line up
        /// with the timestamp and English. Updated after each `configure`.
        let textLeading: NSLayoutConstraint
        /// Studio translation under the line; nil when the clip has none for it.
        let englishLabel: UILabel?
        /// Token ranges in `sentence.textJP` (nil when a surface is not found in order).
        let tokenRanges: [NSRange?]
        let japaneseTokens: [JapaneseToken]?
        /// Font-independent text work, computed once so a size change doesn't redo it.
        let textCache: RowTextCache
        /// Transcript scale this row's text was last configured at.
        var builtScale: CGFloat
    }

    /// Tokens, dictionary lookup surfaces, and furigana for one line (none depend on font size).
    private final class RowTextCache {
        let tokens: [ScrubToken]
        let lookupSurfaces: [String]
        private let sentence: String
        private let readings: [(range: NSRange?, reading: String?)]
        private lazy var resolvedRuby = JapaneseTokenizer.clipFurigana(for: sentence, readings: readings)
        /// Glyph advances at `unitAdvancesPointSize`, measured once. A drag multiplies them.
        private var unitAdvances: [CGFloat] = []
        private var unitAdvancesPointSize: CGFloat = 0

        init(sentence: String, japaneseTokens: [JapaneseToken]?, readings: [(NSRange?, String?)]) {
            self.sentence = sentence
            self.readings = readings
            let resolved = japaneseTokens ?? JapaneseTokenizer().tokenize(sentence)
            tokens = resolved.map(\.asScrubToken)
            lookupSurfaces = JMDictStore.shared.effectiveLookupSurfaces(for: resolved)
        }

        func furigana(for text: String) -> [FuriganaAnnotation] {
            guard text == sentence else { return JapaneseTokenizer.furiganaAnnotations(for: text, inSentence: nil) }
            return resolvedRuby.annotations
        }

        func reading(for surface: String, at index: Int) -> String? {
            guard tokens.indices.contains(index), tokens[index].text == surface else { return nil }
            return resolvedRuby.kana[tokens[index].range]
        }

        /// Width of each wrapped line at `scale`, packing whole tokens into `contentWidth`.
        /// The 22pt advances are cached; this multiply-and-pack is what runs while the slider moves.
        func previewLineWidths(
            scale: CGFloat,
            contentWidth: CGFloat,
            tokenSpacing: CGFloat,
            unitPointSize: CGFloat
        ) -> [CGFloat] {
            let limit = max(1, contentWidth)
            let advances = unitTokenAdvances(pointSize: unitPointSize)
            guard !advances.isEmpty else {
                let font = UIFont.systemFont(ofSize: unitPointSize * scale, weight: .regular)
                let width = (sentence as NSString).size(withAttributes: [.font: font]).width
                return [min(limit, max(1, width))]
            }
            var lines: [CGFloat] = []
            var used: CGFloat = 0
            for index in advances.indices {
                let tokenWidth = advances[index] * scale
                let gap = gapBeforeToken(index, spacing: tokenSpacing)
                if used > 0, used + gap + tokenWidth > limit {
                    lines.append(min(used, limit))
                    used = tokenWidth
                } else {
                    used += (used > 0 ? gap : 0) + tokenWidth
                }
            }
            lines.append(min(max(used, 1), limit))
            return lines
        }

        private func unitTokenAdvances(pointSize: CGFloat) -> [CGFloat] {
            if unitAdvancesPointSize == pointSize { return unitAdvances }
            let font = UIFont.systemFont(ofSize: pointSize, weight: .regular)
            unitAdvances = tokens.map { ($0.text as NSString).size(withAttributes: [.font: font]).width }
            unitAdvancesPointSize = pointSize
            return unitAdvances
        }

        /// Tracking inserted before this token: only between tokens that touch and do not share a lookup.
        private func gapBeforeToken(_ index: Int, spacing: CGFloat) -> CGFloat {
            guard index > 0, spacing > 0 else { return 0 }
            guard tokens[index].range.lowerBound == tokens[index - 1].range.upperBound else { return 0 }
            guard lookupSurfaces.count == tokens.count else { return spacing }
            if lookupSurfaces[index] == lookupSurfaces[index - 1] { return 0 }
            return spacing
        }
    }

    /// Shorts player stops. Compact and medium are shares of the page height;
    /// full is as tall as fits above the transport bar (or as wide as the page allows).
    private enum PortraitDetent: String, CaseIterable {
        case compact
        case small
        case medium
        case full
    }
    private static let portraitCompactFraction: CGFloat = 0.3
    private static let portraitSmallFraction: CGFloat = 0.4
    private static let portraitMediumFraction: CGFloat = 0.5
    private static let portraitDetentKey = "clips.portraitPlayerDetent"
    /// How far ahead a release's velocity is projected when picking a detent.
    private static let detentProjectionSeconds: CGFloat = 0.2
    /// Past the smallest / largest detent, a drag moves the player this much per point.
    private static let detentRubberBand: CGFloat = 0.25
    /// Captions fade in over the last stretch of a drag toward the full detent.
    private static let captionFadeDistance: CGFloat = 80
    /// Share of the visible transcript height the spoken line can sit in before the view
    /// scrolls: a new line that ends below it turns the page, and so does a wrapping line's marker.
    private static let wrapFollowThreshold: CGFloat = 0.6
    /// Wrap-following holds off this long after any auto-scroll so animations don't fight.
    private static let wrapFollowSettleSeconds: CFTimeInterval = 0.4
    /// Captions keep a finished line up this long before clearing.
    private static let captionHoldSeconds: TimeInterval = 1.5
    private static let resizeHandleHeight: CGFloat = 22
    /// Side margin the Shorts player may shrink to at the full detent.
    private static let fullDetentSideInset: CGFloat = 8
    /// Clip facts sit in a row along the player's top edge: gap under the nav bar, gap above the player.
    private static let infoRowTopPadding: CGFloat = 4
    private static let infoRowBottomPadding: CGFloat = 8
    /// Landscape: gap between the player's bottom edge and the top of the transcript.
    private static let landscapeGapBelowPlayer: CGFloat = 4
    /// Windows at least this wide and wider than tall put the player beside the
    /// transcript (see `wantsSideBySideLayout`).
    private static let sideBySideMinWidth: CGFloat = 500
    /// Share of the page width for the player's column: Shorts are narrow, so the
    /// transcript gets more; a 16:9 player gets a bit less than half.
    private static let sideBySidePortraitColumnFraction: CGFloat = 0.45
    /// Side by side, a 16:9 player's column is resizable: the grabber in the gutter
    /// snaps between these shares of the page width (the first is the default).
    /// Wider stops drop out when the video would outgrow the column's height or
    /// squeeze the transcript under `sideBySideMinTranscriptWidth`.
    private static let sideBySideLandscapeColumnFractions: [CGFloat] = [0.44, 0.56, 0.68]
    private static let sideBySideMinTranscriptWidth: CGFloat = 320
    private static let sideBySideColumnKey = "clips.sideBySideLandscapeColumnFraction"
    private static let sideBySideColumnDidChange = Notification.Name("ClipPlayer.sideBySideColumnDidChange")
    /// The column grabber's band in the gutter, and how far its touch target reaches past it.
    private static let columnHandleWidth: CGFloat = 22
    /// Side by side: smallest gap between the player and the transport bar under it.
    private static let sideBySideGapAbovePlayerBar: CGFloat = 12
    /// Side by side: extra room between the player's column and the transcript, on top of
    /// the column's own side inset and the transcript's leading inset.
    private static let sideBySideColumnGap: CGFloat = 24
    /// iPad: the floating line-breakdown and word-detail sheets.
    private static let floatingSheetStyle = FloatingSheetStyle(
        corner: .bottomRight,
        width: 450,
        topMargin: 24,
        edgeMargin: 16
    )
    /// Lines fade out over this band as they scroll up to the player; the first
    /// line rests just under it. Tall enough that a line dissolves gradually
    /// rather than reading as sliced off under the grabber.
    private static let transcriptFadeHeight: CGFloat = 36
    /// Keep the last word lit this long after it ends (covers short pauses).
    private static let playerCornerRadius: CGFloat = 16
    private static let highlightHoldSeconds: TimeInterval = 0.6
    /// Start a replayed sentence slightly early so the first mora isn't clipped.
    private static let replayLeadInSeconds: TimeInterval = 0.15
    /// How far the back button jumps.
    private static let skipBackSeconds: TimeInterval = 5
    /// After the user scrolls, wait this long before auto-scrolling again.
    /// Extra room between tokens so neighbors are easier to tap.
    private static let tokenSpacing: CGFloat = 6
    /// Room between wrapped lines with furigana off, close to the ruby reserve.
    private static let plainLineSpacing: CGFloat = 10
    /// Same as the dialogue transport bar.
    private static let transportButtonSize: CGFloat = 50
    private static let transportGlyphPointSize: CGFloat = 22
    /// Dialogue transport bar: buttons 8 pt above the home indicator, 8 pt clear above.
    private static let transportBarVerticalPadding: CGFloat = 8
    private static let horizontalInset: CGFloat = 20
    private static let calloutGap: CGFloat = 6
    // Pager feel: same values as DialogueNestedPagingExperimentViewController.
    private static let pageCommitThreshold: CGFloat = 0.52
    private static let pageVelocityThreshold: CGFloat = 1.15
    private static let pageTransitionResistance: CGFloat = 0.52
    private static let seamChevronSize: CGFloat = 52
    private static let seamChevronPointSize: CGFloat = 22
    private static let playbackRates: [Double] = [0.6, 0.8, 1, 1.2, 1.4]
    /// Remembered across clips (and launches): every player starts at the last speed picked.
    private static let playbackRateKey = "clipPlayer.playbackRate"
    static var preferredPlaybackRate: Double {
        get {
            let stored = UserDefaults.standard.double(forKey: playbackRateKey)
            return playbackRates.contains { abs($0 - stored) < 0.01 } ? stored : 1
        }
        set { UserDefaults.standard.set(newValue, forKey: playbackRateKey) }
    }
    /// Remembered across clips. Off by default: our transport bar drives playback.
    private static let showsYouTubeControlsKey = "clipPlayer.showsYouTubeControls"

    /// Tapping a word for its quick definition pauses the video (default), or lets it play on.
    private static let wordTapPausesKey = "clipPlayer.wordTapPauses"
    private static var wordTapPauses: Bool {
        get { UserDefaults.standard.object(forKey: wordTapPausesKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: wordTapPausesKey) }
    }
    private static var showsYouTubeControls: Bool {
        get { UserDefaults.standard.bool(forKey: showsYouTubeControlsKey) }
        set { UserDefaults.standard.set(newValue, forKey: showsYouTubeControlsKey) }
    }

    /// Furigana and English lines: remembered across clips and launches, on by default.
    /// Changing either updates every open player (feed neighbors included).
    private static let showsFuriganaKey = "clipPlayer.showsFurigana"
    private static let showsEnglishKey = "clipPlayer.showsEnglish"
    private static var prefersFurigana: Bool {
        get { UserDefaults.standard.object(forKey: showsFuriganaKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: showsFuriganaKey) }
    }
    private static var prefersEnglish: Bool {
        get { UserDefaults.standard.object(forKey: showsEnglishKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: showsEnglishKey) }
    }
    private static let textDisplayDidChange = Notification.Name("ClipPlayer.textDisplayDidChange")

    /// Experiment (options menu): highlights open from a transport-bar button as a
    /// sheet instead of a second vertical page under the transcript.
    /// Experiment (options menu): blurred thumbnail glow behind the player
    /// (ClipAmbientBackdrop.swift). Settings are shared across players.
    private var ambientBackdrop: ClipAmbientBackdropView?
    /// Karaoke marker fill: yellow, or the thumbnail's hue when that experiment
    /// is on (ClipThumbnailAccent.swift).
    private var karaokeHighlightColor = ClipThumbnailAccent.fallback
    private var karaokeAccentTask: Task<Void, Never>?
    private static let highlightsInSheetKey = "clipPlayer.highlightsInSheet"
    private static var highlightsInSheet: Bool {
        get { UserDefaults.standard.bool(forKey: highlightsInSheetKey) }
        set { UserDefaults.standard.set(newValue, forKey: highlightsInSheetKey) }
    }

    /// Set by `ClipFeedViewController` before the view loads: this screen is one page of
    /// a vertical feed, so highlights always open as a sheet (the feed owns vertical paging).
    var isInFeed = false
    /// Set by the feed for the clip on screen. Nil on a neighbor page.
    var analyticsVisit: ClipVisitAnalytics?
    /// Where a standalone player was opened from. Feed pages use the visit's source.
    var analyticsSource = "unknown"
    /// Off when reached from Explore, a search, or a tag's list (see
    /// `ClipFeedViewController.allowsExploring`). Set before the view loads.
    var allowsExploring = true
    /// Clip Details links to a channel's and tags' lists even with `allowsExploring` off.
    var linksFromDetails = false
    /// Line breakdowns open as a half-height sheet instead of a push. For hosts whose
    /// navigation stack isn't the clip's own (e.g. the clip feed inside onboarding).
    var presentsBreakdownAsSheet = false
    /// Onboarding's real-clips step: just the video and the transcript, on the host's
    /// background. No clip facts, transport bar, highlights, line breakdowns, Shorts grabber,
    /// or side-by-side layout; a Short keeps one fixed size. A tap on the video plays and
    /// pauses. Set before the view loads.
    var isOnboardingStage = false
    /// A word in the transcript was tapped (onboarding moves its directions along).
    var onWordTapped: (() -> Void)?
    /// Played to the clip's end (each time, if it loops).
    var onClipFinished: (() -> Void)?
    /// Onboarding's Recenter pin: above the safe area, which the host may supply
    /// (`feedSafeAreaInsets`) rather than the view's own.
    private var onboardingRecenterBottom: NSLayoutConstraint?
    /// The clip's payload, when the host already fetched it: used instead of fetching again.
    /// Set before the view loads.
    var preloadedPayload: ClipPayload?
    /// A feed page sits at an arbitrary offset in the feed's scroll view, so its own safe
    /// area wobbles mid-swipe; the feed passes its (stable) insets instead.
    var feedSafeAreaInsets: UIEdgeInsets? {
        didSet {
            guard isViewLoaded, oldValue != feedSafeAreaInsets else { return }
            view.setNeedsLayout()
        }
    }
    private var safeInsets: UIEdgeInsets { feedSafeAreaInsets ?? view.safeAreaInsets }
    /// The transcript: the feed's scroll handoff drives this as the page's inner scroll view.
    var transcriptScrollView: UIScrollView { scrollView }
    var navigationMenuItem: UIBarButtonItem? { navigationItem.rightBarButtonItems?.first }

    /// Vertical drag anywhere outside the transcript (video, info row, transport bar):
    /// the feed moves its pager with the finger.
    var onFeedPan: ((UIPanGestureRecognizer) -> Void)?
    /// The embed reported playing (each time, including after buffering or a pause).
    var onPlaybackPlaying: (() -> Void)?
    /// Actually playing: not loading, buffering, or paused.
    var isPlaybackPlaying: Bool { playerView.state == .playing }
    private lazy var feedSwipePan = UIPanGestureRecognizer(target: self, action: #selector(feedPanned(_:)))

    /// Feed autoplay: starts now, or as soon as the embed is ready.
    func startPlayback() {
        // Gated: the clip's payload failed to load, so don't autoplay the video.
        guard !loadFailed else { return }
        applyPendingTranscriptScale()
        applyPreferredPlaybackRate()
        playerView.play()
        // Already playing (a resume that doesn't post a new state): count it once.
        if playerView.state == .playing { noteClipPlaying() }
    }

    @objc private func feedPanned(_ pan: UIPanGestureRecognizer) {
        if pan.state == .began { dismissCallout(animated: true) }
        onFeedPan?(pan)
    }

    /// Leaving a feed page: stop audio and close any open callout.
    func pausePlayback() {
        playerView.pause()
        dismissCallout(animated: false)
    }

    var isPlaybackActive: Bool { playerView.isPlaying }

    /// Clip Replay experiment (`ClipRecordingViewController`): hides the transport bar,
    /// clip info, resize grabber, and page chevron, and turns YouTube's controls off,
    /// so a screen recording shows only the video and transcript. A tap on the video
    /// still plays and pauses.
    func setRecordingStage(_ recording: Bool, animated: Bool) {
        guard isViewLoaded else { return }
        dismissCallout(animated: false)
        let alpha: CGFloat = recording ? 0 : 1
        let chrome = { [self] in
            transportBar.alpha = alpha
            clipInfoLabel.alpha = alpha
            resizeHandle.alpha = alpha
        }
        if animated {
            UIView.animate(withDuration: 0.25, animations: chrome)
        } else {
            chrome()
        }
        seamChevron.isHidden = recording
        playerView.setShowsControls(recording ? false : Self.showsYouTubeControls)
    }

    /// Back to the clip's first line, following the transcript from the top.
    func restartFromBeginning(play: Bool) {
        guard let payload, !payload.isDeprecated else { return }
        resumeFollowingPlayback(scroll: false)
        playerView.seek(to: payload.media.startSec)
        if !rows.isEmpty { autoScroll(toRow: 0) }
        if play {
            applyPreferredPlaybackRate()
            playerView.play()
        }
    }

    private let clipID: String
    private let preview: ClipSummary?
    private var payload: ClipPayload?
    /// The payload fetch failed (e.g. a 401), so the preview video is gated: the
    /// feed must not autoplay it. Reset each time loading is retried.
    private var loadFailed = false
    /// What the embed was last loaded with, so the payload doesn't reload a preview-started player.
    private var loadedMedia: (videoID: String, startSec: Double)?

    private let playerView = YouTubeClipPlayerView()
    /// Clip facts under the player: duration, line count, highlight counts.
    private let clipInfoLabel = UILabel()
    private let transportBar = UIView()
    /// The bottom transport bar shapes the transcript's soft bottom edge (dialogue pattern).
    private let transportEdgeInteraction: UIScrollEdgeElementContainerInteraction = {
        let interaction = UIScrollEdgeElementContainerInteraction()
        interaction.edge = .bottom
        return interaction
    }()
    private var transportButtonsBottom: NSLayoutConstraint!
    private let skipBackButton = GlassIconButton(
        symbolName: "gobackward.5",
        pointSize: ClipPlayerViewController.transportGlyphPointSize,
        glyphDimension: ClipPlayerViewController.transportGlyphPointSize + 4,
        accessibilityLabel: "Back 5 seconds"
    )
    private let playPauseButton = GlassIconButton(
        symbolName: "play.fill",
        pointSize: ClipPlayerViewController.transportGlyphPointSize,
        glyphDimension: ClipPlayerViewController.transportGlyphPointSize + 4,
        accessibilityLabel: "Play"
    )
    /// Glass pill centered above the transport bar (Maps' "Re-center"); shown only
    /// while the transcript isn't following playback.
    private let recenterButton: UIButton = {
        var config = UIButton.Configuration.glass()
        config.cornerStyle = .capsule
        config.title = "Recenter"
        config.image = UIImage(systemName: "arrow.down")
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        config.imagePadding = 6
        config.baseForegroundColor = .label
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var updated = attributes
            updated.font = .systemFont(ofSize: 15, weight: .semibold)
            return updated
        }
        let button = UIButton(configuration: config)
        button.accessibilityHint = "Scrolls the transcript to the line being spoken and follows along."
        return button
    }()
    /// Which way the recenter arrow points: toward the spoken line from the scrolled position.
    private var recenterPointsUp = false
    private static let recenterHiddenTransform = CGAffineTransform(translationX: 0, y: 12).scaledBy(x: 0.9, y: 0.9)
    /// Left of play; sheet mode only (see `highlightsInSheet`).
    private let highlightsButton = GlassIconButton(
        symbolName: "text.book.closed",
        pointSize: ClipPlayerViewController.transportGlyphPointSize,
        glyphDimension: ClipPlayerViewController.transportGlyphPointSize + 4,
        accessibilityLabel: "Highlights"
    )
    /// Bottom-left: shows the speed ("1×") and opens the speed picker.
    private let speedButton: UIButton = {
        var config = UIButton.Configuration.glass()
        config.cornerStyle = .capsule
        config.baseForegroundColor = .label
        config.contentInsets = .zero
        config.titleLineBreakMode = .byClipping
        let button = UIButton(configuration: config)
        button.showsMenuAsPrimaryAction = true
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()
    private let elapsedLabel = UILabel()
    /// Outer vertical pager under the transport bar: transcript, then highlights.
    private let outerScrollView = UIScrollView()
    private let pagesStack = UIStackView()
    private let transcriptPage = UIView()
    private let highlightsPage = UIView()
    private var highlightsPageHeight: NSLayoutConstraint!
    /// Transcript (page 0).
    private let scrollView: UIScrollView = ClipTranscriptScrollView()
    private let stack = UIStackView()
    /// VOCAB / GRAMMAR / notes from Studio (page 1), like a lesson's highlights page.
    private let highlightsScrollView: UIScrollView = ClipTranscriptScrollView()
    private let highlightsView = DialogueLearningHighlightsContentView()
    private var hasHighlightsPage = false
    private var handoffCoordinator: NestedVerticalScrollHandoffCoordinator?
    private var activePage = 0
    /// Playing when we paged to highlights; resume on the way back.
    private var resumeOnTranscriptPage = false
    private let seamChevron = UIButton(type: .system)
    private var seamChevronCenterY: NSLayoutConstraint!
    private var seamPointsUp = false
    private let seamScrollEdgeInteraction = UIScrollEdgeElementContainerInteraction()
    /// Pages run edge to edge under the nav bar (dialogue lesson pattern); the
    /// player is pushed down by the safe-area top on page 0.
    private var playerTop: NSLayoutConstraint!
    private var landscapePlayerConstraints: [NSLayoutConstraint] = []
    private var portraitPlayerConstraints: [NSLayoutConstraint] = []
    private var portraitPlayerHeight: NSLayoutConstraint!
    /// Drag under the Shorts player to move between detents; remembered across clips.
    private let resizeHandle = ClipPlayerResizeHandle()
    private var edgeBelowPlayer: NSLayoutConstraint!
    private var edgeBelowHandle: NSLayoutConstraint!
    private var isPortraitLayout = false
    /// Wide windows (iPad landscape, an open foldable): the player sits in a left
    /// column and the transcript scrolls beside it, full height.
    private var isSideBySideLayout = false
    /// Player above the transcript (phones, iPad portrait, narrow windows).
    private var stackedLayoutConstraints: [NSLayoutConstraint] = []
    /// Player in the left column, transcript in the right.
    private var sideBySideLayoutConstraints: [NSLayoutConstraint] = []
    /// Side by side: the left column's room for the player, between the nav bar and transport bar.
    private let sideBySidePlayerArea = UILayoutGuide()
    private var sideBySidePlayerAreaTop: NSLayoutConstraint!
    private var sideBySideTranscriptTop: NSLayoutConstraint!
    private var sideBySidePlayerWidth: NSLayoutConstraint!
    private var sideBySidePlayerHeight: NSLayoutConstraint!
    /// Side by side: the player column's width, set each layout pass from the column fraction.
    private var sideBySideColumnWidth: NSLayoutConstraint!
    /// Side by side, 16:9 only: drag left / right to widen or narrow the player's column.
    private let columnResizeHandle = ClipPlayerResizeHandle(axis: .horizontal)
    /// The 16:9 column's resting stop (remembered across clips and launches).
    private var sideBySideLandscapeFraction: CGFloat = {
        let stored = CGFloat(UserDefaults.standard.double(forKey: ClipPlayerViewController.sideBySideColumnKey))
        return ClipPlayerViewController.sideBySideLandscapeColumnFractions.contains { abs($0 - stored) < 0.001 }
            ? stored
            : ClipPlayerViewController.sideBySideLandscapeColumnFractions[0]
    }()
    /// Live while the column grabber is dragged or springing; nil at rest.
    private var draggedColumnFraction: CGFloat?
    private var columnResizeStartFraction: CGFloat = 0
    private var isDraggingColumn = false
    /// Transcript stack's trailing pin; swapped for `frozenTranscriptWidth` during a column drag.
    private var transcriptStackTrailing: NSLayoutConstraint!
    /// Holds the transcript at its drag-start width so its lines don't re-wrap every frame.
    private var frozenTranscriptWidth: NSLayoutConstraint?
    private var portraitDetent: PortraitDetent = {
        let stored = UserDefaults.standard.string(forKey: ClipPlayerViewController.portraitDetentKey)
        return stored.flatMap(PortraitDetent.init(rawValue:)) ?? .medium
    }()
    private var resizeStartHeight: CGFloat = 0
    /// Tick as a drag passes a detent; a light tap when the player settles on a new one.
    private lazy var detentCrossHaptic = UISelectionFeedbackGenerator(view: resizeHandle)
    private lazy var detentLandHaptic = UIImpactFeedbackGenerator(style: .light, view: resizeHandle)
    /// True from drag start until the snap animation lands; layout passes leave the height alone.
    private var isResizingPlayer = false
    /// Spans the info row above the player down to the handle under it (or a
    /// small gap under a landscape player); the transcript starts at its bottom.
    private let infoEdgeContainer: UIView = {
        let view = ClipPassthroughView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = .clear
        return view
    }()
    /// Hosts the transcript and fades its top edge where lines slide under the player.
    private let transcriptFadeView = ClipTopFadeView()
    /// Spoken line over the bottom fifth of the Shorts player at the full detent.
    private let captionOverlay = ClipCaptionOverlayView()
    /// Soft white rim over the player (and its caption overlay) so it lifts off the backdrop.
    private let playerBorderView = UIView()
    /// Last token started (drives the caption's spoken part); nil before the first word.
    private var captionToken: TokenRef?
    /// Host-owned anchor for the top edge effect, like the dialogue lesson, so the
    /// strip under the nav bar matches on every page.
    private let topScrollEdgeInteraction: UIScrollEdgeElementContainerInteraction = {
        let interaction = UIScrollEdgeElementContainerInteraction()
        interaction.edge = .top
        return interaction
    }()
    private let topScrollEdgeContainer: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }()
    private let statusLabel = UILabel()
    /// Covers the player on a deprecated clip (video deleted or delisted).
    private let unavailableLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)

    /// Debug iPad-only size multiplier for the transcript; 1 everywhere else.
    /// During a slider drag this is the live value; UserDefaults updates on release.
    private var previewTranscriptScale: CGFloat?
    private var transcriptScale: CGFloat {
        if let previewTranscriptScale { return previewTranscriptScale }
        return traitCollection.userInterfaceIdiom == .pad ? ExperimentSettings.clipTranscriptScale : 1
    }
    /// True while the size slider is showing skeleton line boxes instead of glyphs.
    private var isPreviewingTranscriptScale = false
    private var appliedTranscriptScale: CGFloat = 1
    private var needsTranscriptScale = false
    private var pendingTranscriptScale: CGFloat?
    private var transcriptScaleApplyScheduled = false
    private var pendingTranscriptScaleIsFinal = false
    /// Bumped when a drag starts and when a size commits, so chunks for an older scale stop.
    private var transcriptScaleGeneration = 0
    private static let lyricFontSize: CGFloat = 22
    private var lyricFont: UIFont { UIFont.systemFont(ofSize: Self.lyricFontSize * transcriptScale, weight: .regular) }

    private func englishFont() -> UIFont {
        UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15 * transcriptScale))
    }
    private var showsFurigana = ClipPlayerViewController.prefersFurigana
    private var showsEnglish = ClipPlayerViewController.prefersEnglish
    private var loopsClip = true
    private var rows: [Row] = []
    private var timeline: [TimedToken] = []
    private var activeToken: TokenRef?
    private var activeSentence: Int?
    /// Token whose compact definition callout is showing.
    private var calloutToken: TokenRef?
    private var displayLink: CADisplayLink?
    private var isUserScrolling = false
    /// Transcript follows the spoken line until the learner scrolls it; the
    /// recenter button (or back-5 / a line's timestamp) turns following back on.
    private var isFollowingPlayback = true
    private var lastLoopSeekTime: CFTimeInterval = 0
    /// When the transcript last auto-scrolled; wrap-following waits for that to settle.
    private var lastAutoScrollTime: CFTimeInterval = 0
    private var lastElapsedSecond = -1
    private var shownPlaying = false

    /// From the list row: lets the screen take the clip's final shape and start
    /// the embed before the full payload arrives.
    init(clipID: String, title: String? = nil, preview: ClipSummary? = nil) {
        self.clipID = clipID
        self.preview = preview
        super.init(nibName: nil, bundle: nil)
        self.title = title ?? preview?.title ?? clipID
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ExperimentPalette.pageBackground
        navigationItem.largeTitleDisplayMode = .never
        if isOnboardingStage { portraitDetent = .medium }
        configureLayout()
        if isOnboardingStage {
            view.backgroundColor = .clear
            [outerScrollView, transcriptPage, highlightsPage].forEach { $0.backgroundColor = .clear }
        } else {
            configureOptionsMenu()
        }
        configurePlayerCallbacks()
        let backgroundTap = UITapGestureRecognizer(target: self, action: #selector(backgroundTapped(_:)))
        backgroundTap.cancelsTouchesInView = false
        backgroundTap.delegate = self
        view.addGestureRecognizer(backgroundTap)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(ambientVideoChangedElsewhere(_:)),
            name: ClipAmbientSettings.didChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(portraitDetentChangedElsewhere(_:)),
            name: Self.portraitDetentDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(sideBySideColumnChangedElsewhere(_:)),
            name: Self.sideBySideColumnDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(textDisplayChangedElsewhere),
            name: Self.textDisplayDidChange,
            object: nil
        )
        if isInFeed {
            // The transcript hands off at its edges; everywhere else drags the feed directly.
            feedSwipePan.delegate = self
            view.addGestureRecognizer(feedSwipePan)
        }
        applyPreview()
        load()
    }

    /// Final player shape, poster, and clip facts from the list row, so nothing
    /// jumps when the payload lands (a Short never starts as a 16:9 frame).
    private func applyPreview() {
        guard let preview else { return }
        applyPlayerOrientation(portrait: preview.isPortrait)
        loadPlayer(videoID: preview.videoID, startSec: preview.startSec)
        setClipInfo([
            Self.formatTime(max(0, preview.endSec - preview.startSec)),
            Self.counted(preview.sentenceCount, "line", "lines"),
        ])
    }

    private func loadPlayer(videoID: String, startSec: Double) {
        if let loadedMedia, loadedMedia.videoID == videoID, loadedMedia.startSec == startSec { return }
        loadedMedia = (videoID, startSec)
        ambientBackdrop?.loadThumbnail(videoID: videoID)
        updateKaraokeAccent()
        playerView.preferredPlaybackRate = Self.preferredPlaybackRate
        playerView.load(videoID: videoID, startSeconds: startSec, showsControls: Self.showsYouTubeControls)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applyPendingTranscriptScale()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        ensureStandaloneVisit()
        if !isInFeed { analyticsVisit?.openWatchWindow() }
        startDisplayLink()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if !isInFeed { analyticsVisit?.closeWatchWindow() }
        playerView.pause()
        dismissCallout(animated: false)
        stopDisplayLink()
    }

    // MARK: - Layout

    private func configureLayout() {
        configurePager()

        // Page 0: player, transport bar, transcript.
        playerView.translatesAutoresizingMaskIntoConstraints = false
        transcriptPage.addSubview(playerView)

        clipInfoLabel.translatesAutoresizingMaskIntoConstraints = false
        clipInfoLabel.font = UIFont.monospacedDigitSystemFont(
            ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize,
            weight: .medium
        )
        clipInfoLabel.textColor = .secondaryLabel
        clipInfoLabel.textAlignment = .center
        clipInfoLabel.numberOfLines = 1
        clipInfoLabel.adjustsFontSizeToFitWidth = true
        clipInfoLabel.minimumScaleFactor = 0.8
        // Handle and info row live in the edge container, so the transcript's top
        // edge effect takes its shape from them as lines scroll underneath.
        infoEdgeContainer.addSubview(clipInfoLabel)

        resizeHandle.translatesAutoresizingMaskIntoConstraints = false
        resizeHandle.isHidden = true
        resizeHandle.addGestureRecognizer(
            UIPanGestureRecognizer(target: self, action: #selector(resizeHandlePanned(_:)))
        )
        resizeHandle.onAdjust = { [weak self] step in
            self?.stepPortraitDetent(by: Int(step))
        }
        infoEdgeContainer.addSubview(resizeHandle)

        columnResizeHandle.translatesAutoresizingMaskIntoConstraints = false
        columnResizeHandle.isHidden = true
        columnResizeHandle.addGestureRecognizer(
            UIPanGestureRecognizer(target: self, action: #selector(columnResizeHandlePanned(_:)))
        )
        columnResizeHandle.onAdjust = { [weak self] step in
            self?.stepSideBySideColumn(by: Int(step))
        }

        captionOverlay.translatesAutoresizingMaskIntoConstraints = false
        captionOverlay.alpha = 0
        captionOverlay.layer.cornerRadius = Self.playerCornerRadius
        captionOverlay.layer.cornerCurve = .continuous
        captionOverlay.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        transcriptPage.addSubview(captionOverlay)

        playerBorderView.translatesAutoresizingMaskIntoConstraints = false
        playerBorderView.isUserInteractionEnabled = false
        playerBorderView.backgroundColor = .clear
        playerBorderView.layer.cornerRadius = Self.playerCornerRadius
        playerBorderView.layer.cornerCurve = .continuous
        playerBorderView.layer.borderWidth = 1
        playerBorderView.layer.borderColor = UIColor.white.withAlphaComponent(0.16).cgColor
        transcriptPage.addSubview(playerBorderView)

        // The feed doesn't show the clip facts row; the player sits right under the safe area.
        clipInfoLabel.isHidden = isInFeed || isOnboardingStage

        // Stacked, the transcript starts at the player's bottom edge (under the Shorts
        // grabber) and fades out there: lines never show above the player, and a
        // resize just moves the transcript's top with the player. Side by side, it
        // fills the right column instead (`applyPlayerLayout`).
        configureInnerScrollView(scrollView)
        // The fade replaces the system top edge effect for the transcript.
        scrollView.topEdgeEffect.isHidden = true
        transcriptFadeView.translatesAutoresizingMaskIntoConstraints = false
        transcriptFadeView.fadeHeight = Self.transcriptFadeHeight
        transcriptFadeView.addSubview(scrollView)
        transcriptPage.insertSubview(transcriptFadeView, at: 0)
        transcriptPage.addSubview(infoEdgeContainer)
        // Over the transcript's leading edge, which it overlaps slightly.
        transcriptPage.addSubview(columnResizeHandle)
        stack.axis = .vertical
        stack.spacing = 22
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)

        // Page 1: highlights.
        configureInnerScrollView(highlightsScrollView)
        highlightsPage.addSubview(highlightsScrollView)
        // Same as the dialogue lesson's highlights page: the content view straight
        // in the scroll view (its own VOCAB / GRAMMAR / notes titles, no page header).
        highlightsView.translatesAutoresizingMaskIntoConstraints = false
        highlightsScrollView.addSubview(highlightsView)
        highlightsView.onSelectVocabulary = { [weak self] word in
            self?.presentVocabulary(word)
        }
        highlightsView.onSelectGrammar = { [weak self] pattern in
            self?.presentGrammar(pattern)
        }

        configureTransportBar()
        transportBar.isHidden = isOnboardingStage
        configureSeamChevron()
        installHandoffCoordinator()

        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.hidesWhenStopped = true
        view.addSubview(spinner)

        unavailableLabel.font = .preferredFont(forTextStyle: .subheadline)
        unavailableLabel.adjustsFontForContentSizeCategory = true
        unavailableLabel.textColor = .white
        unavailableLabel.backgroundColor = .black
        unavailableLabel.numberOfLines = 0
        unavailableLabel.textAlignment = .center
        unavailableLabel.isHidden = true
        unavailableLabel.translatesAutoresizingMaskIntoConstraints = false
        playerView.addSubview(unavailableLabel)
        NSLayoutConstraint.activate([
            unavailableLabel.topAnchor.constraint(equalTo: playerView.topAnchor),
            unavailableLabel.bottomAnchor.constraint(equalTo: playerView.bottomAnchor),
            unavailableLabel.leadingAnchor.constraint(equalTo: playerView.leadingAnchor),
            unavailableLabel.trailingAnchor.constraint(equalTo: playerView.trailingAnchor),
        ])

        // Above the pager, like the dialogue lesson's top edge host.
        view.addSubview(topScrollEdgeContainer)
        topScrollEdgeContainer.addInteraction(topScrollEdgeInteraction)
        topScrollEdgeInteraction.scrollView = scrollView

        playerTop = playerView.topAnchor.constraint(equalTo: transcriptPage.topAnchor)
        transcriptStackTrailing = stack.trailingAnchor.constraint(
            equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -8
        )
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            topScrollEdgeContainer.topAnchor.constraint(equalTo: view.topAnchor),
            topScrollEdgeContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topScrollEdgeContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topScrollEdgeContainer.bottomAnchor.constraint(equalTo: guide.topAnchor),

            playerView.widthAnchor.constraint(lessThanOrEqualTo: transcriptPage.widthAnchor),

            resizeHandle.topAnchor.constraint(equalTo: playerView.bottomAnchor),
            resizeHandle.centerXAnchor.constraint(equalTo: transcriptPage.centerXAnchor),
            resizeHandle.widthAnchor.constraint(equalToConstant: 120),
            resizeHandle.heightAnchor.constraint(equalToConstant: Self.resizeHandleHeight),

            playerBorderView.topAnchor.constraint(equalTo: playerView.topAnchor),
            playerBorderView.bottomAnchor.constraint(equalTo: playerView.bottomAnchor),
            playerBorderView.leadingAnchor.constraint(equalTo: playerView.leadingAnchor),
            playerBorderView.trailingAnchor.constraint(equalTo: playerView.trailingAnchor),

            captionOverlay.leadingAnchor.constraint(equalTo: playerView.leadingAnchor),
            captionOverlay.trailingAnchor.constraint(equalTo: playerView.trailingAnchor),
            captionOverlay.bottomAnchor.constraint(equalTo: playerView.bottomAnchor),
            // Bottom fifth of the player; grows for a long line (up to half).
            captionOverlay.heightAnchor.constraint(greaterThanOrEqualTo: playerView.heightAnchor, multiplier: 0.2),
            {
                let fifth = captionOverlay.heightAnchor.constraint(equalTo: playerView.heightAnchor, multiplier: 0.2)
                fifth.priority = .defaultLow
                return fifth
            }(),
            {
                let cap = captionOverlay.heightAnchor.constraint(lessThanOrEqualTo: playerView.heightAnchor, multiplier: 0.5)
                cap.priority = .defaultHigh
                return cap
            }(),

            // Info row along the player's top edge.
            clipInfoLabel.bottomAnchor.constraint(equalTo: playerView.topAnchor, constant: -Self.infoRowBottomPadding),

            infoEdgeContainer.topAnchor.constraint(equalTo: clipInfoLabel.topAnchor, constant: -Self.infoRowTopPadding),

            transcriptFadeView.trailingAnchor.constraint(equalTo: transcriptPage.trailingAnchor),
            transcriptFadeView.bottomAnchor.constraint(equalTo: transcriptPage.bottomAnchor),

            scrollView.topAnchor.constraint(equalTo: transcriptFadeView.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: transcriptFadeView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: transcriptFadeView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: transcriptFadeView.bottomAnchor),

            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: Self.horizontalInset),
            transcriptStackTrailing,

            highlightsScrollView.topAnchor.constraint(equalTo: highlightsPage.topAnchor),
            highlightsScrollView.leadingAnchor.constraint(equalTo: highlightsPage.leadingAnchor),
            highlightsScrollView.trailingAnchor.constraint(equalTo: highlightsPage.trailingAnchor),
            highlightsScrollView.bottomAnchor.constraint(equalTo: highlightsPage.bottomAnchor),

            highlightsView.topAnchor.constraint(equalTo: highlightsScrollView.contentLayoutGuide.topAnchor, constant: 8),
            highlightsView.leadingAnchor.constraint(equalTo: highlightsScrollView.contentLayoutGuide.leadingAnchor, constant: 20),
            highlightsView.trailingAnchor.constraint(equalTo: highlightsScrollView.contentLayoutGuide.trailingAnchor, constant: -20),
            highlightsView.bottomAnchor.constraint(equalTo: highlightsScrollView.contentLayoutGuide.bottomAnchor, constant: -32),
            highlightsView.widthAnchor.constraint(equalTo: highlightsScrollView.frameLayoutGuide.widthAnchor, constant: -40),

            // Just below the player, not centered over the video, so a load
            // error (e.g. a 401 on the transcript) is readable on the background.
            statusLabel.topAnchor.constraint(equalTo: playerView.bottomAnchor, constant: 20),
            statusLabel.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 32),
            statusLabel.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -32),
            spinner.centerXAnchor.constraint(equalTo: outerScrollView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: outerScrollView.centerYAnchor),
        ])
        edgeBelowPlayer = infoEdgeContainer.bottomAnchor.constraint(
            equalTo: playerView.bottomAnchor, constant: Self.landscapeGapBelowPlayer
        )
        edgeBelowHandle = infoEdgeContainer.bottomAnchor.constraint(equalTo: resizeHandle.bottomAnchor, constant: 2)
        edgeBelowPlayer.isActive = true
        // Landscape: a rounded 16:9 card inside the page's side insets.
        landscapePlayerConstraints = [
            playerView.widthAnchor.constraint(equalTo: transcriptPage.widthAnchor, constant: -Self.horizontalInset * 2),
            playerView.heightAnchor.constraint(equalTo: playerView.widthAnchor, multiplier: 9.0 / 16.0),
        ]
        // Shorts: a centered 9:16 frame taking a fixed share of the page height,
        // leaving the transcript below it as in the landscape layout.
        // Height is set from `portraitDetent` once the page has a size (updateInnerInsets).
        portraitPlayerHeight = playerView.heightAnchor.constraint(equalToConstant: 300)
        portraitPlayerConstraints = [
            portraitPlayerHeight,
            playerView.widthAnchor.constraint(equalTo: playerView.heightAnchor, multiplier: 9.0 / 16.0),
        ]

        // Stacked: player centered under the nav bar, info row and transcript full width below it.
        stackedLayoutConstraints = [
            playerTop,
            playerView.centerXAnchor.constraint(equalTo: transcriptPage.centerXAnchor),
            clipInfoLabel.leadingAnchor.constraint(equalTo: transcriptPage.leadingAnchor, constant: Self.horizontalInset),
            clipInfoLabel.trailingAnchor.constraint(equalTo: transcriptPage.trailingAnchor, constant: -Self.horizontalInset),
            infoEdgeContainer.leadingAnchor.constraint(equalTo: transcriptPage.leadingAnchor),
            infoEdgeContainer.trailingAnchor.constraint(equalTo: transcriptPage.trailingAnchor),
            transcriptFadeView.topAnchor.constraint(equalTo: infoEdgeContainer.bottomAnchor),
            transcriptFadeView.leadingAnchor.constraint(equalTo: transcriptPage.leadingAnchor),
            recenterButton.centerXAnchor.constraint(equalTo: transportBar.centerXAnchor),
            // Onboarding hides the transport bar: sit above the safe area instead (`updateInnerInsets`).
            isOnboardingStage
                ? { () -> NSLayoutConstraint in
                    let bottom = recenterButton.bottomAnchor.constraint(equalTo: transcriptPage.bottomAnchor, constant: -8)
                    onboardingRecenterBottom = bottom
                    return bottom
                }()
                : recenterButton.bottomAnchor.constraint(equalTo: transportBar.topAnchor, constant: -4),
            speedButton.leadingAnchor.constraint(equalTo: transportBar.leadingAnchor, constant: Self.horizontalInset),
            playPauseButton.trailingAnchor.constraint(equalTo: transportBar.trailingAnchor, constant: -Self.horizontalInset),
            elapsedLabel.centerXAnchor.constraint(equalTo: transportBar.centerXAnchor),
        ]

        // Side by side: the player fits (keeping its shape) in the left column between the
        // nav bar and the transport bar; the transcript runs full height on the right.
        // The column's width is set each layout pass (`updateSideBySidePlayerSize`).
        transcriptPage.addLayoutGuide(sideBySidePlayerArea)
        sideBySidePlayerAreaTop = sideBySidePlayerArea.topAnchor.constraint(equalTo: transcriptPage.topAnchor)
        sideBySideTranscriptTop = transcriptFadeView.topAnchor.constraint(equalTo: transcriptPage.topAnchor)
        // Sized in code each layout pass (`updateSideBySidePlayerSize`), not by competing
        // optional constraints, so it re-fits as the window is resized.
        sideBySidePlayerWidth = playerView.widthAnchor.constraint(equalToConstant: 0)
        sideBySidePlayerHeight = playerView.heightAnchor.constraint(equalToConstant: 0)
        sideBySideColumnWidth = sideBySidePlayerArea.widthAnchor.constraint(equalToConstant: 0)
        sideBySideLayoutConstraints = [
            sideBySideColumnWidth,
            // The column grabber sits midway across the gutter, level with the video.
            columnResizeHandle.centerXAnchor.constraint(
                equalTo: sideBySidePlayerArea.trailingAnchor,
                constant: (Self.sideBySideColumnGap + Self.horizontalInset) / 2
            ),
            columnResizeHandle.centerYAnchor.constraint(equalTo: playerView.centerYAnchor),
            columnResizeHandle.widthAnchor.constraint(equalToConstant: Self.columnHandleWidth),
            columnResizeHandle.heightAnchor.constraint(equalToConstant: 120),
            sideBySidePlayerAreaTop,
            sideBySidePlayerArea.leadingAnchor.constraint(equalTo: transcriptPage.leadingAnchor, constant: Self.horizontalInset),
            sideBySidePlayerArea.bottomAnchor.constraint(
                equalTo: transportBar.topAnchor, constant: -Self.sideBySideGapAbovePlayerBar
            ),
            playerView.centerXAnchor.constraint(equalTo: sideBySidePlayerArea.centerXAnchor),
            playerView.centerYAnchor.constraint(equalTo: sideBySidePlayerArea.centerYAnchor),
            sideBySidePlayerWidth,
            sideBySidePlayerHeight,
            clipInfoLabel.leadingAnchor.constraint(equalTo: sideBySidePlayerArea.leadingAnchor),
            clipInfoLabel.trailingAnchor.constraint(equalTo: sideBySidePlayerArea.trailingAnchor),
            infoEdgeContainer.leadingAnchor.constraint(equalTo: sideBySidePlayerArea.leadingAnchor),
            infoEdgeContainer.trailingAnchor.constraint(equalTo: sideBySidePlayerArea.trailingAnchor),
            sideBySideTranscriptTop,
            // Gutter: the column's side inset, this gap, then the transcript's own leading inset.
            transcriptFadeView.leadingAnchor.constraint(
                equalTo: sideBySidePlayerArea.trailingAnchor, constant: Self.sideBySideColumnGap
            ),
            recenterButton.centerXAnchor.constraint(equalTo: transcriptFadeView.centerXAnchor),
            // The bar's center under the transcript is free here (the elapsed time sits
            // under the video), so the recenter button drops into the controls' row.
            recenterButton.centerYAnchor.constraint(equalTo: skipBackButton.centerYAnchor),
            // Video controls sit under the video: speed's center on its leading edge and
            // play/pause's center on its trailing edge (kept on screen when a 16:9 player
            // fills the column).
            {
                let centerOnEdge = speedButton.centerXAnchor.constraint(equalTo: playerView.leadingAnchor)
                centerOnEdge.priority = .defaultHigh
                return centerOnEdge
            }(),
            speedButton.leadingAnchor.constraint(greaterThanOrEqualTo: transportBar.leadingAnchor, constant: 8),
            playPauseButton.centerXAnchor.constraint(equalTo: playerView.trailingAnchor),
            elapsedLabel.centerXAnchor.constraint(equalTo: sideBySidePlayerArea.centerXAnchor),
        ]

        NSLayoutConstraint.activate(stackedLayoutConstraints + landscapePlayerConstraints)
    }

    /// Activates the stacked or side-by-side constraints for the current window and clip shape.
    private func applyPlayerLayout() {
        let usesResizeHandle = isPortraitLayout && !isSideBySideLayout && !isOnboardingStage
        NSLayoutConstraint.deactivate(
            landscapePlayerConstraints + portraitPlayerConstraints
                + stackedLayoutConstraints + sideBySideLayoutConstraints
                + [edgeBelowPlayer!, edgeBelowHandle!]
        )
        if isSideBySideLayout {
            updateSideBySidePlayerSize()
            NSLayoutConstraint.activate(sideBySideLayoutConstraints)
        } else {
            if isPortraitLayout { updatePortraitPlayerHeight() }
            NSLayoutConstraint.activate(
                stackedLayoutConstraints + (isPortraitLayout ? portraitPlayerConstraints : landscapePlayerConstraints)
            )
        }
        if usesResizeHandle {
            edgeBelowHandle.isActive = true
        } else {
            edgeBelowPlayer.isActive = true
        }
        resizeHandle.isHidden = !usesResizeHandle
        columnResizeHandle.isHidden = !(isSideBySideLayout && !isPortraitLayout)
    }

    /// Side by side: the largest player of the clip's shape that fits the left column
    /// between the nav bar and the transport bar. Worked out from the page size (not the
    /// layout guide, which isn't laid out yet mid-pass), so it follows window resizes.
    private func updateSideBySidePlayerSize() {
        guard isSideBySideLayout else { return }
        let page = view.bounds.size
        guard page.width > 0, page.height > 0 else { return }
        let columnFraction = isPortraitLayout
            ? Self.sideBySidePortraitColumnFraction
            : draggedColumnFraction ?? restingLandscapeColumnFraction()
        let areaWidth = max(page.width * columnFraction - Self.horizontalInset * 2, 0)
        let areaHeight = sideBySidePlayerAreaHeight()
        let aspect: CGFloat = isPortraitLayout ? 9.0 / 16.0 : 16.0 / 9.0
        let width = floor(min(areaWidth, areaHeight * aspect))
        let height = floor(width / aspect)
        if abs(sideBySideColumnWidth.constant - areaWidth) > 0.5 { sideBySideColumnWidth.constant = areaWidth }
        // Mid-drag, resizing the web player every frame is what stutters: keep its
        // laid-out size and scale it instead (same shape, so it looks the same). The
        // snap at the end applies the real size and springs the scale back to 1.
        if isDraggingColumn, sideBySidePlayerWidth.constant > 0 {
            setPlayerDragScale(width / sideBySidePlayerWidth.constant)
            return
        }
        setPlayerDragScale(1)
        if abs(sideBySidePlayerWidth.constant - width) > 0.5 { sideBySidePlayerWidth.constant = width }
        if abs(sideBySidePlayerHeight.constant - height) > 0.5 { sideBySidePlayerHeight.constant = height }
    }

    /// Scales the player (and its border, pinned to the same frame) about its center.
    private func setPlayerDragScale(_ scale: CGFloat) {
        let transform = abs(scale - 1) < 0.001 ? .identity : CGAffineTransform(scaleX: scale, y: scale)
        guard playerView.transform != transform else { return }
        playerView.transform = transform
        playerBorderView.transform = transform
    }

    /// Column drag: pins the transcript to its current width so the stack doesn't
    /// re-wrap every line on every frame; it slides with the column edge (clipped by
    /// the scroll view) and reflows once when the column lands.
    private func freezeTranscriptWidth() {
        guard frozenTranscriptWidth == nil else { return }
        let width = stack.bounds.width
        guard width > 0 else { return }
        let frozen = stack.widthAnchor.constraint(equalToConstant: width)
        transcriptStackTrailing.isActive = false
        frozen.isActive = true
        frozenTranscriptWidth = frozen
    }

    private func unfreezeTranscriptWidth() {
        guard let frozen = frozenTranscriptWidth else { return }
        frozen.isActive = false
        transcriptStackTrailing.isActive = true
        frozenTranscriptWidth = nil
    }

    /// Side by side: the left column's height for the player, between the info row and transport bar.
    private func sideBySidePlayerAreaHeight() -> CGFloat {
        let transportBarHeight = safeInsets.bottom + Self.transportBarVerticalPadding * 2 + Self.transportButtonSize
        return max(
            view.bounds.height - (safeInsets.top + infoRowHeight) - transportBarHeight - Self.sideBySideGapAbovePlayerBar,
            0
        )
    }

    // MARK: - Side-by-side column (16:9)

    /// The 16:9 column stops that make sense for this window, ascending, each with the
    /// configured fraction it stands for. A stop past the point where the video fills the
    /// column's height, or that leaves the transcript too narrow, is pulled in to that
    /// limit (and dropped when it lands on the stop before it).
    private func sideBySideColumnStops() -> [(configured: CGFloat, value: CGFloat)] {
        let all = Self.sideBySideLandscapeColumnFractions
        let pageWidth = view.bounds.width
        guard pageWidth > 0 else { return all.map { ($0, $0) } }
        let fillsHeight = (sideBySidePlayerAreaHeight() * 16.0 / 9.0 + Self.horizontalInset * 2) / pageWidth
        let keepsTranscript = (pageWidth - Self.sideBySideMinTranscriptWidth - Self.sideBySideColumnGap) / pageWidth
        let cap = max(min(fillsHeight, keepsTranscript), all[0])
        var stops: [(configured: CGFloat, value: CGFloat)] = []
        for fraction in all {
            let value = min(fraction, cap)
            if let last = stops.last, value - last.value < 0.04 { continue }
            stops.append((fraction, value))
        }
        return stops
    }

    /// The remembered stop, or the widest this window allows under it.
    private func restingLandscapeColumnFraction() -> CGFloat {
        let stops = sideBySideColumnStops()
        return (stops.last { $0.configured <= sideBySideLandscapeFraction + 0.001 } ?? stops[0]).value
    }

    /// Re-sizes the column (dragged fraction, or the resting stop) and re-lays the page.
    private func applySideBySideColumn() {
        updateSideBySidePlayerSize()
        transcriptPage.layoutIfNeeded()
        updateInnerInsets()
    }

    @objc private func columnResizeHandlePanned(_ pan: UIPanGestureRecognizer) {
        let pageWidth = view.bounds.width
        guard pageWidth > 0 else { return }
        let stops = sideBySideColumnStops()
        switch pan.state {
        case .began:
            columnResizeStartFraction = draggedColumnFraction ?? restingLandscapeColumnFraction()
            draggedColumnFraction = columnResizeStartFraction
            isDraggingColumn = true
            freezeTranscriptWidth()
            detentCrossHaptic.prepare()
            detentLandHaptic.prepare()
            dismissCallout(animated: true)
            columnResizeHandle.setActive(true)
        case .changed:
            let proposed = columnResizeStartFraction + pan.translation(in: view).x / pageWidth
            let lower = stops[0].value, upper = stops[stops.count - 1].value
            let fraction: CGFloat
            if proposed > upper {
                fraction = upper + (proposed - upper) * Self.detentRubberBand
            } else if proposed < lower {
                fraction = lower - (lower - proposed) * Self.detentRubberBand
            } else {
                fraction = proposed
            }
            let previous = draggedColumnFraction ?? fraction
            if stops.contains(where: { (previous - $0.value) * (fraction - $0.value) < 0 }) {
                detentCrossHaptic.selectionChanged()
                detentCrossHaptic.prepare()
            }
            draggedColumnFraction = fraction
            applySideBySideColumn()
        case .ended, .cancelled, .failed:
            columnResizeHandle.setActive(false)
            isDraggingColumn = false
            let velocity = pan.state == .ended ? pan.velocity(in: view).x / pageWidth : 0
            let current = draggedColumnFraction ?? columnResizeStartFraction
            let projected = current + velocity * Self.detentProjectionSeconds
            guard let nearest = stops.min(by: { abs($0.value - projected) < abs($1.value - projected) }) else { return }
            snapSideBySideColumn(to: nearest, velocity: velocity)
        default:
            break
        }
    }

    /// Springs the column to `stop`; `velocity` (page widths per second) carries the drag in.
    private func snapSideBySideColumn(to stop: (configured: CGFloat, value: CGFloat), velocity: CGFloat = 0) {
        let current = draggedColumnFraction ?? restingLandscapeColumnFraction()
        if stop.configured != sideBySideLandscapeFraction {
            detentLandHaptic.impactOccurred()
            sideBySideLandscapeFraction = stop.configured
            UserDefaults.standard.set(Double(stop.configured), forKey: Self.sideBySideColumnKey)
            // Other open players (feed neighbours) take the same column.
            NotificationCenter.default.post(name: Self.sideBySideColumnDidChange, object: self)
        }
        let distance = stop.value - current
        let relativeVelocity = abs(distance) > 0.001 ? velocity / distance : 0
        draggedColumnFraction = stop.value
        // The transcript re-wraps once, at the landing width, inside the spring.
        unfreezeTranscriptWidth()
        UIView.animate(
            springDuration: 0.45,
            bounce: 0.12,
            initialSpringVelocity: relativeVelocity,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            self.applySideBySideColumn()
        } completion: { _ in
            // A new drag may have caught the spring; it owns the fraction now.
            guard !self.isDraggingColumn else { return }
            self.draggedColumnFraction = nil
            if self.isFollowingPlayback, let activeSentence = self.activeSentence {
                self.autoScroll(toRow: activeSentence, onlyIfNeeded: true)
            }
        }
    }

    /// VoiceOver adjustable: one stop wider (+1) or narrower (-1).
    private func stepSideBySideColumn(by step: Int) {
        let stops = sideBySideColumnStops()
        let current = restingLandscapeColumnFraction()
        guard let index = stops.firstIndex(where: { abs($0.value - current) < 0.001 }) else { return }
        let next = min(max(index + step, 0), stops.count - 1)
        guard next != index else { return }
        dismissCallout(animated: true)
        snapSideBySideColumn(to: stops[next])
    }

    /// Another player changed the remembered column: match it without animating.
    @objc private func sideBySideColumnChangedElsewhere(_ notification: Notification) {
        guard (notification.object as AnyObject?) !== self else { return }
        let stored = CGFloat(UserDefaults.standard.double(forKey: Self.sideBySideColumnKey))
        guard Self.sideBySideLandscapeColumnFractions.contains(where: { abs($0 - stored) < 0.001 }),
              stored != sideBySideLandscapeFraction else { return }
        sideBySideLandscapeFraction = stored
        guard isViewLoaded, isSideBySideLayout, !isPortraitLayout else { return }
        applySideBySideColumn()
    }

    /// Side by side once the window has room for two columns: any window at least
    /// `sideBySideMinWidth` wide for a Short (a 9:16 player fits a narrow column, so tall
    /// windows and iPad portrait qualify), and only wider-than-tall ones for 16:9, whose
    /// player would get tiny in a portrait-shaped column. Nil before the view has a size.
    private var wantsSideBySideLayout: Bool? {
        let size = view.bounds.size
        guard size.width > 0, size.height > 0 else { return nil }
        guard size.width >= Self.sideBySideMinWidth, !isOnboardingStage else { return false }
        // Landscape windows only: a portrait iPad stacks the player over the transcript.
        return size.width > size.height
    }

    private func updateSideBySideLayoutIfNeeded() {
        guard let wants = wantsSideBySideLayout, wants != isSideBySideLayout else { return }
        isSideBySideLayout = wants
        if !wants {
            isDraggingColumn = false
            unfreezeTranscriptWidth()
            setPlayerDragScale(1)
        }
        applyPlayerLayout()
        updateCaptionOverlayVisibility()
    }

    /// Swaps the player between the 16:9 full-width frame and the centered 9:16 Shorts frame.
    /// Posted by the player whose Shorts size the user changed.
    private static let portraitDetentDidChange = Notification.Name("ClipPlayer.portraitDetentDidChange")

    /// Another player changed the remembered Shorts size: match it without animating
    /// (this page is offscreen or just peeking in during a feed swipe).
    @objc private func portraitDetentChangedElsewhere(_ notification: Notification) {
        guard (notification.object as AnyObject?) !== self,
              let stored = UserDefaults.standard.string(forKey: Self.portraitDetentKey),
              let detent = PortraitDetent(rawValue: stored),
              detent != portraitDetent, !isOnboardingStage else { return }
        portraitDetent = detent
        guard isViewLoaded, isPortraitLayout, !isSideBySideLayout else { return }
        updatePortraitPlayerHeight()
        transcriptPage.layoutIfNeeded()
        updateInnerInsets()
    }

    /// Adds or removes the ambient backdrop (Shorts and landscape) when the experiment is on.
    private func updateAmbientVideo() {
        guard isViewLoaded else { return }
        let wants = ClipAmbientSettings.isEnabled && !isOnboardingStage
        if wants, ambientBackdrop == nil {
            let backdrop = ClipAmbientBackdropView()
            if let videoID = loadedMedia?.videoID { backdrop.loadThumbnail(videoID: videoID) }
            backdrop.translatesAutoresizingMaskIntoConstraints = false
            // Behind the transcript and player, over the page background.
            transcriptPage.insertSubview(backdrop, at: 0)
            NSLayoutConstraint.activate([
                backdrop.topAnchor.constraint(equalTo: transcriptPage.topAnchor),
                backdrop.leadingAnchor.constraint(equalTo: transcriptPage.leadingAnchor),
                backdrop.trailingAnchor.constraint(equalTo: transcriptPage.trailingAnchor),
                backdrop.bottomAnchor.constraint(equalTo: transcriptPage.bottomAnchor),
            ])
            ambientBackdrop = backdrop
            transcriptPage.layoutIfNeeded()
            backdrop.track(sourceFrame: playerView.frame, coverageMaxX: ambientCoverageMaxX)
        } else if wants, let backdrop = ambientBackdrop {
            // Tuning changed: re-read settings and re-fit.
            backdrop.applySettings()
            backdrop.track(sourceFrame: playerView.frame, coverageMaxX: ambientCoverageMaxX)
        } else if !wants, let backdrop = ambientBackdrop {
            backdrop.removeFromSuperview()
            ambientBackdrop = nil
        }
    }

    /// Side by side, the ambient glow stays in the player's column (fading out into the
    /// gutter before the transcript); stacked, it spans the page.
    private var ambientCoverageMaxX: CGFloat? {
        guard isSideBySideLayout else { return nil }
        return sideBySidePlayerArea.layoutFrame.maxX + Self.horizontalInset
    }

    @objc private func ambientVideoChangedElsewhere(_ notification: Notification) {
        updateAmbientVideo()
        updateKaraokeAccent()
    }

    /// Picks the karaoke fill for the loaded video. A cached color applies at once
    /// (no yellow flash when coming back to a clip); otherwise the thumbnail is
    /// fetched and the live marker crossfades to its hue.
    private func updateKaraokeAccent() {
        karaokeAccentTask?.cancel()
        karaokeAccentTask = nil
        guard ClipAmbientSettings.thumbnailHighlight, let videoID = loadedMedia?.videoID else {
            applyKaraokeHighlightColor(ClipThumbnailAccent.fallback, animated: false)
            return
        }
        if let cached = ClipThumbnailAccent.cachedColor(videoID: videoID) {
            applyKaraokeHighlightColor(cached, animated: false)
            return
        }
        karaokeAccentTask = Task { @MainActor [weak self] in
            let color = await ClipThumbnailAccent.color(videoID: videoID)
            guard !Task.isCancelled, let self, self.loadedMedia?.videoID == videoID,
                  ClipAmbientSettings.thumbnailHighlight else { return }
            self.applyKaraokeHighlightColor(color, animated: true)
        }
    }

    private func applyKaraokeHighlightColor(_ color: UIColor, animated: Bool) {
        guard color != karaokeHighlightColor else { return }
        karaokeHighlightColor = color
        guard let activeToken, rows.indices.contains(activeToken.sentence) else { return }
        let row = rows[activeToken.sentence]
        let range = row.tokenRanges.indices.contains(activeToken.token) ? row.tokenRanges[activeToken.token] : nil
        if animated {
            UIView.transition(with: row.textView, duration: 0.25, options: .transitionCrossDissolve) {
                self.setKaraoke(row: activeToken.sentence, range: range)
            }
        } else {
            setKaraoke(row: activeToken.sentence, range: range)
        }
    }

    /// Sliders in a half-height sheet; the glow above updates live.
    private func presentClipDetails() {
        guard let payload, presentedViewController == nil else { return }
        dismissCallout(animated: false)
        let sheet = ClipDetailsViewController.makeSheet(
            payload: payload,
            saveSummary: saveSummary,
            onSelectClip: { [weak self] clip in self?.openClipFromSameVideo(clip) },
            onPlayAll: { [weak self] clips in
                self?.playVideoClipsInFeed(clips, analyticsSource: ClipAnalytics.moreFromVideo, allowsExploring: true)
            },
            // A tag's or channel's list is exploring: only offered where exploring is allowed.
            onPlayFeed: (allowsExploring || linksFromDetails)
                ? { [weak self] clips, start, source in
                    self?.playVideoClipsInFeed(clips, startingAt: start, analyticsSource: source, allowsExploring: false)
                }
                : nil
        )
        present(sheet, animated: true)
    }

    /// "More From This Video" in Clip Details: closes the sheet and opens that clip on top of this one.
    private func openClipFromSameVideo(_ clip: ClipSummary) {
        dismiss(animated: true) { [weak self] in
            guard let self else { return }
            guard FreeClipAllowance.canPlay(clip.clipID) else {
                ProGate.presentPaywall(from: self, placement: .clip)
                return
            }
            FreeClipAllowance.grant(clip.clipID)
            let player = ClipPlayerViewController(clipID: clip.clipID, preview: clip)
            player.analyticsSource = ClipAnalytics.moreFromVideo
            player.allowsExploring = self.allowsExploring
            player.linksFromDetails = self.linksFromDetails
            if let navigationController = self.navigationController {
                navigationController.pushViewController(player, animated: true)
            } else {
                self.present(UINavigationController(rootViewController: player), animated: true)
            }
        }
    }

    /// "Play All" in Clip Details (the video's clips, in order), or clips picked from
    /// a tag's or channel's list: closes the sheet and plays them as a feed. A list's
    /// feed offers no way to explore further.
    private func playVideoClipsInFeed(
        _ clips: [ClipSummary],
        startingAt start: Int = 0,
        analyticsSource: String,
        allowsExploring: Bool
    ) {
        dismiss(animated: true) { [weak self] in
            guard let self else { return }
            self.playerView.pause()
            let feed = ClipFeedViewController(clips: clips, startingAt: start)
            feed.analyticsSource = analyticsSource
            feed.allowsExploring = self.allowsExploring && allowsExploring
            if let navigationController = self.navigationController {
                navigationController.pushViewController(feed, animated: true)
            } else {
                self.present(UINavigationController(rootViewController: feed), animated: true)
            }
        }
    }

    private func presentAmbientTuning() {
        guard presentedViewController == nil else { return }
        dismissCallout(animated: false)
        let nav = UINavigationController(rootViewController: ClipAmbientTuningViewController())
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.largestUndimmedDetentIdentifier = .medium
            sheet.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }

    #if DEBUG
    /// Popover slider that live-resizes the transcript. The options menu is rebuilt each time it
    /// opens, so its percentage subtitle stays current.
    private func presentTranscriptSizeSlider() {
        guard presentedViewController == nil else { return }
        dismissCallout(animated: false)
        let slider = ClipTextSizeSliderViewController { [weak self] scale, isFinal in
            guard let self else { return }
            // Several slider steps in one run-loop pass collapse into a single apply.
            self.pendingTranscriptScale = scale
            self.pendingTranscriptScaleIsFinal = self.pendingTranscriptScaleIsFinal || isFinal
            guard !self.transcriptScaleApplyScheduled else { return }
            self.transcriptScaleApplyScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.transcriptScaleApplyScheduled = false
                guard let pending = self.pendingTranscriptScale else { return }
                let final = self.pendingTranscriptScaleIsFinal
                self.pendingTranscriptScale = nil
                self.pendingTranscriptScaleIsFinal = false
                if final {
                    self.previewTranscriptScale = nil
                    ExperimentSettings.clipTranscriptScale = pending
                } else {
                    self.previewTranscriptScale = pending
                }
                self.applyTranscriptScale(final: final)
                // Neighbour pages defer anyway; only tell them once the drag ends.
                if final {
                    NotificationCenter.default.post(name: Self.textDisplayDidChange, object: self)
                }
            }
        }
        slider.modalPresentationStyle = .popover
        slider.preferredContentSize = CGSize(width: 320, height: 110)
        if let popover = slider.popoverPresentationController {
            // The options button belongs to the feed host, so anchor near the top-trailing corner.
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.maxX - 44, y: view.safeAreaInsets.top, width: 44, height: 44)
            popover.permittedArrowDirections = [.up]
            popover.delegate = slider
        }
        present(slider, animated: true)
    }
    #endif

    private func applyPlayerOrientation(portrait: Bool) {
        isPortraitLayout = portrait
        defer { updateAmbientVideo() }
        // Whether two columns fit depends on the clip's shape too.
        if let wants = wantsSideBySideLayout { isSideBySideLayout = wants }
        applyPlayerLayout()
        // Both shapes are rounded cards inset from the page edges.
        playerView.layer.cornerRadius = Self.playerCornerRadius
        playerView.layer.cornerCurve = .continuous
        playerView.clipsToBounds = true
        updateCaptionOverlayVisibility()
    }

    // MARK: - Shorts player detents

    /// Player height at each detent for the current page size, ascending. Full is
    /// the tallest that still clears the info row and transport bar, and never
    /// wider than the page minus its side insets.
    private func portraitDetentHeights() -> [(detent: PortraitDetent, height: CGFloat)]? {
        let pageHeight = transcriptPage.bounds.height
        let pageWidth = transcriptPage.bounds.width
        guard pageHeight > 0, pageWidth > 0 else { return nil }
        // Full clears the info row above, the grabber and transport bar below, and
        // may run nearly edge to edge.
        let widthCap = (pageWidth - Self.fullDetentSideInset * 2) * 16.0 / 9.0
        let belowPlayer = Self.resizeHandleHeight
            + safeInsets.bottom + Self.transportBarVerticalPadding * 2 + Self.transportButtonSize
        let full = max(0, min(widthCap, pageHeight - safeInsets.top - infoRowHeight - belowPlayer))
        // Compact and medium keep the page's side insets.
        let insetWidthCap = (pageWidth - Self.horizontalInset * 2) * 16.0 / 9.0
        let medium = min(pageHeight * Self.portraitMediumFraction, full, insetWidthCap)
        let small = min(pageHeight * Self.portraitSmallFraction, medium)
        let compact = min(pageHeight * Self.portraitCompactFraction, small)
        return [(.compact, compact), (.small, small), (.medium, medium), (.full, full)]
    }

    private func portraitHeight(for detent: PortraitDetent) -> CGFloat? {
        portraitDetentHeights()?.first { $0.detent == detent }?.height
    }

    /// Re-applies the current detent after the page size changes.
    private func updatePortraitPlayerHeight() {
        guard let height = portraitHeight(for: portraitDetent) else { return }
        if abs(portraitPlayerHeight.constant - height) > 0.5 {
            portraitPlayerHeight.constant = height
        }
        updateCaptionOverlayVisibility()
    }

    /// Follows the finger, with rubber-banding past the smallest and largest detents.
    private func dragPortraitPlayer(to proposed: CGFloat) {
        guard let heights = portraitDetentHeights(),
              let lower = heights.first?.height,
              let upper = heights.last?.height else { return }
        let height: CGFloat
        if proposed > upper {
            height = upper + (proposed - upper) * Self.detentRubberBand
        } else if proposed < lower {
            height = lower - (lower - proposed) * Self.detentRubberBand
        } else {
            height = proposed
        }
        let previous = portraitPlayerHeight.constant
        // Strictly passing a detent (opposite sides); leaving the one the drag started on doesn't count.
        if heights.contains(where: { (previous - $0.height) * (height - $0.height) < 0 }) {
            detentCrossHaptic.selectionChanged()
            detentCrossHaptic.prepare()
        }
        portraitPlayerHeight.constant = height
        transcriptPage.layoutIfNeeded()
        updateInnerInsets()
        updateCaptionOverlayVisibility()
    }

    /// Springs to `detent`; `velocity` (pt/s, + = taller) carries the drag into the spring.
    private func snapPortraitPlayer(to detent: PortraitDetent, velocity: CGFloat = 0) {
        guard let target = portraitHeight(for: detent) else { return }
        if detent != portraitDetent {
            detentLandHaptic.impactOccurred()
        }
        let changed = detent != portraitDetent
        portraitDetent = detent
        UserDefaults.standard.set(detent.rawValue, forKey: Self.portraitDetentKey)
        if changed {
            // Other open players (feed neighbours) take the same size.
            NotificationCenter.default.post(name: Self.portraitDetentDidChange, object: self)
        }
        let distance = target - portraitPlayerHeight.constant
        let relativeVelocity = abs(distance) > 1 ? velocity / distance : 0
        isResizingPlayer = true
        portraitPlayerHeight.constant = target
        UIView.animate(
            springDuration: 0.45,
            bounce: 0.12,
            initialSpringVelocity: relativeVelocity,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            self.transcriptPage.layoutIfNeeded()
            // Inside the animation so the transcript's offset glides with the player.
            self.updateInnerInsets()
            self.updateCaptionOverlayVisibility()
        } completion: { _ in
            self.isResizingPlayer = false
            // Keep the spoken line in view under the new player size.
            if self.isFollowingPlayback, let activeSentence = self.activeSentence {
                self.autoScroll(toRow: activeSentence, onlyIfNeeded: true)
            }
        }
    }

    /// VoiceOver adjustable: one detent taller (+1) or shorter (-1).
    private func stepPortraitDetent(by step: Int) {
        let all = PortraitDetent.allCases
        guard let index = all.firstIndex(of: portraitDetent) else { return }
        let next = min(max(index + step, 0), all.count - 1)
        guard next != index else { return }
        dismissCallout(animated: true)
        snapPortraitPlayer(to: all[next])
    }

    @objc private func resizeHandlePanned(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            isResizingPlayer = true
            resizeStartHeight = portraitPlayerHeight.constant
            detentCrossHaptic.prepare()
            detentLandHaptic.prepare()
            dismissCallout(animated: true)
            resizeHandle.setActive(true)
        case .changed:
            dragPortraitPlayer(to: resizeStartHeight + pan.translation(in: transcriptPage).y)
        case .ended, .cancelled, .failed:
            resizeHandle.setActive(false)
            let velocity = pan.state == .ended ? pan.velocity(in: transcriptPage).y : 0
            let projected = portraitPlayerHeight.constant + velocity * Self.detentProjectionSeconds
            let nearest = portraitDetentHeights()?
                .min { abs($0.height - projected) < abs($1.height - projected) }?
                .detent ?? portraitDetent
            snapPortraitPlayer(to: nearest, velocity: velocity)
        default:
            break
        }
    }

    // MARK: - Caption overlay

    /// Captions show over the Shorts player only near the full detent, where the
    /// transcript has little room; they fade in over the last stretch of the drag.
    private func updateCaptionOverlayVisibility() {
        var alpha: CGFloat = 0
        // Side by side, the transcript is always in view: no captions over the video.
        if isPortraitLayout, !isSideBySideLayout, let full = portraitHeight(for: .full), full > 0 {
            let progress = (portraitPlayerHeight.constant - (full - Self.captionFadeDistance)) / Self.captionFadeDistance
            alpha = min(max(progress, 0), 1)
        }
        if abs(captionOverlay.alpha - alpha) > 0.001 {
            captionOverlay.alpha = alpha
            // The captions replace the transcript at the full detent: cross-fade them.
            // Clip facts stay; they sit above the player, clear of the captions.
            scrollView.alpha = 1 - alpha
        }
        let captionsOnly = alpha > 0.99
        scrollView.accessibilityElementsHidden = captionsOnly
        captionOverlay.accessibilityElementsHidden = !captionsOnly
    }

    /// Spoken line with the words said so far at full strength; the English under it when shown.
    private func updateCaptionOverlay() {
        guard let ref = captionToken, rows.indices.contains(ref.sentence) else {
            captionOverlay.setLine(japanese: nil, spokenLength: 0, english: nil)
            return
        }
        let row = rows[ref.sentence]
        let spokenLength = row.tokenRanges.indices.contains(ref.token)
            ? row.tokenRanges[ref.token].map(NSMaxRange) ?? 0
            : 0
        captionOverlay.setLine(
            japanese: row.sentence.textJP,
            spokenLength: spokenLength,
            english: showsEnglish ? row.sentence.textEN : nil
        )
    }

    /// Outer pager: scrolled only by the handoff coordinator (inner overflow) and
    /// the seam chevron, like the dialogue lesson screen.
    private func configurePager() {
        outerScrollView.translatesAutoresizingMaskIntoConstraints = false
        outerScrollView.isPagingEnabled = true
        outerScrollView.showsVerticalScrollIndicator = false
        outerScrollView.showsHorizontalScrollIndicator = false
        outerScrollView.alwaysBounceVertical = false
        outerScrollView.bounces = true
        outerScrollView.isScrollEnabled = false
        outerScrollView.decelerationRate = .fast
        outerScrollView.delaysContentTouches = false
        outerScrollView.contentInsetAdjustmentBehavior = .never
        outerScrollView.clipsToBounds = true
        outerScrollView.backgroundColor = ExperimentPalette.pageBackground
        outerScrollView.delegate = self
        view.addSubview(outerScrollView)

        pagesStack.axis = .vertical
        pagesStack.alignment = .fill
        pagesStack.spacing = 0
        pagesStack.translatesAutoresizingMaskIntoConstraints = false
        outerScrollView.addSubview(pagesStack)
        [transcriptPage, highlightsPage].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            $0.backgroundColor = ExperimentPalette.pageBackground
            pagesStack.addArrangedSubview($0)
        }
        // Highlights page stays collapsed (one-page pager) until the clip has highlights.
        highlightsPage.isHidden = true
        highlightsPageHeight = highlightsPage.heightAnchor.constraint(equalTo: outerScrollView.frameLayoutGuide.heightAnchor)

        NSLayoutConstraint.activate([
            outerScrollView.topAnchor.constraint(equalTo: view.topAnchor),
            outerScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            outerScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            outerScrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            pagesStack.topAnchor.constraint(equalTo: outerScrollView.contentLayoutGuide.topAnchor),
            pagesStack.leadingAnchor.constraint(equalTo: outerScrollView.contentLayoutGuide.leadingAnchor),
            pagesStack.trailingAnchor.constraint(equalTo: outerScrollView.contentLayoutGuide.trailingAnchor),
            pagesStack.bottomAnchor.constraint(equalTo: outerScrollView.contentLayoutGuide.bottomAnchor),
            pagesStack.widthAnchor.constraint(equalTo: outerScrollView.frameLayoutGuide.widthAnchor),

            transcriptPage.heightAnchor.constraint(equalTo: outerScrollView.frameLayoutGuide.heightAnchor),
        ])
    }

    /// Insets are managed by hand (`updateInnerInsets`): top clears the
    /// transport bar, bottom clears the home indicator and seam chevron.
    private func configureInnerScrollView(_ inner: UIScrollView) {
        inner.translatesAutoresizingMaskIntoConstraints = false
        inner.alwaysBounceVertical = true
        inner.delaysContentTouches = false
        inner.contentInsetAdjustmentBehavior = .never
        inner.topEdgeEffect.style = .soft
        inner.topEdgeEffect.isHidden = false
        inner.bottomEdgeEffect.style = .soft
        inner.bottomEdgeEffect.isHidden = false
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateSideBySideLayoutIfNeeded()
        keepOuterPagerOnPageAcrossResize()
        updateInnerInsets()
        updateSeamChevron()
    }

    private var lastOuterPagerHeight: CGFloat = 0

    /// The outer offset is `page × height`, so a rotation or window resize on the
    /// highlights page would leave it straddling the seam: put it back on its page.
    private func keepOuterPagerOnPageAcrossResize() {
        let height = outerScrollView.bounds.height
        guard height > 0 else { return }
        defer { lastOuterPagerHeight = height }
        guard lastOuterPagerHeight > 0, abs(height - lastOuterPagerHeight) > 0.5,
              handoffCoordinator?.isAnimatingPageSnap != true else { return }
        outerScrollView.layoutIfNeeded()
        handoffCoordinator?.settleOnPage(activePage)
    }

    /// Clip facts row between the nav bar and the player's top edge.
    private var infoRowHeight: CGFloat {
        if isInFeed || isOnboardingStage { return Self.infoRowBottomPadding }
        return Self.infoRowTopPadding + ceil(clipInfoLabel.font.lineHeight) + Self.infoRowBottomPadding
    }

    private func updateInnerInsets() {
        let safeBottom = safeInsets.bottom
        let safeTop = safeInsets.top
        if let onboardingRecenterBottom, onboardingRecenterBottom.constant != -(safeBottom + 8) {
            onboardingRecenterBottom.constant = -(safeBottom + 8)
        }
        let playerTopInset = safeTop + infoRowHeight
        if playerTop.constant != playerTopInset {
            playerTop.constant = playerTopInset
        }
        if sideBySidePlayerAreaTop.constant != playerTopInset {
            sideBySidePlayerAreaTop.constant = playerTopInset
        }
        // Side by side, the transcript column starts under the nav bar.
        if sideBySideTranscriptTop.constant != safeTop {
            sideBySideTranscriptTop.constant = safeTop
        }
        updateSideBySidePlayerSize()
        if isPortraitLayout, !isSideBySideLayout, !isResizingPlayer {
            updatePortraitPlayerHeight()
        }
        if let ambientBackdrop {
            transcriptPage.layoutIfNeeded()
            ambientBackdrop.track(sourceFrame: playerView.frame, coverageMaxX: ambientCoverageMaxX)
        }
        let pairs: [(UIScrollView, UIEdgeInsets)] = [
            // Transcript's frame starts under the player; its first line rests just
            // below the fade. It scrolls under the bottom transport bar (which also
            // holds the seam chevron).
            (scrollView, UIEdgeInsets(
                top: Self.transcriptFadeHeight,
                left: 0,
                bottom: safeBottom + (isOnboardingStage ? 0 : Self.transportBarVerticalPadding * 2 + Self.transportButtonSize) + 16,
                right: 0
            )),
            // Dialogue highlights page: clear the nav bar, the resting up-chevron, and a 4 pt band.
            (highlightsScrollView, UIEdgeInsets(
                top: safeTop + Self.seamChevronSize + 4,
                left: 0,
                bottom: safeBottom + 16,
                right: 0
            )),
        ]
        let buttonsBottom = -(safeBottom + Self.transportBarVerticalPadding)
        if transportButtonsBottom.constant != buttonsBottom {
            transportButtonsBottom.constant = buttonsBottom
        }
        // With highlights, the page chevron takes the bar's center slot (as in the dialogue lesson).
        elapsedLabel.isHidden = hasHighlightsPage
        for (inner, insets) in pairs {
            guard inner.contentInset != insets else { continue }
            let topDelta = insets.top - inner.contentInset.top
            inner.contentInset = insets
            inner.verticalScrollIndicatorInsets = insets
            // Keep lines where they were when an inset first applies or changes.
            if inner === scrollView, !inner.isDragging, !inner.isDecelerating {
                inner.contentOffset.y -= topDelta
            }
        }
    }

    private func installHandoffCoordinator() {
        let coordinator = NestedVerticalScrollHandoffCoordinator(
            outerScrollView: outerScrollView,
            innerScrollViews: [scrollView, highlightsScrollView],
            pageCommitThreshold: Self.pageCommitThreshold,
            velocityThreshold: Self.pageVelocityThreshold,
            pageTransitionResistance: Self.pageTransitionResistance
        )
        coordinator.forwardingDelegate = self
        coordinator.onPageTransitionProgressChanged = { [weak self] _ in
            self?.updateSeamChevron()
        }
        coordinator.onPageChanged = { [weak self] page in
            self?.pageDidChange(to: page)
        }
        handoffCoordinator = coordinator
    }

    /// The player scrolls off with page 0, and YouTube doesn't allow playing a
    /// video the user can't see: pause on the way to highlights, resume on return.
    private func pageDidChange(to page: Int) {
        guard page != activePage else { return }
        activePage = page
        topScrollEdgeInteraction.scrollView = page == 0 ? scrollView : highlightsScrollView
        dismissCallout(animated: true)
        if page == 0 {
            if resumeOnTranscriptPage { playerView.play() }
            resumeOnTranscriptPage = false
        } else {
            analyticsVisit?.noteHighlightsViewed()
            resumeOnTranscriptPage = playerView.isPlaying
            playerView.pause()
        }
    }

    // MARK: - Seam chevron

    private func configureSeamChevron() {
        var config = UIButton.Configuration.plain()
        config.baseForegroundColor = .secondaryLabel
        config.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12)
        seamChevron.configuration = config
        seamChevron.translatesAutoresizingMaskIntoConstraints = false
        seamChevron.alpha = 0
        seamChevron.isUserInteractionEnabled = false
        seamChevron.addInteraction(seamScrollEdgeInteraction)
        applySeamChevronDirection(pointsUp: false)
        seamChevron.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.handoffCoordinator?.snapToPage(self.seamPointsUp ? 0 : 1)
        }, for: .primaryActionTriggered)
        view.addSubview(seamChevron)

        seamChevronCenterY = seamChevron.centerYAnchor.constraint(equalTo: view.topAnchor)
        NSLayoutConstraint.activate([
            seamChevron.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            seamChevronCenterY,
            seamChevron.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.seamChevronSize),
            seamChevron.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.seamChevronSize),
        ])
    }

    /// The chevron tracks the page seam along a rail: bottom of the screen while
    /// the transcript shows, just under the transport bar on the highlights page.
    private func updateSeamChevron() {
        let pageHeight = outerScrollView.bounds.height
        guard hasHighlightsPage, pageHeight > 0 else {
            seamChevron.alpha = 0
            seamChevron.isUserInteractionEnabled = false
            seamScrollEdgeInteraction.scrollView = nil
            return
        }
        let seamViewportY = pageHeight - outerScrollView.contentOffset.y
        let travel = 1 - min(max(seamViewportY / pageHeight, 0), 1)
        let topRest = safeInsets.top + Self.seamChevronSize / 2
        // Same row as the transport buttons' centers (dialogue: safe bottom − 33).
        let bottomRest = view.bounds.height - safeInsets.bottom
            - Self.transportBarVerticalPadding - Self.transportButtonSize / 2
        let centerY = bottomRest + (topRest - bottomRest) * travel
        if abs(seamChevronCenterY.constant - centerY) > 0.25 {
            seamChevronCenterY.constant = centerY
        }
        seamChevron.alpha = 1
        seamChevron.isUserInteractionEnabled = true

        let pointsUp = seamViewportY < pageHeight * 0.5
        if pointsUp != seamPointsUp {
            seamPointsUp = pointsUp
            applySeamChevronDirection(pointsUp: pointsUp)
        }
        seamScrollEdgeInteraction.edge = pointsUp ? .top : .bottom
        seamScrollEdgeInteraction.scrollView = pointsUp ? highlightsScrollView : scrollView
        seamChevron.accessibilityLabel = pointsUp ? "Back to transcript" : "Show highlights"
    }

    private func applySeamChevronDirection(pointsUp: Bool) {
        seamChevron.setImage(
            UIImage(
                systemName: pointsUp ? "chevron.compact.up" : "chevron.compact.down",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: Self.seamChevronPointSize, weight: .medium)
            ),
            for: .normal
        )
    }

    /// Bottom bar like the dialogue lesson: back 5 seconds on the left, play on the
    /// right, and the page chevron (or elapsed time) between them. The bar hosts
    /// the scroll-edge interaction, so the transcript softens around the glass buttons.
    private func configureTransportBar() {
        transportBar.translatesAutoresizingMaskIntoConstraints = false
        transportBar.backgroundColor = .clear
        transportBar.addInteraction(transportEdgeInteraction)
        transportEdgeInteraction.scrollView = scrollView
        transcriptPage.addSubview(transportBar)

        skipBackButton.addAction(UIAction { [weak self] _ in self?.skipBackTapped() }, for: .primaryActionTriggered)
        playPauseButton.addAction(UIAction { [weak self] _ in self?.playPauseTapped() }, for: .primaryActionTriggered)
        highlightsButton.addAction(UIAction { [weak self] _ in self?.presentHighlightsSheet() }, for: .primaryActionTriggered)
        highlightsButton.translatesAutoresizingMaskIntoConstraints = false
        highlightsButton.isHidden = true
        recenterButton.addAction(UIAction { [weak self] _ in
            self?.resumeFollowingPlayback(scroll: true)
        }, for: .primaryActionTriggered)
        recenterButton.translatesAutoresizingMaskIntoConstraints = false
        recenterButton.alpha = 0
        recenterButton.transform = Self.recenterHiddenTransform
        recenterButton.isUserInteractionEnabled = false
        recenterButton.accessibilityElementsHidden = true

        elapsedLabel.translatesAutoresizingMaskIntoConstraints = false
        elapsedLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        elapsedLabel.textColor = .secondaryLabel
        elapsedLabel.textAlignment = .center

        speedButton.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in
                completion(self?.speedMenuElements() ?? [])
            },
        ])
        updateSpeedButton()

        transportBar.addSubview(speedButton)
        transportBar.addSubview(skipBackButton)
        transportBar.addSubview(elapsedLabel)
        transportBar.addSubview(playPauseButton)
        transportBar.addSubview(highlightsButton)
        // Over the transcript, above the bar's center (the elapsed time / page chevron).
        transcriptPage.addSubview(recenterButton)
        setTransportEnabled(false)

        let size = Self.transportButtonSize
        // Kept above the home indicator in updateInnerInsets (pages live in a scroll view,
        // so the safe area is applied by hand).
        transportButtonsBottom = skipBackButton.bottomAnchor.constraint(
            equalTo: transportBar.bottomAnchor,
            constant: -Self.transportBarVerticalPadding
        )
        NSLayoutConstraint.activate([
            transportBar.bottomAnchor.constraint(equalTo: transcriptPage.bottomAnchor),
            transportBar.leadingAnchor.constraint(equalTo: transcriptPage.leadingAnchor),
            transportBar.trailingAnchor.constraint(equalTo: transcriptPage.trailingAnchor),
            transportBar.topAnchor.constraint(equalTo: skipBackButton.topAnchor, constant: -Self.transportBarVerticalPadding),

            speedButton.centerYAnchor.constraint(equalTo: skipBackButton.centerYAnchor),
            speedButton.widthAnchor.constraint(equalToConstant: size),
            speedButton.heightAnchor.constraint(equalToConstant: size),

            skipBackButton.leadingAnchor.constraint(equalTo: speedButton.trailingAnchor, constant: 12),
            transportButtonsBottom,
            skipBackButton.widthAnchor.constraint(equalToConstant: size),
            skipBackButton.heightAnchor.constraint(equalToConstant: size),

            playPauseButton.centerYAnchor.constraint(equalTo: skipBackButton.centerYAnchor),
            playPauseButton.widthAnchor.constraint(equalToConstant: size),
            playPauseButton.heightAnchor.constraint(equalToConstant: size),

            highlightsButton.trailingAnchor.constraint(equalTo: playPauseButton.leadingAnchor, constant: -12),
            highlightsButton.centerYAnchor.constraint(equalTo: skipBackButton.centerYAnchor),
            highlightsButton.widthAnchor.constraint(equalToConstant: size),
            highlightsButton.heightAnchor.constraint(equalToConstant: size),

            recenterButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 40),

            elapsedLabel.centerYAnchor.constraint(equalTo: skipBackButton.centerYAnchor),
        ])
    }

    private func setTransportEnabled(_ enabled: Bool) {
        skipBackButton.isEnabled = enabled
        speedButton.isEnabled = enabled
        playPauseButton.isEnabled = enabled
    }

    private func updatePlayPauseButton() {
        let playing = playerView.isPlaying
        guard playing != shownPlaying else { return }
        shownPlaying = playing
        playPauseButton.setSymbol(playing ? "pause.fill" : "play.fill")
        playPauseButton.accessibilityLabel = playing ? "Pause" : "Play"
        if playing { dismissCallout(animated: true) }
    }

    // MARK: - Options menu

    private func configureOptionsMenu() {
        let menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in
                completion(self?.optionsMenuElements() ?? [])
            },
        ])
        let options = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: menu)
        options.accessibilityLabel = "Options"
        // Feed pages hand only the menu to their host, which adds its own search button.
        navigationItem.rightBarButtonItems = allowsExploring
            ? [options, ClipExplorerViewController.searchBarItem(pushingFrom: self)]
            : [options]
    }

    /// What a save keeps for the saved list: the list row this clip opened from, else
    /// the same fields from its payload (a deep link). Nil until either is here.
    private var saveSummary: ClipSummary? {
        preview ?? payload.map(ClipSummary.init(payload:))
    }

    /// Save Clip / Saved. Nil when signed out or nothing is loaded to save yet.
    private func saveMenuElement() -> UIMenuElement? {
        let store = SavedClipStore.shared
        guard store.isAvailable, let summary = saveSummary else { return nil }
        let saved = store.isSaved(clipID)
        let action = UIAction(
            title: saved ? "Saved" : "Save Clip",
            image: UIImage(systemName: saved ? "bookmark.fill" : "bookmark"),
            state: saved ? .on : .off
        ) { _ in
            store.toggle(summary, from: .menu)
        }
        return UIMenu(options: .displayInline, children: [action])
    }

    private func optionsMenuElements() -> [UIMenuElement] {
        let furigana = UIAction(
            title: "Furigana",
            image: UIImage(systemName: "textformat.size"),
            state: showsFurigana ? .on : .off
        ) { [weak self] _ in
            self?.toggleFurigana()
        }
        let loop = UIAction(
            title: "Loop clip",
            image: UIImage(systemName: "repeat"),
            state: loopsClip ? .on : .off
        ) { [weak self] _ in
            self?.loopsClip.toggle()
        }
        let english = UIAction(
            title: "English",
            image: UIImage(systemName: "character.bubble"),
            attributes: rows.contains { $0.englishLabel != nil } ? [] : .disabled,
            state: showsEnglish ? .on : .off
        ) { [weak self] _ in
            self?.toggleEnglish()
        }
        let wordTapPauses = UIAction(
            title: "Pause on Word Tap",
            image: UIImage(systemName: "hand.tap"),
            state: Self.wordTapPauses ? .on : .off
        ) { _ in
            Self.wordTapPauses.toggle()
        }
        let youTubeControls = UIAction(
            title: "YouTube controls",
            image: UIImage(systemName: "slider.horizontal.below.rectangle"),
            state: playerView.showsControls ? .on : .off
        ) { [weak self] _ in
            guard let self else { return }
            let shows = !self.playerView.showsControls
            Self.showsYouTubeControls = shows
            self.playerView.setShowsControls(shows)
        }
        let highlightsSheet = UIAction(
            title: "Highlights in sheet",
            image: UIImage(systemName: "rectangle.bottomthird.inset.filled"),
            state: Self.highlightsInSheet ? .on : .off
        ) { [weak self] _ in
            guard let self else { return }
            Self.highlightsInSheet.toggle()
            if let payload = self.payload { self.installHighlights(payload) }
        }
        var elements: [UIMenuElement] = [saveMenuElement()].compactMap { $0 }
        elements.append(UIMenu(options: .displayInline, children: [furigana, english, loop, wordTapPauses, youTubeControls]))
        let ambient = UIAction(
            title: "Ambient backdrop",
            image: UIImage(systemName: "sparkles.tv"),
            state: ClipAmbientSettings.isEnabled ? .on : .off
        ) { _ in
            ClipAmbientSettings.isEnabled.toggle()
        }
        let thumbnailHighlight = UIAction(
            title: "Highlight from thumbnail",
            image: UIImage(systemName: "paintpalette"),
            state: ClipAmbientSettings.thumbnailHighlight ? .on : .off
        ) { _ in
            ClipAmbientSettings.thumbnailHighlight.toggle()
        }
        // In the feed, highlights are always a sheet.
        var experiments: [UIMenuElement] = (isInFeed ? [] : [highlightsSheet])
            + [ambient, thumbnailHighlight]
        #if DEBUG
        experiments.append(UIAction(
            title: "Tune ambient…",
            image: UIImage(systemName: "slider.horizontal.3")
        ) { [weak self] _ in
            self?.presentAmbientTuning()
        })
        if traitCollection.userInterfaceIdiom == .pad {
            let percent = Int((ExperimentSettings.clipTranscriptScale * 100).rounded())
            experiments.append(UIAction(
                title: "Transcript Size…",
                subtitle: "\(percent)%",
                image: UIImage(systemName: "textformat.size")
            ) { [weak self] _ in
                self?.presentTranscriptSizeSlider()
            })
        }
        #endif
        elements.append(UIMenu(title: "Experiments", options: .displayInline, children: experiments))
        // For a player that's stuck or blank (it also reloads itself when it can tell).
        let reload = UIAction(title: "Reload Video", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in
            self?.reloadVideo()
        }
        var footer: [UIMenuElement] = [reload]
        if payload != nil {
            // Title, channel, and the Open in YouTube link live on the details sheet.
            let details = UIAction(title: "Clip Details", image: UIImage(systemName: "info.circle")) { [weak self] _ in
                self?.presentClipDetails()
            }
            footer.insert(details, at: 0)
        }
        elements.append(UIMenu(options: .displayInline, children: footer))
        return elements
    }

    private static func rateTitle(_ rate: Double) -> String {
        rate == 1 ? "Normal" : String(format: "%.1f×", rate)
    }

    // MARK: - Speed

    /// Fastest first, like the system's playback speed menus.
    private func speedMenuElements() -> [UIMenuElement] {
        let current = Self.preferredPlaybackRate
        let speeds = Self.playbackRates.reversed().map { rate in
            UIAction(
                title: Self.rateTitle(rate),
                state: abs(rate - current) < 0.01 ? .on : .off
            ) { [weak self] _ in
                self?.setPlaybackRate(rate)
            }
        }
        return [UIMenu(title: "Playback Speed", options: .displayInline, children: speeds)]
    }

    private func setPlaybackRate(_ rate: Double) {
        let changed = abs(rate - Self.preferredPlaybackRate) > 0.01
        Self.preferredPlaybackRate = rate
        playerView.setPlaybackRate(rate)
        updateSpeedButton()
        guard changed else { return }
        Analytics.track(.playbackSpeedChanged, ["speed": rate, "clip_id": clipID])
    }

    /// Feed pages built before the speed changed on another clip catch up when they play.
    private func applyPreferredPlaybackRate() {
        let rate = Self.preferredPlaybackRate
        playerView.preferredPlaybackRate = rate
        if playerView.isReady, abs(playerView.playbackRate - rate) > 0.01 {
            playerView.setPlaybackRate(rate)
        }
        updateSpeedButton()
    }

    private func updateSpeedButton() {
        let rate = Self.preferredPlaybackRate
        let title = String(format: "%.1fx", rate)
        speedButton.configuration?.attributedTitle = AttributedString(
            title,
            attributes: AttributeContainer([
                .font: UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .semibold),
            ])
        )
        speedButton.accessibilityLabel = "Playback speed"
        speedButton.accessibilityValue = Self.rateTitle(rate)
    }

    /// Clip menu → Reload Video. Refetches the clip too if it never loaded.
    private func reloadVideo() {
        guard payload != nil else {
            load()
            return
        }
        // Clears a YouTube error message; the reload reports again if it still fails.
        statusLabel.text = nil
        playerView.reload()
    }

    // MARK: - Loading

    private func load() {
        loadFailed = false
        if let preloadedPayload, preloadedPayload.clipID == clipID {
            apply(preloadedPayload)
            return
        }
        spinner.startAnimating()
        statusLabel.text = nil
        Task { [weak self] in
            do {
                let payload = try await ContentCMSClient.fetchClip(id: self?.clipID ?? "")
                self?.apply(payload)
            } catch {
                guard let self else { return }
                self.spinner.stopAnimating()
                // applyPreview() already started the YouTube video from the list
                // row; only the transcript fetch failed (e.g. a 401). Stop the
                // video and controls so it isn't playing behind the error, and
                // keep the feed from autoplaying it when this page is current.
                self.loadFailed = true
                self.playerView.pause()
                self.setTransportEnabled(false)
                self.statusLabel.text = "Couldn’t load this clip.\n\(error.localizedDescription)"
            }
        }
    }

    private func apply(_ payload: ClipPayload) {
        self.payload = payload
        spinner.stopAnimating()
        // Opened without a list row (e.g. by id): show the video's title once known.
        if title == clipID, let videoTitle = payload.media.title { title = videoTitle }
        if payload.media.isPortrait != isPortraitLayout {
            applyPlayerOrientation(portrait: payload.media.isPortrait)
        }
        // A deprecated clip's video may be gone: keep the transcript (lookups,
        // breakdowns, highlights still work) but never play it.
        let playable = !payload.isDeprecated
        if playable {
            loadPlayer(videoID: payload.media.videoID, startSec: payload.media.startSec)
        } else {
            playerView.pause()
            unavailableLabel.text = "This video is no longer available.\nThe transcript is still here."
            unavailableLabel.isHidden = false
            playerView.bringSubviewToFront(unavailableLabel)
        }
        buildRows(payload)
        updateClipInfo(payload)
        // Lines fade in under the already-placed player instead of popping.
        stack.alpha = 0
        UIView.animate(withDuration: 0.25) { self.stack.alpha = 1 }
        setTransportEnabled(playable)
        guard playable else { return }
        updateElapsed(at: payload.media.startSec)
        startDisplayLink()
    }

    /// e.g. "0:42 · 8 lines · 5 vocab · 2 grammar" (highlight counts only when present).
    private func updateClipInfo(_ payload: ClipPayload) {
        var parts = [
            Self.formatTime(max(0, payload.media.endSec - payload.media.startSec)),
            Self.counted(payload.sentences.count, "line", "lines"),
        ]
        let vocabCount = payload.highlights?.vocabulary?.count ?? 0
        if vocabCount > 0 { parts.append("\(vocabCount) vocab") }
        let grammarCount = payload.highlights?.grammarPatterns?.count ?? 0
        if grammarCount > 0 { parts.append("\(grammarCount) grammar") }
        if let level = payload.jlptLevel { parts.append("N\(level)") }
        setClipInfo(parts)
    }

    private func setClipInfo(_ parts: [String]) {
        clipInfoLabel.text = parts.joined(separator: " · ")
        clipInfoLabel.accessibilityLabel = "Clip length \(parts.joined(separator: ", "))"
    }

    private static func counted(_ count: Int, _ singular: String, _ plural: String) -> String {
        "\(count) \(count == 1 ? singular : plural)"
    }

    private func buildRows(_ payload: ClipPayload) {
        rows.forEach { $0.container.removeFromSuperview() }
        rows = []
        timeline = []

        var tokensBySentence: [Int: [ClipPayload.Token]] = [:]
        for token in payload.tokens.sorted(by: { $0.position < $1.position }) {
            tokensBySentence[token.sentenceIndex, default: []].append(token)
        }

        for (rowIndex, sentence) in payload.sentences.enumerated() {
            let tokens = tokensBySentence[sentence.index] ?? []
            let mapped = Self.mapTokens(tokens.map(\.surface), onto: sentence.textJP)

            let timeButton = UIButton(type: .system)
            var timeConfig = UIButton.Configuration.plain()
            timeConfig.title = Self.formatTime(sentence.startSec)
            // Vertical padding makes the small timestamp an easier tap target.
            timeConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0)
            timeConfig.baseForegroundColor = .tertiaryLabel
            timeConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var updated = attributes
                updated.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
                return updated
            }
            timeButton.configuration = timeConfig
            timeButton.contentHorizontalAlignment = .leading
            timeButton.accessibilityLabel = "Play from \(Self.formatTime(sentence.startSec))"
            timeButton.addAction(UIAction { [weak self] _ in self?.playSentence(rowIndex) }, for: .primaryActionTriggered)

            let textView = LyricsInsetUnderlineTextView()
            textView.translatesAutoresizingMaskIntoConstraints = false
            textView.tintColor = .clear
            textView.isScrollEnabled = false
            textView.tokenSelectionAppearance = .definitionTip
            textView.tokenSpacing = Self.tokenSpacing
            textView.plainLineSpacing = Self.plainLineSpacing
            textView.onWordTapped = { [weak self] surface, _, tokenIndex in
                self?.wordTapped(surface: surface, tokenIndex: tokenIndex, row: rowIndex)
            }

            var englishLabel: UILabel?
            if let english = sentence.textEN?.trimmingCharacters(in: .whitespacesAndNewlines), !english.isEmpty {
                let label = UILabel()
                label.text = english
                label.font = englishFont()
                label.adjustsFontForContentSizeCategory = true
                label.textColor = .secondaryLabel
                label.numberOfLines = 0
                label.isHidden = !showsEnglish
                englishLabel = label
            }

            // The text view keeps a leading inset so readings at the line start are
            // not clipped. Let that inset hang outside the column instead of
            // indenting the Japanese past the timestamp and English.
            let textHost = UIView()
            textHost.addSubview(textView)
            let textLeading = textView.leadingAnchor.constraint(equalTo: textHost.leadingAnchor)
            NSLayoutConstraint.activate([
                textLeading,
                textView.trailingAnchor.constraint(equalTo: textHost.trailingAnchor),
                textView.topAnchor.constraint(equalTo: textHost.topAnchor),
                textView.bottomAnchor.constraint(equalTo: textHost.bottomAnchor),
            ])

            // The column stretches its rows to full width; host the timestamp so only
            // its text is tappable, not the empty space to the right of it.
            let timeHost = UIView()
            timeButton.translatesAutoresizingMaskIntoConstraints = false
            timeHost.addSubview(timeButton)
            NSLayoutConstraint.activate([
                timeButton.leadingAnchor.constraint(equalTo: timeHost.leadingAnchor),
                timeButton.trailingAnchor.constraint(lessThanOrEqualTo: timeHost.trailingAnchor),
                timeButton.topAnchor.constraint(equalTo: timeHost.topAnchor),
                timeButton.bottomAnchor.constraint(equalTo: timeHost.bottomAnchor),
            ])

            let textColumn = UIStackView(arrangedSubviews: [timeHost, textHost] + [englishLabel].compactMap { $0 })
            textColumn.axis = .vertical
            textColumn.alignment = .fill
            textColumn.spacing = 4
            // The timestamp's bottom padding already separates it from the line.
            textColumn.setCustomSpacing(0, after: timeHost)

            let breakdownButton = UIButton(type: .system)
            var chevronConfig = UIButton.Configuration.plain()
            chevronConfig.image = UIImage(
                systemName: "chevron.right",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            )
            chevronConfig.baseForegroundColor = .tertiaryLabel
            breakdownButton.configuration = chevronConfig
            breakdownButton.accessibilityLabel = "Break down this line"
            breakdownButton.translatesAutoresizingMaskIntoConstraints = false
            breakdownButton.setContentHuggingPriority(.required, for: .horizontal)
            breakdownButton.setContentCompressionResistancePriority(.required, for: .horizontal)
            breakdownButton.addAction(UIAction { [weak self] _ in self?.openBreakdown(rowIndex) }, for: .primaryActionTriggered)
            NSLayoutConstraint.activate([
                breakdownButton.widthAnchor.constraint(equalToConstant: 44),
                breakdownButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            ])

            // Onboarding keeps to words: no line breakdowns.
            let container = UIStackView(arrangedSubviews: isOnboardingStage ? [textColumn] : [textColumn, breakdownButton])
            container.axis = .horizontal
            container.alignment = .center
            container.spacing = 4
            stack.addArrangedSubview(container)

            let row = Row(
                sentence: sentence,
                container: container,
                textView: textView,
                textLeading: textLeading,
                englishLabel: englishLabel,
                tokenRanges: mapped.ranges,
                japaneseTokens: mapped.japaneseTokens,
                textCache: RowTextCache(
                    sentence: sentence.textJP,
                    japaneseTokens: mapped.japaneseTokens,
                    // Use the original ranges. Display tokens can merge plural suffixes.
                    readings: zip(mapped.ranges, tokens).map { ($0, $1.reading) }
                ),
                builtScale: transcriptScale
            )
            configureText(row)
            rows.append(row)

            for (tokenIndex, token) in tokens.enumerated() {
                timeline.append(TimedToken(
                    ref: TokenRef(sentence: rowIndex, token: tokenIndex),
                    start: token.startSec,
                    end: token.endSec
                ))
            }
        }
        timeline.sort { $0.start < $1.start }
        activeToken = nil
        activeSentence = nil
        appliedTranscriptScale = transcriptScale
        captionToken = nil
        updateCaptionOverlay()
        updateRowEmphasis()
        installHighlights(payload)
    }

    // MARK: - Highlights

    /// Shows the highlights page (second pager page) when the clip has highlights.
    private func installHighlights(_ payload: ClipPayload) {
        let highlights = payload.learningHighlights
        let hasHighlights = !highlights.isEmpty
        let usesSheet = Self.highlightsInSheet || isInFeed
        hasHighlightsPage = hasHighlights && !usesSheet && !isOnboardingStage
        highlightsButton.isHidden = !(hasHighlights && usesSheet) || isOnboardingStage
        if hasHighlightsPage {
            highlightsView.configure(highlights: highlights)
        }
        highlightsPage.isHidden = !hasHighlightsPage
        highlightsPageHeight.isActive = hasHighlightsPage
        view.layoutIfNeeded()
        if !hasHighlightsPage, activePage != 0 {
            handoffCoordinator?.settleOnPage(0)
            pageDidChange(to: 0)
        }
        updateInnerInsets()
        updateSeamChevron()
    }

    private func presentHighlightsSheet() {
        guard let payload, presentedViewController == nil else { return }
        ensureStandaloneVisit()
        analyticsVisit?.noteHighlightsViewed()
        dismissCallout(animated: false)
        playerView.pause()
        let sheet = ClipHighlightsSheetViewController(highlights: payload.learningHighlights)
        sheet.onSelectVocabulary = { [weak self, weak sheet] word in
            guard let self, let sheet else { return }
            // Layer the dictionary over the highlights so closing it returns there.
            let sentence = self.rows.first { $0.sentence.textJP.contains(word) }?.sentence
            WordDictionaryDetailSheetPresenter.present(
                surface: word,
                sentence: sentence?.textJP,
                glossFraming: .word,
                lineEnglish: sentence?.textEN,
                ranksSenses: true,
                analyticsSource: ClipAnalytics.clip,
                vocabularySource: self.vocabularySource(for: sentence),
                from: sheet
            )
        }
        sheet.onSelectGrammar = { [weak self, weak sheet] pattern in
            // Pushes inside the sheet's own navigation controller.
            guard let self, let sheet else { return }
            self.presentGrammar(pattern, from: sheet)
        }
        let nav = UINavigationController(rootViewController: sheet)
        if let presentation = nav.sheetPresentationController {
            presentation.detents = [.medium(), .large()]
            presentation.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }

    private func presentVocabulary(_ word: String) {
        dismissCallout(animated: false)
        // Context: the first line that contains the word, when there is one.
        let sentence = rows.first { $0.sentence.textJP.contains(word) }?.sentence
        playerView.pause()
        WordDictionaryDetailSheetPresenter.present(
            surface: word,
            sentence: sentence?.textJP,
            glossFraming: .word,
            lineEnglish: sentence?.textEN,
            ranksSenses: true,
            analyticsSource: ClipAnalytics.clip,
            vocabularySource: vocabularySource(for: sentence),
            from: self
        )
    }

    private func presentGrammar(_ pattern: DialogueGrammarPatternRef, from presenter: UIViewController? = nil) {
        guard let payload else { return }
        dismissCallout(animated: false)
        playerView.pause()
        let lines = payload.scenarioLines
        GrammarPatternDetailPresenter.push(
            pattern: pattern,
            catalogPattern: payload.teachingPattern(for: pattern),
            spokenLines: lines,
            request: GeminiGrammarUsage.request(for: pattern, in: lines),
            from: presenter ?? self
        )
    }

    private func configureText(_ row: Row) {
        let cache = row.textCache
        row.textView.configure(
            sentence: row.sentence.textJP,
            lyricFont: lyricFont,
            tokens: cache.tokens,
            lookupSurfaces: cache.lookupSurfaces,
            showsFurigana: showsFurigana,
            applyRuby: showsFurigana
                ? { JapaneseFuriganaBuilder.applyFurigana(to: $0, text: $1, font: $2, annotations: cache.furigana(for: $1)) }
                : nil,
            // CMS (or tokenizer) tokens are real words: a one-word line like 正解 must not
            // be split into per-character taps.
            preservesTokenBoundaries: true
        )
        // The inset depends on font size and furigana, so refresh it every time.
        row.textLeading.constant = -row.textView.textContainerInset.left
    }

    /// Surfaces located left to right in `text` (same rule as DialogueTokenSync).
    static func mapTokens(
        _ surfaces: [String],
        onto text: String
    ) -> (ranges: [NSRange?], japaneseTokens: [JapaneseToken]?) {
        var searchStart = text.startIndex
        var ranges: [NSRange?] = []
        var japaneseTokens: [JapaneseToken] = []
        var complete = !surfaces.isEmpty
        for surface in surfaces {
            let trimmed = surface.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let range = text.range(of: trimmed, range: searchStart..<text.endIndex) else {
                ranges.append(nil)
                complete = false
                continue
            }
            ranges.append(NSRange(range, in: text))
            // 私|たち reads as one word, but the token gap split it (and the
            // reading over 私 made the hole look worse). Join the plural suffix
            // to its noun for display and taps; karaoke keeps `ranges`.
            if Self.pluralSuffixes.contains(trimmed),
               let previous = japaneseTokens.last,
               previous.range.upperBound == range.lowerBound {
                let joined = previous.range.lowerBound..<range.upperBound
                japaneseTokens[japaneseTokens.count - 1] = JapaneseToken(text: String(text[joined]), range: joined)
            } else {
                japaneseTokens.append(JapaneseToken(text: trimmed, range: range))
            }
            searchStart = range.upperBound
        }
        return (ranges, complete ? japaneseTokens : nil)
    }

    /// Suffixes that make one word with the noun before them (私たち, 子供達).
    private static let pluralSuffixes: Set<String> = ["たち", "達"]

    // MARK: - Player

    private func configurePlayerCallbacks() {
        playerView.onStateChange = { [weak self] state in
            self?.updatePlayPauseButton()
            if state == .playing {
                self?.noteClipPlaying()
                self?.onPlaybackPlaying?()
            }
        }
        playerView.onError = { [weak self] code in
            guard let self else { return }
            let reason: String
            switch code {
            case 101, 150: reason = "The owner doesn’t allow this video to be embedded."
            case 100: reason = "This video is private or was removed."
            default: reason = "YouTube player error \(code)."
            }
            self.statusLabel.text = reason
        }
    }

    private func startDisplayLink() {
        guard displayLink == nil, let payload, !payload.isDeprecated, view.window != nil else { return }
        let link = CADisplayLink(target: DisplayLinkProxy(self), selector: #selector(DisplayLinkProxy.tick))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    fileprivate func tick() {
        guard let payload, playerView.isReady else { return }
        let time = playerView.currentTime
        if playerView.isPlaying,
           time >= payload.media.endSec,
           CACurrentMediaTime() - lastLoopSeekTime > 1 {
            lastLoopSeekTime = CACurrentMediaTime()
            analyticsVisit?.noteCompleted(speed: playerView.playbackRate)
            onClipFinished?()
            if loopsClip {
                playerView.seek(to: payload.media.startSec)
            } else {
                playerView.pause()
                playerView.seek(to: payload.media.startSec)
            }
            return
        }
        updateElapsed(at: time)
        updateHighlight(at: time)
    }

    private func updateElapsed(at time: TimeInterval) {
        guard let payload else { return }
        let elapsed = max(0, Int((time - payload.media.startSec).rounded(.down)))
        guard elapsed != lastElapsedSecond else { return }
        lastElapsedSecond = elapsed
        let total = max(0, payload.media.endSec - payload.media.startSec)
        elapsedLabel.text = "\(Self.formatTime(TimeInterval(elapsed))) / \(Self.formatTime(total))"
    }

    // MARK: - Highlight

    private func updateHighlight(at time: TimeInterval) {
        // Last token that has started.
        var low = 0
        var high = timeline.count - 1
        var found: Int?
        while low <= high {
            let mid = (low + high) / 2
            if timeline[mid].start <= time {
                found = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }

        let nextToken: TokenRef?
        if let found, time < timeline[found].end + Self.highlightHoldSeconds {
            nextToken = timeline[found].ref
        } else {
            nextToken = nil
        }
        let nextSentence = found.map { timeline[$0].ref.sentence }

        // The caption keeps its line through short gaps, then clears until the next one.
        let nextCaptionToken = found.map { timeline[$0].ref }.flatMap { ref -> TokenRef? in
            guard rows.indices.contains(ref.sentence),
                  time < rows[ref.sentence].sentence.endSec + Self.captionHoldSeconds else { return nil }
            return ref
        }
        let tokenChanged = nextToken != activeToken
        if tokenChanged {
            if let previous = activeToken, previous.sentence != nextToken?.sentence {
                setKaraoke(row: previous.sentence, range: nil)
            }
            if let nextToken {
                let row = rows[nextToken.sentence]
                let range = row.tokenRanges.indices.contains(nextToken.token)
                    ? row.tokenRanges[nextToken.token]
                    : nil
                setKaraoke(row: nextToken.sentence, range: range)
            }
            activeToken = nextToken
        }

        if tokenChanged || nextCaptionToken != captionToken {
            captionToken = nextCaptionToken
            updateCaptionOverlay()
        }

        if nextSentence != activeSentence {
            activeSentence = nextSentence
            updateRowEmphasis()
            updateRecenterArrow()
            if let nextSentence { autoScroll(toRow: nextSentence, onlyIfNeeded: true) }
        } else if tokenChanged, let nextToken {
            // Same line, next word: follow the marker as the line wraps.
            followKaraokeLine(row: nextToken.sentence)
            updateRecenterArrow()
        }
    }

    /// Long lines wrap past the visible transcript. Once the marker's wrapped line
    /// sinks below the upper part of the view, scroll so it sits one line under
    /// the top (the previous wrapped line stays for context).
    private func followKaraokeLine(row index: Int) {
        guard rows.indices.contains(index),
              activePage == 0,
              handoffCoordinator?.isAnimatingPageSnap != true,
              !isUserScrolling,
              isFollowingPlayback,
              // Same hold as `autoScroll(toRow:)`: the open callout keeps its word in place.
              calloutToken == nil,
              CACurrentMediaTime() - lastAutoScrollTime > Self.wrapFollowSettleSeconds,
              let line = rows[index].textView.karaokeLineFragmentRectsInTextView().first else { return }
        let lineFrame = rows[index].textView.convert(line, to: scrollView)
        let inset = scrollView.adjustedContentInset
        let visibleTop = scrollView.contentOffset.y + inset.top
        let visibleHeight = scrollView.bounds.height - inset.top - inset.bottom
        guard visibleHeight > 0 else { return }
        let comfortable = lineFrame.minY >= visibleTop
            && lineFrame.maxY <= visibleTop + visibleHeight * Self.wrapFollowThreshold
        guard !comfortable else { return }
        let minY = -inset.top
        let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + inset.bottom)
        let target = min(maxY, max(minY, lineFrame.minY - lineFrame.height - inset.top - 12))
        guard abs(target - scrollView.contentOffset.y) > 1 else { return }
        lastAutoScrollTime = CACurrentMediaTime()
        scrollView.setContentOffset(CGPoint(x: 0, y: target), animated: true)
    }

    private func setKaraoke(row index: Int, range: NSRange?) {
        guard rows.indices.contains(index) else { return }
        let textView = rows[index].textView
        let displayRange = range.flatMap {
            DialogueContentLineWrap.mapOriginalUTF16Range($0, onto: textView.displayedString)
        }
        textView.setKaraokeHighlight(
            range: displayRange,
            fullHeight: true,
            highlightColor: karaokeHighlightColor
        )
    }

    /// Lines already reached stay full strength; only lines not spoken yet are grayed.
    private func updateRowEmphasis() {
        for (index, row) in rows.enumerated() {
            let spoken = activeSentence.map { index <= $0 } ?? false
            // Scrolled away from playback: show every line at full strength so it's easy to read.
            row.container.alpha = (spoken || !isFollowingPlayback) ? 1 : 0.45
        }
    }

    /// Parks the active line just below the transport bar.
    /// `onlyIfNeeded` (playback moving to a new line) leaves the transcript still while the line
    /// sits fully in the upper part of the view, so a tall transcript (landscape iPad) turns a
    /// page every few lines instead of moving on every one. Small views scroll about as before.
    private func autoScroll(toRow index: Int, onlyIfNeeded: Bool = false) {
        guard rows.indices.contains(index),
              activePage == 0,
              handoffCoordinator?.isAnimatingPageSnap != true,
              !isUserScrolling,
              isFollowingPlayback,
              // Playing on under a word's definition: keep its line where the callout points.
              calloutToken == nil else { return }
        view.layoutIfNeeded()
        let rowFrame = rows[index].container.convert(rows[index].container.bounds, to: scrollView)
        let inset = scrollView.adjustedContentInset
        if onlyIfNeeded {
            let visibleTop = scrollView.contentOffset.y + inset.top
            let visibleHeight = scrollView.bounds.height - inset.top - inset.bottom
            let comfortable = rowFrame.minY >= visibleTop
                && rowFrame.maxY <= visibleTop + visibleHeight * Self.wrapFollowThreshold
            if visibleHeight > 0, comfortable { return }
        }
        let minY = -inset.top
        let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + inset.bottom)
        let target = min(maxY, max(minY, rowFrame.minY - inset.top - 12))
        lastAutoScrollTime = CACurrentMediaTime()
        scrollView.setContentOffset(CGPoint(x: 0, y: target), animated: true)
    }

    // MARK: - Follow playback

    private func setFollowingPlayback(_ following: Bool) {
        guard following != isFollowingPlayback else { return }
        isFollowingPlayback = following
        UIView.animate(withDuration: 0.25) { self.updateRowEmphasis() }
        if !following { updateRecenterArrow() }
        recenterButton.isUserInteractionEnabled = !following
        recenterButton.accessibilityElementsHidden = following
        UIView.animate(
            withDuration: 0.3,
            delay: 0,
            usingSpringWithDamping: 0.8,
            initialSpringVelocity: 0,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            self.recenterButton.alpha = following ? 0 : 1
            self.recenterButton.transform = following ? Self.recenterHiddenTransform : .identity
        }
    }

    /// Points the recenter arrow from the pill toward the highlighted word: up when the
    /// word (or, between words, the spoken line) sits above the pill, down otherwise.
    private func updateRecenterArrow() {
        guard !isFollowingPlayback else { return }
        let row = activeSentence ?? 0
        guard rows.indices.contains(row) else { return }
        let targetY: CGFloat
        if activeToken?.sentence == row,
           let line = rows[row].textView.karaokeLineFragmentRectsInTextView().first {
            targetY = rows[row].textView.convert(line, to: scrollView).midY
        } else {
            targetY = rows[row].textView.convert(rows[row].textView.bounds, to: scrollView).midY
        }
        guard let pillParent = recenterButton.superview else { return }
        // `center` ignores the pill's hidden scale/offset transform.
        let pillY = pillParent.convert(recenterButton.center, to: scrollView).y
        let pointsUp = targetY < pillY
        guard pointsUp != recenterPointsUp else { return }
        recenterPointsUp = pointsUp
        // The glyph stays `arrow.down`; flipping it 180° swings the arrow toward the line.
        // Unseen (following, so the pill is hidden) it just snaps.
        let flip = pointsUp ? CGAffineTransform(rotationAngle: .pi) : .identity
        if recenterButton.alpha > 0 {
            UIView.animate(
                withDuration: 0.45,
                delay: 0,
                usingSpringWithDamping: 0.7,
                initialSpringVelocity: 0,
                options: [.beginFromCurrentState, .allowUserInteraction]
            ) {
                self.recenterButton.imageView?.transform = flip
            }
        } else {
            recenterButton.imageView?.transform = flip
        }
        recenterButton.accessibilityLabel = pointsUp ? "Recenter, current line is above" : "Recenter, current line is below"
    }

    /// Back to following the spoken line; `scroll` jumps there now instead of at the next line.
    private func resumeFollowingPlayback(scroll: Bool) {
        setFollowingPlayback(true)
        guard scroll else { return }
        autoScroll(toRow: activeSentence ?? 0)
    }

    // MARK: - Transport actions

    private func playPauseTapped() {
        if playerView.isPlaying {
            playerView.pause()
        } else {
            playerView.play()
        }
    }

    /// Jump back a few seconds (clamped to the clip's start); play state is unchanged.
    private func skipBackTapped() {
        guard let payload, !payload.isDeprecated else { return }
        let target = max(payload.media.startSec, playerView.currentTime - Self.skipBackSeconds)
        resumeFollowingPlayback(scroll: false)
        playerView.seek(to: target)
    }

    /// A line's timestamp: back to that line, scrolled into place, and play from it.
    private func playSentence(_ index: Int) {
        guard let payload, !payload.isDeprecated, rows.indices.contains(index) else { return }
        resumeFollowingPlayback(scroll: false)
        let start = max(payload.media.startSec, rows[index].sentence.startSec - Self.replayLeadInSeconds)
        playerView.seek(to: start)
        playerView.play()
        autoScroll(toRow: index)
    }

    private func toggleFurigana() {
        Self.prefersFurigana = !showsFurigana
        applyFurigana(Self.prefersFurigana)
        NotificationCenter.default.post(name: Self.textDisplayDidChange, object: self)
    }

    private func toggleEnglish() {
        Self.prefersEnglish = !showsEnglish
        applyEnglish(Self.prefersEnglish, animated: true)
        NotificationCenter.default.post(name: Self.textDisplayDidChange, object: self)
    }

    /// Another player flipped furigana or English: match it without animating (this
    /// page is offscreen or just peeking in during a feed swipe).
    @objc private func textDisplayChangedElsewhere() {
        applyFurigana(Self.prefersFurigana)
        applyEnglish(Self.prefersEnglish, animated: false)
        // Feed neighbours sit in the pager (in the window) and never get viewWillAppear on
        // a swipe, so they wait for `startPlayback()`; the page that moved the slider has
        // already applied it. Pages not in the window wait for viewWillAppear.
        if isInFeed || viewIfLoaded?.window == nil {
            needsTranscriptScale = true
        } else {
            applyTranscriptScale(final: true)
        }
    }

    private func applyPendingTranscriptScale() {
        guard needsTranscriptScale else { return }
        needsTranscriptScale = false
        applyTranscriptScale(final: true)
    }

    /// Re-sizes the transcript after the debug text-size slider moves. While the finger is down,
    /// every row shows skeleton line boxes at an estimated height. On release, the on-screen rows
    /// get real glyphs immediately and the rest finish in small chunks.
    private func applyTranscriptScale(final: Bool) {
        let scale = transcriptScale
        if !final {
            presentTranscriptScalePreview(scale)
            return
        }
        let stale = rows.indices.filter { abs(rows[$0].builtScale - scale) > 0.0001 }
        appliedTranscriptScale = scale
        guard !stale.isEmpty else {
            cancelTranscriptScalePreview(restoreGlyphs: true)
            return
        }
        // Leave skeletons on rows that are not configured yet so this layout pass does not
        // measure their old glyphs. `configure` drops the skeleton as each row is rebuilt.
        cancelTranscriptScalePreview(restoreGlyphs: false)
        transcriptScaleGeneration += 1
        let generation = transcriptScaleGeneration
        dismissCallout(animated: false)
        // Reconfiguring drops the karaoke marker; re-apply on the next tick.
        activeToken = nil

        let near = Set(nearbyRowIndices())
        let first = stale.filter { near.contains($0) }
        reconfigureRows(first, anchorRows: first, scale: scale)

        let nearSet = Set(first)
        let remaining = stale.filter { !nearSet.contains($0) }
        let lastNear = near.max() ?? -1
        // Below the screen first, then above (closest to the screen first).
        let ordered = remaining.filter { $0 > lastNear }.sorted()
            + remaining.filter { $0 <= lastNear }.sorted(by: >)
        applyTranscriptScaleChunk(ordered[...], scale: scale, generation: generation)
    }

    /// Skeleton line boxes for every row at `scale`. No attributed-string rebuild and no Core Text.
    private func presentTranscriptScalePreview(_ scale: CGFloat) {
        if !isPreviewingTranscriptScale {
            isPreviewingTranscriptScale = true
            // Drop a chunk still finishing the previous size.
            transcriptScaleGeneration += 1
            dismissCallout(animated: false)
        }
        appliedTranscriptScale = scale
        let anchor = transcriptAnchor(among: [])
        let english = englishFont()
        let font = lyricFont
        for row in rows {
            let width = row.textView.scalePreviewContentWidth(font: font, showsFurigana: showsFurigana)
            let widths = row.textCache.previewLineWidths(
                scale: scale,
                contentWidth: width,
                tokenSpacing: Self.tokenSpacing,
                unitPointSize: Self.lyricFontSize
            )
            let fractions = widths.map { width > 1 ? min(1, $0 / width) : 1 }
            row.textView.setScalePreview(
                lineWidthFractions: fractions,
                font: font,
                showsFurigana: showsFurigana
            )
            row.englishLabel?.font = english
            row.textLeading.constant = -row.textView.textContainerInset.left
        }
        stack.layoutIfNeeded()
        scrollView.layoutIfNeeded()
        if isFollowingPlayback, let activeSentence {
            autoScroll(toRow: activeSentence, onlyIfNeeded: true)
        } else if let anchor {
            restoreTranscriptAnchor(anchor)
        }
    }

    /// Ends the skeleton. `restoreGlyphs` redraws text that is already at `scale`; otherwise
    /// the rows keep their boxes until `configure` replaces them.
    private func cancelTranscriptScalePreview(restoreGlyphs: Bool) {
        guard isPreviewingTranscriptScale else { return }
        isPreviewingTranscriptScale = false
        guard restoreGlyphs else { return }
        for row in rows {
            row.textView.clearScalePreview()
        }
        stack.layoutIfNeeded()
        scrollView.layoutIfNeeded()
    }

    private func applyTranscriptScaleChunk(_ pending: ArraySlice<Int>, scale: CGFloat, generation: Int) {
        guard !pending.isEmpty, generation == transcriptScaleGeneration else { return }
        let chunk = Array(pending.prefix(6))
        let rest = pending.dropFirst(chunk.count)
        DispatchQueue.main.async { [weak self] in
            guard let self, generation == self.transcriptScaleGeneration else { return }
            self.reconfigureRows(chunk, anchorRows: self.nearbyRowIndices(tight: true), scale: scale)
            self.applyTranscriptScaleChunk(rest, scale: scale, generation: generation)
        }
    }

    /// Reconfigures `indices` at `scale`, then lays out and keeps an on-screen row where it was.
    private func reconfigureRows(_ indices: [Int], anchorRows: [Int], scale: CGFloat) {
        guard !indices.isEmpty else { return }
        let anchor = transcriptAnchor(among: anchorRows)
        let english = englishFont()
        for index in indices where rows.indices.contains(index) {
            configureText(rows[index])
            rows[index].englishLabel?.font = english
            rows[index].builtScale = scale
        }
        stack.layoutIfNeeded()
        scrollView.layoutIfNeeded()
        if isFollowingPlayback, let activeSentence {
            autoScroll(toRow: activeSentence, onlyIfNeeded: true)
        } else if let anchor {
            restoreTranscriptAnchor(anchor)
        }
    }

    /// Rows on screen, or (default) within about half a screen above and below it. The active
    /// line is always included.
    private func nearbyRowIndices(tight: Bool = false) -> [Int] {
        let inset = scrollView.adjustedContentInset
        let visible = CGRect(
            x: 0,
            y: scrollView.contentOffset.y + inset.top,
            width: scrollView.bounds.width,
            height: max(0, scrollView.bounds.height - inset.top - inset.bottom)
        )
        let area = tight ? visible : visible.insetBy(dx: 0, dy: -visible.height / 2)
        var result = rows.indices.filter { area.intersects(scrollView.convert(rows[$0].container.frame, from: stack)) }
        if !tight, let activeSentence, rows.indices.contains(activeSentence), !result.contains(activeSentence) {
            result.append(activeSentence)
        }
        return result
    }

    /// The active row when on screen, else the first on-screen row, with its distance from the
    /// top of the visible area.
    private func transcriptAnchor(among candidates: [Int]) -> (index: Int, offset: CGFloat)? {
        let onScreen = nearbyRowIndices(tight: true)
        let pool = candidates.isEmpty ? onScreen : candidates
        let index: Int
        if let activeSentence, onScreen.contains(activeSentence), pool.contains(activeSentence) || candidates.isEmpty {
            index = activeSentence
        } else if let firstOnScreen = onScreen.sorted().first {
            index = firstOnScreen
        } else {
            return nil
        }
        let y = scrollView.convert(rows[index].container.frame, from: stack).minY
        return (index, y - scrollView.contentOffset.y)
    }

    private func restoreTranscriptAnchor(_ anchor: (index: Int, offset: CGFloat)) {
        guard rows.indices.contains(anchor.index) else { return }
        let inset = scrollView.adjustedContentInset
        let newY = scrollView.convert(rows[anchor.index].container.frame, from: stack).minY
        let minOffset = -inset.top
        let maxOffset = max(minOffset, scrollView.contentSize.height - scrollView.bounds.height + inset.bottom)
        let target = min(maxOffset, max(minOffset, newY - anchor.offset))
        if abs(target - scrollView.contentOffset.y) > 0.5 {
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: target), animated: false)
        }
    }

    private func applyFurigana(_ shows: Bool) {
        guard shows != showsFurigana else { return }
        dismissCallout(animated: false)
        showsFurigana = shows
        rows.forEach(configureText)
        // Reconfiguring drops the karaoke marker; re-apply on the next tick.
        activeToken = nil
    }

    private func applyEnglish(_ shows: Bool, animated: Bool) {
        guard shows != showsEnglish else { return }
        showsEnglish = shows
        updateCaptionOverlay()
        let changes = {
            for row in self.rows {
                row.englishLabel?.isHidden = !shows
                row.englishLabel?.alpha = shows ? 1 : 0
            }
            self.stack.layoutIfNeeded()
        }
        if animated {
            UIView.animate(withDuration: 0.2, animations: changes)
        } else {
            changes()
        }
    }

    // MARK: - Breakdown

    /// Sentence scrub for one line, with neighboring lines as nuance context.
    private func openBreakdown(_ index: Int) {
        guard rows.indices.contains(index) else { return }
        dismissCallout(animated: false)
        playerView.pause()
        let row = rows[index]
        let lines = rows.map {
            DialogueNuanceContext.Line(speaker: "", japanese: $0.sentence.textJP, english: $0.sentence.textEN)
        }
        let scrub = SentenceScrubExperimentViewController(
            sentence: row.sentence.textJP,
            englishTranslation: row.sentence.textEN,
            dialogueContext: DialogueNuanceContext.around(lines: lines, focusedIndex: index),
            tokens: row.japaneseTokens,
            reportIssue: lineReportAction(for: row.sentence),
            analyticsSource: ClipAnalytics.clip
        )
        scrub.vocabularySource = vocabularySource(for: row.sentence)
        if traitCollection.horizontalSizeClass == .regular {
            // iPad: a floating, undimmed sheet, so the clip and transcript stay in view
            // (and usable) beside it. Another line's breakdown replaces the open one.
            HapticsHelper.lightHaptic()
            let sheet = UINavigationController(rootViewController: scrub)
            if let presented = presentedViewController {
                presented.dismiss(animated: true) { [weak self] in
                    self?.presentFloatingSheet(sheet, style: Self.floatingSheetStyle)
                }
            } else {
                presentFloatingSheet(sheet, style: Self.floatingSheetStyle)
            }
        } else if presentsBreakdownAsSheet || navigationController == nil {
            HapticsHelper.lightHaptic()
            present(TutorBreakdownSheet(rootViewController: scrub), animated: true)
        } else {
            navigationController?.pushViewController(scrub, animated: true)
        }
    }

    /// This clip as a saved word's source, pointing at `sentence` when the line is known.
    private func vocabularySource(for sentence: ClipPayload.Sentence?) -> VocabularySource {
        .clip(
            id: clipID,
            title: vocabularySourceClipTitle,
            lineIndex: sentence?.index,
            startSec: sentence?.startSec
        )
    }

    /// The clip's title for a saved word's "Featured in" line. Nil while the title is still the bare id.
    private var vocabularySourceClipTitle: String? {
        guard let title, title != clipID else { return nil }
        return title
    }

    /// "Report an Issue" on the line breakdown screen, with this line attached.
    /// Nil (hidden) until the payload is in, or when this learner can't send.
    private func lineReportAction(for sentence: ClipPayload.Sentence) -> (() -> Void)? {
        guard let payload, ClipFeedbackClient.canSend else { return nil }
        let line = ClipLineSnapshot(
            sentence: sentence,
            tokens: payload.tokens.filter { $0.sentenceIndex == sentence.index }
        )
        let clipID = payload.clipID
        return { [weak self] in
            guard var top = self?.navigationController?.topViewController ?? self else { return }
            // From the breakdown sheet when it's presented rather than pushed.
            while let presented = top.presentedViewController { top = presented }
            top.present(ClipIssueReportViewController.makeSheet(clipID: clipID, line: line), animated: true)
        }
    }

    // MARK: - Definition callout

    /// A player opened on its own (not a feed page) keeps its own visit.
    private func ensureStandaloneVisit() {
        guard !isInFeed, analyticsVisit == nil else { return }
        analyticsVisit = ClipVisitAnalytics(
            clipID: clipID,
            source: analyticsSource,
            jlptLevel: preview?.jlptLevel,
            orientation: preview?.orientation?.rawValue,
            alreadySeen: ClipSeenStore.contains(clipID)
        )
    }

    /// Embed reported playing. Once per visit; pause, resume, and loop seeks don't repeat it.
    private func noteClipPlaying() {
        ensureStandaloneVisit()
        let orientation: String?
        if payload != nil {
            orientation = payload?.media.isPortrait == true ? "portrait" : "landscape"
        } else {
            orientation = preview?.orientation?.rawValue
        }
        analyticsVisit?.notePlaying(
            jlptLevel: payload?.jlptLevel ?? preview?.jlptLevel,
            orientation: orientation
        )
    }

    private func trackTokenTapped() {
        ensureStandaloneVisit()
        Analytics.track(.clipTokenTapped, [
            "clip_id": clipID,
            "source": analyticsVisit?.source ?? analyticsSource,
        ])
    }

    /// First tap: pause and show the rich callout (reading, dictionary form, part of speech,
    /// first senses) over the word. Tapping it opens the full dictionary sheet.
    private func wordTapped(surface: String, tokenIndex: Int, row rowIndex: Int) {
        guard rows.indices.contains(rowIndex) else { return }
        let ref = TokenRef(sentence: rowIndex, token: tokenIndex)
        if calloutToken == ref {
            dismissCallout(animated: true)
            return
        }
        // "Pause on Word Tap" off: the video plays on under the definition (auto-scroll
        // holds while it's open; see `autoScroll(toRow:)`).
        if Self.wordTapPauses { playerView.pause() }
        onWordTapped?()

        let row = rows[rowIndex]
        let reading = row.textCache.reading(for: surface, at: tokenIndex)
        let fragments = row.textView.mergedWordLineFragmentRectsInTextView(forTokenIndex: tokenIndex)
        guard !fragments.isEmpty else {
            trackTokenTapped()
            presentDictionary(surface: surface, sentence: row.sentence, tokenReading: reading)
            return
        }
        if let previous = calloutToken, previous.sentence != rowIndex, rows.indices.contains(previous.sentence) {
            rows[previous.sentence].textView.setDefinitionSelectionHighlight(tokenIndex: nil)
        }
        calloutToken = ref
        trackTokenTapped()
        row.textView.setDefinitionSelectionHighlight(tokenIndex: tokenIndex)

        DefinitionCalloutPresenter.shared.presentOrUpdate(
            content: .jmdict(surface: surface, sentence: row.sentence.textJP, tokenReading: reading),
            surface: surface,
            lineFragments: fragments,
            in: row.textView,
            gap: Self.calloutGap,
            onLongPress: flagHandler(sentence: row.sentence.textJP),
            onOutsideTap: { [weak self] in self?.dismissCallout(animated: true) }
        ) { [weak self] surface in
            guard let self else { return }
            self.dismissCallout(animated: true)
            self.presentDictionary(surface: surface, sentence: row.sentence, tokenReading: reading)
        }
    }

    /// Debug builds: press and hold the callout to flag a missing or wrong definition for
    /// Settings → Dictionary checks. Only a haptic and a VoiceOver announcement confirm it.
    private func flagHandler(sentence: String) -> ((String) -> Void)? {
        #if DEBUG
        return { [weak self] surface in
            DictionaryFlagStore.shared.flag(surface: surface, sentence: sentence, source: self?.title)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            UIAccessibility.post(notification: .announcement, argument: "Flagged \(surface)")
        }
        #else
        return nil
        #endif
    }

    private func dismissCallout(animated: Bool) {
        guard let token = calloutToken else { return }
        calloutToken = nil
        if rows.indices.contains(token.sentence) {
            rows[token.sentence].textView.setDefinitionSelectionHighlight(tokenIndex: nil)
        }
        DefinitionCalloutPresenter.shared.dismiss(animated: animated)
        // Following held while the callout was open; catch up if playback moved on.
        if isFollowingPlayback, let activeSentence, activeSentence != token.sentence {
            autoScroll(toRow: activeSentence, onlyIfNeeded: true)
        }
    }

    /// The sheet keeps the tapped token (聞きました) as the headword, names its form,
    /// and lists the dictionary form (聞く) under it.
    private func presentDictionary(surface: String, sentence: ClipPayload.Sentence, tokenReading: String?) {
        playerView.pause()
        let present = { [weak self] in
            guard let self else { return }
            WordDictionaryDetailSheetPresenter.present(
                surface: surface,
                sentence: sentence.textJP,
                lineEnglish: sentence.textEN,
                keepsTappedFormAsHeadword: true,
                tokenReading: tokenReading,
                ranksSenses: true,
                floating: Self.floatingSheetStyle,
                analyticsSource: self.isOnboardingStage ? ClipAnalytics.onboarding : ClipAnalytics.clip,
                vocabularySource: self.vocabularySource(for: sentence),
                from: self
            )
        }
        // iPad's floating sheets leave the transcript usable, so a word can be tapped while
        // a breakdown or another word's sheet is open: that one makes way for this one.
        if traitCollection.horizontalSizeClass == .regular, let presented = presentedViewController {
            presented.dismiss(animated: true, completion: present)
        } else {
            present()
        }
    }

    /// Taps on empty space close the callout; words and buttons handle their own taps.
    @objc private func backgroundTapped(_ gesture: UITapGestureRecognizer) {
        dismissCallout(animated: true)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === feedSwipePan else { return true }
        let velocity = feedSwipePan.velocity(in: view)
        return abs(velocity.y) > abs(velocity.x)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        gestureRecognizer === feedSwipePan
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === feedSwipePan {
            // The transcript scrolls itself (and hands off at its edges); the Shorts grabber resizes.
            guard let touched = touch.view else { return true }
            return !touched.isDescendant(of: scrollView)
                && !touched.isDescendant(of: resizeHandle)
                && !touched.isDescendant(of: columnResizeHandle)
        }
        guard calloutToken != nil else { return false }
        var view = touch.view
        while let current = view {
            // Empty space beside a line's words dismisses like any other background.
            if let textView = current as? LyricsInsetUnderlineTextView {
                return textView.tokenIndex(at: touch.location(in: textView), requiringHit: true) == nil
                    && !DefinitionCalloutPresenter.shared.isShowingCallout(at: touch.location(in: self.view), in: self.view)
            }
            if current is UIControl { return false }
            view = current.superview
        }
        return !DefinitionCalloutPresenter.shared.isShowingCallout(at: touch.location(in: self.view), in: self.view)
    }

    // MARK: - UIScrollViewDelegate

    // Inner scroll views report through the handoff coordinator's forwardingDelegate.

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView === outerScrollView { updateSeamChevron() }
        if scrollView === self.scrollView { updateRecenterArrow() }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        dismissCallout(animated: true)
        guard scrollView === self.scrollView else { return }
        isUserScrolling = true
        setFollowingPlayback(false)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard scrollView === self.scrollView else { return }
        if !decelerate { endUserScroll() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === self.scrollView else { return }
        endUserScroll()
    }

    private func endUserScroll() {
        isUserScrolling = false
    }

    // MARK: - Formatting

    private static func formatTime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - CSFeedbackKit context

/// The clip on screen. Feed neighbors keep an empty context so a preloaded page doesn't win.
extension ClipPlayerViewController: FeedbackContextProvider {
    func feedbackValues() -> FeedbackValues {
        if isInFeed, analyticsVisit == nil { return [:] }
        let feedLine = isInFeed ? ["View: Feed"] : []
        if let payload {
            return ClipDetails(payload: payload).csFeedbackValues(extraFocusLines: feedLine)
        }
        var lines = ["Clip: \(clipID)"]
        if let preview {
            lines.append("Video: \(preview.title ?? "Untitled") (\(preview.videoID))")
            if let channel = preview.channelName { lines.append("Channel: \(channel)") }
        }
        lines += feedLine
        var values: FeedbackValues = [
            "qaSource": .string("screen"),
            "focusTitle": .string("Clip"),
            "sourceId": .string(clipID),
            "clipId": .string(clipID),
            "studioLink": .string(ContentCMSClient.studioClipEditorLink(clipID: clipID)),
            "focus": .strings(lines),
        ]
        if let videoID = preview?.videoID { values["videoId"] = .string(videoID) }
        if let title = preview?.title { values["videoTitle"] = .string(title) }
        if let channel = preview?.channelName { values["channelName"] = .string(channel) }
        return values
    }
}

/// Grabber under the Shorts player (`.vertical`: drag up / down between detents), or
/// beside a side-by-side 16:9 player (`.horizontal`: drag left / right to resize its
/// column). VoiceOver swipes up / down to step either one.
private final class ClipPlayerResizeHandle: UIView {
    /// +1 = bigger, -1 = smaller (VoiceOver adjustable).
    var onAdjust: ((CGFloat) -> Void)?
    private let axis: NSLayoutConstraint.Axis
    private let grabber = UIView()

    /// `axis` is the direction of the drag.
    init(axis: NSLayoutConstraint.Axis = .vertical) {
        self.axis = axis
        super.init(frame: .zero)
        grabber.translatesAutoresizingMaskIntoConstraints = false
        grabber.backgroundColor = .tertiaryLabel
        grabber.layer.cornerRadius = 2.5
        grabber.layer.cornerCurve = .continuous
        addSubview(grabber)
        NSLayoutConstraint.activate([
            grabber.centerXAnchor.constraint(equalTo: centerXAnchor),
            grabber.centerYAnchor.constraint(equalTo: centerYAnchor),
            grabber.widthAnchor.constraint(equalToConstant: axis == .vertical ? 36 : 5),
            grabber.heightAnchor.constraint(equalToConstant: axis == .vertical ? 5 : 36),
        ])
        isAccessibilityElement = true
        accessibilityLabel = axis == .vertical ? "Resize video" : "Resize video column"
        accessibilityTraits = .adjustable
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setActive(_ active: Bool) {
        UIView.animate(withDuration: 0.2) {
            self.grabber.backgroundColor = active ? .secondaryLabel : .tertiaryLabel
            self.grabber.transform = !active ? .identity
                : self.axis == .vertical ? CGAffineTransform(scaleX: 1.25, y: 1.2)
                : CGAffineTransform(scaleX: 1.2, y: 1.25)
        }
    }

    override func accessibilityIncrement() { onAdjust?(1) }
    override func accessibilityDecrement() { onAdjust?(-1) }

    /// Bigger touch target than the visible 22 pt band.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        axis == .vertical
            ? bounds.insetBy(dx: 0, dy: -10).contains(point)
            : bounds.insetBy(dx: -8, dy: -10).contains(point)
    }
}

/// Captions over the bottom of the Shorts player: a progressive blur (clear at
/// the top, strongest under the text) with a light scrim, the spoken line
/// (words said so far at full strength, the rest dimmed), and its English.
/// Display only; it stands in for the transcript, which is hidden while the
/// player is at the full detent.
private final class ClipCaptionOverlayView: UIView {
    private static let spokenColor = UIColor.white
    private static let unspokenColor = UIColor.white.withAlphaComponent(0.55)

    private let blur = ClipProgressiveBlurView(style: .systemUltraThinMaterialDark, steps: 4)
    private let scrim = ClipGradientView()
    private let japaneseLabel = UILabel()
    private let englishLabel = UILabel()
    private let japaneseFont = UIFont.systemFont(ofSize: 19, weight: .semibold)
    private var shown: (japanese: String?, spokenLength: Int, english: String?) = (nil, 0, nil)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        clipsToBounds = true

        scrim.gradient.colors = [UIColor.black.withAlphaComponent(0).cgColor, UIColor.black.withAlphaComponent(0.3).cgColor]
        scrim.gradient.locations = [0, 1]
        [blur, scrim].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            addSubview($0)
            NSLayoutConstraint.activate([
                $0.topAnchor.constraint(equalTo: topAnchor),
                $0.leadingAnchor.constraint(equalTo: leadingAnchor),
                $0.trailingAnchor.constraint(equalTo: trailingAnchor),
                $0.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        japaneseLabel.font = japaneseFont
        japaneseLabel.numberOfLines = 0
        englishLabel.font = .systemFont(ofSize: 13, weight: .medium)
        englishLabel.textColor = UIColor.white.withAlphaComponent(0.85)
        englishLabel.numberOfLines = 2
        for label in [japaneseLabel, englishLabel] {
            label.textAlignment = .center
            label.layer.shadowColor = UIColor.black.cgColor
            label.layer.shadowOpacity = 0.35
            label.layer.shadowRadius = 3
            label.layer.shadowOffset = .zero
        }

        let textStack = UIStackView(arrangedSubviews: [japaneseLabel, englishLabel])
        textStack.axis = .vertical
        textStack.alignment = .fill
        textStack.spacing = 4
        textStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(textStack)
        NSLayoutConstraint.activate([
            textStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            textStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            textStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            // Room above the text for the blur to ramp up.
            textStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 28),
        ])
        setLine(japanese: nil, spokenLength: 0, english: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// `spokenLength` is a UTF-16 prefix of `japanese` drawn at full strength.
    func setLine(japanese: String?, spokenLength: Int, english: String?) {
        let english = english?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        guard shown.japanese != japanese
            || shown.spokenLength != spokenLength
            || shown.english != english else { return }
        shown = (japanese, spokenLength, english)

        guard let japanese else {
            japaneseLabel.attributedText = nil
            japaneseLabel.isHidden = true
            englishLabel.text = nil
            englishLabel.isHidden = true
            return
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineSpacing = 4
        let text = NSMutableAttributedString(
            string: japanese,
            attributes: [.font: japaneseFont, .foregroundColor: Self.unspokenColor, .paragraphStyle: paragraph]
        )
        let spoken = min(max(spokenLength, 0), text.length)
        if spoken > 0 {
            text.addAttribute(.foregroundColor, value: Self.spokenColor, range: NSRange(location: 0, length: spoken))
        }
        japaneseLabel.attributedText = text
        japaneseLabel.isHidden = false
        englishLabel.text = english
        englishLabel.isHidden = english == nil
    }
}

private final class ClipGradientView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    var gradient: CAGradientLayer { layer as! CAGradientLayer }
}

/// Blur that grows stronger toward the bottom, built from public API: stacked
/// blur bands, each masked to fade in a little lower than the last, so the
/// bottom is blurred by every band and the top by none.
private final class ClipProgressiveBlurView: UIView {
    private var bands: [(effect: UIVisualEffectView, mask: ClipGradientView)] = []

    init(style: UIBlurEffect.Style, steps: Int) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        let count = max(1, steps)
        for step in 0..<count {
            let effect = UIVisualEffectView(effect: UIBlurEffect(style: style))
            effect.frame = bounds
            effect.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            let mask = ClipGradientView()
            // Band n ramps from clear to full over 30% of the height, starting n/count of the way into the top 70%.
            let start = CGFloat(step) / CGFloat(count) * 0.7
            mask.gradient.colors = [UIColor.clear.cgColor, UIColor.black.cgColor]
            mask.gradient.locations = [NSNumber(value: Double(start)), NSNumber(value: Double(min(1, start + 0.3)))]
            effect.mask = mask
            addSubview(effect)
            bands.append((effect, mask))
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for band in bands {
            band.mask.frame = band.effect.bounds
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// Hosts the info row's edge effect: its subviews (the resize grabber) take
/// touches, and empty space passes them through to the transcript underneath.
/// Fades its content in over the top `fadeHeight` points (clear at the edge, opaque below).
private final class ClipTopFadeView: UIView {
    var fadeHeight: CGFloat = 20 {
        didSet { setNeedsLayout() }
    }
    private let fadeMask = CAGradientLayer()
    private static let rampPositions: [Double] = (0...8).map { Double($0) / 8 }
    private static let rampSamples: [CGFloat] = rampPositions.map { t in CGFloat(t * t * (3 - 2 * t)) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Eased (smoothstep) ramp: a linear one leaves a visible hard line at the
        // top where glyphs go from partly visible to gone.
        fadeMask.colors = Self.rampSamples.map { UIColor.black.withAlphaComponent($0).cgColor }
        layer.mask = fadeMask
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Runs past the bottom so a spring-animated resize never clips the
        // transcript's bottom before the frame catches up.
        let height = bounds.height + 1000
        CATransaction.begin()
        // Follow the frame during animated resizes instead of lagging behind with an implicit animation.
        CATransaction.setDisableActions(true)
        fadeMask.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height)
        let end = Double(min(fadeHeight / height, 1))
        fadeMask.locations = Self.rampPositions.map { NSNumber(value: $0 * end) }
        CATransaction.commit()
    }
}

private final class ClipPassthroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// With `delaysContentTouches = false`, UIKit's default refuses to cancel touches in
/// `UIControl`s, so a drag that starts on a line's timestamp or
/// chevron finishes as a tap instead of scrolling. Let the scroll take those touches.
private final class ClipTranscriptScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool {
        if view is UITextInput { return super.touchesShouldCancel(in: view) }
        return true
    }
}

/// CADisplayLink retains its target; this keeps the controller releasable.
private final class DisplayLinkProxy: NSObject {
    weak var target: ClipPlayerViewController?

    init(_ target: ClipPlayerViewController) {
        self.target = target
    }

    @objc func tick() {
        target?.tick()
    }
}


/// Experiment: the clip's VOCAB / GRAMMAR / notes in a bottom sheet.
private final class ClipHighlightsSheetViewController: UIViewController {
    var onSelectVocabulary: ((String) -> Void)?
    var onSelectGrammar: ((DialogueGrammarPatternRef) -> Void)?

    private let highlights: DialogueLearningHighlights
    private let scrollView = UIScrollView()
    private let content = DialogueLearningHighlightsContentView()

    init(highlights: DialogueLearningHighlights) {
        self.highlights = highlights
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ExperimentPalette.pageBackground
        title = "Highlights"
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        content.translatesAutoresizingMaskIntoConstraints = false
        content.configure(highlights: highlights)
        content.onSelectVocabulary = { [weak self] in self?.onSelectVocabulary?($0) }
        content.onSelectGrammar = { [weak self] in self?.onSelectGrammar?($0) }
        view.addSubview(scrollView)
        scrollView.addSubview(content)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            content.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 8),
            content.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 20),
            content.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -20),
            content.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -32),
            content.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -40),
        ])
    }
}

// MARK: - Saved word source

extension ClipPlayerViewController: VocabularySourceProviding {
    /// Fallback for a word saved straight from the player, with no line breakdown in between.
    var vocabularySource: VocabularySource? {
        vocabularySource(for: nil)
    }
}
