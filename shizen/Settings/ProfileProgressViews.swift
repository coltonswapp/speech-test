//
//  ProfileProgressViews.swift
//  shizen
//
//  Profile cards: the stat tiles, one colored row per JLPT level with a
//  progress bar, and Hana at the bottom, who changes mood when tapped.
//  Settings shows the stat tiles too, from the same `ProfileProgressSummary`.
//

import UIKit

// MARK: - Numbers

/// The numbers behind the stat tiles and level rows, so Settings and Profile agree.
@MainActor
enum ProfileProgressSummary {
    struct Track {
        let level: Int
        let completed: Int
        let total: Int
        let stars: Int
    }

    /// Uses the cached lesson index only. Tracks with no playable scenes are left out.
    static func tracks() -> [Track] {
        guard let index = ContentCMSClient.cachedDialogueLessonIndex() else { return [] }
        return DialogueLessonTrack.allCases.compactMap { track in
            let progress = LessonUnitSectionBuilder.trackProgress(
                from: index,
                track: track,
                progress: DialogueProgressStore.shared
            )
            guard progress.totalScenes > 0 else { return nil }
            return Track(
                level: track.rawValue,
                completed: progress.completedScenes,
                total: progress.totalScenes,
                stars: progress.stars
            )
        }
    }

    static func stats(tracks: [Track]? = nil) -> ProfileStatsContentConfiguration {
        let joined = UserProfileStore.shared.profile?.createdAt ?? AuthService.shared.accountCreationDate
        return ProfileStatsContentConfiguration(
            stars: DialogueProgressStore.shared.totalDisplayedStarCount(),
            scenesCompleted: (tracks ?? self.tracks()).reduce(0) { $0 + $1.completed },
            daysSinceJoining: joined.map { daysSince($0) }
        )
    }

    private static func daysSince(_ date: Date, now: Date = Date()) -> Int {
        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: date),
            to: calendar.startOfDay(for: now)
        ).day ?? 0
        return max(days, 0)
    }
}

// MARK: - Shared styling

enum ProfileProgressStyle {
    enum Variant {
        /// One color per stat and per level.
        case colorful
        /// Solid brand badges with dark-ink glyphs: yellow levels; yellow, blue
        /// and pink stats.
        case yellow
    }

    static var variant: Variant = .yellow

    enum Stat {
        case stars, scenes, days
    }

    struct TileColors {
        var background: UIColor
        var badge: UIColor
        var symbol: UIColor
        var value: UIColor
        var caption: UIColor
    }

    struct LevelColors {
        var badge: UIColor
        var badgeText: UIColor
        var barFill: UIColor
        var barTrack: UIColor
    }

    /// Corner radius of an iOS 26 inset-grouped section. Stat tiles use it so they
    /// read as siblings of the sections; level badges nest inside it.
    static let sectionCornerRadius: CGFloat = 26

    /// Radius for a shape inset from the section edge, so its corner follows the
    /// section's curve instead of fighting it.
    static func concentricRadius(inset: CGFloat, minimum: CGFloat = 8) -> CGFloat {
        max(sectionCornerRadius - inset, minimum)
    }

    /// Extra leading and trailing padding on level rows, beyond the cell margins.
    static let levelRowExtraInset: CGFloat = 6

    /// Glyphs and labels on the bright brand badges. White washed out on yellow and
    /// the pastel petals; the mascot themes pair these fills with dark ink.
    static let badgeInk = MascotTheme.darkInk.uiColor

    static var starColor: UIColor {
        variant == .yellow ? Colors.ctaYellow : .systemYellow
    }

    static func colors(for stat: Stat) -> TileColors {
        switch variant {
        case .colorful:
            let tint: UIColor
            switch stat {
            case .stars: tint = .systemYellow
            case .scenes: tint = .systemGreen
            case .days: tint = .systemPink
            }
            return TileColors(
                background: .secondarySystemGroupedBackground,
                badge: tint.withAlphaComponent(0.16),
                symbol: tint,
                value: .label,
                caption: .secondaryLabel
            )
        case .yellow:
            let badge: UIColor
            switch stat {
            case .stars: badge = Colors.ctaYellow
            case .scenes: badge = Colors.petalBlue
            case .days: badge = Colors.petalPink
            }
            return TileColors(
                background: .secondarySystemGroupedBackground,
                badge: badge,
                symbol: Self.badgeInk,
                value: .label,
                caption: .secondaryLabel
            )
        }
    }

    static func colors(forLevel level: Int) -> LevelColors {
        switch variant {
        case .colorful:
            let tint: UIColor
            switch level {
            case 5: tint = .systemGreen
            case 4: tint = .systemBlue
            case 3: tint = .systemPurple
            case 2: tint = .systemOrange
            default: tint = .systemPink
            }
            return LevelColors(
                badge: tint.withAlphaComponent(0.16),
                badgeText: tint,
                barFill: tint,
                barTrack: tint.withAlphaComponent(0.16)
            )
        case .yellow:
            return LevelColors(
                badge: Colors.ctaYellow,
                badgeText: Self.badgeInk,
                barFill: Colors.ctaYellow,
                barTrack: Colors.ctaYellow.withAlphaComponent(0.22)
            )
        }
    }

    static func roundedFont(_ style: UIFont.TextStyle, weight: UIFont.Weight) -> UIFont {
        let base = UIFont.preferredFont(forTextStyle: style)
        let font = UIFont.systemFont(ofSize: base.pointSize, weight: weight)
        guard let rounded = font.fontDescriptor.withDesign(.rounded) else { return font }
        return UIFontMetrics(forTextStyle: style).scaledFont(for: UIFont(descriptor: rounded, size: 0))
    }
}

/// Capsule bar. Fill width is a fraction of the track.
final class ProfileProgressBar: UIView {
    private let fill = UIView()

    var progress: CGFloat = 0 {
        didSet { setNeedsLayout() }
    }

    var fillColor: UIColor = .systemGreen {
        didSet { applyColors() }
    }

    var trackColor: UIColor = UIColor.systemGreen.withAlphaComponent(0.16) {
        didSet { applyColors() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(fill)
        applyColors()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 8)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        let clamped = min(max(progress, 0), 1)
        // A sliver of color even at a few percent, so started levels look started.
        let width = clamped > 0 ? max(bounds.width * clamped, bounds.height) : 0
        fill.frame = CGRect(x: 0, y: 0, width: width, height: bounds.height)
        fill.layer.cornerRadius = bounds.height / 2
    }

    private func applyColors() {
        backgroundColor = trackColor
        fill.backgroundColor = fillColor
    }
}

// MARK: - Stat tiles

struct ProfileStatsContentConfiguration: UIContentConfiguration, Hashable {
    var stars: Int
    var scenesCompleted: Int
    /// Nil when the join date is unknown; the days tile is left out.
    var daysSinceJoining: Int?

    func makeContentView() -> UIView & UIContentView {
        ProfileStatsContentView(configuration: self)
    }

    func updated(for state: UIConfigurationState) -> Self { self }
}

private final class ProfileStatsContentView: UIView, UIContentView {
    private let stack = UIStackView()
    private var current: ProfileStatsContentConfiguration

    var configuration: UIContentConfiguration {
        get { current }
        set {
            guard let config = newValue as? ProfileStatsContentConfiguration, config != current else { return }
            current = config
            rebuild()
        }
    }

    init(configuration: ProfileStatsContentConfiguration) {
        current = configuration
        super.init(frame: .zero)
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.alignment = .fill
        stack.spacing = 10
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        rebuild()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func rebuild() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        stack.addArrangedSubview(makeTile(
            symbol: "star.fill",
            colors: ProfileProgressStyle.colors(for: .stars),
            value: current.stars.formatted(),
            caption: "Stars\ncollected"
        ))
        stack.addArrangedSubview(makeTile(
            symbol: "checkmark.seal.fill",
            colors: ProfileProgressStyle.colors(for: .scenes),
            value: current.scenesCompleted.formatted(),
            caption: "Scenes\ncompleted"
        ))
        if let days = current.daysSinceJoining {
            stack.addArrangedSubview(makeTile(
                symbol: "leaf.fill",
                colors: ProfileProgressStyle.colors(for: .days),
                value: days == 0 ? "New" : days.formatted(),
                caption: "Days as\na member"
            ))
        }
    }

    private func makeTile(
        symbol: String,
        colors: ProfileProgressStyle.TileColors,
        value: String,
        caption: String
    ) -> UIView {
        let tile = UIView()
        tile.backgroundColor = colors.background
        tile.layer.cornerRadius = ProfileProgressStyle.sectionCornerRadius
        tile.layer.cornerCurve = .continuous

        let badge = UIView()
        badge.backgroundColor = colors.badge
        badge.layer.cornerRadius = 15
        badge.translatesAutoresizingMaskIntoConstraints = false

        let icon = UIImageView(image: UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold)
        ))
        icon.tintColor = colors.symbol
        icon.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(icon)

        let valueLabel = UILabel()
        valueLabel.text = value
        valueLabel.font = ProfileProgressStyle.roundedFont(.title1, weight: .bold)
        valueLabel.adjustsFontForContentSizeCategory = true
        valueLabel.adjustsFontSizeToFitWidth = true
        valueLabel.minimumScaleFactor = 0.6
        valueLabel.textColor = colors.value

        let captionLabel = UILabel()
        captionLabel.text = caption
        captionLabel.numberOfLines = 2
        captionLabel.font = .preferredFont(forTextStyle: .caption1)
        captionLabel.adjustsFontForContentSizeCategory = true
        captionLabel.textColor = colors.caption

        let column = UIStackView(arrangedSubviews: [badge, valueLabel, captionLabel])
        column.axis = .vertical
        column.alignment = .leading
        column.spacing = 6
        column.setCustomSpacing(10, after: badge)
        column.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(column)

        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 30),
            badge.heightAnchor.constraint(equalToConstant: 30),
            icon.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            column.topAnchor.constraint(equalTo: tile.topAnchor, constant: 14),
            column.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 14),
            column.trailingAnchor.constraint(lessThanOrEqualTo: tile.trailingAnchor, constant: -10),
            column.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: -14),
        ])

        tile.isAccessibilityElement = true
        tile.accessibilityLabel = "\(value), \(caption.replacingOccurrences(of: "\n", with: " "))"
        return tile
    }
}

// MARK: - Level row

struct ProfileLevelContentConfiguration: UIContentConfiguration, Hashable {
    var level: Int
    var completed: Int
    var total: Int
    var stars: Int

    func makeContentView() -> UIView & UIContentView {
        ProfileLevelContentView(configuration: self)
    }

    func updated(for state: UIConfigurationState) -> Self { self }
}

private final class ProfileLevelContentView: UIView, UIContentView {
    private let badge = UIView()
    private let badgeLabel = UILabel()
    private let percentLabel = UILabel()
    private let bar = ProfileProgressBar()
    private let detailLabel = UILabel()
    private var current: ProfileLevelContentConfiguration

    var configuration: UIContentConfiguration {
        get { current }
        set {
            guard let config = newValue as? ProfileLevelContentConfiguration else { return }
            current = config
            apply()
        }
    }

    init(configuration: ProfileLevelContentConfiguration) {
        current = configuration
        super.init(frame: .zero)
        layout()
        apply()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func layout() {
        badge.layer.cornerCurve = .continuous
        badge.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.font = ProfileProgressStyle.roundedFont(.headline, weight: .heavy)
        badgeLabel.adjustsFontForContentSizeCategory = true
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(badgeLabel)

        detailLabel.font = .preferredFont(forTextStyle: .subheadline)
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = .secondaryLabel

        percentLabel.font = ProfileProgressStyle.roundedFont(.footnote, weight: .semibold)
        percentLabel.textColor = .secondaryLabel
        percentLabel.adjustsFontForContentSizeCategory = true
        percentLabel.setContentHuggingPriority(.required, for: .horizontal)
        percentLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let barRow = UIStackView(arrangedSubviews: [bar, percentLabel])
        barRow.spacing = 10
        barRow.alignment = .center

        let column = UIStackView(arrangedSubviews: [detailLabel, barRow])
        column.axis = .vertical
        column.spacing = 8

        let row = UIStackView(arrangedSubviews: [badge, column])
        row.spacing = 14
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 44),
            badge.heightAnchor.constraint(equalToConstant: 44),
            badgeLabel.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            badgeLabel.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            row.topAnchor.constraint(equalTo: layoutMarginsGuide.topAnchor, constant: 6),
            row.leadingAnchor.constraint(
                equalTo: layoutMarginsGuide.leadingAnchor,
                constant: ProfileProgressStyle.levelRowExtraInset
            ),
            row.trailingAnchor.constraint(
                equalTo: layoutMarginsGuide.trailingAnchor,
                constant: -ProfileProgressStyle.levelRowExtraInset
            ),
            row.bottomAnchor.constraint(equalTo: layoutMarginsGuide.bottomAnchor, constant: -6),
        ])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Inset of the badge from the cell's (and so the section's) leading edge.
        var cell = superview
        while let view = cell, !(view is UICollectionViewCell) { cell = view.superview }
        let inset = cell.map { badge.convert(CGPoint.zero, to: $0).x } ?? badge.frame.minX
        badge.layer.cornerRadius = ProfileProgressStyle.concentricRadius(inset: inset)
    }

    private func apply() {
        let colors = ProfileProgressStyle.colors(forLevel: current.level)
        let fraction = Double(current.completed) / Double(max(current.total, 1))

        badge.backgroundColor = colors.badge
        badgeLabel.textColor = colors.badgeText
        badgeLabel.text = "N\(current.level)"

        bar.fillColor = colors.barFill
        bar.trackColor = colors.barTrack
        bar.progress = CGFloat(fraction)
        percentLabel.text = fraction.formatted(.percent.precision(.fractionLength(0)))

        let scenes = "\(current.completed) of \(current.total) scenes"
        let star = NSTextAttachment(image: UIImage(
            systemName: "star.fill",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2, scale: .small)
        )!.withTintColor(ProfileProgressStyle.starColor, renderingMode: .alwaysOriginal))
        let detail = NSMutableAttributedString(string: "\(scenes) • ")
        detail.append(NSAttributedString(attachment: star))
        detail.append(NSAttributedString(string: " \(current.stars)"))
        detailLabel.attributedText = detail

        isAccessibilityElement = true
        let starWord = current.stars == 1 ? "star" : "stars"
        accessibilityLabel = "N\(current.level), \(scenes), \(current.stars) \(starWord)"
        accessibilityValue = percentLabel.text
    }
}

// MARK: - Hana

struct ProfileHanaContentConfiguration: UIContentConfiguration, Hashable {
    func makeContentView() -> UIView & UIContentView {
        ProfileHanaContentView(configuration: self)
    }

    func updated(for state: UIConfigurationState) -> Self { self }
}

/// Hana sits under the list. Each tap moves her to the next mood. While she's on screen she
/// breathes and keeps busy: glances around, looks up at the list, tilts her head, ponders,
/// double-blinks, and now and then twirls her petals. All of it keeps the current mood's face.
/// Reduce Motion leaves her still apart from blinking.
private final class ProfileHanaContentView: UIView, UIContentView {
    private static let moods: [MascotPreset] = [.happy, .excited, .wink]
    private static let breathKey = "profileHanaBreath"

    private enum Beat {
        case glance, lookUp, tilt, ponder, blink, twirl

        /// Mostly glances; the twirl is a rare treat.
        static let weighted: [Beat] = [
            .glance, .glance, .glance, .glance,
            .lookUp, .lookUp,
            .tilt, .tilt,
            .ponder,
            .blink, .blink,
            .twirl,
        ]
    }

    var configuration: UIContentConfiguration = ProfileHanaContentConfiguration()

    private let mascot = MascotView(frame: CGRect(x: 0, y: 0, width: 120, height: 120))
    private var moodIndex = 0
    private let haptics = UIImpactFeedbackGenerator(style: .light)
    private var beatTimer: Timer?
    private var settleTimer: Timer?

    init(configuration: ProfileHanaContentConfiguration) {
        self.configuration = configuration
        super.init(frame: .zero)

        mascot.setTheme(.pink, animated: false)
        mascot.hapticsEnabled = false
        mascot.isUserInteractionEnabled = false
        mascot.translatesAutoresizingMaskIntoConstraints = false
        addSubview(mascot)

        NSLayoutConstraint.activate([
            mascot.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            mascot.centerXAnchor.constraint(equalTo: centerXAnchor),
            mascot.widthAnchor.constraint(equalToConstant: 120),
            mascot.heightAnchor.constraint(equalToConstant: 120),
            mascot.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
        ])

        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityHint = "Changes Hana's mood."
        showMood(animated: false)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(reduceMotionDidChange),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification,
            object: nil
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            startIdle()
        } else {
            stopIdle()
        }
    }

    @objc private func tapped() {
        moodIndex = (moodIndex + 1) % Self.moods.count
        haptics.impactOccurred()
        showMood(animated: true)
        // Let the new mood read before she wanders off again.
        settleTimer?.invalidate()
        scheduleNextBeat(after: 2.5)
    }

    private func showMood(animated: Bool) {
        let mood = Self.moods[moodIndex]
        if animated {
            mascot.play(mood)
        } else {
            mascot.set(mood.expression, animated: false)
        }
        accessibilityLabel = "Hana, \(mood.title.lowercased())"
    }

    // MARK: - Idle life

    private var restingExpression: MascotExpression { Self.moods[moodIndex].expression }

    @objc private func reduceMotionDidChange() {
        stopIdle()
        if window != nil { startIdle() }
    }

    private func startIdle() {
        guard !UIAccessibility.isReduceMotionEnabled else {
            mascot.idleMotionEnabled = false
            return
        }
        mascot.idleMotionEnabled = true
        startBreathing()
        if beatTimer == nil { scheduleNextBeat(after: 1.2) }
    }

    private func stopIdle() {
        beatTimer?.invalidate()
        beatTimer = nil
        settleTimer?.invalidate()
        settleTimer = nil
        mascot.layer.removeAnimation(forKey: Self.breathKey)
        mascot.set(restingExpression, animated: false)
    }

    /// A slow rise and fall, a little taller than wide, with her base staying put.
    private func startBreathing() {
        guard mascot.layer.animation(forKey: Self.breathKey) == nil else { return }
        let height: CGFloat = 120
        let scaleY: CGFloat = 1.04
        let inhale = CATransform3DConcat(
            CATransform3DMakeScale(1.02, scaleY, 1),
            CATransform3DMakeTranslation(0, -height * (scaleY - 1) / 2, 0)
        )
        let breath = CABasicAnimation(keyPath: "transform")
        breath.fromValue = CATransform3DIdentity
        breath.toValue = inhale
        breath.duration = 2.1
        breath.autoreverses = true
        breath.repeatCount = .infinity
        breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // Survives backgrounding, so she's still breathing when the app comes back.
        breath.isRemovedOnCompletion = false
        mascot.layer.add(breath, forKey: Self.breathKey)
    }

    private func scheduleNextBeat(after delay: TimeInterval) {
        beatTimer?.invalidate()
        beatTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            self?.performBeat()
        }
    }

    /// Returns to the mood's face after `delay`.
    private func settle(after delay: TimeInterval) {
        settleTimer?.invalidate()
        settleTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            guard let self else { return }
            mascot.set(restingExpression)
        }
    }

    private func performBeat() {
        guard window != nil else { return }
        var face = restingExpression
        var hold: TimeInterval = 0

        switch Beat.weighted.randomElement() ?? .glance {
        case .glance:
            let side: CGFloat = Bool.random() ? 1 : -1
            face[.lookX] = side * .random(in: 0.45...0.9)
            face[.lookY] = .random(in: -0.35...0.3)
            hold = .random(in: 1.1...2.2)
        case .lookUp:
            // Up toward the progress cards above her.
            face[.lookX] = .random(in: -0.3...0.3)
            face[.lookY] = -0.8
            face[.tilt] = .random(in: -0.15...0.15)
            hold = .random(in: 1.4...2.2)
        case .tilt:
            let side: CGFloat = Bool.random() ? 1 : -1
            face[.tilt] = side * .random(in: 0.25...0.4)
            face[.lookX] = side * 0.3
            hold = .random(in: 1.2...1.8)
        case .ponder:
            // MascotView glances left, then right, on its own while pondering.
            face[.ponder] = 1
            hold = 3.2
        case .blink:
            mascot.blink()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in self?.mascot.blink() }
        case .twirl:
            mascot.spinPetals(by: 1)
        }

        if hold > 0 {
            mascot.set(face)
            settle(after: hold)
        }
        scheduleNextBeat(after: hold + .random(in: 1.6...3.6))
    }
}
