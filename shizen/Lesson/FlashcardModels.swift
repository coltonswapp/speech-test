//
//  FlashcardModels.swift
//  shizen
//
//  Vocab data + the per-card view used by `FlashcardStackView` (DEBUG).
//

import InteractionKit
import UIKit

struct VocabFlashcard {
    let japanese: String
    let reading: String
    /// One English line: the contextual meaning, or a few comma-separated glosses from a single sense.
    let english: String
    var sentence: String?
    /// Set for phrase cards: the scrub tokens that make up `japanese`.
    var tokens: [String]? = nil
    /// Lemma of `japanese` (e.g. 似合う for 似合ってる), when known.
    var dictionaryForm: String? = nil
    /// Contextual meaning and dialogue line kept with a saved word. Nil for starter cards.
    var storedContext: StoredWordContext? = nil

    var isPhrase: Bool { (tokens?.count ?? 0) > 1 }

    /// Only set when it differs from what's on the card.
    var displayedDictionaryForm: String? {
        guard !isPhrase else { return nil }
        let form = dictionaryForm?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !form.isEmpty, form != japanese.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return form
    }
}

enum VocabFlashcardBank {
    static let starter: [VocabFlashcard] = [
        VocabFlashcard(japanese: "食べる", reading: "たべる", english: "to eat"),
        VocabFlashcard(japanese: "飲む", reading: "のむ", english: "to drink"),
        VocabFlashcard(japanese: "行く", reading: "いく", english: "to go"),
        VocabFlashcard(japanese: "来る", reading: "くる", english: "to come"),
        VocabFlashcard(japanese: "見る", reading: "みる", english: "to see / to watch"),
        VocabFlashcard(japanese: "聞く", reading: "きく", english: "to listen / to ask"),
        VocabFlashcard(japanese: "話す", reading: "はなす", english: "to speak"),
        VocabFlashcard(japanese: "読む", reading: "よむ", english: "to read"),
        VocabFlashcard(japanese: "書く", reading: "かく", english: "to write"),
        VocabFlashcard(japanese: "買う", reading: "かう", english: "to buy"),
        VocabFlashcard(japanese: "ありがとう", reading: "ありがとう", english: "thank you"),
        VocabFlashcard(japanese: "こんにちは", reading: "こんにちは", english: "hello / good afternoon"),
    ]
}

// MARK: - Card view

/// Tap to reveal; right-swipe = "I know it", left-swipe = "review again".
/// Reveal shrinks the keyword and animates the definition into place — no card flip.
final class VocabFlashcardView: UIView {

    private let japaneseLabel = JapaneseFuriganaBuilder.makeTranscriptLabel(font: .systemFont(ofSize: 88, weight: .semibold))
    private let readingLabel = UILabel()
    private let englishLabel = UILabel()
    private let definitionStack = UIStackView()
    private let hintLabel = UILabel()
    private let dictionaryButton = UIButton(type: .system)
    private var card: VocabFlashcard?

    private var japaneseCenterYConstraint: NSLayoutConstraint!
    private var japaneseTopConstraint: NSLayoutConstraint!
    private var definitionCenterYConstraint: NSLayoutConstraint!
    /// Revealed only: keeps a wrapped definition from riding up into the shrunken keyword.
    private var definitionBelowKeywordConstraint: NSLayoutConstraint!

    private static let revealedKeywordScale: CGFloat = 0.42
    private static let definitionEntryOffset: CGFloat = 22
    private static let hiddenDefinitionCenterYOffset: CGFloat = 16
    private static let revealedDefinitionCenterYOffset: CGFloat = 32
    private static let revealedKeywordToDefinitionGap: CGFloat = 14

    private(set) var isRevealed = false
    private var japaneseText = ""
    private var phraseTokens: [String]?
    /// Bumped on each reveal toggle so stale animation completions can't clobber state.
    private var revealAnimationGeneration = 0
    private var furiganaAnimationGeneration = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    func configure(with card: VocabFlashcard) {
        japaneseText = card.japanese
        phraseTokens = card.isPhrase ? card.tokens : nil
        let isPhrase = phraseTokens != nil
        japaneseLabel.numberOfLines = isPhrase ? 2 : 1
        japaneseLabel.lineBreakMode = isPhrase ? .byWordWrapping : .byTruncatingTail
        japaneseLabel.minimumScaleFactor = isPhrase ? Self.phraseMinimumScaleFactor : 0.5
        self.card = card
        updateDictionaryButton(dictionaryForm: card.displayedDictionaryForm)
        applyJapaneseDisplay()
        readingLabel.text = card.reading == card.japanese ? "" : card.reading
        updateReadingLine()

        englishLabel.text = Self.flashcardDefinitionText(card.english)
        setRevealed(false, animated: false)
    }

    func refreshJapaneseDisplay(animated: Bool = false) {
        applyJapaneseDisplay(animated: animated)
    }

    private func applyJapaneseDisplay(animated: Bool = false) {
        let fontSize = phraseTokens == nil
            ? Self.japaneseFontSize(for: japaneseText)
            : Self.phraseFontSize(for: japaneseText)
        let font = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
        let showFurigana = JapaneseFuriganaSettings.showOnFlashcards
        let targetInsets = JapaneseFuriganaBuilder.flashcardTextInsets(for: font, showFurigana: showFurigana)

        guard animated else {
            JapaneseFuriganaBuilder.applyFlashcardDisplay(
                to: japaneseLabel,
                text: japaneseText,
                tokens: phraseTokens,
                font: font,
                textColor: .label
            )
            updateJapaneseOpticalAlignment(animated: false)
            updateReadingLine()
            return
        }

        furiganaAnimationGeneration += 1
        let generation = furiganaAnimationGeneration
        japaneseLabel.layer.removeAllAnimations()

        UIView.animate(
            withDuration: 0.34,
            delay: 0,
            usingSpringWithDamping: 0.88,
            initialSpringVelocity: 0.15,
            options: [.curveEaseInOut, .allowUserInteraction],
            animations: {
                self.japaneseLabel.textInsets = targetInsets
                self.updateJapaneseOpticalAlignment(animated: false)
                self.updateReadingLine()
                self.layoutIfNeeded()
            }
        )

        UIView.transition(
            with: japaneseLabel,
            duration: 0.3,
            options: [.transitionCrossDissolve, .allowUserInteraction],
            animations: {
                guard generation == self.furiganaAnimationGeneration else { return }
                JapaneseFuriganaBuilder.applyFlashcardContent(
                    to: self.japaneseLabel,
                    text: self.japaneseText,
                    tokens: self.phraseTokens,
                    font: font,
                    textColor: .label,
                    showFurigana: showFurigana
                )
            }
        )
    }

    /// Hidden word stays on the card center. Furigana changes the label bounds;
    /// `verticalTextInsetsAffectAlignmentRect` is off so that center tracks the frame.
    private func hiddenJapaneseCenterYOffset() -> CGFloat {
        0
    }

    /// Furigana on the word, or a hiragana line under it. Never both.
    private func updateReadingLine() {
        let hasReading = !(readingLabel.text?.isEmpty ?? true)
        readingLabel.isHidden = !hasReading || JapaneseFuriganaSettings.showOnFlashcards
    }

    private static func flashcardDefinitionText(_ text: String) -> String {
        VocabSenseList.flashcardLine(fromGlossary: text) ?? text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func updateJapaneseOpticalAlignment(animated: Bool) {
        let target = hiddenJapaneseCenterYOffset()
        guard japaneseCenterYConstraint.constant != target else { return }
        japaneseCenterYConstraint.constant = target
        guard animated else { return }
        UIView.animate(
            withDuration: 0.34,
            delay: 0,
            usingSpringWithDamping: 0.88,
            initialSpringVelocity: 0.15,
            options: [.curveEaseInOut, .allowUserInteraction],
            animations: { self.layoutIfNeeded() }
        )
    }

    /// Scales the JP label down as character count grows so 2- and 6-character entries fill comparable visual space.
    private static func japaneseFontSize(for text: String) -> CGFloat {
        switch text.count {
        case ...2: return 88
        case 3: return 72
        case 4: return 60
        case 5: return 50
        case 6: return 44
        default: return 38
        }
    }

    /// Floor for phrases, so a long span wraps instead of shrinking past readable.
    private static let phraseMinimumScaleFactor: CGFloat = 0.85

    /// Phrases wrap to two lines between tokens, so size by roughly half the length.
    private static func phraseFontSize(for text: String) -> CGFloat {
        switch (text.count + 1) / 2 {
        case ...4: return 52
        case 5: return 46
        case 6: return 40
        case 7: return 36
        default: return 32
        }
    }

    func setRevealed(_ revealed: Bool, animated: Bool) {
        guard revealed != isRevealed else { return }
        isRevealed = revealed
        revealAnimationGeneration += 1
        let generation = revealAnimationGeneration
        definitionStack.isUserInteractionEnabled = revealed
        updateHint(revealed: revealed)

        guard animated else {
            applyRevealedVisualState(revealed)
            return
        }

        cancelRevealAnimations()
        prepareDefinitionStackForAnimation(revealed: revealed)

        let applyLayout = {
            self.applyRevealedLayout(revealed)
            self.layoutIfNeeded()
        }

        UIView.animate(
            withDuration: 0.28,
            delay: 0,
            usingSpringWithDamping: 0.9,
            initialSpringVelocity: 0.65,
            options: [.curveEaseOut, .allowUserInteraction],
            animations: applyLayout
        )

        UIView.animate(
            withDuration: revealed ? 0.3 : 0.2,
            delay: 0,
            usingSpringWithDamping: revealed ? 0.88 : 1,
            initialSpringVelocity: revealed ? 0.85 : 0.4,
            options: [.curveEaseOut, .allowUserInteraction],
            animations: {
                self.definitionStack.alpha = revealed ? 1 : 0
                self.definitionStack.transform = revealed
                    ? .identity
                    : CGAffineTransform(translationX: 0, y: Self.definitionEntryOffset)
            },
            completion: { _ in
                self.finishRevealAnimation(generation: generation)
            }
        )
    }

    private func cancelRevealAnimations() {
        [layer, japaneseLabel.layer, definitionStack.layer, hintLabel.layer].forEach {
            $0.removeAllAnimations()
        }
    }

    private func prepareDefinitionStackForAnimation(revealed: Bool) {
        if revealed {
            definitionStack.isHidden = false
        }
    }

    private func finishRevealAnimation(generation: Int) {
        guard generation == revealAnimationGeneration else { return }
        applyDefinitionVisibility(forRevealed: isRevealed)
    }

    private func applyRevealedVisualState(_ revealed: Bool) {
        cancelRevealAnimations()
        prepareDefinitionStackForAnimation(revealed: revealed)
        applyRevealedLayout(revealed)
        applyDefinitionVisibility(forRevealed: revealed)
        layoutIfNeeded()
    }

    private func applyDefinitionVisibility(forRevealed revealed: Bool) {
        if revealed {
            definitionStack.isHidden = false
            definitionStack.alpha = 1
            definitionStack.transform = .identity
        } else {
            definitionStack.alpha = 0
            definitionStack.transform = CGAffineTransform(translationX: 0, y: Self.definitionEntryOffset)
            definitionStack.isHidden = true
        }
    }

    private func applyRevealedLayout(_ revealed: Bool) {
        japaneseCenterYConstraint.isActive = !revealed
        japaneseTopConstraint.isActive = revealed
        definitionBelowKeywordConstraint.isActive = revealed
        japaneseCenterYConstraint.constant = revealed ? 0 : hiddenJapaneseCenterYOffset()
        definitionCenterYConstraint.constant = revealed
            ? Self.revealedDefinitionCenterYOffset
            : Self.hiddenDefinitionCenterYOffset

        let scale = revealed ? Self.revealedKeywordScale : 1
        japaneseLabel.transform = CGAffineTransform(scaleX: scale, y: scale)

        hintLabel.alpha = revealed ? 0.55 : 1
    }

    private func updateHint(revealed: Bool) {
        hintLabel.text = revealed ? "Tap to hide" : "Tap to reveal"
    }

    /// Icon-only by default; with a dictionary form, an underlined lemma sits before the arrow.
    private func updateDictionaryButton(dictionaryForm: String?) {
        var config = dictionaryButton.configuration ?? .plain()
        if let dictionaryForm {
            var attributes = AttributeContainer()
            attributes.font = UIFont.systemFont(ofSize: 15, weight: .medium)
            attributes.underlineStyle = .single
            config.attributedTitle = AttributedString(dictionaryForm, attributes: attributes)
            config.baseForegroundColor = .secondaryLabel
            dictionaryButton.accessibilityLabel = "Dictionary form: \(dictionaryForm)"
        } else {
            config.attributedTitle = nil
            config.baseForegroundColor = .tertiaryLabel
            dictionaryButton.accessibilityLabel = "Open dictionary"
        }
        dictionaryButton.configuration = config
    }

    @objc private func dictionaryButtonTapped() {
        openDetails()
    }

    /// Presents the dictionary entry. The button opens it full height; a swipe up opens it at
    /// medium so the raised card stays visible, and uses `onDismiss` to lower the card again.
    func openDetails(fullSheet: Bool = true, onDismiss: (() -> Void)? = nil) {
        guard let card else {
            onDismiss?()
            return
        }
        card.presentDetails(from: self, fullSheet: fullSheet, onDismiss: onDismiss)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The keyword shrinks via transform, which Auto Layout doesn't see, so
        // place the definition against the scaled glyph bottom by hand.
        let keywordGap = japaneseLabel.bounds.height * Self.revealedKeywordScale / 2
            + Self.revealedKeywordToDefinitionGap
        if definitionBelowKeywordConstraint.constant != keywordGap {
            definitionBelowKeywordConstraint.constant = keywordGap
            super.layoutSubviews()
        }
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
        bringSubviewToFront(dictionaryButton)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        configureAppearance()
        configureShadow()
        setNeedsLayout()
    }

    private func configure() {
        layer.cornerRadius = 18
        layer.cornerCurve = .continuous
        clipsToBounds = true
        layer.masksToBounds = false
        configureAppearance()
        configureShadow()
        layer.shadowRadius = 12
        layer.shadowOffset = CGSize(width: 0, height: 4)

        japaneseLabel.textAlignment = .center
        japaneseLabel.adjustsFontSizeToFitWidth = true
        japaneseLabel.minimumScaleFactor = 0.5
        japaneseLabel.numberOfLines = 1
        japaneseLabel.clipsToBounds = false
        japaneseLabel.translatesAutoresizingMaskIntoConstraints = false
        // Center the frame, ruby included. The inset is only on top, so turning
        // furigana on grows the bounds upward and the glyphs settle into the
        // middle of that taller frame.
        japaneseLabel.verticalTextInsetsAffectAlignmentRect = false

        readingLabel.font = .systemFont(ofSize: 26, weight: .regular)
        readingLabel.textColor = .secondaryLabel
        readingLabel.textAlignment = .center
        readingLabel.numberOfLines = 1
        readingLabel.adjustsFontSizeToFitWidth = true
        readingLabel.minimumScaleFactor = 0.5

        englishLabel.font = .systemFont(ofSize: 24, weight: .semibold)
        englishLabel.textColor = .label
        englishLabel.textAlignment = .center
        englishLabel.numberOfLines = 3

        definitionStack.axis = .vertical
        definitionStack.alignment = .fill
        definitionStack.spacing = 14
        definitionStack.isUserInteractionEnabled = false
        definitionStack.translatesAutoresizingMaskIntoConstraints = false
        definitionStack.addArrangedSubview(readingLabel)
        definitionStack.addArrangedSubview(englishLabel)
        definitionStack.alpha = 0
        definitionStack.isHidden = true

        let symbol = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        var dictionaryConfig = UIButton.Configuration.plain()
        dictionaryConfig.image = UIImage(systemName: "arrow.up.right", withConfiguration: symbol)
        dictionaryConfig.imagePlacement = .trailing
        dictionaryConfig.imagePadding = 4
        dictionaryConfig.titleLineBreakMode = .byTruncatingTail
        dictionaryConfig.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 13)
        dictionaryConfig.baseForegroundColor = .tertiaryLabel
        dictionaryButton.configuration = dictionaryConfig
        dictionaryButton.accessibilityLabel = "Open dictionary"
        dictionaryButton.accessibilityHint = "Shows the full dictionary entry for this word"
        dictionaryButton.translatesAutoresizingMaskIntoConstraints = false
        dictionaryButton.addTarget(self, action: #selector(dictionaryButtonTapped), for: .touchUpInside)

        hintLabel.text = "Tap to reveal"
        hintLabel.font = .preferredFont(forTextStyle: .footnote)
        hintLabel.textColor = .tertiaryLabel
        hintLabel.textAlignment = .center
        hintLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(japaneseLabel)
        addSubview(definitionStack)
        addSubview(hintLabel)
        addSubview(dictionaryButton)

        japaneseCenterYConstraint = japaneseLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        japaneseTopConstraint = japaneseLabel.topAnchor.constraint(equalTo: topAnchor, constant: 64)
        japaneseTopConstraint.isActive = false

        definitionCenterYConstraint = definitionStack.centerYAnchor.constraint(
            equalTo: centerYAnchor,
            constant: Self.hiddenDefinitionCenterYOffset
        )
        // Centered unless that would overlap the keyword; then pushed down.
        definitionCenterYConstraint.priority = .defaultHigh
        definitionBelowKeywordConstraint = definitionStack.topAnchor.constraint(
            greaterThanOrEqualTo: japaneseLabel.centerYAnchor
        )

        NSLayoutConstraint.activate([
            japaneseLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            japaneseCenterYConstraint,
            japaneseLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 20),
            japaneseLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),

            definitionStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            definitionCenterYConstraint,
            definitionStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            definitionStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            {
                let aboveHint = definitionStack.bottomAnchor.constraint(
                    lessThanOrEqualTo: hintLabel.topAnchor,
                    constant: -12
                )
                aboveHint.priority = UILayoutPriority(999)
                return aboveHint
            }(),

            hintLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            hintLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),

            dictionaryButton.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            dictionaryButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            dictionaryButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            dictionaryButton.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.5),
            dictionaryButton.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    private func configureAppearance() {
        backgroundColor = ExperimentPalette.cardSurface
    }

    private func configureShadow() {
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = traitCollection.userInterfaceStyle == .dark ? 0.45 : 0.12
    }
}

extension VocabFlashcardView: DetailsPresentingFlashcard {}

/// A stack card that can open its word's dictionary entry (button or swipe up).
protocol DetailsPresentingFlashcard: StackableFlashcard {
    func openDetails(fullSheet: Bool, onDismiss: (() -> Void)?)
}

extension VocabFlashcard {
    /// iPad only (regular width): a narrow sheet pinned bottom-right instead of a wide
    /// form sheet. iPhone keeps the standard full-width sheet.
    private static let iPadDetailsSheetStyle = FloatingSheetStyle(corner: .bottomRight, edgeMargin: 16)

    /// Opens this word's dictionary sheet from the view controller hosting `view`.
    /// Calls `onDismiss` right away if nothing could be presented.
    func presentDetails(from view: UIView, fullSheet: Bool, onDismiss: (() -> Void)?) {
        let surface = japanese.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !surface.isEmpty, let presenter = view.nearestFlashcardHostViewController() else {
            onDismiss?()
            return
        }
        let trimmedSentence = sentence?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        WordDictionaryDetailSheetPresenter.present(
            surface: surface,
            sentence: trimmedSentence.isEmpty ? storedContext?.line : trimmedSentence,
            glossFraming: .word,
            storedContext: storedContext,
            sourceTitle: storedContext?.source,
            lineEnglish: storedContext?.lineEnglish,
            fullSheet: fullSheet,
            floating: Self.iPadDetailsSheetStyle,
            onDismiss: onDismiss,
            from: presenter
        )
    }
}

private extension UIView {
    func nearestFlashcardHostViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let current = responder {
            if let viewController = current as? UIViewController {
                return viewController
            }
            responder = current.next
        }
        return nil
    }
}

extension FlashcardStackView {
    func setDeck(_ deck: [VocabFlashcard]) {
        setDeck(count: deck.count) { index in
            let card = VocabFlashcardView()
            card.configure(with: deck[index])
            return card
        }
    }

    func refreshFuriganaDisplay(animated: Bool = true) {
        enumerateVisibleCards { card in
            (card as? VocabFlashcardView)?.refreshJapaneseDisplay(animated: animated)
        }
    }
}
