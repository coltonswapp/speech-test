//
//  KanjiDecompositionBatch.swift
//  shizen
//
//  Batch mode for kanji decomposition slides: paste a list of compounds, then
//  step through them in the pager with "Save & Next" (save all slides to Photos,
//  open the next word). Words that can't be decomposed are reported up front.
//

import UIKit

struct KanjiDecompositionBatch {
    struct Item {
        let word: KanjiDecompositionWord
        /// English from the pasted line; shown on the final slide instead of JMDict's gloss.
        let definition: String?
    }

    let items: [Item]
    let index: Int

    var current: Item { items[index] }
    var isLast: Bool { index == items.count - 1 }
    var progressLabel: String { "\(index + 1)/\(items.count)" }

    func next() -> KanjiDecompositionBatch? {
        guard index + 1 < items.count else { return nil }
        return KanjiDecompositionBatch(items: items, index: index + 1)
    }

    struct Resolution {
        let items: [Item]
        /// Input plus why it was skipped.
        let failures: [(input: String, reason: String)]
    }

    private struct ParsedLine {
        let expression: String
        let reading: String?
        let definition: String?
    }

    /// `火花 • ひばな [ spark ]` → expression, reading, definition.
    private static let linePattern = try! NSRegularExpression(
        pattern: #"^\s*(\S+?)\s*[•·]\s*([^\[\]]+?)\s*(?:\[\s*(.*?)\s*\])?\s*$"#
    )

    /// Lines shaped like `火花 • ひばな [ spark ]` keep their reading and English.
    /// Any other line is split on commas/whitespace into bare words.
    private static func parse(_ text: String) -> [ParsedLine] {
        var parsed: [ParsedLine] = []
        for line in text.components(separatedBy: .newlines) {
            let range = NSRange(line.startIndex..., in: line)
            if let match = linePattern.firstMatch(in: line, range: range) {
                func group(_ i: Int) -> String? {
                    guard let r = Range(match.range(at: i), in: line) else { return nil }
                    let value = line[r].trimmingCharacters(in: .whitespaces)
                    return value.isEmpty ? nil : value
                }
                if let expression = group(1) {
                    parsed.append(ParsedLine(expression: expression, reading: group(2), definition: group(3)))
                }
                continue
            }
            let separators = CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",、，;；"))
            for token in line.components(separatedBy: separators) where !token.isEmpty {
                parsed.append(ParsedLine(expression: token, reading: nil, definition: nil))
            }
        }
        return parsed
    }

    /// Keeps the order given and drops duplicates. Each word must be a JMDict expression
    /// of 2–3 kanji that all have a Kanjidic entry. The entry whose reading matches the
    /// pasted reading wins (else the highest-scored one, with the pasted reading swapped in).
    static func resolve(_ text: String) -> Resolution {
        var seen = Set<String>()
        var items: [Item] = []
        var failures: [(input: String, reason: String)] = []

        for line in parse(text) where seen.insert(line.expression).inserted {
            let input = line.expression
            guard (2...3).contains(input.count) else {
                failures.append((input, "needs 2 or 3 kanji"))
                continue
            }
            guard var entry = bestEntry(for: input, reading: line.reading) else {
                failures.append((input, "not in JMDict"))
                continue
            }
            // Spelling variants (入口 for 入り口) and unlisted readings: keep what was pasted.
            if entry.expression != input || (line.reading.map { $0 != entry.displayReading } ?? false) {
                entry = JMDictEntry(
                    id: entry.id,
                    sequence: entry.sequence,
                    expression: input,
                    reading: line.reading ?? entry.reading,
                    primaryReading: line.reading == nil ? entry.primaryReading : nil,
                    glossary: entry.glossary,
                    info: entry.info,
                    tags: entry.tags,
                    score: entry.score
                )
            }
            guard let word = KanjiDecompositionWord.make(from: entry) else {
                failures.append((input, "a kanji is missing from Kanjidic"))
                continue
            }
            items.append(Item(word: word, definition: line.definition))
        }
        return Resolution(items: items, failures: failures)
    }

    /// Exact expression first; failing that, a spelling whose kanji match once
    /// okurigana is dropped (入り口 for 入口). Within either, the pasted reading wins,
    /// then the highest score.
    private static func bestEntry(for input: String, reading: String?) -> JMDictEntry? {
        var candidates = JMDictStore.shared.entries(forSurface: input)
        if let reading {
            candidates += JMDictStore.shared.search(query: reading)
        }
        let byScore: (JMDictEntry, JMDictEntry) -> Bool = { ($0.score ?? 0) > ($1.score ?? 0) }
        let exact = candidates.filter { $0.expression == input }.sorted(by: byScore)
        let variants = candidates
            .filter { $0.expression != input && withoutKana($0.expression) == input }
            .sorted(by: byScore)
        if let reading {
            let matchesReading: (JMDictEntry) -> Bool = { $0.displayReading == reading || $0.reading == reading }
            if let match = exact.first(where: matchesReading) ?? variants.first(where: matchesReading) {
                return match
            }
        }
        return exact.first ?? variants.first
    }

    private static func withoutKana(_ text: String) -> String {
        String(text.unicodeScalars.filter { !(0x3040...0x30FF).contains($0.value) }.map(Character.init))
    }
}

// MARK: - Paste sheet

/// Text box for pasting compounds, one per line (commas and spaces also work).
final class KanjiDecompositionBatchInputViewController: UIViewController {

    private let textView = UITextView()
    private let onStart: (KanjiDecompositionBatch.Resolution) -> Void

    init(onStart: @escaping (KanjiDecompositionBatch.Resolution) -> Void) {
        self.onStart = onStart
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Batch Words"
        view.backgroundColor = .systemBackground

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "Start",
            style: .done,
            target: self,
            action: #selector(start)
        )

        let hint = UILabel()
        hint.text = "One compound per line, e.g. 火花 • ひばな [ spark ]. The reading picks the dictionary entry and the bracketed English goes on the final slide. Each word opens in the slideshow; tap Save & Next to save its slides and move on."
        hint.font = .preferredFont(forTextStyle: .footnote)
        hint.textColor = .secondaryLabel
        hint.numberOfLines = 0
        hint.translatesAutoresizingMaskIntoConstraints = false

        textView.font = .preferredFont(forTextStyle: .title3)
        textView.autocorrectionType = .no
        textView.autocapitalizationType = .none
        textView.backgroundColor = .secondarySystemBackground
        textView.layer.cornerRadius = 12
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 8, bottom: 12, right: 8)
        textView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(hint)
        view.addSubview(textView)
        NSLayoutConstraint.activate([
            hint.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            hint.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            textView.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 12),
            textView.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -12),
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        textView.becomeFirstResponder()
    }

    @objc private func start() {
        let text = textView.text ?? ""
        navigationItem.rightBarButtonItem?.isEnabled = false
        Task.detached(priority: .userInitiated) { [weak self] in
            let resolution = KanjiDecompositionBatch.resolve(text)
            await MainActor.run {
                guard let self else { return }
                self.navigationItem.rightBarButtonItem?.isEnabled = true
                guard !resolution.items.isEmpty || !resolution.failures.isEmpty else { return }
                let onStart = self.onStart
                self.dismiss(animated: true) { onStart(resolution) }
            }
        }
    }
}
