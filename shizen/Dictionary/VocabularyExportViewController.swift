import UIKit

/// Preview and deliver the same folder snapshot, even if the live list changes.
final class VocabularyExportViewController: UIViewController {
    private let owner = AuthService.shared.userId
    private let cards: VocabularyExport
    private let folder: String

    private enum Destination: String, CaseIterable {
        case anki = "Anki", quizlet = "Quizlet", bunpro = "Bunpro", renshuu = "Renshuu"

        var usesWords: Bool { self == .bunpro || self == .renshuu }

        var symbol: String {
            switch self {
            case .anki: return "square.and.arrow.down"
            case .quizlet: return "rectangle.on.rectangle"
            case .bunpro: return "list.bullet"
            case .renshuu: return "text.book.closed"
            }
        }

        var caption: String {
            switch self {
            case .anki: return "TSV file"
            case .quizlet: return "Paste or file"
            case .bunpro, .renshuu: return "Word list"
            }
        }

        var steps: [String] {
            switch self {
            case .anki: return [
                "Save the file to Files and open it in AnkiMobile, or import it in Anki on desktop.",
                "Choose your deck and the Basic note type.",
                "Use Tab as the separator, allow plain text, and map Front then Back."
            ]
            case .quizlet: return [
                "On the Quizlet website, create a flashcard set and choose Import.",
                "Paste your cards, or copy the contents of the shared file.",
                "Choose Tab between term and definition, and New line between cards.",
                "Check the languages and visibility, then save."
            ]
            case .bunpro: return [
                "Edit a Bunpro deck and choose Import new Units → Japanese Text.",
                "Paste the words, then select Import List.",
                "Review the matches before saving."
            ]
            case .renshuu: return [
                "In a Renshuu vocabulary list, choose Add terms individually.",
                "Paste the words and review the matches.",
                "If some are missing, select and copy smaller groups from the preview."
            ]
            }
        }

        var tip: String? {
            switch self {
            case .anki:
                return "Anki can update notes with matching fronts. Ignore matches to protect your edits, or import as new to keep both. Importing as new again creates duplicates."
            case .quizlet:
                return nil
            case .bunpro, .renshuu:
                return "Only Japanese words are copied, using dictionary forms when available. \(rawValue) supplies the meanings."
            }
        }
    }

    private var selected: Destination = .anki
    private var tiles: [Destination: DestinationTile] = [:]
    private let countLabel = UILabel()
    private let cardDetails = UIStackView()
    private let wordDetails = UIStackView()
    private let guideSection = UIStackView()
    private let stepsStack = UIStackView()
    private let tipRow = NoteRow(symbol: "lightbulb")
    private let share = PrimaryButton()
    private let copyButton = PrimaryButton()
    private var copyResetWork: DispatchWorkItem?
    private let scroll = UIScrollView()
    private let footer = UIView()

    init(folder: String, items: [SavedVocabularyItem]) {
        self.folder = folder
        cards = VocabularyExport(items.map {
            .init(surface: $0.surface, reading: $0.reading, primarySenseText: $0.primarySenseText,
                  gloss: $0.gloss, contextGloss: $0.contextGloss,
                  dictionaryForm: $0.dictionaryForm, isPhrase: $0.isPhrase)
        })
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Export Flashcards"
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        NotificationCenter.default.addObserver(self, selector: #selector(checkOwner),
                                               name: AuthService.userDidChangeNotification, object: nil)
        view.backgroundColor = ExperimentPalette.pageBackground

        // Full-bleed scroll view: content slides under the nav bar and the button
        // footer, and the system draws its soft scroll edges at both ends.
        scroll.alwaysBounceVertical = true
        scroll.topEdgeEffect.style = .soft
        scroll.bottomEdgeEffect.style = .soft
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        makeFooter()

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 28
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24)
        ])

        stack.addArrangedSubview(makeHeader())
        stack.addArrangedSubview(section("Export to", content: makeDestinationGrid()))
        for details in [cardDetails, wordDetails] {
            details.axis = .vertical
            details.spacing = 12
            stack.addArrangedSubview(details)
        }
        configureCardDetails()
        configureWordDetails()

        stepsStack.axis = .vertical
        stepsStack.spacing = 14
        let guideCard = UIStackView(arrangedSubviews: [stepsStack, tipRow])
        guideCard.axis = .vertical
        guideCard.spacing = 16
        styleCard(guideCard, margins: .init(top: 18, leading: 16, bottom: 18, trailing: 16))
        guideSection.axis = .vertical
        guideSection.spacing = 8
        guideSection.addArrangedSubview(sectionTitle("How to import"))
        guideSection.addArrangedSubview(guideCard)
        stack.addArrangedSubview(guideSection)

        updateDestination(animated: false)
    }

    // MARK: - Layout pieces

    private func makeHeader() -> UIView {
        let name = label(folder, .title1, weight: .bold)
        countLabel.font = .preferredFont(forTextStyle: .subheadline)
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.textColor = .secondaryLabel
        countLabel.numberOfLines = 0
        let header = UIStackView(arrangedSubviews: [name, countLabel])
        header.axis = .vertical
        header.spacing = 4
        return header
    }

    private func makeDestinationGrid() -> UIView {
        let all = Destination.allCases
        let rows = stride(from: 0, to: all.count, by: 2).map { start -> UIStackView in
            let row = UIStackView(arrangedSubviews: all[start..<min(start + 2, all.count)].map { destination in
                let tile = DestinationTile(title: destination.rawValue, caption: destination.caption, symbol: destination.symbol)
                tile.addAction(UIAction { [weak self] _ in self?.select(destination) }, for: .touchUpInside)
                tiles[destination] = tile
                return tile
            })
            row.axis = .horizontal
            row.spacing = 10
            row.distribution = .fillEqually
            return row
        }
        let grid = UIStackView(arrangedSubviews: rows)
        grid.axis = .vertical
        grid.spacing = 10
        return grid
    }

    private func makeFooter() {
        footer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(footer)
        let edge = UIScrollEdgeElementContainerInteraction()
        edge.edge = .bottom
        edge.scrollView = scroll
        footer.addInteraction(edge)

        copyButton.addAction(UIAction { [weak self] _ in self?.copySelection() }, for: .touchUpInside)
        share.addAction(UIAction { [weak self] _ in self?.shareFile() }, for: .touchUpInside)
        let buttons = UIStackView(arrangedSubviews: [copyButton, share])
        buttons.axis = .vertical
        buttons.spacing = 10
        buttons.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(buttons)
        for button in [copyButton, share] {
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: PrimaryButton.preferredHeight).isActive = true
        }

        NSLayoutConstraint.activate([
            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            buttons.topAnchor.constraint(equalTo: footer.topAnchor, constant: 14),
            buttons.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 20),
            buttons.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -20),
            buttons.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12)
        ])
    }

    /// The footer floats over the scroll view: inset the content by the footer's height
    /// above the safe area (the automatic adjustment already covers the safe area itself).
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let reserved = max(0, footer.frame.height - view.safeAreaInsets.bottom)
        if scroll.contentInset.bottom != reserved {
            scroll.contentInset.bottom = reserved
            scroll.verticalScrollIndicatorInsets.bottom = reserved
        }
    }

    private func configureCardDetails() {
        var notes: [String] = []
        if cards.missingFrontCount > 0 { notes.append("Skipped \(cards.missingFrontCount) without Japanese text.") }
        if cards.missingMeaningCount > 0 { notes.append("Skipped \(cards.missingMeaningCount) without a meaning.") }
        if cards.duplicateFrontCount > 0 { notes.append("Some cards share the same front. Each one is included.") }

        cardDetails.addArrangedSubview(sectionTitle("Preview"))
        cardDetails.setCustomSpacing(8, after: cardDetails.arrangedSubviews[0])
        guard let row = cards.rows.first else {
            cardDetails.addArrangedSubview(emptyCard("No cards to export yet. Saved words need Japanese text and a meaning."))
            notes.forEach { cardDetails.addArrangedSubview(NoteRow(symbol: "info.circle", text: $0)) }
            return
        }

        let front = label(row.front, .largeTitle, weight: .semibold)
        front.textAlignment = .center
        let divider = UIView()
        divider.backgroundColor = ExperimentPalette.cardBorder
        divider.heightAnchor.constraint(equalToConstant: 1).isActive = true
        let back = label(row.back, .body)
        back.textAlignment = .center
        let flashcard = UIStackView(arrangedSubviews: [
            label("FRONT", .caption2, weight: .semibold, color: .tertiaryLabel), front,
            divider,
            label("BACK", .caption2, weight: .semibold, color: .tertiaryLabel), back
        ])
        flashcard.axis = .vertical
        flashcard.spacing = 6
        flashcard.setCustomSpacing(18, after: front)
        flashcard.setCustomSpacing(14, after: divider)
        styleCard(flashcard, margins: .init(top: 16, leading: 18, bottom: 22, trailing: 18))
        flashcard.accessibilityElements = [front, back]
        cardDetails.addArrangedSubview(flashcard)

        if cards.rows.count > 1 {
            let more = label("First of \(cards.rows.count) cards", .footnote, color: .secondaryLabel)
            more.textAlignment = .center
            cardDetails.setCustomSpacing(8, after: flashcard)
            cardDetails.addArrangedSubview(more)
        }
        notes.forEach { cardDetails.addArrangedSubview(NoteRow(symbol: "info.circle", text: $0)) }
    }

    private func configureWordDetails() {
        let words = cards.words
        let count = words.terms.count
        var notes: [String] = []
        if words.phraseCount > 0 { notes.append("Skipped \(words.phraseCount) phrase\(words.phraseCount == 1 ? "" : "s").") }
        if words.duplicateCount > 0 { notes.append("Removed \(words.duplicateCount) duplicate\(words.duplicateCount == 1 ? "" : "s").") }
        if words.missingCount > 0 { notes.append("Skipped \(words.missingCount) without Japanese text.") }
        if words.headingCount > 0 { notes.append("Skipped \(words.headingCount) starting with #.") }

        wordDetails.addArrangedSubview(sectionTitle("Preview"))
        wordDetails.setCustomSpacing(8, after: wordDetails.arrangedSubviews[0])
        guard count > 0 else {
            wordDetails.addArrangedSubview(emptyCard("Save individual words to use this option. For phrases, try Anki or Quizlet."))
            notes.forEach { wordDetails.addArrangedSubview(NoteRow(symbol: "info.circle", text: $0)) }
            return
        }

        let preview = UITextView()
        preview.isEditable = false
        preview.isSelectable = true
        preview.isScrollEnabled = count > 6
        preview.font = .preferredFont(forTextStyle: .title3)
        preview.adjustsFontForContentSizeCategory = true
        preview.backgroundColor = ExperimentPalette.cardSurface
        preview.layer.cornerRadius = 20
        preview.layer.cornerCurve = .continuous
        preview.layer.borderWidth = 1
        preview.layer.borderColor = ExperimentPalette.cardBorder.resolvedColor(with: traitCollection).cgColor
        preview.textContainerInset = .init(top: 14, left: 14, bottom: 14, right: 14)
        preview.text = words.text
        preview.accessibilityLabel = "Japanese words"
        if count > 6 {
            preview.heightAnchor.constraint(equalToConstant: 28 + 6.5 * 30).isActive = true
        }
        wordDetails.addArrangedSubview(preview)
        notes.forEach { wordDetails.addArrangedSubview(NoteRow(symbol: "info.circle", text: $0)) }
    }

    // MARK: - Helpers

    private func section(_ title: String, content: UIView) -> UIView {
        let stack = UIStackView(arrangedSubviews: [sectionTitle(title), content])
        stack.axis = .vertical
        stack.spacing = 8
        return stack
    }

    private func sectionTitle(_ text: String) -> UILabel {
        let title = label(text.uppercased(), .footnote, weight: .semibold, color: .secondaryLabel)
        title.accessibilityTraits = .header
        title.accessibilityLabel = text
        return title
    }

    private func emptyCard(_ text: String) -> UIView {
        let message = label(text, .body, color: .secondaryLabel)
        message.textAlignment = .center
        let card = UIStackView(arrangedSubviews: [message])
        styleCard(card, margins: .init(top: 24, leading: 20, bottom: 24, trailing: 20))
        return card
    }

    private func styleCard(_ stack: UIStackView, margins: NSDirectionalEdgeInsets) {
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = margins
        stack.backgroundColor = ExperimentPalette.cardSurface
        stack.layer.cornerRadius = 20
        stack.layer.cornerCurve = .continuous
        stack.layer.borderWidth = 1
        stack.layer.borderColor = ExperimentPalette.cardBorder.resolvedColor(with: traitCollection).cgColor
    }

    private func label(_ text: String, _ style: UIFont.TextStyle, weight: UIFont.Weight? = nil,
                       color: UIColor = .label) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = Self.font(style, weight: weight)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textColor = color
        return label
    }

    fileprivate static func font(_ style: UIFont.TextStyle, weight: UIFont.Weight? = nil) -> UIFont {
        guard let weight else { return .preferredFont(forTextStyle: style) }
        let base = UIFontDescriptor.preferredFontDescriptor(withTextStyle: style)
        let descriptor = base.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
        return UIFontMetrics(forTextStyle: style).scaledFont(for: UIFont(descriptor: descriptor, size: base.pointSize))
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        // CGColor borders don't follow dynamic colors on their own.
        func refresh(_ view: UIView) {
            if view.layer.borderWidth > 0, !(view is DestinationTile) {
                view.layer.borderColor = ExperimentPalette.cardBorder.resolvedColor(with: traitCollection).cgColor
            }
            view.subviews.forEach(refresh)
        }
        refresh(view)
        tiles.values.forEach { $0.refreshColors() }
    }

    // MARK: - State

    @objc private func checkOwner() {
        if owner != AuthService.shared.userId {
            navigationController?.presentingViewController?.dismiss(animated: true)
        }
    }

    private func select(_ destination: Destination) {
        guard destination != selected else { return }
        selected = destination
        UISelectionFeedbackGenerator().selectionChanged()
        updateDestination(animated: true)
    }

    private func updateDestination(animated: Bool) {
        copyResetWork?.cancel()
        for (destination, tile) in tiles { tile.isSelected = destination == selected }

        let isAnki = selected == .anki
        let words = selected.usesWords
        let count = words ? cards.words.terms.count : cards.rows.count
        let hasContent = count > 0

        if words {
            countLabel.text = count == 1 ? "1 unique word ready" : "\(count) unique words ready"
        } else {
            let total = cards.rows.count + cards.missingFrontCount + cards.missingMeaningCount
            countLabel.text = count == total
                ? (count == 1 ? "1 card ready" : "\(count) cards ready")
                : "\(count) of \(total) cards ready"
        }

        stepsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, step) in selected.steps.enumerated() {
            stepsStack.addArrangedSubview(StepRow(number: index + 1, text: step))
        }
        tipRow.text = selected.tip
        tipRow.isHidden = selected.tip == nil

        copyButton.isEnabled = hasContent
        copyButton.primaryStyle = .blue
        setCopyTitle()
        share.isEnabled = hasContent
        share.setTitle(isAnki ? "Save TSV File" : "Share TSV File", for: .normal)
        share.primaryStyle = isAnki ? .blue : .blueTinted

        let changes = {
            self.cardDetails.isHidden = words
            self.wordDetails.isHidden = !words
            self.copyButton.isHidden = isAnki
            self.share.isHidden = words
            self.guideSection.isHidden = !hasContent
            self.view.layoutIfNeeded()
        }
        if animated {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState], animations: changes)
        } else {
            changes()
        }
    }

    private func setCopyTitle() {
        copyButton.setTitle(selected.usesWords ? "Copy Japanese Words" : "Copy Cards", for: .normal)
    }

    private func copySelection() {
        guard owner == AuthService.shared.userId, copyButton.isEnabled else { return }
        let words = selected.usesWords
        UIPasteboard.general.string = words ? cards.words.text : cards.quizletTSV
        let count = words ? cards.words.terms.count : cards.rows.count
        let unit = words ? "word" : "card"
        let message = "Copied \(count) \(unit)\(count == 1 ? "" : "s")"
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        copyButton.setTitle("✓ " + message, for: .normal)
        UIAccessibility.post(notification: .announcement, argument: message)
        copyResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.setCopyTitle() }
        copyResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private func shareFile() {
        guard owner == AuthService.shared.userId else { return }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let file = directory.appendingPathComponent("Shizen-cards.tsv")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            try (selected == .anki ? cards.ankiTSV : cards.quizletTSV).write(to: file, atomically: true, encoding: .utf8)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            let alert = UIAlertController(title: "Couldn’t create the file", message: "Check available storage and try again.", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: "Retry", style: .default) { [weak self] _ in self?.shareFile() })
            present(alert, animated: true)
            return
        }
        let activity = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = share
        activity.popoverPresentationController?.sourceRect = share.bounds
        activity.completionWithItemsHandler = { _, _, _, _ in
            try? FileManager.default.removeItem(at: directory)
        }
        present(activity, animated: true)
    }
}

// MARK: - Destination tile

private final class DestinationTile: UIControl {
    private static let accent = UIColor(red: 1 / 255, green: 140 / 255, blue: 253 / 255, alpha: 1)
    private static let selectedFill = UIColor { traits in
        UIColor(red: 1 / 255, green: 140 / 255, blue: 253 / 255, alpha: traits.userInterfaceStyle == .dark ? 0.2 : 0.08)
    }

    private let icon = UIImageView()
    private let titleLabel = UILabel()
    private let captionLabel = UILabel()
    private let check = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))

    init(title: String, caption: String, symbol: String) {
        super.init(frame: .zero)
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous

        icon.image = UIImage(systemName: symbol)
        icon.preferredSymbolConfiguration = .init(textStyle: .title3, scale: .medium)
        icon.contentMode = .left
        titleLabel.text = title
        titleLabel.font = VocabularyExportViewController.font(.headline)
        captionLabel.text = caption
        captionLabel.font = VocabularyExportViewController.font(.footnote)
        captionLabel.textColor = .secondaryLabel
        for label in [titleLabel, captionLabel] {
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
        }
        check.preferredSymbolConfiguration = .init(textStyle: .body)
        check.tintColor = Self.accent

        let top = UIStackView(arrangedSubviews: [icon, UIView(), check])
        top.alignment = .center
        let stack = UIStackView(arrangedSubviews: [top, titleLabel, captionLabel])
        stack.axis = .vertical
        stack.spacing = 2
        stack.setCustomSpacing(10, after: top)
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14)
        ])

        isAccessibilityElement = true
        accessibilityLabel = "\(title), \(caption)"
        refreshColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isSelected: Bool {
        didSet { refreshColors() }
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.15) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.97, y: 0.97) : .identity
            }
        }
    }

    func refreshColors() {
        backgroundColor = isSelected ? Self.selectedFill : ExperimentPalette.cardSurface
        layer.borderWidth = isSelected ? 2 : 1
        layer.borderColor = (isSelected ? Self.accent : ExperimentPalette.cardBorder)
            .resolvedColor(with: traitCollection).cgColor
        icon.tintColor = isSelected ? Self.accent : .secondaryLabel
        check.alpha = isSelected ? 1 : 0
        accessibilityTraits = isSelected ? [.button, .selected] : .button
    }
}

// MARK: - Guide rows

private final class StepRow: UIStackView {
    init(number: Int, text: String) {
        super.init(frame: .zero)
        let badge = UILabel()
        badge.text = "\(number)"
        badge.font = .monospacedDigitSystemFont(ofSize: 13, weight: .bold)
        badge.textColor = .white
        badge.textAlignment = .center
        badge.backgroundColor = UIColor(red: 1 / 255, green: 140 / 255, blue: 253 / 255, alpha: 1)
        badge.layer.cornerRadius = 11
        badge.layer.masksToBounds = true
        badge.isAccessibilityElement = false
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 22),
            badge.heightAnchor.constraint(equalToConstant: 22)
        ])
        let badgeColumn = UIStackView(arrangedSubviews: [badge, UIView()])
        badgeColumn.axis = .vertical

        let body = UILabel()
        body.text = text
        body.font = .preferredFont(forTextStyle: .subheadline)
        body.adjustsFontForContentSizeCategory = true
        body.numberOfLines = 0
        body.accessibilityLabel = "Step \(number). \(text)"

        addArrangedSubview(badgeColumn)
        addArrangedSubview(body)
        spacing = 12
        alignment = .fill
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class NoteRow: UIStackView {
    private let body = UILabel()

    var text: String? {
        get { body.text }
        set { body.text = newValue }
    }

    init(symbol: String, text: String? = nil) {
        super.init(frame: .zero)
        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.preferredSymbolConfiguration = .init(textStyle: .footnote)
        icon.tintColor = .secondaryLabel
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let iconColumn = UIStackView(arrangedSubviews: [icon, UIView()])
        iconColumn.axis = .vertical
        body.text = text
        body.font = .preferredFont(forTextStyle: .footnote)
        body.adjustsFontForContentSizeCategory = true
        body.textColor = .secondaryLabel
        body.numberOfLines = 0
        addArrangedSubview(iconColumn)
        addArrangedSubview(body)
        spacing = 8
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
