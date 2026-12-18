#if DEBUG
import UIKit

/// One-word-at-a-time correctness review for Chirp. Everything is on screen: hear Chirp
/// (auto-plays), optionally hear iOS for reference, then give one verdict. "Pitch wrong"
/// lays out every accent pattern as buttons so the right one can be found by ear.
final class JapaneseTTSReviewViewController: UIViewController {
    private let session = JapaneseTTSTestSession.shared
    private let fixtures = JapaneseTTSFixture.all
    private var index = 0
    private var selectedPitch: String?

    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let progressLabel = UILabel()
    private let progressBar = UIProgressView(progressViewStyle: .default)
    private let wordLabel = UILabel()
    private let readingLabel = UILabel()
    private let previousLabel = UILabel()
    private let statusLabel = UILabel()
    private let tokenButton = UIButton(type: .system)
    private let chirpButton = UIButton(type: .system)
    private let iosButton = UIButton(type: .system)
    private let verdictStack = UIStackView()
    private let accentStack = UIStackView()
    private let accentButtons = UIStackView()
    private let usePitchButton = UIButton(type: .system)
    private let summaryLabel = UILabel()
    private let reviewCard = UIStackView()
    private let summaryCard = UIStackView()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Review Chirp"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = ExperimentPalette.pageBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "square.and.arrow.up"), style: .plain, target: self, action: #selector(exportTapped))
        layout()
        index = fixtures.firstIndex { session.review(for: $0, voice: session.chirpVoice) == nil } ?? fixtures.count
        NotificationCenter.default.addObserver(self, selector: #selector(sessionChanged), name: JapaneseTTSTestSession.changed, object: session)
        show(autoplay: true)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        session.stop()
    }

    // MARK: Layout

    private func layout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        view.addSubview(scrollView)
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -32),
            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -40),
        ])

        style(progressLabel, .subheadline, .secondaryLabel)
        progressBar.progressTintColor = Colors.ctaYellow
        style(tokenButton, title: "Connect Google to hear Chirp", symbol: "key", primary: false)
        tokenButton.addAction(UIAction { [weak self] _ in self?.editToken() }, for: .touchUpInside)

        wordLabel.font = .systemFont(ofSize: 52, weight: .bold)
        wordLabel.textAlignment = .center
        wordLabel.adjustsFontSizeToFitWidth = true
        wordLabel.minimumScaleFactor = 0.4
        style(readingLabel, .title3, .secondaryLabel)
        readingLabel.textAlignment = .center
        style(previousLabel, .footnote, .secondaryLabel)
        previousLabel.textAlignment = .center

        style(chirpButton, title: "Chirp", symbol: "play.fill", primary: true)
        chirpButton.addAction(UIAction { [weak self] _ in self?.playChirp() }, for: .touchUpInside)
        style(iosButton, title: "iOS voice", symbol: "play", primary: false)
        iosButton.addAction(UIAction { [weak self] _ in self?.playIOS() }, for: .touchUpInside)
        let players = UIStackView(arrangedSubviews: [chirpButton, iosButton])
        players.distribution = .fillEqually
        players.spacing = 10

        style(statusLabel, .caption1, .secondaryLabel)
        statusLabel.textAlignment = .center

        let correct = verdictButton("Sounds right", symbol: "checkmark.circle.fill", color: .systemGreen) { [weak self] in
            self?.save(.correct)
        }
        let pitch = verdictButton("Pitch wrong", symbol: "waveform.path", color: .systemOrange) { [weak self] in
            self?.showAccents()
        }
        let reading = verdictButton("Reading wrong", symbol: "character.book.closed", color: .systemRed) { [weak self] in
            self?.save(.reading)
        }
        verdictStack.axis = .vertical
        verdictStack.spacing = 10
        [label("Did Chirp say it correctly?", .headline), correct, pitch, reading].forEach(verdictStack.addArrangedSubview)

        accentButtons.axis = .vertical
        accentButtons.spacing = 8
        style(usePitchButton, title: "This one is right", symbol: "checkmark", primary: true)
        usePitchButton.addAction(UIAction { [weak self] _ in
            guard let self, let pitch = self.selectedPitch else { return }
            self.save(.pitchFixed, pitch: pitch)
        }, for: .touchUpInside)
        let none = button("None of these sound right", symbol: "xmark") { [weak self] in self?.save(.pitchUnfixed) }
        let cancel = button("Back", symbol: "chevron.left") { [weak self] in self?.hideAccents() }
        accentStack.axis = .vertical
        accentStack.spacing = 10
        [label("Tap each pattern to hear it, then pick the right one. ↘ marks where pitch drops.", .subheadline),
         accentButtons, usePitchButton, none, cancel].forEach(accentStack.addArrangedSubview)
        accentStack.isHidden = true

        let back = button("Previous", symbol: "chevron.left") { [weak self] in self?.move(by: -1) }
        let skip = button("Skip", symbol: "chevron.right") { [weak self] in self?.move(by: 1) }
        let nav = UIStackView(arrangedSubviews: [back, skip])
        nav.distribution = .fillEqually
        nav.spacing = 10

        reviewCard.axis = .vertical
        reviewCard.spacing = 14
        [progressLabel, progressBar, tokenButton, card([wordLabel, readingLabel, previousLabel]),
         players, statusLabel, card([verdictStack, accentStack]), nav].forEach(reviewCard.addArrangedSubview)
        reviewCard.setCustomSpacing(6, after: progressLabel)

        style(summaryLabel, .body, .label)
        summaryLabel.font = .monospacedDigitSystemFont(ofSize: 16, weight: .regular)
        summaryCard.axis = .vertical
        summaryCard.spacing = 12
        [card([label("Review complete", .title2), summaryLabel]),
         button("Export review CSV", symbol: "square.and.arrow.up") { [weak self] in self?.exportTapped() },
         button("Go back through the words", symbol: "arrow.uturn.left") { [weak self] in self?.index = 0; self?.show(autoplay: true) },
         button("Clear verdicts and start over", symbol: "trash") { [weak self] in self?.confirmRestart() },
        ].forEach(summaryCard.addArrangedSubview)

        stack.addArrangedSubview(reviewCard)
        stack.addArrangedSubview(summaryCard)
    }

    // MARK: State

    private var fixture: JapaneseTTSFixture? { fixtures.indices.contains(index) ? fixtures[index] : nil }

    private func show(autoplay: Bool) {
        hideAccents()
        let done = fixture == nil
        reviewCard.isHidden = done
        summaryCard.isHidden = !done
        refreshToken()
        guard let fixture else {
            session.stop()
            summaryLabel.text = summary()
            return
        }
        let reviewed = fixtures.filter { session.review(for: $0, voice: session.chirpVoice) != nil }.count
        progressLabel.text = "Word \(index + 1) of \(fixtures.count) · \(reviewed) reviewed · \(voiceName)"
        progressBar.progress = Float(reviewed) / Float(fixtures.count)
        wordLabel.text = fixture.expression
        readingLabel.text = "\(fixture.reading) · \(fixture.meaning)"
        if let previous = session.review(for: fixture, voice: session.chirpVoice) {
            previousLabel.text = "Previously: \(previous.verdict.rawValue)" + (previous.chosenPitch.map { " (\(Self.display($0)))" } ?? "")
        } else {
            previousLabel.text = "Chirp gets the kanji only, so this tests its own guess."
        }
        statusLabel.text = " "
        scrollView.setContentOffset(.zero, animated: false)
        if autoplay, session.hasToken { playChirp() }
    }

    private func move(by step: Int) {
        index = min(max(index + step, 0), fixtures.count)
        show(autoplay: true)
    }

    private func save(_ verdict: JapaneseTTSReview.Verdict, pitch: String? = nil) {
        guard let fixture else { return }
        session.saveReview(fixture, voice: session.chirpVoice, verdict: verdict, chosenPitch: pitch)
        // Next unreviewed word after this one, else the summary.
        let next = fixtures.indices.first { $0 > index && session.review(for: fixtures[$0], voice: session.chirpVoice) == nil }
        index = next ?? fixtures.count
        show(autoplay: true)
    }

    private func showAccents() {
        guard let fixture else { return }
        let patterns = JapaneseTTSInput(fixture: fixture).accentPatterns
        guard !patterns.isEmpty else { save(.pitchUnfixed); return }
        accentButtons.arrangedSubviews.forEach { $0.removeFromSuperview() }
        selectedPitch = nil
        for pattern in patterns {
            let row = UIButton(type: .system)
            var config = UIButton.Configuration.gray()
            config.title = pattern.title
            config.subtitle = pattern.subtitle
            config.image = UIImage(systemName: "play.circle")
            config.imagePadding = 10
            config.cornerStyle = .large
            config.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
            row.configuration = config
            row.contentHorizontalAlignment = .leading
            row.accessibilityIdentifier = pattern.yomigana
            row.addAction(UIAction { [weak self, weak row] _ in
                guard let self, let row else { return }
                self.selectedPitch = pattern.yomigana
                self.highlightAccent(row)
                self.playChirp(pitch: pattern.yomigana)
            }, for: .touchUpInside)
            accentButtons.addArrangedSubview(row)
        }
        usePitchButton.isEnabled = false
        verdictStack.isHidden = true
        accentStack.isHidden = false
    }

    private func highlightAccent(_ selected: UIButton) {
        for case let row as UIButton in accentButtons.arrangedSubviews {
            var config = row === selected ? UIButton.Configuration.tinted() : .gray()
            config.title = row.configuration?.title
            config.subtitle = row.configuration?.subtitle
            config.image = UIImage(systemName: row === selected ? "speaker.wave.2.fill" : "play.circle")
            config.imagePadding = 10
            config.cornerStyle = .large
            config.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
            row.configuration = config
        }
        usePitchButton.isEnabled = true
    }

    private func hideAccents() {
        selectedPitch = nil
        accentStack.isHidden = true
        verdictStack.isHidden = false
    }

    // MARK: Playback

    private func playChirp(pitch: String? = nil) {
        guard let fixture else { return }
        guard session.hasToken else { editToken(); return }
        // Kanji text only (no reading, no fixture pitch) unless auditioning a pitch pattern.
        let input = pitch == nil
            ? JapaneseTTSInput(fixture: fixture)
            : JapaneseTTSInput(expression: fixture.expression, reading: fixture.reading, pitch: pitch)
        statusLabel.text = "Playing Chirp…"
        session.play(input, source: "review", mode: .direct, pronunciation: pitch == nil ? .kanji : .pitchOnly) { [weak self] outcome in
            self?.statusLabel.text = outcome == "Played" ? " " : outcome
        }
    }

    private func playIOS() {
        guard let fixture else { return }
        statusLabel.text = "Playing iOS voice…"
        session.play(JapaneseTTSInput(fixture: fixture), source: "review", mode: .current) { [weak self] outcome in
            self?.statusLabel.text = outcome == "Played" ? " " : outcome
        }
    }

    @objc private func sessionChanged() {
        DispatchQueue.main.async { [weak self] in self?.refreshToken() }
    }

    private func refreshToken() {
        tokenButton.isHidden = session.hasToken
        chirpButton.isEnabled = session.hasToken
    }

    private var voiceName: String { session.chirpVoice.replacingOccurrences(of: "ja-JP-Chirp3-HD-", with: "") }

    private static func display(_ yomigana: String) -> String {
        yomigana.replacingOccurrences(of: "^", with: "").replacingOccurrences(of: "!", with: "↘")
    }

    private func summary() -> String {
        let rows = fixtures.compactMap { session.review(for: $0, voice: session.chirpVoice) }
        func count(_ verdict: JapaneseTTSReview.Verdict) -> Int { rows.filter { $0.verdict == verdict }.count }
        let pitchWrong = rows.filter { $0.verdict == .pitchFixed || $0.verdict == .pitchUnfixed }
        var lines = [
            "Voice          \(voiceName)",
            "Reviewed       \(rows.count)/\(fixtures.count)",
            "Correct        \(count(.correct))",
            "Pitch wrong    \(pitchWrong.count)  (mark fixed \(count(.pitchFixed)))",
            "Reading wrong  \(count(.reading))",
        ]
        let fixed = rows.filter { $0.verdict == .pitchFixed }
        if !fixed.isEmpty {
            lines.append("")
            lines.append("Pitch you picked:")
            lines += fixed.map { "  \($0.expression)  \(Self.display($0.chosenPitch ?? ""))" }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Actions

    private func editToken() {
        let alert = UIAlertController(title: "Google Cloud token", message: "On your Mac run: gcloud auth print-access-token\nCopy it, then paste here. It lasts about an hour.", preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "ya29…"
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
        }
        alert.addAction(UIAlertAction(title: "Connect", style: .default) { [weak self, weak alert] _ in
            guard let self else { return }
            self.session.connect(token: alert?.textFields?.first?.text ?? "", project: self.session.project)
            self.refreshToken()
            self.playChirp()
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }

    private func confirmRestart() {
        let alert = UIAlertController(title: "Clear verdicts for \(voiceName)?", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Clear", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.session.clearReviews(voice: self.session.chirpVoice)
            self.index = 0
            self.show(autoplay: true)
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }

    @objc private func exportTapped() {
        let url = FileManager.default.temporaryDirectory.appending(path: "shizen-chirp-review-\(UUID().uuidString.prefix(8)).csv")
        do {
            try session.reviewCSV().write(to: url, atomically: true, encoding: .utf8)
            let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            activity.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
            present(activity, animated: true)
        } catch { showToast(text: error.localizedDescription, sentiment: .negative) }
    }

    // MARK: Helpers

    private func card(_ views: [UIView]) -> UIView {
        let content = UIStackView(arrangedSubviews: views)
        content.axis = .vertical
        content.spacing = 8
        content.backgroundColor = ExperimentPalette.cardSurface
        content.layer.cornerRadius = 20
        content.layer.cornerCurve = .continuous
        content.isLayoutMarginsRelativeArrangement = true
        content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 18, leading: 16, bottom: 18, trailing: 16)
        return content
    }

    private func label(_ text: String, _ textStyle: UIFont.TextStyle) -> UILabel {
        let value = UILabel()
        value.text = text
        style(value, textStyle, .label)
        return value
    }

    private func style(_ label: UILabel, _ textStyle: UIFont.TextStyle, _ color: UIColor) {
        label.font = .preferredFont(forTextStyle: textStyle)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.numberOfLines = 0
    }

    private func style(_ button: UIButton, title: String, symbol: String, primary: Bool) {
        var config = primary ? UIButton.Configuration.filled() : .gray()
        config.title = title
        config.image = UIImage(systemName: symbol)
        config.imagePadding = 8
        config.cornerStyle = .large
        if primary {
            config.baseBackgroundColor = Colors.ctaYellow
            config.baseForegroundColor = .black
        }
        config.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 12, bottom: 14, trailing: 12)
        button.configuration = config
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 50).isActive = true
    }

    private func button(_ title: String, symbol: String, action: @escaping () -> Void) -> UIButton {
        let value = UIButton(type: .system)
        style(value, title: title, symbol: symbol, primary: false)
        value.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return value
    }

    private func verdictButton(_ title: String, symbol: String, color: UIColor, action: @escaping () -> Void) -> UIButton {
        let value = UIButton(type: .system)
        var config = UIButton.Configuration.tinted()
        config.title = title
        config.image = UIImage(systemName: symbol)
        config.imagePadding = 10
        config.cornerStyle = .large
        config.baseBackgroundColor = color
        config.baseForegroundColor = color
        config.contentInsets = NSDirectionalEdgeInsets(top: 16, leading: 14, bottom: 16, trailing: 14)
        value.configuration = config
        value.heightAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true
        value.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return value
    }
}
#endif
