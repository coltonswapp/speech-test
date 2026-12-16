//
//  ImmersionJourneySteps.swift
//  shizen
//
//  The swipe-up flow's story from the demos to the paywall: the route, the pace, then
//  where it gets them.
//
//    Plan      Hana builds the path (the route: level → stories → clips → less help → goal)
//    Pace      with the plan set, how many minutes a day
//    Commit    the promise to follow the plan, and the reminder (`ImmersionCommitReminderStepViewController`)
//    Outlook   the first 8 weeks at that pace, as a chart with milestones
//
//  Also the "How languages stick" sweet-spot chart (`ImmersionSweetSpotView`).
//
//  The outlook's numbers are this app's own math (`ImmersionContent.DailyMix` every day), not
//  research figures, and its goal line is where the path points, not a promise.
//

import NNKit
import UIKit

// MARK: - Shared

extension ImmersionGoal {
    /// The choice without its emoji: "Travel around Japan".
    var title: String {
        choice.components(separatedBy: "  ").last ?? choice
    }
}

extension TutorLevel {
    /// Where the path starts, in the words of the level cards.
    var pathStart: String {
        switch self {
        case .brandNew: return "From zero"
        case .kana, .someKanji: return "From bits and pieces"
        case .conversational: return "From everyday conversation"
        }
    }
}

/// What a pace adds up to, every day at `ImmersionContent.DailyMix`.
struct ImmersionOutlook {
    static let weeks = 8

    let minutesPerDay: Int
    private let mix: ImmersionContent.DailyMix

    init(minutesPerDay: Int) {
        self.minutesPerDay = minutesPerDay
        mix = ImmersionContent.DailyMix(minutes: minutesPerDay)
    }

    func clips(afterWeeks weeks: Int) -> Int { mix.clips * 7 * weeks }
    func listens(afterWeeks weeks: Int) -> Int { (mix.scenes + mix.clips) * 7 * weeks }
    func hours(afterWeeks weeks: Int) -> Int { minutesPerDay * 7 * weeks / 60 }

    /// "≈ 280 scenes and clips"
    var weekEightListens: String {
        "≈ \(listens(afterWeeks: Self.weeks).formatted()) scenes and clips"
    }
}

/// Shared card chrome: the plan card's surface, radius, and hairline.
private final class ImmersionJourneyCard: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = ExperimentPalette.cardSurface
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous
        layer.borderWidth = ExperimentCardStroke.normalWidth
        layer.borderColor = ExperimentPalette.cardBorder.cgColor
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ImmersionJourneyCard, _) in
            view.layer.borderColor = ExperimentPalette.cardBorder.cgColor
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    static func eyebrow(_ text: String, color: UIColor = .secondaryLabel) -> UILabel {
        let label = UILabel()
        label.attributedText = NSAttributedString(string: text.uppercased(), attributes: [
            .font: UIFont.systemFont(ofSize: 12, weight: .heavy),
            .kern: 1.2,
            .foregroundColor: color,
        ])
        return label
    }

    static func roundedFont(ofSize size: CGFloat, weight: UIFont.Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        guard let rounded = base.fontDescriptor.withDesign(.rounded) else { return base }
        return UIFont(descriptor: rounded, size: size)
    }
}

// MARK: - How languages stick · Sweet spot

/// Comprehensible input as a picture: a difficulty bar (too easy · just right · too hard). The
/// marker tries both ends, then settles in the middle, which lights up; the two methods drop in
/// under it as what keeps you there.
final class ImmersionSweetSpotView: UIView {

    private enum Zone: Int, CaseIterable {
        case easy, right, hard

        var title: String {
            switch self {
            case .easy: return "Too easy"
            case .right: return "Just right"
            case .hard: return "Too hard"
            }
        }

        var caption: String {
            switch self {
            case .easy: return "Too easy: nothing new to pick up."
            case .right: return "Just right: you follow along, and the new bits sink in."
            case .hard: return "Too hard: it's just noise."
            }
        }
    }

    private static let markerSize: CGFloat = 30
    private static let trackHeight: CGFloat = 14
    private static let idleColor = UIColor.systemGray4

    private let card = ImmersionJourneyCard()
    private var segments: [UIView] = []
    private var zoneLabels: [UILabel] = []
    private let marker = UIView()
    private var markerCenterX: NSLayoutConstraint?
    private let captionLabel = UILabel()
    private let chipsRow = UIStackView()

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: topAnchor),
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        let eyebrow = ImmersionJourneyCard.eyebrow("How hard is what you hear?")

        // The bar: three segments, the middle one widest.
        let track = UIStackView()
        track.axis = .horizontal
        track.spacing = 3
        track.translatesAutoresizingMaskIntoConstraints = false
        track.layer.cornerRadius = Self.trackHeight / 2
        track.layer.cornerCurve = .continuous
        track.clipsToBounds = true
        segments = Zone.allCases.map { _ in
            let segment = UIView()
            segment.backgroundColor = Self.idleColor
            track.addArrangedSubview(segment)
            return segment
        }

        marker.translatesAutoresizingMaskIntoConstraints = false
        marker.backgroundColor = .label
        marker.layer.cornerRadius = Self.markerSize / 2
        marker.alpha = 0
        let icon = UIImageView(image: UIImage(
            systemName: "headphones",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)
        ))
        icon.tintColor = .systemBackground
        icon.translatesAutoresizingMaskIntoConstraints = false
        marker.addSubview(icon)

        let barArea = UIView()
        barArea.translatesAutoresizingMaskIntoConstraints = false
        barArea.addSubview(track)
        barArea.addSubview(marker)

        let labelsRow = UIView()
        labelsRow.translatesAutoresizingMaskIntoConstraints = false
        zoneLabels = Zone.allCases.map { zone in
            let label = UILabel()
            label.text = zone.title
            label.font = .systemFont(ofSize: 12, weight: .semibold)
            label.textColor = .secondaryLabel
            label.textAlignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            labelsRow.addSubview(label)
            return label
        }

        captionLabel.font = .preferredFont(forTextStyle: .footnote)
        captionLabel.textColor = .secondaryLabel
        captionLabel.textAlignment = .center
        captionLabel.numberOfLines = 2
        captionLabel.text = " "

        chipsRow.axis = .horizontal
        chipsRow.spacing = 8
        chipsRow.alignment = .center
        chipsRow.addArrangedSubview(Self.chip("①  Stories", tint: TutorPalette.sakura))
        chipsRow.addArrangedSubview(Self.chip("②  Real clips", tint: .systemIndigo))
        chipsRow.arrangedSubviews.forEach { $0.alpha = 0 }
        let chipsHolder = UIView()
        chipsRow.translatesAutoresizingMaskIntoConstraints = false
        chipsHolder.addSubview(chipsRow)

        let stack = UIStackView(arrangedSubviews: [eyebrow, barArea, labelsRow, captionLabel, chipsHolder])
        stack.axis = .vertical
        stack.spacing = 10
        stack.setCustomSpacing(16, after: eyebrow)
        stack.setCustomSpacing(6, after: barArea)
        stack.setCustomSpacing(12, after: labelsRow)
        stack.setCustomSpacing(14, after: captionLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        let captionLine = captionLabel.font.lineHeight
        var constraints: [NSLayoutConstraint] = [
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -18),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),

            barArea.heightAnchor.constraint(equalToConstant: Self.markerSize + 8 + Self.trackHeight),
            track.leadingAnchor.constraint(equalTo: barArea.leadingAnchor),
            track.trailingAnchor.constraint(equalTo: barArea.trailingAnchor),
            track.bottomAnchor.constraint(equalTo: barArea.bottomAnchor),
            track.heightAnchor.constraint(equalToConstant: Self.trackHeight),
            segments[0].widthAnchor.constraint(equalTo: track.widthAnchor, multiplier: 0.28),
            segments[1].widthAnchor.constraint(equalTo: track.widthAnchor, multiplier: 0.44),

            marker.topAnchor.constraint(equalTo: barArea.topAnchor),
            marker.widthAnchor.constraint(equalToConstant: Self.markerSize),
            marker.heightAnchor.constraint(equalToConstant: Self.markerSize),
            icon.centerXAnchor.constraint(equalTo: marker.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: marker.centerYAnchor),

            // Room for two lines, so the card doesn't change height as the caption changes.
            captionLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: ceil(captionLine * 2)),

            chipsRow.topAnchor.constraint(equalTo: chipsHolder.topAnchor),
            chipsRow.bottomAnchor.constraint(equalTo: chipsHolder.bottomAnchor),
            chipsRow.centerXAnchor.constraint(equalTo: chipsHolder.centerXAnchor),
            chipsRow.leadingAnchor.constraint(greaterThanOrEqualTo: chipsHolder.leadingAnchor),
        ]
        for (label, segment) in zip(zoneLabels, segments) {
            constraints += [
                label.topAnchor.constraint(equalTo: labelsRow.topAnchor),
                label.bottomAnchor.constraint(equalTo: labelsRow.bottomAnchor),
                label.centerXAnchor.constraint(equalTo: segment.centerXAnchor),
            ]
        }
        NSLayoutConstraint.activate(constraints)
        place(at: .easy)

        isAccessibilityElement = true
        accessibilityLabel = "Too easy, just right, too hard. Immersion means lots of Japanese that's just right: "
            + "a little above your level. Shizen keeps you there with stories and real clips."
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The marker visits too easy, then too hard, then settles on just right, which lights up;
    /// then the two method chips drop in. Tap-to-advance lands it on the end state.
    func play(on timeline: TutorTimeline, completion: @escaping () -> Void) {
        layoutIfNeeded()
        marker.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
        UIView.animate(springDuration: 0.4, bounce: 0.3) {
            self.marker.alpha = 1
            self.marker.transform = .identity
        }
        highlight(.easy)
        timeline.after(1.3) { [weak self] in
            self?.move(to: .hard)
            HapticsHelper.superLightHaptic()
        }
        timeline.after(2.6) { [weak self] in
            guard let self else { return }
            self.move(to: .right)
            UIView.animate(withDuration: 0.4, delay: 0.25, options: [.beginFromCurrentState]) {
                self.segments[Zone.right.rawValue].backgroundColor = TutorPalette.sakura
            }
            HapticsHelper.successHaptic()
        }
        timeline.after(3.4) { [weak self] in
            guard let self else { return }
            let chips = self.chipsRow.arrangedSubviews
            chips.forEach { $0.prepareForSlideIn(slideDistance: TutorStepViewController.slideDistance(10)) }
            UIView.animateSlideIn(chips, duration: 0.5, stagger: 0.12, initialDelay: 0)
        }
        timeline.after(4.1) { completion() }
    }

    private func move(to zone: Zone) {
        place(at: zone)
        UIView.animate(springDuration: 0.55, bounce: 0.25) {
            self.layoutIfNeeded()
        }
        highlight(zone)
    }

    private func place(at zone: Zone) {
        markerCenterX?.isActive = false
        markerCenterX = marker.centerXAnchor.constraint(equalTo: segments[zone.rawValue].centerXAnchor)
        markerCenterX?.isActive = true
    }

    private func highlight(_ zone: Zone) {
        for (index, label) in zoneLabels.enumerated() {
            let isOn = index == zone.rawValue
            label.textColor = isOn ? (zone == .right ? TutorPalette.sakura : .label) : .secondaryLabel
            label.font = .systemFont(ofSize: 12, weight: isOn ? .bold : .semibold)
        }
        UIView.transition(with: captionLabel, duration: 0.2, options: [.transitionCrossDissolve]) {
            self.captionLabel.text = zone.caption
        }
    }

    private static func chip(_ text: String, tint: UIColor) -> UIView {
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 14, weight: .bold)
        label.textColor = tint
        label.translatesAutoresizingMaskIntoConstraints = false
        let chip = UIView()
        chip.backgroundColor = tint.withAlphaComponent(0.14)
        chip.layer.cornerRadius = 15
        chip.layer.cornerCurve = .continuous
        chip.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: chip.topAnchor, constant: 7),
            label.bottomAnchor.constraint(equalTo: chip.bottomAnchor, constant: -7),
            label.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -12),
        ])
        return chip
    }
}

// MARK: - Plan · Path card

/// The route, top to bottom: what they've already done, the two methods, leaning on help less,
/// and their goal at the end. Each stop is a tinted node on a thin line; `rows` cascade in. A
/// stop can show real lessons as a row of thumbnails under its text.
final class ImmersionPathCard: UIView {

    struct Stop {
        let symbol: String
        let tint: UIColor
        let title: String
        let detail: String
        var lessons: [ImmersionContent.PathLessons.Lesson] = []
    }

    private static let nodeSize: CGFloat = 30
    private static let rowSpacing: CGFloat = 16
    private static let thumbnailAspect: CGFloat = 0.62

    private(set) var rows: [UIView] = []

    init(eyebrow: String, stops: [Stop]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let card = ImmersionJourneyCard()
        addSubview(card)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = Self.rowSpacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        let eyebrowLabel = ImmersionJourneyCard.eyebrow(eyebrow, color: TutorPalette.sakura)
        stack.addArrangedSubview(eyebrowLabel)
        stack.setCustomSpacing(14, after: eyebrowLabel)
        rows = stops.enumerated().map { index, stop in
            Self.row(for: stop, continues: index < stops.count - 1)
        }
        rows.forEach { stack.addArrangedSubview($0) }
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: topAnchor),
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -18),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
        ])

        isAccessibilityElement = true
        accessibilityLabel = "Your path. " + stops.map { "\($0.title): \($0.detail)" }.joined(separator: ". ")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func row(for stop: Stop, continues: Bool) -> UIView {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false

        let node = UIView()
        node.backgroundColor = stop.tint
        node.layer.cornerRadius = nodeSize / 2
        node.translatesAutoresizingMaskIntoConstraints = false
        let icon = UIImageView(image: UIImage(
            systemName: stop.symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)
        ))
        icon.tintColor = .white
        icon.translatesAutoresizingMaskIntoConstraints = false
        node.addSubview(icon)

        let title = UILabel()
        title.text = stop.title
        title.font = .systemFont(ofSize: 16, weight: .semibold)
        title.textColor = .label
        title.numberOfLines = 0
        let detail = UILabel()
        detail.text = stop.detail
        detail.font = .preferredFont(forTextStyle: .footnote)
        detail.textColor = .secondaryLabel
        detail.numberOfLines = 0
        let text = UIStackView(arrangedSubviews: [title, detail])
        text.axis = .vertical
        text.spacing = 2
        text.translatesAutoresizingMaskIntoConstraints = false
        if !stop.lessons.isEmpty {
            let tiles = lessonTiles(stop.lessons)
            text.addArrangedSubview(tiles)
            text.setCustomSpacing(10, after: detail)
        }

        row.addSubview(node)
        row.addSubview(text)
        var constraints = [
            node.topAnchor.constraint(equalTo: row.topAnchor),
            node.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            node.widthAnchor.constraint(equalToConstant: nodeSize),
            node.heightAnchor.constraint(equalToConstant: nodeSize),
            icon.centerXAnchor.constraint(equalTo: node.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: node.centerYAnchor),
            row.bottomAnchor.constraint(greaterThanOrEqualTo: node.bottomAnchor),

            text.topAnchor.constraint(equalTo: row.topAnchor, constant: 1),
            text.leadingAnchor.constraint(equalTo: node.trailingAnchor, constant: 12),
            text.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            text.bottomAnchor.constraint(equalTo: row.bottomAnchor),
        ]
        if continues {
            // Down to the next stop's node, across the gap between rows.
            let line = UIView()
            line.backgroundColor = UIColor.separator
            line.translatesAutoresizingMaskIntoConstraints = false
            row.insertSubview(line, belowSubview: node)
            constraints += [
                line.topAnchor.constraint(equalTo: node.bottomAnchor),
                line.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: rowSpacing),
                line.centerXAnchor.constraint(equalTo: node.centerXAnchor),
                line.widthAnchor.constraint(equalToConstant: 2),
            ]
        }
        NSLayoutConstraint.activate(constraints)
        return row
    }

    /// Up to three real lessons side by side: thumbnail over title. Always three columns, so one
    /// or two lessons keep the same size.
    private static func lessonTiles(_ lessons: [ImmersionContent.PathLessons.Lesson]) -> UIView {
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 8
        row.alignment = .top
        row.distribution = .fillEqually
        for index in 0 ..< ImmersionContent.pathLessonPreviewCount {
            guard lessons.indices.contains(index) else {
                row.addArrangedSubview(UIView())
                continue
            }
            let lesson = lessons[index]
            let image = UIImageView()
            image.contentMode = .scaleAspectFill
            image.clipsToBounds = true
            image.backgroundColor = .systemGray5
            image.layer.cornerRadius = 8
            image.layer.cornerCurve = .continuous
            image.translatesAutoresizingMaskIntoConstraints = false
            image.heightAnchor.constraint(equalTo: image.widthAnchor, multiplier: thumbnailAspect).isActive = true
            if let url = lesson.thumbnailURL {
                if let cached = LessonThumbnailLoader.cachedImage(for: url) {
                    image.image = cached
                } else {
                    LessonThumbnailLoader.load(url: url) { [weak image] loaded in
                        guard let image, let loaded else { return }
                        UIView.transition(with: image, duration: 0.2, options: [.transitionCrossDissolve]) {
                            image.image = loaded
                        }
                    }
                }
            }
            let title = UILabel()
            title.text = lesson.title
            title.font = .systemFont(ofSize: 11, weight: .semibold)
            title.textColor = .secondaryLabel
            title.numberOfLines = 2
            let tile = UIStackView(arrangedSubviews: [image, title])
            tile.axis = .vertical
            tile.spacing = 4
            row.addArrangedSubview(tile)
        }
        return row
    }
}

// MARK: - Plan · Build

/// Hana builds the route while she works at the bottom (a short checklist, about four seconds),
/// then the path card cascades in and she flies up to cheer it on. The minutes come next, on
/// their own screen (`ImmersionPaceStepViewController`).
final class ImmersionPathStepViewController: ImmersionStepViewController {

    override var progressBeatCount: Int { 2 }

    private static let hanaSize: CGFloat = 120

    private var chat: TutorChatView?
    private let checklist = UIStackView()
    /// Where Hana works while the path builds: the empty CTA area, under the checklist.
    private let hanaSpot = UIView()

    /// The goal's ballpark when there's no goal this session.
    private static let defaultClipBallpark = 400

    private var checklistCount: Int { immersion.listeningGoal == nil ? 3 : 4 }

    /// Each row's text, read when the row comes in, so the lesson count can still land.
    /// The lesson count is real (`ImmersionSession.pathLessons`); the clip number is a ballpark.
    private func checklistText(at index: Int) -> String {
        let goal = immersion.listeningGoal
        switch index {
        case 0:
            guard let lessons = immersion.pathLessons else { return "Pitching stories at your level" }
            let count = lessons.levelLessonCount
            return "Found \(count) story \(count == 1 ? "lesson" : "lessons") at your level"
        case 1:
            guard let goal else { return "Found \(Self.defaultClipBallpark)+ real clips at your level" }
            return "Found \(goal.clipBallpark)+ \(goal.clipKind) clips at your level"
        case 2 where goal != nil:
            return "Aiming it all at “\(goal?.title ?? "")”"
        default:
            return "Putting your plan together"
        }
    }

    /// Real where it can be: the scene they just heard, their level's first unit and lessons,
    /// the clips leaning toward their goal. Falls back to plain copy for anything not loaded.
    private var stops: [ImmersionPathCard.Stop] {
        let lessons = immersion.pathLessons
        let goal = immersion.listeningGoal
        let start: ImmersionPathCard.Stop = immersion.heardScene.map { scene in
            ImmersionPathCard.Stop(symbol: "checkmark", tint: .systemGreen, title: "Already started",
                  detail: "You heard “\(scene.scenario.menuTitle)” and watched your first real clip")
        } ?? ImmersionPathCard.Stop(symbol: "mappin", tint: .systemGray, title: immersion.level.pathStart,
                   detail: "Everything starts at your level")
        let stories: ImmersionPathCard.Stop = lessons.map { lessons -> ImmersionPathCard.Stop in
            let count = lessons.levelLessonCount
            return ImmersionPathCard.Stop(symbol: "headphones", tint: TutorPalette.sakura, title: "Stories at your level",
                         detail: "Starting with \(lessons.unitTitle) · \(count) \(count == 1 ? "lesson" : "lessons")",
                         lessons: lessons.firstLessons)
        } ?? ImmersionPathCard.Stop(symbol: "headphones", tint: TutorPalette.sakura, title: "Stories at your level",
                   detail: "Short scenes with help on every word")
        let clips: ImmersionPathCard.Stop = .init(
            symbol: "play.rectangle.fill", tint: .systemIndigo, title: "Real clips, every day",
            detail: goal.map { "Leaning toward \($0.clipKind) clips · \($0.clipBallpark)+ at your level" }
                ?? "Real speed, synced transcripts, picked for you"
        )
        return [
            start,
            stories,
            clips,
            .init(symbol: "ear", tint: .systemTeal, title: "Less English, more Japanese",
                  detail: "Lean on the help less as your ear catches up"),
            .init(symbol: "flag.checkered", tint: .systemOrange,
                  title: goal?.title ?? "Natural, everyday Japanese",
                  detail: "Your goal"),
        ]
    }

    override func buildStage() {
        setupOnboarding(title: "Let’s build you a plan…", subtitle: "Hana is mapping out your path.")
        chat = nil
        // Usually loaded during the lesson demo already; this is the fallback.
        immersion.startLoadingPathLessons()

        checklist.arrangedSubviews.forEach { $0.removeFromSuperview() }
        checklist.axis = .vertical
        checklist.spacing = 18
        checklist.alpha = 1
        checklist.transform = .identity
        checklist.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(checklist)
        NSLayoutConstraint.activate([
            checklist.topAnchor.constraint(equalTo: stage.topAnchor, constant: 28),
            checklist.leadingAnchor.constraint(equalTo: stage.leadingAnchor, constant: 36),
            checklist.trailingAnchor.constraint(equalTo: stage.trailingAnchor, constant: -36),
        ])

        // On `view`, below the clipped stage. Re-added each build so constraints don't pile up.
        hanaSpot.removeFromSuperview()
        hanaSpot.translatesAutoresizingMaskIntoConstraints = false
        hanaSpot.isUserInteractionEnabled = false
        view.addSubview(hanaSpot)
        NSLayoutConstraint.activate([
            hanaSpot.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            hanaSpot.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
            hanaSpot.widthAnchor.constraint(equalToConstant: Self.hanaSize),
            hanaSpot.heightAnchor.constraint(equalToConstant: Self.hanaSize),
        ])
    }

    /// First time in: she pops in at the bottom and gets to work. Coming back from the promise,
    /// she's already in the chat.
    override func hanaStageDidAppear(firstTime: Bool) {
        guard firstTime, let hanaStage else {
            hanaStage?.hide()
            return
        }
        hanaStage.dock(at: hanaSpot, expression: MascotPreset.working.expression)
    }

    override func play() {
        timeline.after(0.4) { [weak self] in
            self?.runChecklist(index: 0)
        }
    }

    private func runChecklist(index: Int) {
        guard index < checklistCount else {
            timeline.after(0.4) { [weak self] in self?.revealPath() }
            return
        }
        let row = TutorChecklistRow(text: checklistText(at: index))
        checklist.addArrangedSubview(row)
        slideIn([row])
        row.startWorking()
        timeline.after(0.75 + Double(index) * 0.12) { [weak self] in
            row.complete()
            HapticsHelper.superLightHaptic()
            self?.timeline.after(0.15) { [weak self] in
                self?.runChecklist(index: index + 1)
            }
        }
    }

    /// The checklist lifts away and the path card cascades in, stop by stop. Hana keeps working
    /// at the bottom until she speaks, then flies up into the chat.
    private func revealPath() {
        let checklist = checklist
        UIView.animate(withDuration: AnimationDefaults.standardDuration) {
            checklist.alpha = 0
            checklist.transform = CGAffineTransform(translationX: 0, y: -16)
        }
        advanceProgressBeat(to: 1)
        transitionHeader(title: "Here’s your plan.", subtitle: "Built for \(immersion.displayName) · \(immersion.level.pathStart.lowercased())")

        let chat = installChat()
        self.chat = chat
        let card = ImmersionPathCard(eyebrow: "Your path", stops: stops)
        card.rows.forEach { $0.alpha = 0 }
        timeline.after(0.2) { [weak self] in
            guard let self else { return }
            chat.appendCustom(card)
            HapticsHelper.successHaptic()
            for (index, row) in card.rows.enumerated() {
                self.timeline.after(0.3 + Double(index) * 0.22) { [weak self] in
                    self?.slideIn([row])
                    HapticsHelper.superLightHaptic()
                }
            }
            let landed = 0.3 + Double(card.rows.count) * 0.22 + 0.7
            self.timeline.after(landed) { [weak self] in self?.cheerPlan() }
        }
    }

    private func cheerPlan() {
        chat?.play([
            .tutorJapanese(TutorLine("できた！", "All done!")),
            .tutorText("This plan is going to be **great**!"),
        ]) { [weak self] in
            self?.revealCTA("Love it")
        }
    }
}

// MARK: - Pace

/// With the plan set, Hana asks how much time a day; picking one brings in the CTA to the promise.
final class ImmersionPaceStepViewController: ImmersionStepViewController {

    private static let paceIcons = ["☕️", "🍵", "🔥"]

    private var chat: TutorChatView?
    private var paceCards: [OnboardingSummaryCard] = []

    override func buildStage() {
        setupOnboarding(title: "How much time each day?", subtitle: "A scene takes about three minutes. Most clips, about one.")
        paceCards = []
        chat = installChat()
    }

    override func play() {
        timeline.after(0.35) { [weak self] in
            self?.chat?.play([
                .tutorText("With your plan set, how much time would you like to study **every day**?"),
            ]) { [weak self] in
                self?.showPaceOptions()
            }
        }
    }

    private func showPaceOptions() {
        guard let chat else { return }
        paceCards = ImmersionContent.minuteOptions.enumerated().map { index, minutes in
            let card = OnboardingSummaryCard()
            let icon = Self.paceIcons.indices.contains(index) ? Self.paceIcons[index] : "🎧"
            card.text = "\(icon)  \(minutes) min a day"
            card.detail = "That's \(ImmersionContent.DailyMix(minutes: minutes).summary)"
            card.addAction(UIAction { [weak self, weak card] _ in
                guard let self, let card else { return }
                immersion.minutesPerDay = minutes
                paceCards.forEach { $0.isChosen = $0 === card }
                playSelectionHaptic()
                revealCTA("That’s my pace")
            }, for: .touchUpInside)
            return card
        }
        chat.appendCustom(paceCards, stagger: 0.07, scrollDuration: 0.4)
    }
}

// MARK: - Outlook · The first 8 weeks

/// After the promise: what their pace adds up to over 8 weeks, as a line that draws itself with
/// milestones popping in at weeks 1, 4, and 8, then where it's all pointing (their goal).
final class ImmersionOutlookStepViewController: ImmersionStepViewController {

    override var progressBeatCount: Int { 2 }

    private var chat: TutorChatView?

    override func buildStage() {
        setupOnboarding(title: "Your first 8 weeks", subtitle: "At \(immersion.minutesPerDay) min a day, every day.")
        chat = installChat()
    }

    override func play() {
        let outlook = ImmersionOutlook(minutesPerDay: immersion.minutesPerDay)
        let card = ImmersionOutlookCard(outlook: outlook, goalMoment: immersion.listeningGoal?.moment)
        timeline.after(0.3) { [weak self] in
            guard let self, let chat = self.chat else { return }
            chat.appendCustom(card)
            self.timeline.after(0.4) { [weak self] in
                guard let self else { return }
                card.play(on: self.timeline) { [weak self] in
                    self?.playReaction()
                }
            }
        }
    }

    private func playReaction() {
        advanceProgressBeat(to: 1)
        chat?.play([
            .tutorJapanese(TutorLine("すごいでしょ？", "Pretty great, right?")),
            .tutorText("All of it, just **\(immersion.minutesPerDay) minutes** at a time."),
        ]) { [weak self] in
            self?.revealCTA("I’m in")
        }
    }
}

/// The outlook card: a self-drawing line of everything heard (scenes and clips, cumulative) over
/// 8 weeks, three milestone rows, and the goal it points toward.
final class ImmersionOutlookCard: UIView {

    private let chart: OutlookLineChart
    private let milestoneRows: [UIView]
    private let goalRow: UIView?

    init(outlook: ImmersionOutlook, goalMoment: String?) {
        let weeks = ImmersionOutlook.weeks
        let milestones: [(week: Int, tint: UIColor, text: String)] = [
            (1, TutorPalette.sakura, "Your first story lesson, start to finish"),
            (4, .systemIndigo, "≈ \(outlook.clips(afterWeeks: 4).formatted()) real clips at your level"),
            (weeks, .systemOrange, "\(outlook.weekEightListens) · \(outlook.hours(afterWeeks: weeks)) hrs of Japanese"),
        ]
        chart = OutlookLineChart(weeks: weeks, milestones: milestones.map { (week: $0.week, tint: $0.tint) })
        milestoneRows = milestones.map { Self.milestoneRow(week: $0.week, tint: $0.tint, text: $0.text) }
        goalRow = goalMoment.map(Self.goalRow(moment:))
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let card = ImmersionJourneyCard()
        addSubview(card)
        let eyebrow = ImmersionJourneyCard.eyebrow("At \(outlook.minutesPerDay) min a day")
        let stack = UIStackView(arrangedSubviews: ([eyebrow, chart] as [UIView]) + milestoneRows + [goalRow].compactMap { $0 })
        stack.axis = .vertical
        stack.spacing = 12
        stack.setCustomSpacing(10, after: eyebrow)
        stack.setCustomSpacing(18, after: chart)
        if let last = milestoneRows.last, goalRow != nil {
            stack.setCustomSpacing(16, after: last)
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: topAnchor),
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -18),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
            chart.heightAnchor.constraint(equalToConstant: 150),
        ])
        milestoneRows.forEach { $0.alpha = 0 }
        goalRow?.alpha = 0

        isAccessibilityElement = true
        accessibilityLabel = "Your first 8 weeks at \(outlook.minutesPerDay) minutes a day. "
            + milestones.map { "Week \($0.week): \($0.text)" }.joined(separator: ". ")
            + (goalMoment.map { ". Getting closer to \($0)." } ?? "")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The line draws; each milestone row slides in as its dot pops; then the goal.
    func play(on timeline: TutorTimeline, completion: @escaping () -> Void) {
        layoutIfNeeded()
        let drawDuration: TimeInterval = 1.4
        chart.play(on: timeline, duration: drawDuration) { [weak self] index in
            guard let self, self.milestoneRows.indices.contains(index) else { return }
            let row = self.milestoneRows[index]
            row.prepareForSlideIn(slideDistance: TutorStepViewController.slideDistance(12))
            row.animateSlideIn(duration: 0.45)
        }
        let afterLine = drawDuration + 0.5
        if let goalRow {
            timeline.after(afterLine) {
                goalRow.prepareForSlideIn(slideDistance: TutorStepViewController.slideDistance(12))
                goalRow.animateSlideIn(duration: 0.5)
                HapticsHelper.successHaptic()
            }
        }
        timeline.after(afterLine + (goalRow == nil ? 0.2 : 0.9)) { completion() }
    }

    private static func milestoneRow(week: Int, tint: UIColor, text: String) -> UIView {
        let badge = UILabel()
        badge.attributedText = NSAttributedString(string: "WEEK \(week)", attributes: [
            .font: UIFont.systemFont(ofSize: 11, weight: .heavy),
            .kern: 0.8,
            .foregroundColor: tint,
        ])
        badge.textAlignment = .center
        badge.translatesAutoresizingMaskIntoConstraints = false
        let badgeBox = UIView()
        badgeBox.backgroundColor = tint.withAlphaComponent(0.14)
        badgeBox.layer.cornerRadius = 8
        badgeBox.layer.cornerCurve = .continuous
        badgeBox.translatesAutoresizingMaskIntoConstraints = false
        badgeBox.addSubview(badge)

        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = .label
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false

        let row = UIView()
        row.addSubview(badgeBox)
        row.addSubview(label)
        NSLayoutConstraint.activate([
            badgeBox.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            badgeBox.centerYAnchor.constraint(equalTo: label.centerYAnchor),
            badgeBox.widthAnchor.constraint(equalToConstant: 64),
            badge.topAnchor.constraint(equalTo: badgeBox.topAnchor, constant: 5),
            badge.bottomAnchor.constraint(equalTo: badgeBox.bottomAnchor, constant: -5),
            badge.leadingAnchor.constraint(equalTo: badgeBox.leadingAnchor, constant: 4),
            badge.trailingAnchor.constraint(equalTo: badgeBox.trailingAnchor, constant: -4),
            row.topAnchor.constraint(lessThanOrEqualTo: badgeBox.topAnchor),
            row.bottomAnchor.constraint(greaterThanOrEqualTo: badgeBox.bottomAnchor),

            label.topAnchor.constraint(equalTo: row.topAnchor),
            label.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            label.leadingAnchor.constraint(equalTo: badgeBox.trailingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: row.trailingAnchor),
        ])
        return row
    }

    private static func goalRow(moment: String) -> UIView {
        let label = UILabel()
        let text = NSMutableAttributedString(string: "🏁  Getting closer to ", attributes: [
            .font: UIFont.preferredFont(forTextStyle: .subheadline),
            .foregroundColor: UIColor.secondaryLabel,
        ])
        text.append(NSAttributedString(string: moment + ".", attributes: [
            .font: UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold),
            .foregroundColor: UIColor.label,
        ]))
        label.attributedText = text
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false

        let box = UIView()
        box.backgroundColor = UIColor.systemOrange.withAlphaComponent(0.1)
        box.layer.cornerRadius = 14
        box.layer.cornerCurve = .continuous
        box.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
            label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -12),
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
        ])
        return box
    }
}

/// Everything heard, cumulative, from today to week `weeks`: a line over a soft fill, a dot at
/// each milestone week, and "Today · Wk 4 · Wk 8" along the bottom. Every day at the same pace,
/// so the line is straight; the milestones carry the story.
private final class OutlookLineChart: UIView {

    private static let axisHeight: CGFloat = 18
    private static let dotSize: CGFloat = 12
    private static let lineColor = TutorPalette.sakura

    private let weeks: Int
    private let milestones: [(week: Int, tint: UIColor)]
    private let baseline = CAShapeLayer()
    private let line = CAShapeLayer()
    private let fill = CAGradientLayer()
    private let fillMask = CAShapeLayer()
    private var dots: [UIView] = []
    private var axisLabels: [(week: Int, label: UILabel)] = []

    init(weeks: Int, milestones: [(week: Int, tint: UIColor)]) {
        self.weeks = weeks
        self.milestones = milestones
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        baseline.strokeColor = ExperimentPalette.cardBorder.cgColor
        baseline.lineWidth = 1
        baseline.fillColor = nil
        layer.addSublayer(baseline)

        fill.colors = [Self.lineColor.withAlphaComponent(0.28).cgColor, Self.lineColor.withAlphaComponent(0).cgColor]
        fill.startPoint = CGPoint(x: 0.5, y: 0)
        fill.endPoint = CGPoint(x: 0.5, y: 1)
        fill.mask = fillMask
        fill.opacity = 0
        layer.addSublayer(fill)

        line.strokeColor = Self.lineColor.cgColor
        line.lineWidth = 3
        line.lineCap = .round
        line.fillColor = nil
        line.strokeEnd = 0
        layer.addSublayer(line)

        dots = milestones.map { milestone in
            let dot = UIView()
            dot.backgroundColor = milestone.tint
            dot.layer.cornerRadius = Self.dotSize / 2
            dot.layer.borderWidth = 2.5
            dot.layer.borderColor = ExperimentPalette.cardSurface.cgColor
            dot.alpha = 0
            addSubview(dot)
            return dot
        }

        for (week, text) in [(0, "Today"), (weeks / 2, "Wk \(weeks / 2)"), (weeks, "Wk \(weeks)")] {
            let label = UILabel()
            label.text = text
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = .secondaryLabel
            label.sizeToFit()
            addSubview(label)
            axisLabels.append((week: week, label: label))
        }

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: OutlookLineChart, _) in
            view.baseline.strokeColor = ExperimentPalette.cardBorder.cgColor
            view.dots.forEach { $0.layer.borderColor = ExperimentPalette.cardSurface.cgColor }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The plot area: inset so the end dot and the labels stay inside.
    private var plot: CGRect {
        let inset = Self.dotSize / 2 + 2
        return CGRect(
            x: inset,
            y: inset,
            width: max(0, bounds.width - inset * 2),
            height: max(0, bounds.height - Self.axisHeight - inset - 4)
        )
    }

    private func point(atWeek week: Int) -> CGPoint {
        let progress = CGFloat(week) / CGFloat(weeks)
        let plot = plot
        return CGPoint(x: plot.minX + plot.width * progress, y: plot.maxY - plot.height * progress)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Standalone layers animate every change by default; layout should just land.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let plot = plot
        let start = point(atWeek: 0)
        let end = point(atWeek: weeks)

        let base = UIBezierPath()
        base.move(to: CGPoint(x: plot.minX, y: plot.maxY))
        base.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
        baseline.path = base.cgPath

        let path = UIBezierPath()
        path.move(to: start)
        path.addLine(to: end)
        line.path = path.cgPath

        fill.frame = bounds
        let area = UIBezierPath()
        area.move(to: start)
        area.addLine(to: end)
        area.addLine(to: CGPoint(x: end.x, y: plot.maxY))
        area.close()
        fillMask.path = area.cgPath

        for (dot, milestone) in zip(dots, milestones) {
            dot.bounds = CGRect(x: 0, y: 0, width: Self.dotSize, height: Self.dotSize)
            dot.center = point(atWeek: milestone.week)
        }
        for (week, label) in axisLabels {
            let x = point(atWeek: week).x
            let width = label.bounds.width
            let clampedX = min(max(x - width / 2, 0), bounds.width - width)
            label.frame = CGRect(x: clampedX, y: bounds.height - Self.axisHeight + 2, width: width, height: label.bounds.height)
        }
    }

    /// Draws the line over `duration`, fades the fill in under it, and pops each milestone dot as
    /// the line reaches it, calling `milestoneReached` with its index.
    func play(on timeline: TutorTimeline, duration: TimeInterval, milestoneReached: @escaping (Int) -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.strokeEnd = 1
        fill.opacity = 1
        CATransaction.commit()

        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0
        draw.toValue = 1
        draw.duration = duration
        draw.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        line.add(draw, forKey: "draw")

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = duration
        fade.beginTime = CACurrentMediaTime() + duration * 0.3
        fade.fillMode = .backwards
        fill.add(fade, forKey: "fade")

        for (index, milestone) in milestones.enumerated() {
            // Ease-in-out timing: roughly where the stroke is at this week.
            let progress = Double(milestone.week) / Double(weeks)
            let delay = duration * Self.easeInOutInverse(progress)
            let dot = dots[index]
            timeline.after(delay) {
                dot.transform = CGAffineTransform(scaleX: 0.3, y: 0.3)
                UIView.animate(springDuration: 0.45, bounce: 0.45) {
                    dot.alpha = 1
                    dot.transform = .identity
                }
                HapticsHelper.lightHaptic()
                milestoneReached(index)
            }
        }
    }

    /// When an ease-in-out curve reaches `progress`: close enough for timing the dots.
    private static func easeInOutInverse(_ progress: Double) -> Double {
        // Smoothstep inverse, solved numerically; it's monotonic on 0...1.
        var low = 0.0
        var high = 1.0
        for _ in 0 ..< 20 {
            let mid = (low + high) / 2
            let value = mid * mid * (3 - 2 * mid)
            if value < progress { low = mid } else { high = mid }
        }
        return (low + high) / 2
    }
}
