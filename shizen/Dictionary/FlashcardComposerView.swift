//
//  FlashcardComposerView.swift
//  shizen
//
//  Create-flashcard composer. A small preview of the card, a picker for which
//  form becomes the card (as written · dictionary · transitivity pair), and a Create button.
//  The card flies to the Dynamic Island through `FlashcardIslandFlight`.
//

import UIKit

// MARK: - Options

struct FlashcardFormOption: Equatable {
    enum Kind: Equatable {
        case asWritten
        case dictionary
        case pair
    }

    let kind: Kind
    /// Short picker label: "As written", "Dictionary", "Intransitive".
    let label: String
    let headword: String
    let reading: String?
    let definition: String?
    /// The row to save when this option is picked. Nil in the experiment.
    var item: SavedVocabularyItem? = nil
}

enum FlashcardFormOptions {

    /// Transitive → intransitive. Looked up both ways.
    private static let transitivityPairs: [(transitive: String, intransitive: String)] = [
        ("開ける", "開く"), ("閉める", "閉まる"), ("始める", "始まる"), ("付ける", "付く"),
        ("消す", "消える"), ("出す", "出る"), ("入れる", "入る"), ("決める", "決まる"),
        ("変える", "変わる"), ("落とす", "落ちる"), ("起こす", "起きる"), ("止める", "止まる"),
        ("届ける", "届く"), ("集める", "集まる"), ("壊す", "壊れる"), ("直す", "直る"),
        ("見つける", "見つかる"), ("続ける", "続く"), ("上げる", "上がる"), ("下げる", "下がる"),
    ]

    static func build(surface rawSurface: String, sentence: String?) -> [FlashcardFormOption] {
        let surface = rawSurface.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !surface.isEmpty else { return [] }

        let lookup = JMDictStore.shared.lookup(forSurface: surface, inSentence: sentence)
        let senseRows = lookup.preferredKanaSequence == nil ? lookup.rankedEntries : lookup.primaryEntryRows
        let definition = VocabSenseList.flashcardLine(from: senseRows)
        let primary = lookup.primaryEntry

        var options: [FlashcardFormOption] = []

        if let dictionaryForm = lookup.dictionaryForm {
            options.append(FlashcardFormOption(
                kind: .asWritten,
                label: "As written",
                headword: surface,
                reading: nil,
                definition: definition
            ))
            options.append(FlashcardFormOption(
                kind: .dictionary,
                label: "Dictionary",
                headword: dictionaryForm,
                reading: lookup.dictionaryFormReading,
                definition: definition
            ))
        } else {
            let reading = primary.flatMap { $0.expression == surface ? $0.displayReading : nil }
            options.append(FlashcardFormOption(
                kind: .dictionary,
                label: "Dictionary",
                headword: surface,
                reading: reading == surface ? nil : reading,
                definition: definition
            ))
        }

        let lemma = lookup.dictionaryForm ?? lookup.resolvedLemma ?? surface
        if let pair = pairOption(for: lemma) {
            options.append(pair)
        }

        var seen = Set<String>()
        return options.filter { seen.insert($0.headword).inserted }
    }

    /// Options for the dictionary sheet's save draft: the draft itself (dictionary form),
    /// the tapped form when it differs, and the transitivity partner. Phrases get one option.
    static func build(draft: SavedVocabularyItem, tappedSurface rawTapped: String) -> [FlashcardFormOption] {
        let definition = draft.primarySenseText
        let dictionary = FlashcardFormOption(
            kind: .dictionary,
            label: draft.isPhrase ? "Phrase" : "Dictionary",
            headword: draft.surface,
            reading: draft.reading,
            definition: definition,
            item: draft
        )
        guard !draft.isPhrase else { return [dictionary] }

        var options: [FlashcardFormOption] = []
        let tapped = rawTapped.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tapped.isEmpty, tapped != draft.surface {
            let lookup = JMDictStore.shared.lookup(forSurface: tapped, inSentence: draft.sentence)
            let reading = JMDictStore.shared.kanaReadingForDisplay(
                surface: tapped,
                matching: lookup.primaryEntry,
                inSentence: draft.sentence
            )
            var item = draft
            item.surface = tapped
            item.dictionaryForm = draft.surface
            item.reading = reading.isEmpty ? nil : reading
            options.append(FlashcardFormOption(
                kind: .asWritten,
                label: "As written",
                headword: tapped,
                reading: item.reading,
                definition: definition,
                item: item
            ))
        }
        options.append(dictionary)

        if var pair = pairOption(for: draft.dictionaryForm ?? draft.surface) {
            var item = draft
            item.surface = pair.headword
            item.dictionaryForm = nil
            item.reading = pair.reading
            item.gloss = pair.definition
            item.senses = pair.definition.map { [VocabSense(text: $0)] } ?? []
            item.primarySenseIndex = nil
            // The sentence uses the other verb, so its context does not carry over.
            item.sentence = nil
            item.lineEnglish = nil
            item.contextGloss = nil
            pair.item = item
            options.append(pair)
        }

        var seen = Set<String>()
        return options.filter { seen.insert($0.headword).inserted }
    }

    private static func pairOption(for lemma: String) -> FlashcardFormOption? {
        let match: (headword: String, label: String)?
        if let row = transitivityPairs.first(where: { $0.transitive == lemma }) {
            match = (row.intransitive, "Intransitive")
        } else if let row = transitivityPairs.first(where: { $0.intransitive == lemma }) {
            match = (row.transitive, "Transitive")
        } else {
            match = nil
        }
        guard let match else { return nil }

        let lookup = JMDictStore.shared.lookup(forSurface: match.headword)
        let entry = lookup.primaryEntry
        return FlashcardFormOption(
            kind: .pair,
            label: match.label,
            headword: match.headword,
            reading: entry?.displayReading,
            definition: VocabSenseList.flashcardLine(from: lookup.primaryEntryRows)
        )
    }
}

// MARK: - Card preview

final class FlashcardPreviewCardView: UIView {

    static let cornerRadius: CGFloat = 22

    private let readingLabel = UILabel()
    private let headwordLabel = UILabel()
    private let divider = UIView()
    private let definitionLabel = UILabel()
    private let contextLabel = UILabel()
    private let badgeLabel = PaddedLabel()
    private let stack = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemGroupedBackground
        layer.cornerRadius = Self.cornerRadius
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.12
        layer.shadowRadius = 16
        layer.shadowOffset = CGSize(width: 0, height: 6)
        // Slight outline, so the card reads as an object even on a same-colour background.
        layer.borderWidth = 1
        applyBorderColor()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (card: FlashcardPreviewCardView, _) in
            card.applyBorderColor()
        }

        readingLabel.font = .systemFont(ofSize: 13, weight: .medium)
        readingLabel.textColor = .secondaryLabel
        readingLabel.textAlignment = .center

        headwordLabel.font = .systemFont(ofSize: 34, weight: .semibold)
        headwordLabel.textAlignment = .center
        headwordLabel.adjustsFontSizeToFitWidth = true
        headwordLabel.minimumScaleFactor = 0.5

        divider.backgroundColor = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        divider.widthAnchor.constraint(equalToConstant: 48).isActive = true

        definitionLabel.font = .systemFont(ofSize: 15, weight: .regular)
        definitionLabel.textColor = .label
        definitionLabel.textAlignment = .center
        definitionLabel.numberOfLines = 2

        contextLabel.font = .systemFont(ofSize: 13)
        contextLabel.textColor = .tertiaryLabel
        contextLabel.textAlignment = .center
        contextLabel.numberOfLines = 1

        badgeLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        badgeLabel.textColor = .systemBlue
        badgeLabel.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.12)
        badgeLabel.layer.cornerRadius = 8
        badgeLabel.clipsToBounds = true
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badgeLabel)

        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        [readingLabel, headwordLabel, divider, definitionLabel, contextLabel].forEach(stack.addArrangedSubview)
        stack.setCustomSpacing(2, after: readingLabel)
        stack.setCustomSpacing(10, after: headwordLabel)
        stack.setCustomSpacing(10, after: divider)
        addSubview(stack)

        NSLayoutConstraint.activate([
            badgeLabel.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            badgeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 24),
            heightAnchor.constraint(equalToConstant: 196),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(option: FlashcardFormOption, sentence: String?, tappedSurface: String) {
        readingLabel.text = option.reading ?? " "
        headwordLabel.text = option.headword
        definitionLabel.text = option.definition ?? "No dictionary meaning"
        definitionLabel.textColor = option.definition == nil ? .tertiaryLabel : .label
        badgeLabel.text = option.label

        if let sentence, !sentence.isEmpty, option.kind != .pair {
            contextLabel.attributedText = Self.highlight(tappedSurface, in: sentence)
            contextLabel.isHidden = false
        } else {
            contextLabel.isHidden = true
        }
    }

    private func applyBorderColor() {
        layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: Self.cornerRadius).cgPath
    }

    private static func highlight(_ surface: String, in sentence: String) -> NSAttributedString {
        let text = NSMutableAttributedString(string: sentence, attributes: [
            .foregroundColor: UIColor.tertiaryLabel,
            .font: UIFont.systemFont(ofSize: 13),
        ])
        let range = (sentence as NSString).range(of: surface)
        if range.location != NSNotFound {
            text.addAttributes([
                .foregroundColor: UIColor.secondaryLabel,
                .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
            ], range: range)
        }
        return text
    }
}

private final class PaddedLabel: UILabel {
    var insets = UIEdgeInsets(top: 3, left: 7, bottom: 3, right: 7)

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: insets))
    }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + insets.left + insets.right, height: size.height + insets.top + insets.bottom)
    }
}

// MARK: - Composer

final class FlashcardComposerView: UIView {

    enum OptionSwapStyle: Int, CaseIterable {
        case crossfade
        case flip
        case slide

        var title: String {
            switch self {
            case .crossfade: return "Fade"
            case .flip: return "Flip"
            case .slide: return "Slide"
            }
        }
    }

    var swapStyle: OptionSwapStyle = .crossfade
    /// Called with the picked folder (nil when no folders were given) and the card view,
    /// so the caller can launch the flight from its frame.
    var onCreate: ((FlashcardFormOption, String?, FlashcardPreviewCardView) -> Void)?

    let cardView = FlashcardPreviewCardView()
    private let pickerLabel = UILabel()
    private let optionStack = UIStackView()
    private let createButton = PrimaryButton()
    private let folderButton = UIButton(type: .system)
    private let actionRow = UIStackView()
    private var optionButtons: [UIButton] = []
    private var folders: [(id: String, name: String)] = []
    private var selectedFolderID: String?

    private var options: [FlashcardFormOption] = []
    private var selectedIndex = 0
    private var sentence: String?
    private var tappedSurface = ""

    override init(frame: CGRect) {
        super.init(frame: frame)

        pickerLabel.text = "SAVE AS"
        pickerLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        pickerLabel.textColor = .secondaryLabel

        optionStack.axis = .horizontal
        optionStack.spacing = 8
        optionStack.distribution = .fillEqually

        createButton.primaryStyle = .blue
        createButton.setTitle("Create flashcard", for: .normal)
        createButton.heightAnchor.constraint(equalToConstant: PrimaryButton.preferredHeight).isActive = true
        createButton.addAction(UIAction { [weak self] _ in self?.handleCreate() }, for: .touchUpInside)

        // Folder picker beside Create, in the primary button's secondary style.
        let secondary = PrimaryButton.appearance(for: .secondary)
        var folderConfig = UIButton.Configuration.filled()
        folderConfig.cornerStyle = .fixed
        folderConfig.background.cornerRadius = secondary.cornerRadius
        folderConfig.background.backgroundColor = secondary.backgroundColor
        folderConfig.baseForegroundColor = secondary.titleColor
        folderConfig.image = UIImage(
            systemName: "chevron.up.chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        )
        folderConfig.imagePlacement = .trailing
        folderConfig.imagePadding = 6
        folderConfig.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 14)
        folderConfig.titleLineBreakMode = .byTruncatingTail
        folderConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var attrs = attrs
            attrs.font = .systemFont(ofSize: 17, weight: .semibold)
            return attrs
        }
        folderButton.configuration = folderConfig
        folderButton.showsMenuAsPrimaryAction = true
        folderButton.isHidden = true
        folderButton.setContentHuggingPriority(.required, for: .horizontal)
        folderButton.heightAnchor.constraint(equalToConstant: PrimaryButton.preferredHeight).isActive = true

        actionRow.axis = .horizontal
        actionRow.spacing = 10
        actionRow.addArrangedSubview(folderButton)
        actionRow.addArrangedSubview(createButton)
        // Long folder names truncate instead of squeezing Create.
        folderButton.widthAnchor.constraint(lessThanOrEqualTo: actionRow.widthAnchor, multiplier: 0.42).isActive = true

        let stack = UIStackView(arrangedSubviews: [cardView, pickerLabel, optionStack, actionRow])
        stack.axis = .vertical
        stack.spacing = 12
        stack.setCustomSpacing(20, after: cardView)
        stack.setCustomSpacing(6, after: pickerLabel)
        stack.setCustomSpacing(20, after: optionStack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(surface: String, sentence: String?) {
        configure(options: FlashcardFormOptions.build(surface: surface, sentence: sentence), sentence: sentence, tappedSurface: surface)
    }

    func configure(options: [FlashcardFormOption], sentence: String?, tappedSurface surface: String) {
        self.sentence = sentence
        tappedSurface = surface
        self.options = options
        // A flight may have left the card hidden.
        cardView.alpha = 1
        cardView.transform = .identity
        // Default to the dictionary form: that is what the save stored before the picker.
        selectedIndex = options.firstIndex(where: { $0.kind == .dictionary }) ?? 0
        rebuildOptionButtons()
        if options.indices.contains(selectedIndex) {
            cardView.configure(option: options[selectedIndex], sentence: sentence, tappedSurface: surface)
        }
        setCreated(false, animated: false)
    }

    /// Shows a folder picker beside Create. Empty hides it.
    func setFolders(_ folders: [(id: String, name: String)], selectedID: String?) {
        self.folders = folders
        selectedFolderID = folders.contains(where: { $0.id == selectedID }) ? selectedID : folders.first?.id
        folderButton.isHidden = folders.count < 2
        refreshFolderButton()
    }

    private func refreshFolderButton() {
        let selectedName = folders.first(where: { $0.id == selectedFolderID })?.name
        folderButton.configuration?.title = selectedName
        folderButton.menu = UIMenu(children: folders.map { folder in
            UIAction(title: folder.name, state: folder.id == selectedFolderID ? .on : .off) { [weak self] _ in
                self?.selectedFolderID = folder.id
                self?.refreshFolderButton()
            }
        })
    }

    /// Resets the button after a save, or shows "Created" in the primary button's disabled look.
    func setCreated(_ created: Bool, animated: Bool) {
        let apply = {
            self.createButton.setTitle(created ? "Created" : "Create flashcard", for: .normal)
            self.createButton.isEnabled = !created
            self.createButton.isUserInteractionEnabled = true
        }
        if animated {
            UIView.transition(with: createButton, duration: 0.2, options: .transitionCrossDissolve, animations: apply)
        } else {
            apply()
        }
    }

    private func rebuildOptionButtons() {
        optionButtons.forEach { $0.removeFromSuperview() }
        optionButtons = options.enumerated().map { index, option in
            let button = UIButton(type: .system)
            button.addAction(UIAction { [weak self] _ in self?.select(index) }, for: .touchUpInside)
            optionStack.addArrangedSubview(button)
            return button
        }
        // One option: nothing to pick.
        pickerLabel.isHidden = options.count < 2
        optionStack.isHidden = options.count < 2
        refreshOptionButtons()
    }

    private func refreshOptionButtons() {
        for (index, button) in optionButtons.enumerated() {
            let option = options[index]
            let isSelected = index == selectedIndex
            var config: UIButton.Configuration = isSelected ? .tinted() : .gray()
            config.cornerStyle = .large
            config.titleAlignment = .center
            config.title = option.headword
            config.subtitle = option.label
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
                var attrs = attrs
                attrs.font = .systemFont(ofSize: 17, weight: .semibold)
                return attrs
            }
            config.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
                var attrs = attrs
                attrs.font = .systemFont(ofSize: 11, weight: .medium)
                return attrs
            }
            config.baseForegroundColor = isSelected ? .systemBlue : .label
            config.background.strokeColor = isSelected ? .systemBlue : .clear
            config.background.strokeWidth = isSelected ? 1.5 : 0
            config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 6, bottom: 10, trailing: 6)
            button.configuration = config
        }
    }

    private func select(_ index: Int) {
        guard index != selectedIndex, options.indices.contains(index) else { return }
        let forward = index > selectedIndex
        selectedIndex = index
        UISelectionFeedbackGenerator().selectionChanged()
        refreshOptionButtons()
        setCreated(false, animated: true)

        let option = options[index]
        let update = { self.cardView.configure(option: option, sentence: self.sentence, tappedSurface: self.tappedSurface) }

        switch swapStyle {
        case .crossfade:
            UIView.transition(with: cardView, duration: 0.22, options: .transitionCrossDissolve, animations: update)
            cardView.transform = CGAffineTransform(scaleX: 0.97, y: 0.97)
            UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.6, initialSpringVelocity: 0.5) {
                self.cardView.transform = .identity
            }
        case .flip:
            UIView.transition(
                with: cardView,
                duration: 0.35,
                options: forward ? .transitionFlipFromRight : .transitionFlipFromLeft,
                animations: update
            )
        case .slide:
            let offset: CGFloat = forward ? -24 : 24
            UIView.animate(withDuration: 0.12, animations: {
                self.cardView.alpha = 0
                self.cardView.transform = CGAffineTransform(translationX: offset, y: 0)
            }, completion: { _ in
                update()
                self.cardView.transform = CGAffineTransform(translationX: -offset, y: 0)
                UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0.4) {
                    self.cardView.alpha = 1
                    self.cardView.transform = .identity
                }
            })
        }
    }

    private func handleCreate() {
        guard options.indices.contains(selectedIndex) else { return }
        // No visual change here: the caller marks the card created once the flight starts.
        // Only block a second tap meanwhile.
        createButton.isUserInteractionEnabled = false
        onCreate?(options[selectedIndex], folders.isEmpty ? nil : selectedFolderID, cardView)
    }
}
