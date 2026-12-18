#if DEBUG
import AVFoundation
import UIKit

/// Tunes the speaker-button fetch ring. Edits `FetchStrokeRingStyle.current` live, which the
/// real dictionary buttons also read, so values can be checked in context right after.
final class FetchRingPlaygroundViewController: UIViewController {
    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let largeButton = UIButton(type: .system)
    private let compactButton = UIButton(type: .system)
    private lazy var largeRing = FetchStrokeRingView(color: .systemYellow)
    private lazy var compactRing = FetchStrokeRingView(color: .systemYellow, lineWidth: 2)
    private let resultLabel = UILabel()
    private let latencyField = UITextField()
    private let wordField = UITextField()
    private var latencyMS: Double = 600
    private var randomLatency = false
    private var playSound = true
    private var refreshers: [() -> Void] = []
    private var runID = 0
    private var player: AVAudioPlayer?
    private let speaker = WordUtteranceSpeaker()

    private var style: FetchStrokeRingStyle {
        get { FetchStrokeRingStyle.current }
        set { FetchStrokeRingStyle.current = newValue }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Fetch ring"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = ExperimentPalette.pageBackground
        layout()
        refreshAll()
    }

    // MARK: Layout

    private func layout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.keyboardDismissMode = .interactive
        view.addSubview(scrollView)
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -32),
            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -40),
        ])

        // Preview: the same glass buttons the dictionary card uses. Tap either to run.
        configureGlass(largeButton, size: 56, glyph: 22)
        configureGlass(compactButton, size: 40, glyph: 16)
        largeRing.attach(to: largeButton)
        compactRing.attach(to: compactButton)
        largeButton.addAction(UIAction { [weak self] _ in self?.simulate() }, for: .touchUpInside)
        compactButton.addAction(UIAction { [weak self] _ in self?.simulate() }, for: .touchUpInside)
        let buttons = UIStackView(arrangedSubviews: [largeButton, compactButton])
        buttons.spacing = 28
        buttons.alignment = .center
        let previewRow = UIStackView(arrangedSubviews: [UIView(), buttons, UIView()])
        previewRow.distribution = .equalCentering
        styleLabel(resultLabel, .footnote, .secondaryLabel)
        resultLabel.textAlignment = .center
        resultLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        resultLabel.text = "Tap a button to simulate a fetch."
        stack.addArrangedSubview(card([previewRow, resultLabel], spacing: 14))

        // Simulated download
        latencyField.borderStyle = .roundedRect
        latencyField.keyboardType = .numberPad
        latencyField.textAlignment = .right
        latencyField.widthAnchor.constraint(equalToConstant: 80).isActive = true
        latencyField.addAction(UIAction { [weak self] _ in
            guard let self, let value = Double(self.latencyField.text ?? "") else { return }
            self.latencyMS = min(max(value, 0), 5000)
            self.refreshAll()
        }, for: .editingChanged)
        let presets = UIStackView(arrangedSubviews: [50, 200, 400, 800, 1500, 3000].map { ms in
            smallButton("\(ms)") { [weak self] in
                self?.latencyMS = Double(ms)
                self?.refreshAll()
                self?.simulate()
            }
        })
        presets.distribution = .fillEqually
        presets.spacing = 6
        stack.addArrangedSubview(card([
            header("Simulated download"),
            slider("Download time", unit: "ms", range: 0...3000, get: { [unowned self] in self.latencyMS }, set: { [unowned self] in self.latencyMS = $0 }),
            row("Exact (ms)", latencyField),
            presets,
            toggle("Random 50–1500 ms each run", get: { [unowned self] in self.randomLatency }, set: { [unowned self] in self.randomLatency = $0 }),
            toggle("Speak when it lands", get: { [unowned self] in self.playSound }, set: { [unowned self] in self.playSound = $0 }),
            primaryButton("Simulate fetch", symbol: "play.fill") { [weak self] in self?.simulate() },
        ], spacing: 10))

        // Ring
        stack.addArrangedSubview(card([
            header("Ring"),
            slider("Full circle", unit: "ms", range: 100...2000, get: { [unowned self] in self.style.fullCircleDuration * 1000 }, set: { [unowned self] in self.style.fullCircleDuration = $0 / 1000 }),
            slider("Hold at", unit: "%", range: 30...100, get: { [unowned self] in self.style.holdFraction * 100 }, set: { [unowned self] in self.style.holdFraction = $0 / 100 }),
            slider("Appear delay", unit: "ms", range: 0...600, get: { [unowned self] in self.style.appearDelay * 1000 }, set: { [unowned self] in self.style.appearDelay = $0 / 1000 }),
            slider("Fade out", unit: "ms", range: 0...600, get: { [unowned self] in self.style.fadeDuration * 1000 }, set: { [unowned self] in self.style.fadeDuration = $0 / 1000 }),
            slider("Line width", unit: "×", range: 0.4...3, step: 0.1, get: { [unowned self] in self.style.lineWidthScale }, set: { [unowned self] in self.style.lineWidthScale = $0 }),
            curvePicker("Draw curve", get: { [unowned self] in self.style.drawCurve }, set: { [unowned self] in self.style.drawCurve = $0 }),
            curvePicker("Close curve", get: { [unowned self] in self.style.closeCurve }, set: { [unowned self] in self.style.closeCurve = $0 }),
            toggle("Pulse while waiting", get: { [unowned self] in self.style.holdPulse }, set: { [unowned self] in self.style.holdPulse = $0 }),
            caption("These values also drive the dictionary's speaker buttons in this Debug build."),
        ], spacing: 10))

        // Real fetch
        wordField.borderStyle = .roundedRect
        wordField.text = "たべる"
        wordField.placeholder = "Kana reading"
        wordField.autocorrectionType = .no
        wordField.autocapitalizationType = .none
        stack.addArrangedSubview(card([
            header("Real Chirp fetch"),
            caption("Calls the gateway directly, skipping the phone's cache. The server bucket still caches, so only a word's very first request is a true miss."),
            wordField,
            primaryButton("Fetch from gateway", symbol: "icloud.and.arrow.down") { [weak self] in self?.realFetch() },
        ], spacing: 10))

        stack.addArrangedSubview(card([
            secondaryButton("Copy values as Swift", symbol: "doc.on.doc") { [weak self] in self?.copyValues() },
            secondaryButton("Reset to shipped defaults", symbol: "arrow.counterclockwise") { [weak self] in
                self?.style = .standard
                self?.refreshAll()
            },
        ], spacing: 8))
    }

    // MARK: Runs

    private func simulate() {
        view.endEditing(true)
        runID += 1
        let id = runID
        let latency = randomLatency ? Double.random(in: 50...1500) : latencyMS
        player?.stop()
        speaker.stop()
        largeRing.begin()
        compactRing.begin()
        resultLabel.text = String(format: "Downloading… %.0f ms", latency)
        DispatchQueue.main.asyncAfter(deadline: .now() + latency / 1000) { [weak self] in
            guard let self, self.runID == id else { return }
            self.land(after: latency, source: "simulated")
            if self.playSound { self.speaker.speak(self.wordField.text?.isEmpty == false ? self.wordField.text! : "たべる") }
        }
    }

    private func realFetch() {
        view.endEditing(true)
        let reading = (wordField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reading.isEmpty else { return }
        runID += 1
        let id = runID
        player?.stop()
        speaker.stop()
        largeRing.begin()
        compactRing.begin()
        resultLabel.text = "Fetching \(reading)…"
        let started = CACurrentMediaTime()
        struct Body: Encodable { let reading: String }
        Task { @MainActor [weak self] in
            do {
                let data = try await LLMGatewayClient.postData("v1/tts", body: Body(reading: reading), timeout: 10)
                guard let self, self.runID == id else { return }
                let elapsed = (CACurrentMediaTime() - started) * 1000
                self.land(after: elapsed, source: "gateway · \(data.count / 1024) KB")
                try? PlaybackAudioSession.activateForPlayback()
                self.player = try? AVAudioPlayer(data: data)
                self.player?.play()
            } catch {
                guard let self, self.runID == id else { return }
                self.largeRing.end()
                self.compactRing.end()
                self.resultLabel.text = "Failed: \(error.localizedDescription)"
            }
        }
    }

    private func land(after ms: Double, source: String) {
        largeRing.end()
        compactRing.end()
        let style = self.style
        let holdReachedAt = style.appearDelay * 1000 + style.fullCircleDuration * style.holdFraction * 1000
        let note: String
        if ms < style.appearDelay * 1000 {
            note = "landed inside the appear delay, ring never shown"
        } else if ms < holdReachedAt {
            note = "landed before the hold point"
        } else {
            note = String(format: "waited %.0f ms at the hold point", ms - holdReachedAt)
        }
        resultLabel.text = String(format: "%.0f ms (%@)\n%@", ms, source, note)
    }

    private func copyValues() {
        let s = style
        let text = """
        var fullCircleDuration: Double = \(String(format: "%.3f", s.fullCircleDuration))
        var holdFraction: Double = \(String(format: "%.2f", s.holdFraction))
        var appearDelay: Double = \(String(format: "%.3f", s.appearDelay))
        var fadeDuration: Double = \(String(format: "%.3f", s.fadeDuration))
        var lineWidthScale: Double = \(String(format: "%.1f", s.lineWidthScale))
        var drawCurve: Curve = .\(s.drawCurve.rawValue)
        var closeCurve: Curve = .\(s.closeCurve.rawValue)
        var holdPulse = \(s.holdPulse)
        """
        UIPasteboard.general.string = text
        showToast(text: "Copied ring values", sentiment: .positive)
    }

    private func refreshAll() { refreshers.forEach { $0() } }

    // MARK: Controls

    private func slider(_ title: String, unit: String, range: ClosedRange<Double>, step: Double = 10,
                        get: @escaping () -> Double, set: @escaping (Double) -> Void) -> UIView {
        let name = UILabel()
        styleLabel(name, .subheadline, .label)
        name.text = title
        let value = UILabel()
        styleLabel(value, .subheadline, .secondaryLabel)
        value.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        value.textAlignment = .right
        let control = UISlider()
        control.minimumValue = Float(range.lowerBound)
        control.maximumValue = Float(range.upperBound)
        control.minimumTrackTintColor = .systemYellow
        let format = step < 1 ? "%.1f %@" : "%.0f %@"
        control.addAction(UIAction { [weak self] _ in
            let snapped = (Double(control.value) / step).rounded() * step
            set(snapped)
            value.text = String(format: format, snapped, unit)
            if self?.latencyField.isFirstResponder == false { self?.latencyField.text = String(format: "%.0f", self?.latencyMS ?? 0) }
        }, for: .valueChanged)
        refreshers.append {
            let current = get()
            control.value = Float(current)
            value.text = String(format: format, current, unit)
        }
        let top = UIStackView(arrangedSubviews: [name, value])
        let column = UIStackView(arrangedSubviews: [top, control])
        column.axis = .vertical
        column.spacing = 2
        return column
    }

    private func curvePicker(_ title: String, get: @escaping () -> FetchStrokeRingStyle.Curve,
                             set: @escaping (FetchStrokeRingStyle.Curve) -> Void) -> UIView {
        let curves = FetchStrokeRingStyle.Curve.allCases
        let control = UISegmentedControl(items: ["Linear", "Ease in", "Ease out", "In-out"])
        control.addAction(UIAction { _ in set(curves[control.selectedSegmentIndex]) }, for: .valueChanged)
        refreshers.append { control.selectedSegmentIndex = curves.firstIndex(of: get()) ?? 0 }
        let label = UILabel()
        styleLabel(label, .subheadline, .label)
        label.text = title
        let column = UIStackView(arrangedSubviews: [label, control])
        column.axis = .vertical
        column.spacing = 6
        return column
    }

    private func toggle(_ title: String, get: @escaping () -> Bool, set: @escaping (Bool) -> Void) -> UIView {
        let control = UISwitch()
        control.onTintColor = .systemYellow
        control.addAction(UIAction { _ in set(control.isOn) }, for: .valueChanged)
        refreshers.append { control.isOn = get() }
        return row(title, control)
    }

    private func row(_ title: String, _ trailing: UIView) -> UIView {
        let label = UILabel()
        styleLabel(label, .subheadline, .label)
        label.text = title
        trailing.setContentHuggingPriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [label, trailing])
        row.alignment = .center
        row.spacing = 8
        return row
    }

    private func configureGlass(_ button: UIButton, size: CGFloat, glyph: CGFloat) {
        var config = UIButton.Configuration.glass()
        config.cornerStyle = .capsule
        config.image = UIImage(systemName: "speaker.wave.2.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: glyph, weight: .semibold))
        config.baseForegroundColor = .systemYellow
        button.configuration = config
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: size),
            button.heightAnchor.constraint(equalToConstant: size),
        ])
    }

    private func card(_ views: [UIView], spacing: CGFloat) -> UIView {
        let content = UIStackView(arrangedSubviews: views)
        content.axis = .vertical
        content.spacing = spacing
        content.backgroundColor = ExperimentPalette.cardSurface
        content.layer.cornerRadius = 20
        content.layer.cornerCurve = .continuous
        content.isLayoutMarginsRelativeArrangement = true
        content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)
        return content
    }

    private func header(_ text: String) -> UILabel {
        let label = UILabel()
        styleLabel(label, .headline, .label)
        label.text = text
        return label
    }

    private func caption(_ text: String) -> UILabel {
        let label = UILabel()
        styleLabel(label, .caption1, .secondaryLabel)
        label.text = text
        return label
    }

    private func styleLabel(_ label: UILabel, _ textStyle: UIFont.TextStyle, _ color: UIColor) {
        label.font = .preferredFont(forTextStyle: textStyle)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.numberOfLines = 0
    }

    private func primaryButton(_ title: String, symbol: String, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.title = title
        config.image = UIImage(systemName: symbol)
        config.imagePadding = 8
        config.cornerStyle = .large
        config.baseBackgroundColor = Colors.ctaYellow
        config.baseForegroundColor = .black
        let button = UIButton(configuration: config)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }

    private func secondaryButton(_ title: String, symbol: String, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.gray()
        config.title = title
        config.image = UIImage(systemName: symbol)
        config.imagePadding = 8
        config.cornerStyle = .large
        let button = UIButton(configuration: config)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }

    private func smallButton(_ title: String, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.gray()
        config.title = title
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 2, bottom: 6, trailing: 2)
        let button = UIButton(configuration: config)
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }
}
#endif
