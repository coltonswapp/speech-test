//
//  RecallFlashcardView.swift
//  shizen
//
//  Reverse flashcard for practice "Recall" mode: the meaning (plus the saved
//  sentence with the word blanked) is the prompt, and the learner says the
//  Japanese before tapping to check. Self-graded with the same swipes.
//

import InteractionKit
import UIKit

final class RecallFlashcardView: UIView, DetailsPresentingFlashcard {

    private(set) var isRevealed = false
    private var card: VocabFlashcard?
    private var blankedSentence: NSAttributedString?
    private var filledSentence: NSAttributedString?

    private let promptLabel = UILabel()
    private let sentenceLabel = UILabel()
    private let lengthHintLabel = UILabel()
    /// Ruby label, as on the recognise cards; furigana replaces a separate reading line.
    private let japaneseLabel = JapaneseFuriganaBuilder.makeTranscriptLabel(font: .systemFont(ofSize: 52, weight: .semibold))
    private let answerStack = UIStackView()
    private let hintLabel = UILabel()

    private static let blank = "＿＿＿"
    private static let sentenceFont = UIFont.systemFont(ofSize: 19, weight: .regular)

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with card: VocabFlashcard) {
        self.card = card
        let sentence = Self.contextSentence(for: card)
        let english = card.english.trimmingCharacters(in: .whitespacesAndNewlines)
        // Saved words without a gloss fall back to their sentence as `english`; blank it too.
        promptLabel.text = english == sentence ? Self.blanking(card.japanese, in: english) : english

        if let sentence, sentence.contains(card.japanese) {
            blankedSentence = Self.sentence(sentence, replacing: card.japanese, with: Self.blank, color: .tertiaryLabel)
            filledSentence = Self.sentence(sentence, replacing: card.japanese, with: card.japanese, color: tintColor)
        } else {
            // A sentence without the exact surface (e.g. a different inflection) would give it away.
            blankedSentence = nil
            filledSentence = nil
        }
        sentenceLabel.attributedText = blankedSentence
        sentenceLabel.isHidden = blankedSentence == nil

        let kana = card.reading.isEmpty ? card.japanese : card.reading
        lengthHintLabel.text = kana.count == 1 ? "1 kana" : "\(kana.count) kana"

        // Ruby always shows on the answer, whatever the recognise-card furigana toggle says.
        let font = UIFont.systemFont(ofSize: Self.answerFontSize(for: card), weight: .semibold)
        japaneseLabel.numberOfLines = card.isPhrase ? 2 : 1
        japaneseLabel.textInsets = JapaneseFuriganaBuilder.flashcardTextInsets(for: font, showFurigana: true)
        JapaneseFuriganaBuilder.applyFlashcardContent(
            to: japaneseLabel,
            text: card.japanese,
            tokens: card.isPhrase ? card.tokens : nil,
            font: font,
            textColor: .label,
            showFurigana: true
        )

        isRevealed = true
        setRevealed(false, animated: false)
    }

    func setRevealed(_ revealed: Bool, animated: Bool) {
        guard revealed != isRevealed else { return }
        isRevealed = revealed
        hintLabel.text = revealed ? "Tap to hide" : "Say it, then tap to check"
        let apply = {
            self.answerStack.alpha = revealed ? 1 : 0
            self.answerStack.transform = revealed ? .identity : CGAffineTransform(translationX: 0, y: 14)
            self.lengthHintLabel.alpha = revealed ? 0 : 1
            self.hintLabel.alpha = revealed ? 0.55 : 1
        }
        let swapSentence = {
            self.sentenceLabel.attributedText = revealed ? self.filledSentence : self.blankedSentence
        }
        guard animated else {
            apply()
            swapSentence()
            return
        }
        UIView.animate(
            withDuration: 0.3,
            delay: 0,
            usingSpringWithDamping: 0.88,
            initialSpringVelocity: 0.6,
            options: [.curveEaseOut, .allowUserInteraction],
            animations: apply
        )
        UIView.transition(
            with: sentenceLabel,
            duration: 0.25,
            options: [.transitionCrossDissolve, .allowUserInteraction],
            animations: swapSentence
        )
    }

    /// Opening details shows the answer, so the card flips to revealed first.
    func openDetails(fullSheet: Bool = true, onDismiss: (() -> Void)? = nil) {
        guard let card else {
            onDismiss?()
            return
        }
        setRevealed(true, animated: true)
        card.presentDetails(from: self, fullSheet: fullSheet, onDismiss: onDismiss)
    }

    // MARK: - Text

    /// Smaller for longer words so the ruby line still fits the card width.
    private static func answerFontSize(for card: VocabFlashcard) -> CGFloat {
        if card.isPhrase { return 34 }
        switch card.japanese.count {
        case ...2: return 56
        case 3: return 50
        case 4: return 44
        case 5: return 40
        default: return 34
        }
    }

    private static func contextSentence(for card: VocabFlashcard) -> String? {
        let raw = card.sentence ?? card.storedContext?.line ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func blanking(_ word: String, in text: String) -> String {
        guard !word.isEmpty else { return text }
        return text.replacingOccurrences(of: word, with: blank)
    }

    private static func sentence(
        _ sentence: String,
        replacing word: String,
        with replacement: String,
        color: UIColor
    ) -> NSAttributedString {
        let result = NSMutableAttributedString(
            string: sentence,
            attributes: [.font: sentenceFont, .foregroundColor: UIColor.secondaryLabel]
        )
        var searchStart = sentence.startIndex
        var ranges: [Range<String.Index>] = []
        while let range = sentence.range(of: word, range: searchStart..<sentence.endIndex) {
            ranges.append(range)
            searchStart = range.upperBound
        }
        // Replace back to front so earlier ranges stay valid.
        for range in ranges.reversed() {
            let replacementText = NSAttributedString(
                string: replacement,
                attributes: [
                    .font: UIFont.systemFont(ofSize: sentenceFont.pointSize, weight: .semibold),
                    .foregroundColor: color,
                ]
            )
            result.replaceCharacters(in: NSRange(range, in: sentence), with: replacementText)
        }
        return result
    }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        layer.shadowOpacity = traitCollection.userInterfaceStyle == .dark ? 0.45 : 0.12
    }

    private func configure() {
        backgroundColor = ExperimentPalette.cardSurface
        layer.cornerRadius = 18
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = traitCollection.userInterfaceStyle == .dark ? 0.45 : 0.12
        layer.shadowRadius = 12
        layer.shadowOffset = CGSize(width: 0, height: 4)

        promptLabel.font = .systemFont(ofSize: 28, weight: .semibold)
        promptLabel.textColor = .label
        promptLabel.textAlignment = .center
        promptLabel.numberOfLines = 3
        promptLabel.adjustsFontSizeToFitWidth = true
        promptLabel.minimumScaleFactor = 0.6

        sentenceLabel.textAlignment = .center
        sentenceLabel.numberOfLines = 3
        sentenceLabel.adjustsFontSizeToFitWidth = true
        sentenceLabel.minimumScaleFactor = 0.7

        lengthHintLabel.font = .preferredFont(forTextStyle: .footnote)
        lengthHintLabel.textColor = .tertiaryLabel
        lengthHintLabel.textAlignment = .center

        japaneseLabel.textAlignment = .center
        japaneseLabel.adjustsFontSizeToFitWidth = true
        japaneseLabel.minimumScaleFactor = 0.5
        japaneseLabel.lineBreakMode = .byWordWrapping

        answerStack.axis = .vertical
        answerStack.alignment = .fill
        answerStack.addArrangedSubview(japaneseLabel)

        let content = UIStackView(arrangedSubviews: [promptLabel, sentenceLabel, lengthHintLabel, answerStack])
        content.axis = .vertical
        content.alignment = .fill
        content.spacing = 14
        content.setCustomSpacing(20, after: lengthHintLabel)
        content.translatesAutoresizingMaskIntoConstraints = false

        hintLabel.font = .preferredFont(forTextStyle: .footnote)
        hintLabel.textColor = .tertiaryLabel
        hintLabel.textAlignment = .center
        hintLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(content)
        addSubview(hintLabel)

        NSLayoutConstraint.activate([
            content.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -8),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            content.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 24),
            content.bottomAnchor.constraint(lessThanOrEqualTo: hintLabel.topAnchor, constant: -12),

            hintLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            hintLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
        ])
    }
}
