import UIKit

enum OnboardingChrome {
    static let backButtonSize: CGFloat = 44
    static let horizontalInset: CGFloat = 24
    static let titleHorizontalInset: CGFloat = 28
    static let titleTopInset: CGFloat = 76
    static let titleFont = UIFont.systemFont(ofSize: 22, weight: .bold)
    static let subtitleFont = UIFont.preferredFont(forTextStyle: .subheadline)

    @discardableResult
    static func makeCircularIconButton(symbolName: String) -> GlassIconButton {
        let button = GlassIconButton(
            symbolName: symbolName,
            pointSize: 17,
            tintColor: .label
        )
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: backButtonSize),
            button.heightAnchor.constraint(equalToConstant: backButtonSize),
        ])
        return button
    }

    static func makeGlassPlayButton(size: CGFloat = 56, glyphPointSize: CGFloat = 22) -> GlassIconButton {
        let button = GlassIconButton(
            symbolName: "play.fill",
            pointSize: glyphPointSize,
            tintColor: .systemYellow,
            accessibilityLabel: "Play"
        )
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: size),
            button.heightAnchor.constraint(equalToConstant: size),
        ])
        return button
    }

    static func makeDialogueBubble(
        text: String,
        font: UIFont,
        side: DialogueSpeakerSide? = nil,
        showsTail: Bool = false,
        emphasis: CGFloat = 1
    ) -> DialogueJapaneseBubbleView {
        let label = FuriganaTranscriptLabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.textAlignment = .natural
        let markup = BubbleHighlightMarkup.parse(text)
        JapaneseFuriganaBuilder.applyDialogueBubbleDisplay(
            to: label,
            text: markup.text,
            font: font,
            attributed: JapaneseFuriganaBuilder.dialogueBubbleAttributedString(
                for: markup.text,
                font: font,
                textColor: .label,
                highlights: markup.highlights,
                highlightColor: BubbleHighlightMarkup.markerColor
            )
        )

        let bubble = DialogueJapaneseBubbleView(label: label)
        bubble.setBackgroundStyle(.glass)
        bubble.setEmphasis(emphasis)
        if let side {
            bubble.setUnderglowConfiguration(.forSpeaker(side))
            if showsTail {
                bubble.setTailEdge(side == .leading ? .leading : .trailing)
            }
        } else {
            bubble.setUnderglowConfiguration(.default)
        }
        return bubble
    }
}

/// `**word**` in bubble copy draws a blue highlighter stroke behind that word. An unpaired
/// `**` leaves the line as written.
enum BubbleHighlightMarkup {
    static let marker = "**"

    /// See-through so the glyphs read through it; stronger in dark mode, where a faint wash
    /// disappears into the glass.
    static let markerColor = UIColor { traits in
        UIColor.systemBlue.resolvedColor(with: traits)
            .withAlphaComponent(traits.userInterfaceStyle == .dark ? 0.45 : 0.25)
    }

    /// `text` without markers, plus the UTF-16 ranges that were wrapped in them.
    static func parse(_ text: String) -> (text: String, highlights: [NSRange]) {
        let parts = text.components(separatedBy: marker)
        guard parts.count > 1, parts.count % 2 == 1 else { return (text, []) }
        var plain = ""
        var highlights: [NSRange] = []
        for (index, part) in parts.enumerated() {
            let start = (plain as NSString).length
            plain += part
            if index % 2 == 1, !part.isEmpty {
                highlights.append(NSRange(location: start, length: (part as NSString).length))
            }
        }
        return (plain, highlights)
    }

    /// `text` as read aloud: markers removed.
    static func plain(_ text: String) -> String {
        parse(text).text
    }
}
