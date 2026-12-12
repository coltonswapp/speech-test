//
//  JapaneseFuriganaBuilder.swift
//  shizen
//

import CoreText
import StringTools
import UIKit

enum JapaneseFuriganaSettings {
    private static let tutorDefaultsKey = "JapaneseFuriganaShowInTutor"
    private static let flashcardsDefaultsKey = "JapaneseFuriganaShowOnFlashcards"

    /// Prototype default: furigana on in tutor transcripts.
    static var showInTutorTranscripts: Bool {
        get {
            if UserDefaults.standard.object(forKey: tutorDefaultsKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: tutorDefaultsKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: tutorDefaultsKey) }
    }

    /// Prototype default: furigana on flashcard keywords.
    static var showOnFlashcards: Bool {
        get {
            if UserDefaults.standard.object(forKey: flashcardsDefaultsKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: flashcardsDefaultsKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: flashcardsDefaultsKey) }
    }
}

/// Insets the text drawing rect so ruby on the first line is not clipped at the label's top edge.
final class FuriganaTranscriptLabel: UILabel {
    var textInsets = UIEdgeInsets.zero {
        didSet {
            guard textInsets != oldValue else { return }
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
    }

    /// When true (default), vertical `textInsets` sit outside Auto Layout so ruby
    /// can paint into surrounding padding. Dialogue bubbles set this false so
    /// ruby reserves real height inside the bubble.
    var verticalTextInsetsAffectAlignmentRect = true {
        didSet {
            guard verticalTextInsetsAffectAlignmentRect != oldValue else { return }
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
    }

    /// Auto Layout reads `intrinsicContentSize` as the alignment rect, which
    /// already excludes the vertical insets, so counting them there too leaves
    /// a ruby-sized void under the glyphs. Set this so the alignment rect hugs
    /// the base text and neighbors can sit against the characters.
    var alignmentRectHugsBaseText = false {
        didSet {
            guard alignmentRectHugsBaseText != oldValue else { return }
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
    }

    private var intrinsicVerticalInsetCorrection: CGFloat {
        guard alignmentRectHugsBaseText, verticalTextInsetsAffectAlignmentRect else { return 0 }
        return textInsets.top + textInsets.bottom
    }

    /// Distance from the top of the base text (the alignment rect top when
    /// vertical insets sit outside it) to the optical middle of the first
    /// line's characters, ignoring ruby.
    var firstLineCharacterCenterOffset: CGFloat? {
        guard let attributedText, attributedText.length > 0 else { return nil }
        let base = Self.attributedStringByRemovingRuby(attributedText)
        let storage = NSTextStorage(attributedString: base)
        let manager = NSLayoutManager()
        manager.usesFontLeading = true
        let container = NSTextContainer(size: CGSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: .greatestFiniteMagnitude
        ))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        guard manager.numberOfGlyphs > 0 else { return nil }
        let fragment = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        let baseline = fragment.minY + manager.location(forGlyphAt: 0).y
        let baseFont = base.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
            ?? font
            ?? .systemFont(ofSize: 17)
        // Kana and kanji fill the ideographic em box: 0.88 em above the
        // baseline, 0.12 em below. Its middle is 0.38 em above the baseline.
        return baseline - baseFont.pointSize * 0.38
    }

    /// When true, color-only attributed updates skip intrinsic-size invalidation
    /// so dialogue emphasis can recolor without re-wrapping the line.
    private var ignoreIntrinsicInvalidation = false
    /// Spoken-token marker. Compact and full both paint in `drawText`.
    private var tokenHighlightRange: NSRange?
    private var tokenHighlightIsFullHeight = false
    private var tokenHighlightFillColor = tokenSyncHighlightColor

    /// Text tagged with this (value: `UIColor`) gets a highlighter stroke painted behind it.
    static let markerHighlightKey = NSAttributedString.Key("shizen.markerHighlight")

    /// Tappable word ranges (UTF-16, in `attributedText`), each drawn with a thin
    /// underline like the clips transcript. Empty draws nothing.
    var underlinedRanges: [NSRange] = [] {
        didSet {
            guard underlinedRanges != oldValue else { return }
            underlineSegmentCache = nil
            setNeedsDisplay()
        }
    }

    /// Index into `underlinedRanges` drawn as selected (tinted wash + underline),
    /// e.g. while its definition callout is open.
    var selectedUnderlineIndex: Int? {
        didSet {
            guard selectedUnderlineIndex != oldValue else { return }
            setNeedsDisplay()
        }
    }

    /// Light enough in light mode not to compete with the glyphs; stronger in dark,
    /// where a faint line disappears into the glass bubble.
    var underlineColor: UIColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.4)
            : UIColor.black.withAlphaComponent(0.16)
    } {
        didSet { setNeedsDisplay() }
    }

    private static let underlineWidth: CGFloat = 3
    /// Round caps reach half the line width past each end, so this has to clear
    /// them: (3.5 × 2) − 3 leaves a visible ~4pt gap between neighboring words.
    private static let underlineHorizontalPadding: CGFloat = 3.5

    /// Underline geometry only depends on string, ranges, and size; recolors reuse it.
    private var underlineSegmentCache: (
        key: UnderlineSegmentCacheKey,
        segments: [[(rect: CGRect, baselineY: CGFloat)]]
    )?

    private struct UnderlineSegmentCacheKey: Equatable {
        let string: String
        let ranges: [NSRange]
        let drawRect: CGRect
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Ruby like わたし on 私 paints a few points past the first glyph.
        clipsToBounds = false
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        clipsToBounds = false
    }

    override var attributedText: NSAttributedString? {
        get { super.attributedText }
        set {
            tokenHighlightRange = nil
            let previousOverflow = horizontalRubyOverflow
            super.attributedText = newValue
            invalidateIntrinsicContentSize()
            // The ruby overhang lives in `alignmentRectInsets`. A stack that
            // pins this label's width will not re-apply the frame on its own,
            // so 静か → な kept the old overhang and drew な past the margin.
            if horizontalRubyOverflow != previousOverflow {
                superview?.setNeedsLayout()
                setNeedsDisplay()
            }
        }
    }

    override func invalidateIntrinsicContentSize() {
        guard !ignoreIntrinsicInvalidation else { return }
        super.invalidateIntrinsicContentSize()
    }

    /// Marker fill behind the spoken token. Text stays `foregroundColor`.
    /// Default matches the yellow bubble underglow; prefer the bubble's own glow when known.
    static let tokenSyncHighlightColor = DialogueBubbleUnderglowColor.yellow.tokenHighlightUIColor
    /// On saturated Messages-style fills, a colored wash fights white glyphs.
    static let tokenSyncHighlightColorOnBlueBubble = UIColor.black.withAlphaComponent(0.25)
    /// Underline-like bar as a fraction of point size; sits on the baseline
    /// and overlaps the lower part of the glyphs.
    private static let tokenHighlightHeightFactor: CGFloat = 0.34
    private static let tokenHighlightBelowBaselineFactor: CGFloat = 0.08
    /// Soften the marker just enough that it doesn't read as a hard box.
    private static let tokenHighlightCornerRadius: CGFloat = 2

    /// Recolors glyphs without changing font or layout. Ruby annotations keep
    /// their own color.
    func setForegroundColorPreservingLayout(_ color: UIColor) {
        setTokenHighlightPreservingLayout(
            foregroundColor: color,
            highlightedRange: nil,
            fullHeight: tokenHighlightIsFullHeight,
            highlightColor: tokenHighlightFillColor
        )
    }

    /// Recolors the full string and optionally paints a yellow highlight behind
    /// a token range, without relayout. Pass `nil` to clear the marker.
    ///
    /// Both styles paint a rounded wash in `drawText`, measured without ruby
    /// so wrapped lines stay on the glyph baseline.
    func setTokenHighlightPreservingLayout(
        foregroundColor: UIColor,
        highlightedRange: NSRange?,
        fullHeight: Bool,
        highlightColor: UIColor = tokenSyncHighlightColor
    ) {
        guard let current = attributedText, current.length > 0 else { return }
        let fullRange = NSRange(location: 0, length: current.length)
        var clampedHighlight: NSRange?
        if let highlightedRange,
           highlightedRange.location >= 0,
           NSMaxRange(highlightedRange) <= current.length,
           highlightedRange.length > 0 {
            clampedHighlight = highlightedRange
        }

        let highlightChanged = !NSEqualRanges(
            tokenHighlightRange ?? NSRange(location: NSNotFound, length: 0),
            clampedHighlight ?? NSRange(location: NSNotFound, length: 0)
        )
        let styleChanged = tokenHighlightIsFullHeight != fullHeight
        let fillChanged = !tokenHighlightFillColor.isVisuallyEqual(to: highlightColor, in: traitCollection)
        tokenHighlightRange = clampedHighlight
        tokenHighlightIsFullHeight = fullHeight
        tokenHighlightFillColor = highlightColor

        var colorAlreadyApplied = true
        current.enumerateAttribute(.foregroundColor, in: fullRange) { value, _, stop in
            guard let value = value as? UIColor,
                  value.isVisuallyEqual(to: foregroundColor, in: traitCollection) else {
                colorAlreadyApplied = false
                stop.pointee = true
                return
            }
        }

        var hasBackground = false
        current.enumerateAttribute(.backgroundColor, in: fullRange) { value, _, stop in
            guard value is UIColor else { return }
            hasBackground = true
            stop.pointee = true
        }

        let needsAttributedUpdate = !colorAlreadyApplied
            || styleChanged
            || fillChanged
            || (fullHeight && highlightChanged)
            || (!fullHeight && hasBackground)

        if needsAttributedUpdate {
            let mutable = NSMutableAttributedString(attributedString: current)
            mutable.addAttribute(.foregroundColor, value: foregroundColor, range: fullRange)
            mutable.removeAttribute(.backgroundColor, range: fullRange)
            ignoreIntrinsicInvalidation = true
            super.attributedText = mutable
            ignoreIntrinsicInvalidation = false
        }

        if highlightChanged || styleChanged || fillChanged || needsAttributedUpdate {
            setNeedsDisplay()
        }
    }

    override var alignmentRectInsets: UIEdgeInsets {
        let overflow = horizontalRubyOverflow
        return UIEdgeInsets(
            top: verticalTextInsetsAffectAlignmentRect ? textInsets.top : 0,
            left: textInsets.left + overflow,
            bottom: verticalTextInsetsAffectAlignmentRect ? textInsets.bottom : 0,
            right: textInsets.right + overflow
        )
    }

    /// Ruby sits above glyphs, but UILabel counts it as extra advance and
    /// trailing `lineSpacing`. Hug the longest wrapped line and the stacked
    /// base-line height so a wrap-then-shrink pass does not leave a gap.
    override var intrinsicContentSize: CGSize {
        var size = super.intrinsicContentSize
        guard size.width != UIView.noIntrinsicMetric else { return size }
        let limit: CGFloat
        if preferredMaxLayoutWidth > 0 {
            limit = max(1, preferredMaxLayoutWidth - textInsets.left - textInsets.right)
        } else {
            limit = CGFloat.greatestFiniteMagnitude
        }
        let fitted = fittedBaseTextSize(limitingWidth: limit)
        size.width = fitted.width
        size.height = max(1, fitted.height - intrinsicVerticalInsetCorrection)
        return size
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        var fitted = super.sizeThatFits(size)
        let limit: CGFloat
        if size.width > 0, size.width < CGFloat.greatestFiniteMagnitude / 2 {
            limit = max(1, size.width - textInsets.left - textInsets.right)
        } else {
            limit = CGFloat.greatestFiniteMagnitude
        }
        let base = fittedBaseTextSize(limitingWidth: limit)
        fitted.width = base.width
        fitted.height = base.height
        return fitted
    }

    private func fittedBaseTextSize(limitingWidth: CGFloat) -> CGSize {
        guard let attributedText, attributedText.length > 0 else {
            return CGSize(width: 1, height: textInsets.top + textInsets.bottom)
        }
        let wrapped = JapaneseFuriganaBuilder.usedBaseTextLayout(
            for: attributedText,
            limitingWidth: limitingWidth,
            maxLines: numberOfLines
        )
        // Height at the hugged width, not the column cap — otherwise a
        // wrap-at-max that then shrinks to one line keeps two-line space.
        let heightLimit = max(1, min(limitingWidth, wrapped.width))
        let stacked = JapaneseFuriganaBuilder.usedBaseTextLayout(
            for: attributedText,
            limitingWidth: heightLimit,
            maxLines: numberOfLines
        )
        // A 1pt hug can flip the wrap back to one line in measurement while
        // drawing still wraps — keep the taller stack so 店 is not clipped.
        let height = stacked.lineCount < wrapped.lineCount ? wrapped.height : stacked.height
        return CGSize(
            width: max(1, ceil(wrapped.width) + textInsets.left + textInsets.right),
            height: max(1, ceil(height) + textInsets.top + textInsets.bottom)
        )
    }

    /// The rect `drawText` lays the base text out in.
    private var textDrawRect: CGRect {
        let overflow = horizontalRubyOverflow
        return bounds.inset(by: UIEdgeInsets(
            top: textInsets.top,
            left: textInsets.left + overflow,
            bottom: textInsets.bottom,
            right: textInsets.right + overflow
        ))
    }

    /// Where `range` sits in the base text, one segment per line it spans, in this label's
    /// coordinates. Measured the same way as the token highlight: ruby stripped, on the
    /// glyph baseline. For drawing your own marks under words.
    func baseTextSegments(for range: NSRange) -> [(rect: CGRect, baselineY: CGFloat)] {
        textSegments(for: range, in: textDrawRect)
    }

    override func drawText(in rect: CGRect) {
        let drawRect = textDrawRect
        guard let attributedText, attributedText.length > 0 else {
            super.drawText(in: drawRect)
            return
        }
        drawTokenHighlight(in: drawRect)
        drawMarkerHighlights(in: drawRect, attributed: attributedText)
        drawTokenUnderlines(in: drawRect)
        if attributedTextHasRuby {
            // Do not ask Core Text to paint ruby. `NSAttributedString.draw`
            // stretches each kanji to the reading width (少々 / しょうしょう)
            // and can shift later readings off their glyphs (ま sitting
            // before 待). Base line first, readings centered on top.
            drawBaseTextWithRubyOverlay(attributedText, in: drawRect)
        } else if numberOfLines > 0 {
            let storage = NSTextStorage(attributedString: attributedText)
            let manager = NSLayoutManager()
            manager.usesFontLeading = true
            let container = NSTextContainer(size: drawRect.size)
            container.lineFragmentPadding = 0
            container.maximumNumberOfLines = numberOfLines
            container.lineBreakMode = lineBreakMode
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
            manager.drawGlyphs(forGlyphRange: manager.glyphRange(for: container), at: drawRect.origin)
        } else {
            attributedText.draw(
                with: drawRect,
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            )
        }
    }

    private func drawBaseTextWithRubyOverlay(_ attributed: NSAttributedString, in drawRect: CGRect) {
        guard drawRect.width > 0, drawRect.height > 0 else { return }

        let base = Self.attributedStringByRemovingRuby(attributed)
        let storage = NSTextStorage(attributedString: base)
        let manager = NSLayoutManager()
        manager.usesFontLeading = true
        let container = NSTextContainer(size: CGSize(
            width: drawRect.width,
            height: .greatestFiniteMagnitude
        ))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = numberOfLines
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)

        let glyphs = manager.glyphRange(for: container)
        manager.drawGlyphs(forGlyphRange: glyphs, at: drawRect.origin)

        let rubyKey = NSAttributedString.Key(kCTRubyAnnotationAttributeName as String)
        attributed.enumerateAttribute(rubyKey, in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
            guard let value,
                  let reading = Self.reading(fromRubyAnnotation: value),
                  !reading.isEmpty,
                  range.length > 0
            else { return }
            self.drawRubyReading(
                reading,
                sizeFactor: Self.sizeFactor(fromRubyAnnotation: value),
                over: range,
                in: drawRect,
                manager: manager,
                container: container,
                attributed: base
            )
        }
    }

    private func drawRubyReading(
        _ reading: String,
        sizeFactor: CGFloat,
        over range: NSRange,
        in drawRect: CGRect,
        manager: NSLayoutManager,
        container: NSTextContainer,
        attributed: NSAttributedString
    ) {
        let glyphRange = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { return }

        let baseFont = attributed.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont
            ?? font
            ?? .systemFont(ofSize: 17)
        let factor = sizeFactor > 0 ? sizeFactor : JapaneseFuriganaBuilder.rubySizeFactor
        let rubyFont = UIFont.systemFont(ofSize: baseFont.pointSize * factor, weight: .regular)
        let rubyAttrs: [NSAttributedString.Key: Any] = [
            .font: rubyFont,
            .foregroundColor: Self.rubyColor(
                over: range,
                in: attributed,
                traits: traitCollection
            ),
        ]
        let rubySize = (reading as NSString).size(withAttributes: rubyAttrs)

        var didDraw = false
        manager.enumerateLineFragments(forGlyphRange: glyphRange) { fragmentRect, _, _, lineGlyphRange, _ in
            guard !didDraw else { return }
            let intersection = NSIntersectionRange(lineGlyphRange, glyphRange)
            guard intersection.length > 0 else { return }

            var tokenRect = CGRect.null
            manager.enumerateEnclosingRects(
                forGlyphRange: intersection,
                withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                in: container
            ) { rect, _ in
                tokenRect = tokenRect.union(rect)
            }
            guard !tokenRect.isNull, tokenRect.width > 0 else { return }

            let baseline = manager.location(forGlyphAt: intersection.location).y
            let baselineY = drawRect.minY + fragmentRect.minY + baseline
            let glyphTop = baselineY - baseFont.ascender
            let rubyRect = CGRect(
                x: drawRect.minX + tokenRect.midX - rubySize.width / 2,
                y: glyphTop - rubySize.height + 1,
                width: rubySize.width,
                height: rubySize.height
            )
            (reading as NSString).draw(
                with: rubyRect,
                options: .usesLineFragmentOrigin,
                attributes: rubyAttrs,
                context: nil
            )
            didDraw = true
        }
    }

    /// White-on-blue Messages bubbles: secondaryLabel is too dark on the fill.
    /// Keep a slight fade vs the body so ruby still reads as annotation.
    private static func rubyColor(
        over range: NSRange,
        in attributed: NSAttributedString,
        traits: UITraitCollection
    ) -> UIColor {
        let location = min(max(range.location, 0), max(0, attributed.length - 1))
        guard attributed.length > 0,
              let base = attributed.attribute(.foregroundColor, at: location, effectiveRange: nil) as? UIColor
        else {
            return JapaneseFuriganaBuilder.rubyTextColor
        }
        let resolved = base.resolvedColor(with: traits)
        if resolved.relativeLuminance > 0.82 {
            return UIColor.white.withAlphaComponent(0.78)
        }
        return JapaneseFuriganaBuilder.rubyTextColor
    }

    private static func reading(fromRubyAnnotation value: Any) -> String? {
        let annotation = (value as AnyObject) as! CTRubyAnnotation
        return CTRubyAnnotationGetTextForPosition(annotation, .before) as String?
    }

    private static func sizeFactor(fromRubyAnnotation value: Any) -> CGFloat {
        let annotation = (value as AnyObject) as! CTRubyAnnotation
        return CTRubyAnnotationGetSizeFactor(annotation)
    }

    /// Paints the token wash. Measurement strips ruby and keys off each
    /// fragment's glyph baseline so wrapped lines stay on their glyphs —
    /// laying out *with* ruby inflates the first fragment and drops the
    /// marker below the baseline.
    private func drawTokenHighlight(in drawRect: CGRect) {
        guard let range = tokenHighlightRange,
              let attributed = attributedText,
              range.location >= 0,
              range.length > 0,
              NSMaxRange(range) <= attributed.length else { return }
        let font = attributed.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont
            ?? self.font
            ?? .systemFont(ofSize: 17)

        tokenHighlightFillColor.setFill()
        for segment in textSegments(for: range, in: drawRect) {
            let highlight = tokenHighlightRect(
                x: segment.rect.minX,
                width: segment.rect.width,
                baselineY: segment.baselineY,
                font: font
            )
            let radius = min(
                Self.tokenHighlightCornerRadius,
                min(highlight.width, highlight.height) / 2
            )
            UIBezierPath(roundedRect: highlight, cornerRadius: radius).fill()
        }
    }

    // MARK: Marker highlights

    /// A highlighter swipe behind each `markerHighlightKey` run, one per line it spans: from just
    /// under the baseline to a bit over the x-height, so it sits low like a real marker, with
    /// ends slanted the way a chisel tip leaves them.
    private func drawMarkerHighlights(in drawRect: CGRect, attributed: NSAttributedString) {
        let full = NSRange(location: 0, length: attributed.length)
        attributed.enumerateAttribute(Self.markerHighlightKey, in: full, options: []) { value, range, _ in
            guard let color = value as? UIColor, range.length > 0 else { return }
            let font = attributed.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont
                ?? baseFont
            let top = font.xHeight + font.pointSize * 0.12
            let bottom = font.pointSize * 0.14
            let slant = font.pointSize * 0.12
            let overhang = font.pointSize * 0.18
            color.setFill()
            for segment in textSegments(for: range, in: drawRect) {
                // Kept inside the label: anything past its bounds is clipped flat.
                let minX = max(bounds.minX, segment.rect.minX - overhang)
                let maxX = min(bounds.maxX, segment.rect.maxX + overhang)
                let minY = max(bounds.minY, segment.baselineY - top)
                let maxY = min(bounds.maxY, segment.baselineY + bottom)
                guard maxX - minX > slant * 2, maxY > minY else { continue }
                // Fill only: stroking a see-through fill doubles the alpha into an outline.
                let path = UIBezierPath()
                path.move(to: CGPoint(x: minX + slant, y: minY))
                path.addLine(to: CGPoint(x: maxX, y: minY + 1))
                path.addLine(to: CGPoint(x: maxX - slant, y: maxY))
                path.addLine(to: CGPoint(x: minX, y: maxY - 1))
                path.close()
                path.fill()
            }
        }
    }

    // MARK: Word underlines

    /// Index into `underlinedRanges` under `point` (label coordinates), with a few
    /// points of slop so short words like は stay easy to hit.
    func underlinedRangeIndex(at point: CGPoint) -> Int? {
        let font = baseFont
        var best: (index: Int, distance: CGFloat)?
        for (index, segments) in underlineSegments(in: textDrawRect).enumerated() {
            for segment in segments {
                let hit = CGRect(
                    x: segment.rect.minX - 4,
                    y: segment.baselineY - font.pointSize - 6,
                    width: segment.rect.width + 8,
                    height: font.pointSize * 1.3 + 10
                )
                guard hit.contains(point) else { continue }
                let distance = abs(point.x - segment.rect.midX)
                if best == nil || distance < best!.distance {
                    best = (index, distance)
                }
            }
        }
        return best?.index
    }

    /// Glyph boxes (one per wrapped line) for `underlinedRanges[index]`, in label
    /// coordinates. For anchoring a definition callout over the word.
    func underlinedRangeFragments(at index: Int) -> [CGRect] {
        let all = underlineSegments(in: textDrawRect)
        guard all.indices.contains(index) else { return [] }
        let font = baseFont
        return all[index].map { segment in
            CGRect(
                x: segment.rect.minX,
                y: segment.baselineY - font.pointSize,
                width: segment.rect.width,
                height: font.pointSize * 1.2
            )
        }
    }

    private var baseFont: UIFont {
        if let attributedText, attributedText.length > 0,
           let font = attributedText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont {
            return font
        }
        return font ?? .systemFont(ofSize: 17)
    }

    private func drawTokenUnderlines(in drawRect: CGRect) {
        guard !underlinedRanges.isEmpty else { return }
        let all = underlineSegments(in: drawRect)
        guard !all.isEmpty else { return }
        let font = baseFont
        let underlineY: (CGFloat) -> CGFloat = { baselineY in
            // Just under the glyphs; deeper would drop into the next line's ruby.
            baselineY + max(2, font.pointSize * 0.14)
        }
        let pad = Self.underlineHorizontalPadding

        for (index, segments) in all.enumerated() {
            let isSelected = index == selectedUnderlineIndex
            if isSelected {
                tintColor.withAlphaComponent(0.18).setFill()
                for segment in segments {
                    let wash = CGRect(
                        x: segment.rect.minX - 2,
                        y: segment.baselineY - font.pointSize * 0.95,
                        width: segment.rect.width + 4,
                        height: font.pointSize * 1.2
                    )
                    UIBezierPath(roundedRect: wash, cornerRadius: 5).fill()
                }
            }
            let color = isSelected ? tintColor ?? .systemBlue : underlineColor
            color.setStroke()
            for segment in segments where segment.rect.width > pad * 2 {
                let y = underlineY(segment.baselineY)
                let path = UIBezierPath()
                path.move(to: CGPoint(x: segment.rect.minX + pad, y: y))
                path.addLine(to: CGPoint(x: segment.rect.maxX - pad, y: y))
                path.lineWidth = isSelected ? Self.underlineWidth + 0.5 : Self.underlineWidth
                path.lineCapStyle = .round
                path.stroke()
            }
        }
    }

    /// One layout pass for every underlined range, cached until the string, ranges,
    /// or size change (emphasis recolors redraw every frame).
    private func underlineSegments(in drawRect: CGRect) -> [[(rect: CGRect, baselineY: CGFloat)]] {
        guard let attributed = attributedText,
              attributed.length > 0,
              !underlinedRanges.isEmpty,
              drawRect.width > 0,
              drawRect.height > 0 else { return [] }
        let key = UnderlineSegmentCacheKey(
            string: attributed.string,
            ranges: underlinedRanges,
            drawRect: drawRect
        )
        if let cache = underlineSegmentCache, cache.key == key {
            return cache.segments
        }

        let stripped = Self.attributedStringByRemovingRuby(attributed)
        let storage = NSTextStorage(attributedString: stripped)
        let manager = NSLayoutManager()
        manager.usesFontLeading = true
        let container = NSTextContainer(size: CGSize(width: drawRect.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)

        let segments = underlinedRanges.map { range -> [(rect: CGRect, baselineY: CGFloat)] in
            guard range.location >= 0, range.length > 0, NSMaxRange(range) <= attributed.length else { return [] }
            let glyphRange = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphRange.length > 0 else { return [] }
            var result: [(rect: CGRect, baselineY: CGFloat)] = []
            manager.enumerateLineFragments(forGlyphRange: glyphRange) { fragmentRect, _, _, lineGlyphRange, _ in
                let intersection = NSIntersectionRange(lineGlyphRange, glyphRange)
                guard intersection.length > 0 else { return }
                var tokenRect = CGRect.null
                manager.enumerateEnclosingRects(
                    forGlyphRange: intersection,
                    withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                    in: container
                ) { rect, _ in
                    tokenRect = tokenRect.union(rect)
                }
                guard !tokenRect.isNull, tokenRect.width > 0 else { return }
                let baseline = manager.location(forGlyphAt: intersection.location).y
                result.append((
                    CGRect(x: drawRect.minX + tokenRect.minX, y: drawRect.minY + tokenRect.minY,
                           width: tokenRect.width, height: tokenRect.height),
                    drawRect.minY + fragmentRect.minY + baseline
                ))
            }
            return result
        }
        underlineSegmentCache = (key, segments)
        return segments
    }

    /// Token geometry shared by the highlight and `baseTextSegments(for:)`.
    private func textSegments(for range: NSRange, in drawRect: CGRect) -> [(rect: CGRect, baselineY: CGFloat)] {
        guard let attributed = attributedText,
              range.location >= 0,
              range.length > 0,
              NSMaxRange(range) <= attributed.length,
              drawRect.width > 0,
              drawRect.height > 0 else { return [] }

        let stripped = Self.attributedStringByRemovingRuby(attributed)
        let storage = NSTextStorage(attributedString: stripped)
        let manager = NSLayoutManager()
        manager.usesFontLeading = true
        let container = NSTextContainer(size: CGSize(
            width: drawRect.width,
            height: .greatestFiniteMagnitude
        ))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)

        let glyphRange = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { return [] }

        var segments: [(rect: CGRect, baselineY: CGFloat)] = []
        manager.enumerateLineFragments(forGlyphRange: glyphRange) { fragmentRect, _, _, lineGlyphRange, _ in
            let intersection = NSIntersectionRange(lineGlyphRange, glyphRange)
            guard intersection.length > 0 else { return }

            var tokenRect = CGRect.null
            manager.enumerateEnclosingRects(
                forGlyphRange: intersection,
                withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                in: container
            ) { rect, _ in
                tokenRect = tokenRect.union(rect)
            }
            guard !tokenRect.isNull, tokenRect.width > 0 else { return }

            let baseline = manager.location(forGlyphAt: intersection.location).y
            let baselineY = drawRect.minY + fragmentRect.minY + baseline
            segments.append((
                CGRect(x: drawRect.minX + tokenRect.minX, y: drawRect.minY + tokenRect.minY,
                       width: tokenRect.width, height: tokenRect.height),
                baselineY
            ))
        }
        return segments
    }

    private func tokenHighlightRect(
        x: CGFloat,
        width: CGFloat,
        baselineY: CGFloat,
        font: UIFont
    ) -> CGRect {
        if tokenHighlightIsFullHeight {
            let height = font.ascender + abs(font.descender)
            return CGRect(
                x: x,
                y: baselineY - font.ascender,
                width: width,
                height: height
            )
        }
        let height = max(5, font.pointSize * Self.tokenHighlightHeightFactor)
        let belowBaseline = font.pointSize * Self.tokenHighlightBelowBaselineFactor
        return CGRect(
            x: x,
            y: baselineY - height + belowBaseline,
            width: width,
            height: height
        )
    }

    fileprivate static func attributedStringByRemovingRuby(
        _ attributed: NSAttributedString
    ) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attributedString: attributed)
        let rubyKey = NSAttributedString.Key(kCTRubyAnnotationAttributeName as String)
        mutable.removeAttribute(rubyKey, range: NSRange(location: 0, length: mutable.length))
        return mutable
    }

    override func textRect(forBounds bounds: CGRect, limitedToNumberOfLines numberOfLines: Int) -> CGRect {
        let insetBounds = bounds.inset(by: textInsets)
        guard let attributedText, attributedText.length > 0 else {
            var rect = super.textRect(forBounds: insetBounds, limitedToNumberOfLines: numberOfLines)
            rect.origin.x -= textInsets.left
            rect.origin.y -= textInsets.top
            rect.size.width += textInsets.left + textInsets.right
            rect.size.height += textInsets.top + textInsets.bottom
            return rect
        }
        let limit = insetBounds.width > 0 ? insetBounds.width : CGFloat.greatestFiniteMagnitude
        let layout = JapaneseFuriganaBuilder.usedBaseTextLayout(
            for: attributedText,
            limitingWidth: limit,
            maxLines: numberOfLines
        )
        let usedWidth = insetBounds.width > 0
            ? min(layout.width, insetBounds.width)
            : layout.width
        return CGRect(
            x: bounds.minX,
            y: bounds.minY,
            width: usedWidth + textInsets.left + textInsets.right,
            height: layout.height + textInsets.top + textInsets.bottom
        )
    }

    /// Extra drawing width so line-start/end ruby is not clipped.
    private var horizontalRubyOverflow: CGFloat {
        let font = self.font
            ?? attributedText?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        guard let font, attributedTextHasRuby else { return 0 }
        return JapaneseFuriganaBuilder.rubyHorizontalOverhangInset(for: font)
    }

    private var attributedTextHasRuby: Bool {
        guard let attributedText, attributedText.length > 0 else { return false }
        let key = NSAttributedString.Key(kCTRubyAnnotationAttributeName as String)
        var found = false
        attributedText.enumerateAttribute(key, in: NSRange(location: 0, length: attributedText.length)) { value, _, stop in
            guard value != nil else { return }
            found = true
            stop.pointee = true
        }
        return found
    }
}

enum JapaneseFuriganaBuilder {
    private static let cache = NSCache<NSString, NSAttributedString>()
    fileprivate static let rubySizeFactor: CGFloat = 0.45
    fileprivate static let rubyTextColor = UIColor.secondaryLabel
    /// Bump when ruby alignment / drawing changes so cached strings don't keep the old layout.
    private static let rubyLayoutRevision = "ruby-glued-runs-v16"

    /// Vertical gap between transcript lines in the same speaker turn.
    static let transcriptLineSpacing: CGFloat = 18

    /// Extra gap when the speaker changes (user ↔ assistant).
    static let transcriptSpeakerTurnSpacing: CGFloat = 24

    /// Internal top inset inside the label — ruby draws above the first line of glyphs.
    static func transcriptRubyTopInset(for font: UIFont) -> CGFloat {
        guard JapaneseFuriganaSettings.showInTutorTranscripts else { return 0 }
        return rubyTopInset(for: font)
    }

    /// Top inset for UITextView `textContainerInset` (sentence scrub, etc.).
    static func rubyTopInset(for font: UIFont) -> CGFloat {
        let rubyReserve = font.pointSize * rubySizeFactor
        return ceil(rubyReserve * 2.75 + 10)
    }

    private static func paragraphStyleForFurigana(font: UIFont) -> NSParagraphStyle {
        wrappingFuriganaParagraphStyle(font: font)
    }

    /// Dictionary headword: the first line stays at the font's own height so
    /// romaji sits against the characters, and the ruby reserve goes between
    /// wrapped lines only, where line 2+ readings need it.
    static func headwordParagraphStyle(font: UIFont) -> NSParagraphStyle {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.minimumLineHeight = font.lineHeight
        paragraphStyle.lineSpacing = ceil(font.pointSize * rubySizeFactor) + 4
        paragraphStyle.lineBreakMode = .byWordWrapping
        if #available(iOS 14.0, *) {
            paragraphStyle.lineBreakStrategy = []
        }
        return paragraphStyle
    }

    /// Line height and spacing that leave room for ruby when Japanese wraps.
    /// Compact scenario style is single-line and will clip readings on line 2.
    static func wrappingFuriganaParagraphStyle(font: UIFont) -> NSParagraphStyle {
        let rubyReserve = font.pointSize * rubySizeFactor
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.minimumLineHeight = font.lineHeight + rubyReserve * 0.8
        paragraphStyle.lineSpacing = max(8, rubyReserve * 0.52)
        paragraphStyle.lineBreakMode = .byWordWrapping
        if #available(iOS 14.0, *) {
            paragraphStyle.lineBreakStrategy = []
        }
        return paragraphStyle
    }

    private static func compactParagraphStyleForFurigana(font: UIFont) -> NSParagraphStyle {
        let rubyReserve = font.pointSize * rubySizeFactor
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.minimumLineHeight = font.lineHeight + rubyReserve * 0.35
        paragraphStyle.lineSpacing = 0
        return paragraphStyle
    }

    private static func usageLadderParagraphStyleForFurigana(font: UIFont) -> NSParagraphStyle {
        let rubyReserve = font.pointSize * rubySizeFactor
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.minimumLineHeight = font.lineHeight + rubyReserve * 0.55
        paragraphStyle.lineSpacing = 3
        paragraphStyle.lineBreakMode = .byWordWrapping
        return paragraphStyle
    }

    /// Horizontal room so ruby can overhang a single kanji (わたし on 私)
    /// without clipping at the label / bubble edge. Used at draw time only —
    /// do not put this in paragraph indent, which corrupts UILabel wrapping.
    fileprivate static func rubyHorizontalOverhangInset(for font: UIFont) -> CGFloat {
        ceil(font.pointSize * rubySizeFactor * 0.85)
    }

    /// Width of the drawn base line, including optical glyph overflow.
    /// Ruby is painted as an overlay, so measurement strips it — otherwise
    /// Core Text counts furigana as extra advance and the bubble goes wide.
    static func usedBaseTextWidth(
        for attributed: NSAttributedString,
        limitingWidth: CGFloat = .greatestFiniteMagnitude
    ) -> CGFloat {
        usedBaseTextLayout(for: attributed, limitingWidth: limitingWidth).width
    }

    /// Base-glyph layout after wrapping. Height counts `lineSpacing` only
    /// *between* lines — UILabel otherwise keeps a trailing gap on one line.
    static func usedBaseTextLayout(
        for attributed: NSAttributedString,
        limitingWidth: CGFloat = .greatestFiniteMagnitude,
        maxLines: Int = 0
    ) -> (width: CGFloat, height: CGFloat, lineCount: Int) {
        guard attributed.length > 0 else {
            return (0, 0, 0)
        }
        let measured = FuriganaTranscriptLabel.attributedStringByRemovingRuby(attributed)

        let cap: CGFloat
        if limitingWidth > 0, limitingWidth.isFinite, limitingWidth < CGFloat.greatestFiniteMagnitude / 2 {
            cap = limitingWidth
        } else {
            cap = CGFloat.greatestFiniteMagnitude
        }

        let framesetter = CTFramesetterCreateWithAttributedString(measured)
        let path = CGPath(
            rect: CGRect(x: 0, y: 0, width: cap, height: 10_000),
            transform: nil
        )
        let frame = CTFramesetterCreateFrame(
            framesetter,
            CFRange(location: 0, length: measured.length),
            path,
            nil
        )
        let lines = CTFrameGetLines(frame)
        let count = CFArrayGetCount(lines)
        guard count > 0 else { return (0, 0, 0) }

        let paragraph = measured.length > 0
            ? measured.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
            : nil
        let lineSpacing = paragraph?.lineSpacing ?? 0
        let minimumLineHeight = paragraph?.minimumLineHeight ?? 0

        var longest: CGFloat = 0
        var stackedHeight: CGFloat = 0
        var visibleLines = 0
        for index in 0..<count {
            let line = unsafeBitCast(CFArrayGetValueAtIndex(lines, index), to: CTLine.self)
            guard CTLineGetGlyphCount(line) > 0 else { continue }

            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let typographic = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            let ink = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
            let inkWidth = ink.maxX - min(ink.minX, 0)
            longest = max(longest, typographic, inkWidth)

            let lineHeight = max(ascent + descent + max(0, leading), minimumLineHeight)
            if visibleLines > 0 {
                stackedHeight += lineSpacing
            }
            stackedHeight += lineHeight
            visibleLines += 1
            if maxLines > 0, visibleLines >= maxLines { break }
        }
        return (longest, stackedHeight, visibleLines)
    }

    private static func dialogueBubbleParagraphStyle(font: UIFont, hasFurigana: Bool) -> NSParagraphStyle {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineBreakMode = .byWordWrapping
        paragraphStyle.minimumLineHeight = font.lineHeight
        if hasFurigana {
            // Gap between wrapped lines only — ruby on line 2+ sits in this
            // space. Extra minimumLineHeight on a single line just lengthens
            // the box and drops the glyphs.
            let rubyReserve = font.pointSize * rubySizeFactor
            paragraphStyle.lineSpacing = ceil(rubyReserve) + 4
        } else {
            paragraphStyle.lineSpacing = 0
        }
        return paragraphStyle
    }

    private static func dialogueScrollParagraphStyleForFurigana(font: UIFont) -> NSParagraphStyle {
        let rubyReserve = font.pointSize * rubySizeFactor
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.minimumLineHeight = font.lineHeight + rubyReserve * 0.85
        paragraphStyle.lineSpacing = 6
        return paragraphStyle
    }

    static func applyFurigana(
        to attributed: NSMutableAttributedString,
        text: String,
        font: UIFont,
        inSentence sentence: String? = nil
    ) {
        applyFurigana(
            to: attributed,
            text: text,
            font: font,
            paragraphStyle: paragraphStyleForFurigana(font: font),
            inSentence: sentence
        )
    }

    private static func applyFurigana(
        to attributed: NSMutableAttributedString,
        text: String,
        font: UIFont,
        paragraphStyle: NSParagraphStyle,
        inSentence sentence: String? = nil
    ) {
        guard !text.isEmpty, attributed.length > 0 else { return }
        applyFurigana(
            to: attributed,
            text: text,
            font: font,
            paragraphStyle: paragraphStyle,
            annotations: JapaneseTokenizer.furiganaAnnotations(for: text, inSentence: sentence)
        )
    }

    /// Applies annotations computed earlier (they depend only on the text, not the font), so a
    /// font-size change can skip re-tokenizing.
    static func applyFurigana(
        to attributed: NSMutableAttributedString,
        text: String,
        font: UIFont,
        annotations: [FuriganaAnnotation]
    ) {
        guard !text.isEmpty, attributed.length > 0 else { return }
        applyFurigana(
            to: attributed,
            text: text,
            font: font,
            paragraphStyle: paragraphStyleForFurigana(font: font),
            annotations: annotations
        )
    }

    private static func applyFurigana(
        to attributed: NSMutableAttributedString,
        text: String,
        font: UIFont,
        paragraphStyle: NSParagraphStyle,
        annotations: [FuriganaAnnotation]
    ) {
        let fullRange = NSRange(location: 0, length: attributed.length)
        attributed.addAttribute(.paragraphStyle, value: paragraphStyle, range: fullRange)

        let rubyFont = rubyFont(for: font)
        let rubyAttributes: [NSAttributedString.Key: Any] = [
            .foregroundColor: rubyTextColor,
            .font: rubyFont,
        ]

        for furi in annotations {
            let range = NSRange(furi.range, in: text)
            guard range.location != NSNotFound, NSMaxRange(range) <= attributed.length else { continue }
            // `.center` widens each kanji to the ruby width (つか on 疲).
            // `.auto` + overhang lets furigana sit above without stretching
            // the base line.
            attributed.addAttribute(
                NSAttributedString.Key(kCTRubyAnnotationAttributeName as String),
                value: furi.rubyAnnotation(
                    alignment: .auto,
                    overhang: .auto,
                    sizeFActor: rubySizeFactor,
                    attributes: rubyAttributes
                ),
                range: range
            )
        }
    }

    private static func rubyFont(for baseFont: UIFont) -> UIFont {
        UIFont.systemFont(ofSize: baseFont.pointSize * rubySizeFactor, weight: .regular)
    }

    static func makeTranscriptLabel(font: UIFont) -> FuriganaTranscriptLabel {
        let label = FuriganaTranscriptLabel()
        label.clipsToBounds = false
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.font = font
        return label
    }

    static func attributedString(
        for text: String,
        font: UIFont,
        textColor: UIColor,
        inSentence sentence: String? = nil,
        tokenReading: String? = nil
    ) -> NSAttributedString {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: textColor])
        }

        let sentenceKey = sentence?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cacheKey =
            "\(trimmed)|\(sentenceKey)|\(tokenReading ?? "")|\(font.fontName)|\(font.pointSize)|\(textColor.cgColor.hashValue)|\(transcriptRubyTopInset(for: font))|\(transcriptLineSpacing)|\(rubyLayoutRevision)" as NSString
        if let cached = cache.object(forKey: cacheKey) {
            return cached
        }

        let base = NSMutableAttributedString(
            string: trimmed,
            attributes: [
                .font: font,
                .foregroundColor: textColor,
            ]
        )
        if let tokenReading, let ruby = JapaneseTokenizer.alignedRuby(
            for: trimmed, range: trimmed.startIndex..<trimmed.endIndex, reading: tokenReading
        ) {
            applyFurigana(to: base, text: trimmed, font: font, annotations: ruby)
        } else {
            applyFurigana(to: base, text: trimmed, font: font, inSentence: sentence)
        }

        let result = NSAttributedString(attributedString: base)
        cache.setObject(result, forKey: cacheKey)
        return result
    }

    /// Joins selected tokens and applies furigana to each one, so readings stay
    /// on their own word instead of merging across the span. A zero-width space
    /// between tokens is a wrap point; word joiners keep each token intact.
    static func attributedString(
        joining tokens: [String],
        font: UIFont,
        textColor: UIColor,
        inSentence sentence: String? = nil
    ) -> NSAttributedString {
        let pieces = tokens
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard pieces.count > 1 else {
            return attributedString(for: pieces.first ?? "", font: font, textColor: textColor, inSentence: sentence)
        }

        let paragraph = wrappingFuriganaParagraphStyle(font: font)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
            .paragraphStyle: paragraph,
        ]
        let result = NSMutableAttributedString()
        for (index, piece) in pieces.enumerated() {
            let pieceString = NSMutableAttributedString(string: piece, attributes: attrs)
            // Read each piece from the line so お越しください matches the
            // sentence ruby (おこし), not MeCab's isolated guess (おごし).
            applyFurigana(to: pieceString, text: piece, font: font, paragraphStyle: paragraph, inSentence: sentence)
            result.append(gluingCharactersForTokenWrap(pieceString))
            if index < pieces.count - 1 {
                result.append(NSAttributedString(string: "\u{200B}", attributes: attrs))
            }
        }
        return result
    }

    /// Prevents Japanese char-wrap inside a token (お|店) so only the ZWSP
    /// between tokens is a break opportunity.
    private static func gluingCharactersForTokenWrap(_ attributed: NSAttributedString) -> NSAttributedString {
        let string = attributed.string
        guard string.count > 1 else { return attributed }
        let rubyKey = NSAttributedString.Key(kCTRubyAnnotationAttributeName as String)
        let mutable = NSMutableAttributedString(attributedString: attributed)
        var utf16 = 0
        var insertAt: [Int] = []
        for character in string {
            utf16 += String(character).utf16.count
            insertAt.append(utf16)
        }
        insertAt.removeLast()
        for location in insertAt.reversed() {
            guard location > 0, location <= mutable.length else { continue }
            var attrs = mutable.attributes(at: location - 1, effectiveRange: nil)
            // A rubyless joiner inside ヶ月 splits the run, and each half draws かげつ.
            if !DialogueContentLineWrap.sharesRubyAnnotation(mutable, before: location) {
                attrs.removeValue(forKey: rubyKey)
            }
            mutable.insert(NSAttributedString(string: "\u{2060}", attributes: attrs), at: location)
        }
        return mutable
    }

    static func usageLadderAttributedString(for text: String, font: UIFont, textColor: UIColor) -> NSAttributedString {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: textColor])
        }

        let cacheKey =
            "usage-ladder|\(trimmed)|\(font.fontName)|\(font.pointSize)|\(textColor.cgColor.hashValue)|\(rubyLayoutRevision)" as NSString
        if let cached = cache.object(forKey: cacheKey) {
            return cached
        }

        let base = NSMutableAttributedString(
            string: trimmed,
            attributes: [
                .font: font,
                .foregroundColor: textColor,
            ]
        )
        applyFurigana(
            to: base,
            text: trimmed,
            font: font,
            paragraphStyle: usageLadderParagraphStyleForFurigana(font: font)
        )

        let result = NSAttributedString(attributedString: base)
        cache.setObject(result, forKey: cacheKey)
        return result
    }

    static func dialogueScrollAttributedString(for text: String, font: UIFont, textColor: UIColor) -> NSAttributedString {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: textColor])
        }

        let cacheKey =
            "dialogue-scroll|\(trimmed)|\(font.fontName)|\(font.pointSize)|\(textColor.cgColor.hashValue)|\(rubyLayoutRevision)" as NSString
        if let cached = cache.object(forKey: cacheKey) {
            return cached
        }

        let base = NSMutableAttributedString(
            string: trimmed,
            attributes: [
                .font: font,
                .foregroundColor: textColor,
            ]
        )
        applyFurigana(
            to: base,
            text: trimmed,
            font: font,
            paragraphStyle: dialogueScrollParagraphStyleForFurigana(font: font)
        )

        let result = NSAttributedString(attributedString: base)
        cache.setObject(result, forKey: cacheKey)
        return result
    }

    static func dialogueBubbleAttributedString(for text: String, font: UIFont, textColor: UIColor) -> NSAttributedString {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: textColor])
        }

        let cacheKey =
            "dialogue-bubble|\(trimmed)|\(font.fontName)|\(font.pointSize)|\(textColor.cgColor.hashValue)|\(rubyLayoutRevision)" as NSString
        if let cached = cache.object(forKey: cacheKey) {
            return cached
        }

        let base = NSMutableAttributedString(
            string: trimmed,
            attributes: [
                .font: font,
                .foregroundColor: textColor,
            ]
        )
        applyFurigana(
            to: base,
            text: trimmed,
            font: font,
            paragraphStyle: dialogueBubbleParagraphStyle(
                font: font,
                hasFurigana: textHasFurigana(trimmed)
            )
        )

        let result = DialogueContentLineWrap.preparingForLayout(base)
        cache.setObject(result, forKey: cacheKey)
        return result
    }

    /// A bubble line with a highlighter stroke in `highlightColor` behind some words (drawn by
    /// `FuriganaTranscriptLabel` from `markerHighlightKey`). `highlights` are UTF-16 ranges into
    /// `text` as given (before trimming); they're tagged before furigana and line-wrap glue, so
    /// the joiners those insert carry the tag along instead of shifting it.
    static func dialogueBubbleAttributedString(
        for text: String,
        font: UIFont,
        textColor: UIColor,
        highlights: [NSRange],
        highlightColor: UIColor
    ) -> NSAttributedString {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !highlights.isEmpty else {
            return dialogueBubbleAttributedString(for: text, font: font, textColor: textColor)
        }

        let rangesKey = highlights.map { "\($0.location):\($0.length)" }.joined(separator: ",")
        let cacheKey =
            "dialogue-bubble-highlight|\(trimmed)|\(font.fontName)|\(font.pointSize)|\(textColor.cgColor.hashValue)|\(rangesKey)|\(highlightColor.cgColor.hashValue)|\(rubyLayoutRevision)" as NSString
        if let cached = cache.object(forKey: cacheKey) {
            return cached
        }

        let base = NSMutableAttributedString(
            string: trimmed,
            attributes: [
                .font: font,
                .foregroundColor: textColor,
            ]
        )
        // Trimmed text starts at the first non-whitespace character, so its first match is that offset.
        let leading = (text as NSString).range(of: trimmed).location
        let length = base.length
        for range in highlights {
            let start = max(0, range.location - leading)
            let end = min(length, range.location + range.length - leading)
            guard end > start else { continue }
            let shifted = NSRange(location: start, length: end - start)
            base.addAttribute(FuriganaTranscriptLabel.markerHighlightKey, value: highlightColor, range: shifted)
        }
        applyFurigana(
            to: base,
            text: trimmed,
            font: font,
            paragraphStyle: dialogueBubbleParagraphStyle(
                font: font,
                hasFurigana: textHasFurigana(trimmed)
            )
        )

        let result = DialogueContentLineWrap.preparingForLayout(base)
        cache.setObject(result, forKey: cacheKey)
        return result
    }

    /// Progressive Speak-as-B paint: blue matched prefix + gray remainder (furigana-safe).
    /// `prefixUTF16Length` is measured on the trimmed display string.
    static func dialogueBubbleAttributedString(
        for text: String,
        font: UIFont,
        prefixUTF16Length: Int,
        prefixColor: UIColor,
        remainderColor: UIColor
    ) -> NSAttributedString {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: remainderColor])
        }

        let nsLen = (trimmed as NSString).length
        let clamped = max(0, min(prefixUTF16Length, nsLen))
        let cacheKey =
            "dialogue-bubble-progressive|\(trimmed)|\(font.fontName)|\(font.pointSize)|\(clamped)|\(prefixColor.cgColor.hashValue)|\(remainderColor.cgColor.hashValue)|\(rubyLayoutRevision)" as NSString
        if let cached = cache.object(forKey: cacheKey) {
            return cached
        }

        let base = NSMutableAttributedString(
            string: trimmed,
            attributes: [
                .font: font,
                .foregroundColor: remainderColor,
            ]
        )
        if clamped > 0 {
            base.addAttribute(
                .foregroundColor,
                value: prefixColor,
                range: NSRange(location: 0, length: clamped)
            )
        }
        applyFurigana(
            to: base,
            text: trimmed,
            font: font,
            paragraphStyle: dialogueBubbleParagraphStyle(
                font: font,
                hasFurigana: textHasFurigana(trimmed)
            )
        )

        let result = DialogueContentLineWrap.preparingForLayout(base)
        cache.setObject(result, forKey: cacheKey)
        return result
    }

    static func scenarioAttributedString(for text: String, font: UIFont, textColor: UIColor) -> NSAttributedString {
        attributedString(
            for: text,
            font: font,
            textColor: textColor,
            cachePrefix: "scenario",
            paragraphStyle: compactParagraphStyleForFurigana(font: font)
        )
    }

    /// Like `scenarioAttributedString`, but with line height for wrapped ruby.
    static func wrappingScenarioAttributedString(
        for text: String,
        font: UIFont,
        textColor: UIColor
    ) -> NSAttributedString {
        attributedString(
            for: text,
            font: font,
            textColor: textColor,
            cachePrefix: "wrappingScenario",
            paragraphStyle: wrappingFuriganaParagraphStyle(font: font)
        )
    }

    private static func attributedString(
        for text: String,
        font: UIFont,
        textColor: UIColor,
        cachePrefix: String,
        paragraphStyle: NSParagraphStyle
    ) -> NSAttributedString {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: textColor])
        }

        let cacheKey =
            "\(cachePrefix)|\(trimmed)|\(font.fontName)|\(font.pointSize)|\(textColor.cgColor.hashValue)|\(rubyLayoutRevision)" as NSString
        if let cached = cache.object(forKey: cacheKey) {
            return cached
        }

        let base = NSMutableAttributedString(
            string: trimmed,
            attributes: [
                .font: font,
                .foregroundColor: textColor,
            ]
        )
        applyFurigana(
            to: base,
            text: trimmed,
            font: font,
            paragraphStyle: paragraphStyle
        )

        let result = NSAttributedString(attributedString: base)
        cache.setObject(result, forKey: cacheKey)
        return result
    }

    static func apply(to label: UILabel, text: String, font: UIFont, textColor: UIColor) {
        let topInset = JapaneseFuriganaSettings.showInTutorTranscripts ? transcriptRubyTopInset(for: font) : 0
        if let furiganaLabel = label as? FuriganaTranscriptLabel {
            furiganaLabel.textInsets = UIEdgeInsets(top: topInset, left: 0, bottom: 4, right: 0)
        }

        if JapaneseFuriganaSettings.showInTutorTranscripts {
            label.attributedText = attributedString(for: text, font: font, textColor: textColor)
        } else {
            label.attributedText = nil
            label.font = font
            label.text = text
            label.textColor = textColor
        }
    }

    static func flashcardTextInsets(for font: UIFont, showFurigana: Bool) -> UIEdgeInsets {
        let topInset = showFurigana ? wordDetailRubyTopInset(for: font) : 0
        return UIEdgeInsets(top: topInset, left: 0, bottom: 0, right: 0)
    }

    /// `tokens` with more than one entry render as a phrase: furigana per token, wrapping only between tokens.
    static func applyFlashcardDisplay(
        to label: FuriganaTranscriptLabel,
        text: String,
        tokens: [String]? = nil,
        font: UIFont,
        textColor: UIColor
    ) {
        label.textInsets = flashcardTextInsets(
            for: font,
            showFurigana: JapaneseFuriganaSettings.showOnFlashcards
        )
        applyFlashcardContent(
            to: label,
            text: text,
            tokens: tokens,
            font: font,
            textColor: textColor,
            showFurigana: JapaneseFuriganaSettings.showOnFlashcards
        )
    }

    static func applyFlashcardContent(
        to label: FuriganaTranscriptLabel,
        text: String,
        tokens: [String]? = nil,
        font: UIFont,
        textColor: UIColor,
        showFurigana: Bool
    ) {
        let pieces = (tokens ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if pieces.count > 1 {
            label.attributedText = flashcardPhraseAttributedString(
                pieces: pieces,
                font: font,
                textColor: textColor,
                showFurigana: showFurigana
            )
            return
        }
        if showFurigana {
            label.attributedText = flashcardAttributedString(for: text, font: font, textColor: textColor)
        } else {
            label.attributedText = nil
            label.font = font
            label.text = text
            label.textColor = textColor
        }
    }

    private static func flashcardPhraseAttributedString(
        pieces: [String],
        font: UIFont,
        textColor: UIColor,
        showFurigana: Bool
    ) -> NSAttributedString {
        let result: NSMutableAttributedString
        if showFurigana {
            result = NSMutableAttributedString(
                attributedString: attributedString(joining: pieces, font: font, textColor: textColor)
            )
        } else {
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
            result = NSMutableAttributedString()
            for (index, piece) in pieces.enumerated() {
                result.append(gluingCharactersForTokenWrap(NSAttributedString(string: piece, attributes: attrs)))
                if index < pieces.count - 1 {
                    result.append(NSAttributedString(string: "\u{200B}", attributes: attrs))
                }
            }
        }
        let fullRange = NSRange(location: 0, length: result.length)
        var styled: [(NSRange, NSParagraphStyle)] = []
        result.enumerateAttribute(.paragraphStyle, in: fullRange) { value, range, _ in
            let style = ((value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle)
                ?? NSMutableParagraphStyle()
            style.alignment = .center
            style.lineBreakMode = .byWordWrapping
            styled.append((range, style))
        }
        for (range, style) in styled {
            result.addAttribute(.paragraphStyle, value: style, range: range)
        }
        return result
    }

    private static func flashcardAttributedString(for text: String, font: UIFont, textColor: UIColor) -> NSAttributedString {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: textColor])
        }

        let cacheKey =
            "flashcard|\(trimmed)|\(font.fontName)|\(font.pointSize)|\(textColor.cgColor.hashValue)|\(rubyLayoutRevision)" as NSString
        if let cached = cache.object(forKey: cacheKey) {
            return cached
        }

        let base = NSMutableAttributedString(
            string: trimmed,
            attributes: [
                .font: font,
                .foregroundColor: textColor,
            ]
        )
        applyFurigana(to: base, text: trimmed, font: font)

        let result = NSAttributedString(attributedString: base)
        cache.setObject(result, forKey: cacheKey)
        return result
    }

    /// Top inset for the word-detail row: enough for ruby without the full transcript padding.
    static func wordDetailRubyTopInset(for font: UIFont) -> CGFloat {
        let rubyReserve = font.pointSize * rubySizeFactor
        return ceil(rubyReserve + 4)
    }

    /// Just the ruby glyph height, for a line that sits right under a heading.
    static func rubyGlyphTopInset(for font: UIFont) -> CGFloat {
        ceil(font.pointSize * rubySizeFactor)
    }

    /// Insets for speech-bubble dialogue lines (title-sized Japanese with ruby).
    static func dialogueBubbleDisplayInsets(for font: UIFont, text: String = "") -> UIEdgeInsets {
        if !text.isEmpty, !textHasFurigana(text) {
            // Bubble chrome is 6/10 (top/bottom) for the corner radius; extra
            // top inset drops the glyphs onto the same optical midline as ruby.
            return UIEdgeInsets(top: 5, left: 0, bottom: 1, right: 0)
        }
        // Only the ruby glyph height — extra slop here reads as a void above じっか
        // and drops the base line off optical center.
        let top = ceil(font.pointSize * rubySizeFactor)
        return UIEdgeInsets(top: top, left: 0, bottom: 3, right: 0)
    }

    static func applyDialogueBubbleDisplay(
        to label: FuriganaTranscriptLabel,
        text: String,
        font: UIFont,
        textColor: UIColor
    ) {
        applyDialogueBubbleDisplay(
            to: label,
            text: text,
            font: font,
            attributed: dialogueBubbleAttributedString(for: text, font: font, textColor: textColor)
        )
    }

    static func applyDialogueBubbleDisplay(
        to label: FuriganaTranscriptLabel,
        text: String,
        font: UIFont,
        prefixUTF16Length: Int,
        prefixColor: UIColor,
        remainderColor: UIColor
    ) {
        applyDialogueBubbleDisplay(
            to: label,
            text: text,
            font: font,
            attributed: dialogueBubbleAttributedString(
                for: text,
                font: font,
                prefixUTF16Length: prefixUTF16Length,
                prefixColor: prefixColor,
                remainderColor: remainderColor
            )
        )
    }

    static func applyDialogueBubbleDisplay(
        to label: FuriganaTranscriptLabel,
        text: String,
        font: UIFont,
        attributed: NSAttributedString
    ) {
        label.verticalTextInsetsAffectAlignmentRect = false
        applyScrubDisplay(
            to: label,
            attributed: attributed,
            contentInsets: dialogueBubbleDisplayInsets(for: font, text: text)
        )
        DialogueContentLineWrap.applyOrphanGlue(to: label)
    }

    /// Insets for compact furigana rows (example lists, scenario dialogue).
    static func compactDisplayInsets(for font: UIFont) -> UIEdgeInsets {
        let top = max(2, wordDetailRubyTopInset(for: font) - 6)
        return UIEdgeInsets(top: top, left: 0, bottom: 0, right: 0)
    }

    private static let dialoguePillPlainVocabUpwardNudge: CGFloat = 7
    private static let dialoguePillPlainGrammarUpwardNudge: CGFloat = 8
    private static let dialoguePillGrammarBottomInset: CGFloat = 4

    /// Insets for dialogue learning pills — compact ruby room plus grammar bottom balance.
    static func dialoguePillDisplayInsets(
        for font: UIFont,
        text: String,
        style: DialogueGlassPillStyle
    ) -> UIEdgeInsets {
        if textHasFurigana(text) {
            var insets = compactDisplayInsets(for: font)
            insets.top = max(2, insets.top - 2)
            insets.bottom = 0
            return insets
        }
        if style == .grammar {
            return UIEdgeInsets(top: 0, left: 0, bottom: dialoguePillGrammarBottomInset, right: 0)
        }
        return .zero
    }

    /// Positions the label within the pill's fixed-height band.
    static func dialoguePillLabelBandTopOffset(
        for font: UIFont,
        text: String,
        style: DialogueGlassPillStyle
    ) -> CGFloat {
        let bandHeight = dialoguePillFixedBandHeight(for: font)
        if textHasFurigana(text) {
            return 2
        }

        let textInsets = dialoguePillDisplayInsets(for: font, text: text, style: style)
        let plainHeight = dialoguePillMeasuredLabelHeight(
            for: text,
            font: font,
            textInsets: textInsets
        )

        let centered = (bandHeight - plainHeight) / 2
        switch style {
        case .vocab:
            return max(0, centered - dialoguePillPlainVocabUpwardNudge)
        case .grammar:
            return max(0, centered - dialoguePillPlainGrammarUpwardNudge)
        }
    }

    /// Label band height for the tallest furigana pill — keeps every capsule the same height.
    static func dialoguePillFixedBandHeight(for font: UIFont) -> CGFloat {
        let label = FuriganaTranscriptLabel()
        label.numberOfLines = 1
        let sample = "図"
        applyScrubDisplay(
            to: label,
            attributed: scenarioAttributedString(for: sample, font: font, textColor: .label),
            contentInsets: dialoguePillDisplayInsets(for: font, text: sample, style: .vocab)
        )
        return ceil(
            label.sizeThatFits(CGSize(width: 1_000, height: CGFloat.greatestFiniteMagnitude)).height
        )
    }

    static func dialoguePillMeasuredLabelHeight(
        for text: String,
        font: UIFont,
        textInsets: UIEdgeInsets
    ) -> CGFloat {
        let label = FuriganaTranscriptLabel()
        label.numberOfLines = 1
        applyScrubDisplay(
            to: label,
            attributed: scenarioAttributedString(for: text, font: font, textColor: .label),
            contentInsets: textInsets
        )
        return ceil(
            label.sizeThatFits(CGSize(width: 1_000, height: CGFloat.greatestFiniteMagnitude)).height
        )
    }

    private static func textHasFurigana(_ text: String) -> Bool {
        !JapaneseTokenizer.furiganaAnnotations(for: text).isEmpty
    }

    /// Insets for the grammar dialogue scroll card (large title-sized Japanese).
    static func dialogueScrollDisplayInsets(for font: UIFont) -> UIEdgeInsets {
        UIEdgeInsets(top: wordDetailRubyTopInset(for: font), left: 0, bottom: 4, right: 0)
    }

    /// Sentence scrub always shows furigana (independent of the tutor transcript toggle).
    static func applyScrubDisplay(
        to label: FuriganaTranscriptLabel,
        attributed: NSAttributedString,
        contentInsets: UIEdgeInsets
    ) {
        label.textInsets = contentInsets
        label.attributedText = attributed
    }

}

private extension UIColor {
    var relativeLuminance: CGFloat {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        if getRed(&r, green: &g, blue: &b, alpha: &a) {
            return 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        var white: CGFloat = 0
        if getWhite(&white, alpha: &a) {
            return white
        }
        return 0
    }

    func isVisuallyEqual(to other: UIColor, in traits: UITraitCollection) -> Bool {
        let a = resolvedColor(with: traits)
        let b = other.resolvedColor(with: traits)
        var r1: CGFloat = 0
        var g1: CGFloat = 0
        var b1: CGFloat = 0
        var a1: CGFloat = 0
        var r2: CGFloat = 0
        var g2: CGFloat = 0
        var b2: CGFloat = 0
        var a2: CGFloat = 0
        guard a.getRed(&r1, green: &g1, blue: &b1, alpha: &a1),
              b.getRed(&r2, green: &g2, blue: &b2, alpha: &a2) else {
            return a == b
        }
        return abs(r1 - r2) < 0.004
            && abs(g1 - g2) < 0.004
            && abs(b1 - b2) < 0.004
            && abs(a1 - a2) < 0.004
    }
}
