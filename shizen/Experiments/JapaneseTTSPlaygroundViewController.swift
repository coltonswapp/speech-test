#if DEBUG
import AVFoundation
import UIKit

final class JapaneseTTSPlaygroundViewController: UIViewController {
    private let session = JapaneseTTSTestSession.shared
    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let expressionField = UITextField()
    private let readingField = UITextField()
    private let pitchField = UITextField()
    private let accentButton = UIButton(type: .system)
    private let pronunciationButton = UIButton(type: .system)
    private let modeControl = UISegmentedControl(items: JapaneseTTSMode.allCases.map(\.rawValue))
    private let fixtureButton = UIButton(type: .system)
    private let fixtureDetailLabel = UILabel()
    private let voiceButton = UIButton(type: .system)
    private let tokenButton = UIButton(type: .system)
    private let playButton = UIButton(type: .system)
    private let dictionarySwitch = UISwitch()
    private let seedButton = UIButton(type: .system)
    private let saveButton = UIButton(type: .system)
    private let cacheLabel = UILabel()
    private let statusLabel = UILabel()
    private let stagesLabel = UILabel()
    private let qualityButton = UIButton(type: .system)
    private let summaryLabel = UILabel()
    private let costLabel = UILabel()
    private let countLabel = UILabel()
    private let tapsField = UITextField()
    private let charactersField = UITextField()
    private let freeField = UITextField()
    private let hitField = UITextField()
    private var selectedFixture = JapaneseTTSFixture.all[0]
    private var refreshScheduled = false
    private var lastVoiceMenuKey = ""

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Japanese TTS"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = ExperimentPalette.pageBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "square.and.arrow.up"), style: .plain, target: self, action: #selector(exportTapped))
        configureLayout()
        select(selectedFixture)
        NotificationCenter.default.addObserver(self, selector: #selector(scheduleRefresh), name: JapaneseTTSTestSession.changed, object: session)
        refresh()
    }

    private func configureLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.keyboardDismissMode = .interactive
        view.addSubview(scrollView)
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -32),
            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -40),
        ])

        let review = UIButton(type: .system)
        configureButton(review, title: "Review Chirp · 30 words", symbol: "checklist", primary: true)
        review.addAction(UIAction { [weak self] _ in
            self?.navigationController?.pushViewController(JapaneseTTSReviewViewController(), animated: true)
        }, for: .touchUpInside)
        stack.addArrangedSubview(card(vertical([
            review,
            label("One word at a time: hear Chirp, judge reading and pitch, fix pitch by ear. The tools below are for free-form testing.", style: .caption1, color: .secondaryLabel),
        ], spacing: 8)))

        setupField(expressionField, placeholder: "Japanese word or phrase", style: .largeTitle)
        setupField(readingField, placeholder: "Reading (kana)", style: .body)
        setupField(pitchField, placeholder: "Pitch, e.g. ^は!し", style: .body)
        pitchField.accessibilityLabel = "Pitch accent in Yomigana"
        pitchField.addAction(UIAction { [weak self] _ in self?.updateAccentMenu() }, for: .editingChanged)
        expressionField.addAction(UIAction { [weak self] _ in
            self?.readingField.text = ""
            self?.pitchField.text = ""
            self?.updateFixturePresentation()
        }, for: .editingChanged)
        readingField.addAction(UIAction { [weak self] _ in
            self?.pitchField.text = ""
            self?.updateFixturePresentation()
        }, for: .editingChanged)
        expressionField.accessibilityLabel = "Japanese word"
        readingField.accessibilityLabel = "Intended reading"

        configureButton(fixtureButton, title: "Choose fixture", symbol: "list.bullet", primary: false)
        fixtureButton.showsMenuAsPrimaryAction = true
        let next = button("Next", symbol: "chevron.right") { [weak self] in self?.nextFixture() }
        let reading = button("Readings", symbol: "character.book.closed") { [weak self] in self?.chooseReading() }
        configureLabel(fixtureDetailLabel, style: .caption1, color: .secondaryLabel)
        configureButton(accentButton, title: "Accent", symbol: "waveform.path", primary: false)
        accentButton.showsMenuAsPrimaryAction = true
        let word = vertical([
            horizontal([fixtureButton, next]),
            expressionField,
            horizontal([readingField, reading]),
            horizontal([pitchField, accentButton]),
            label("^ starts the phrase, ! marks where pitch drops, no ! means flat. Pick a pattern from Accent to hear it.", style: .caption1, color: .secondaryLabel),
            fixtureDetailLabel,
        ], spacing: 12)
        stack.addArrangedSubview(card(word))

        modeControl.accessibilityLabel = "Playback provider"
        modeControl.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.session.mode = JapaneseTTSMode.allCases[self.modeControl.selectedSegmentIndex]
        }, for: .valueChanged)
        configureButton(pronunciationButton, title: "Pronunciation", symbol: "textformat.alt", primary: false)
        pronunciationButton.showsMenuAsPrimaryAction = true
        configureButton(voiceButton, title: "Voice", symbol: "waveform", primary: false)
        voiceButton.showsMenuAsPrimaryAction = true
        configureButton(tokenButton, title: "Connect Google", symbol: "key", primary: false)
        tokenButton.addAction(UIAction { [weak self] _ in self?.editToken() }, for: .touchUpInside)
        configureButton(playButton, title: "Speak", symbol: "speaker.wave.2.fill", primary: true)
        playButton.addAction(UIAction { [weak self] _ in self?.play() }, for: .touchUpInside)
        let stop = button("Stop", symbol: "stop.fill") { [weak self] in self?.session.stop() }
        dictionarySwitch.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.session.useForDictionary = self.dictionarySwitch.isOn
        }, for: .valueChanged)
        let dictionaryRow = horizontal([label("Use for dictionary taps", style: .subheadline), dictionarySwitch])
        let openDictionary = button("Open word in dictionary", symbol: "arrow.up.right.square") { [weak self] in self?.openDictionary() }
        stack.addArrangedSubview(card(vertical([
            label("Playback", style: .headline), modeControl, voiceButton, pronunciationButton, tokenButton,
            horizontal([playButton, stop]), dictionaryRow, openDictionary,
        ], spacing: 12)))

        configureLabel(statusLabel, style: .headline)
        configureLabel(stagesLabel, style: .caption1, color: .secondaryLabel)
        stagesLabel.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        configureButton(qualityButton, title: "Rate pronunciation", symbol: "checkmark.bubble", primary: false)
        qualityButton.showsMenuAsPrimaryAction = true
        qualityButton.menu = UIMenu(children: ["Pass — reading, pitch, naturalness", "Reading issue", "Pitch issue", "Naturalness issue", "Multiple issues"].map { verdict in
            UIAction(title: verdict) { [weak self] _ in self?.session.rateLatest(verdict) }
        })
        stack.addArrangedSubview(card(vertical([statusLabel, stagesLabel, qualityButton], spacing: 11)))

        configureLabel(cacheLabel, style: .subheadline, color: .secondaryLabel)
        configureButton(seedButton, title: "Seed missing fixtures", symbol: "arrow.down.circle", primary: false)
        seedButton.addAction(UIAction { [weak self] _ in self?.seedTapped() }, for: .touchUpInside)
        configureButton(saveButton, title: "Save last Chirp clip", symbol: "square.and.arrow.down", primary: false)
        saveButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            do { try self.session.saveLastAudio() } catch { self.showToast(text: error.localizedDescription, sentiment: .negative) }
        }, for: .touchUpInside)
        let remove = button("Remove selected device file", symbol: "trash") { [weak self] in
            guard let self else { return }
            do { try self.session.removeFile(for: self.input) } catch { self.showToast(text: error.localizedDescription, sentiment: .negative) }
        }
        stack.addArrangedSubview(card(vertical([
            label("Device replay", style: .headline), cacheLabel, seedButton, saveButton, remove,
        ], spacing: 9)))

        configureLabel(countLabel, style: .caption1, color: .secondaryLabel)
        configureLabel(summaryLabel, style: .footnote)
        summaryLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        let reset = button("Clear history", symbol: "trash") { [weak self] in self?.confirmClear() }
        let export = button("Export CSV", symbol: "square.and.arrow.up") { [weak self] in self?.exportTapped() }
        stack.addArrangedSubview(card(vertical([
            label("Benchmark results", style: .headline), countLabel, summaryLabel,
            label("Targets: 500 ms on Wi-Fi, 800 ms on cellular. Compare the same voice; p95 from 30 taps is directional.", style: .caption1, color: .secondaryLabel),
            horizontal([export, reset]),
        ], spacing: 10)))

        for (field, value) in [(tapsField, "500000"), (charactersField, "5"), (freeField, "1000000"), (hitField, "70")] {
            setupField(field, placeholder: "0", style: .body)
            field.keyboardType = .decimalPad
            field.text = value
            field.textAlignment = .right
            field.widthAnchor.constraint(equalToConstant: 110).isActive = true
            field.addAction(UIAction { [weak self] _ in self?.refreshCost() }, for: .editingChanged)
        }
        configureLabel(costLabel, style: .subheadline)
        stack.addArrangedSubview(card(vertical([
            label("Monthly synthesis estimate", style: .headline),
            parameter("Speaker taps", tapsField), parameter("Characters per request", charactersField),
            button("Use measured characters", symbol: "chart.bar") { [weak self] in self?.useMeasuredCharacters() },
            parameter("Remaining free characters", freeField), parameter("Device hit rate (%)", hitField), costLabel,
            label("$30 per million characters after the remaining free allowance. Excludes storage, downloads and backend costs.", style: .caption1, color: .secondaryLabel),
        ], spacing: 9)))
    }

    private var input: JapaneseTTSInput {
        .init(expression: expressionField.text ?? "", reading: readingField.text ?? "", pitch: pitchField.text)
    }

    private func select(_ fixture: JapaneseTTSFixture) {
        selectedFixture = fixture
        expressionField.text = fixture.expression
        readingField.text = fixture.reading
        updateFixturePresentation()
    }

    private func nextFixture() {
        guard let index = JapaneseTTSFixture.all.firstIndex(of: selectedFixture) else { return }
        select(JapaneseTTSFixture.all[(index + 1) % JapaneseTTSFixture.all.count])
    }

    private func updateFixturePresentation() {
        let fixture = input.fixture
        if let fixture { selectedFixture = fixture }
        let index = fixture.flatMap { JapaneseTTSFixture.all.firstIndex(of: $0) }
        let text = index.map { "Fixture \($0 + 1)/30" } ?? "Custom word"
        fixtureButton.configuration?.title = text
        fixtureButton.menu = UIMenu(title: "Benchmark fixtures", children: JapaneseTTSFixture.all.map { item in
            UIAction(title: "\(item.expression) · \(item.reading)", subtitle: item.meaning, state: item == fixture ? .on : .off) { [weak self] _ in self?.select(item) }
        })
        let pitch = fixture?.pitch.map { " · Tokyo pitch \($0)" } ?? ""
        fixtureDetailLabel.text = fixture.map { "\($0.meaning)\(pitch)" } ?? "Custom text"
        readingField.accessibilityHint = "Intended reading\(pitch)"
        readingField.placeholder = "Reading (kana)"
        pitchField.placeholder = fixture?.pitch.map { "Fixture pitch \($0)" } ?? "Pitch, e.g. ^は!し"
        updateAccentMenu()
    }

    private func updateAccentMenu() {
        let current = input.pitch
        let patterns = input.accentPatterns
        accentButton.isEnabled = !patterns.isEmpty
        let clear = UIAction(title: "No pitch mark", subtitle: "Let Chirp guess", image: UIImage(systemName: "xmark.circle"), state: current == nil ? .on : .off) { [weak self] _ in
            self?.pitchField.text = ""
            self?.updateAccentMenu()
        }
        let options = patterns.map { pattern in
            UIAction(title: pattern.title, subtitle: "\(pattern.subtitle) · \(pattern.yomigana)", state: current == pattern.yomigana ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.pitchField.text = pattern.yomigana
                self.updateAccentMenu()
                if self.session.mode == .direct { self.play() }
            }
        }
        accentButton.menu = UIMenu(title: "Tokyo accent patterns", children: [clear, UIMenu(title: "", options: .displayInline, children: options)])
    }

    private func chooseReading() {
        view.endEditing(true)
        let word = input.expression
        guard !word.isEmpty else { return }
        let entries = JMDictStore.shared.search(query: word, limit: 80).filter { $0.expression == word }
        var seen = Set<String>()
        let readings = entries.filter { seen.insert($0.displayReading).inserted }
        guard !readings.isEmpty else {
            showToast(text: "No exact dictionary entry. Enter the intended kana reading.", sentiment: .negative)
            return
        }
        let alert = UIAlertController(title: "Choose reading", message: word, preferredStyle: .alert)
        for entry in readings.prefix(12) {
            alert.addAction(UIAlertAction(title: entry.displayReading, style: .default) { [weak self] _ in
                self?.readingField.text = entry.displayReading
                self?.updateFixturePresentation()
            })
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }

    private func openDictionary() {
        view.endEditing(true)
        guard !input.expression.isEmpty else { return }
        session.useForDictionary = true
        let sheet = WordDictionaryDetailViewController(surface: input.expression, allowsCommonUses: false, keepsTappedFormAsHeadword: true, tokenReading: input.reading.isEmpty ? nil : input.reading)
        sheet.modalPresentationStyle = .pageSheet
        sheet.sheetPresentationController?.detents = [.large()]
        sheet.sheetPresentationController?.prefersGrabberVisible = true
        present(sheet, animated: true)
    }

    private func play() {
        view.endEditing(true)
        session.play(input, source: "playground")
    }

    private func editToken() {
        let alert = UIAlertController(title: "Google Cloud token", message: "Run gcloud auth print-access-token on your Mac and paste the temporary token here. Enable Text-to-Speech in the billed project. The token is held in memory for this app session.", preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "OAuth access token"
            field.isSecureTextEntry = true
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
        }
        alert.addTextField { [weak self] field in
            field.placeholder = "Billing project ID"
            field.text = self?.session.project
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
        }
        alert.addAction(UIAlertAction(title: "Connect", style: .default) { [weak self, weak alert] _ in
            let token = alert?.textFields?.first?.text ?? ""
            let project = alert?.textFields?.last?.text ?? ""
            alert?.textFields?.first?.text = nil
            self?.session.connect(token: token, project: project)
        })
        if session.hasToken {
            alert.addAction(UIAlertAction(title: "Disconnect", style: .destructive) { [weak self] _ in self?.session.disconnect() })
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }

    private func seedTapped() {
        if session.isSeeding { session.cancelSeed(); return }
        guard session.hasToken else { editToken(); return }
        let alert = UIAlertController(title: "Seed device fixtures?", message: "Missing files will be synthesized using the selected Chirp voice and saved on this device. Each missing file uses one paid API request, subject to your free allowance.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Seed", style: .default) { [weak self] _ in self?.session.seedMissingFixtures() })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }

    @objc private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            self.refresh()
        }
    }

    private func refresh() {
        modeControl.selectedSegmentIndex = JapaneseTTSMode.allCases.firstIndex(of: session.mode) ?? 0
        dictionarySwitch.isOn = session.useForDictionary
        tokenButton.configuration?.title = session.hasToken ? "Google token loaded" : "Connect Google"
        tokenButton.configuration?.image = UIImage(systemName: session.hasToken ? "checkmark.circle" : "key")
        updateVoices()
        updatePronunciationMenu()
        cacheLabel.text = "\(session.savedCount(voice: session.chirpVoice))/30 saved · \(session.chirpVoice.replacingOccurrences(of: "ja-JP-Chirp3-HD-", with: ""))\n\(session.seedProgress ?? "Seed for offline replay.")"
        seedButton.configuration?.title = session.isSeeding ? "Cancel seeding" : "Seed missing fixtures"
        saveButton.isEnabled = session.canSaveLast && !session.isSeeding
        playButton.isEnabled = !session.isSeeding
        statusLabel.text = session.status
        let latest = session.trials.last(where: { $0.source != "seed" })
        if let row = latest {
            func ms(_ value: Double?) -> String { value.map { String(format: "%.0f ms", $0) } ?? "—" }
            let audioSize = row.bytes.map { "\($0) bytes" } ?? (row.mode == .current ? "iOS speech" : "No audio bytes")
            let quality = row.quality ?? (row.outcome == "Played" ? "Awaiting quality review" : "Playback unsuccessful")
            var sent = ""
            if let text = row.sentText {
                sent = "\nSent \(text)" + (row.sentPronunciation.map { " · yomigana \($0)" } ?? " · no override")
            }
            if let note = row.note { sent += "\n\(note)" }
            if row.outcome != "Played" { sent += "\n\(row.outcome)" }
            stagesLabel.text = "\(row.mode.rawValue) · \(row.network) · \(row.firstTap ? "First tap" : "Repeat")\(sent)\nBytes ready   \(ms(row.bytesReadyMS))\nPrepared      \(ms(row.preparedMS))\nPlayback      \(ms(row.playbackMS))\nAPI roundtrip \(ms(row.requestMS))\n\(audioSize) · \(row.attempts) synthesis attempt(s)\n\(quality)"
        } else {
            stagesLabel.text = "\(session.network) · tap Speak to measure."
        }
        qualityButton.isEnabled = latest?.outcome == "Played"
        refreshSummary()
        refreshCost()
    }

    private func updatePronunciationMenu() {
        let mode = session.pronunciationMode
        pronunciationButton.configuration?.title = mode.rawValue
        pronunciationButton.configuration?.subtitle = session.mode == .direct ? nil : "Chirp only"
        pronunciationButton.menu = UIMenu(title: "What Chirp receives", children: JapaneseTTSPronunciationMode.allCases.map { option in
            UIAction(title: option.rawValue, subtitle: option.detail, state: option == mode ? .on : .off) { [weak self] _ in self?.session.pronunciationMode = option }
        })
    }

    private func updateVoices() {
        let key = "\(session.mode.rawValue)|\(session.chirpVoice)|\(session.appleVoiceID ?? "automatic")"
        guard key != lastVoiceMenuKey else { return }
        lastVoiceMenuKey = key
        if session.mode == .current {
            let current = session.currentAppleVoice
            voiceButton.configuration?.title = current.map { "iOS · \($0.name)" } ?? "iOS default"
            let auto = UIAction(title: "Automatic (current app voice)", state: session.appleVoiceID == nil ? .on : .off) { [weak self] _ in self?.session.appleVoiceID = nil }
            let choices = WordUtteranceSpeaker.rankedVoices(languageIdentifier: "ja-JP").map { voice in
                UIAction(title: voice.name, subtitle: voice.quality == .premium ? "Premium" : voice.quality == .enhanced ? "Enhanced" : "Default", state: session.appleVoiceID == voice.identifier ? .on : .off) { [weak self] _ in self?.session.appleVoiceID = voice.identifier }
            }
            voiceButton.menu = UIMenu(title: "Installed Japanese voices", children: [auto] + choices)
        } else {
            voiceButton.configuration?.title = "Chirp 3 HD · \(session.chirpVoice.replacingOccurrences(of: "ja-JP-Chirp3-HD-", with: ""))"
            let options = JapaneseChirpClient.voices.map { voice in
                UIAction(title: voice.replacingOccurrences(of: "ja-JP-Chirp3-HD-", with: ""), subtitle: voice == JapaneseChirpClient.benchmarkVoice ? "Benchmark voice" : nil, state: session.chirpVoice == voice ? .on : .off) { [weak self] _ in self?.session.chirpVoice = voice }
            }
            voiceButton.menu = UIMenu(title: "Japanese Chirp voices", children: options)
        }
    }

    private func refreshSummary() {
        let rows = session.trials.filter { $0.source != "seed" }
        let attempts = session.trials.reduce(0) { $0 + $1.attempts }
        let chars = session.trials.reduce(0) { $0 + $1.characters }
        countLabel.text = "\(rows.count) taps · \(attempts) API attempts · \(chars) estimated billed characters (includes seeding)"
        var lines: [String] = []
        for mode in JapaneseTTSMode.allCases {
            let voice = mode == .current ? session.currentAppleVoice?.identifier ?? "ja-JP default" : session.chirpVoice
            let modeRows = rows.filter { $0.mode == mode && $0.voice == voice }
            for source in Set(modeRows.map(\.source)).sorted() {
                let sourceRows = modeRows.filter { $0.source == source }
                for network in Set(sourceRows.map(\.network)).sorted() {
                    let samples = sourceRows.filter { $0.network == network }
                    let times = samples.compactMap(\.playbackMS).sorted()
                    let failed = samples.count - times.count
                    let failureRate = String(format: "%.0f%%", 100 * Double(failed) / Double(samples.count))
                    let timeoutCount = samples.filter { $0.outcome.localizedCaseInsensitiveContains("timeout") }.count
                    let firstTimes = samples.filter(\.firstTap).compactMap(\.playbackMS).sorted()
                    let repeatTimes = samples.filter { !$0.firstTap }.compactMap(\.playbackMS).sorted()
                    func percentile(_ values: [Double], _ p: Double) -> String {
                        guard !values.isEmpty else { return "—" }
                        let index = max(0, Int(ceil(Double(values.count) * p)) - 1)
                        return String(format: "%.0f", values[index])
                    }
                    lines.append("\(mode.rawValue) · \(network)\n\(source.capitalized) · \(samples.count) taps · \(failed) unsuccessful (\(failureRate)) · \(timeoutCount) timeout\np50 \(percentile(times, 0.50)) ms · p95 \(percentile(times, 0.95)) ms\nFirst p50 \(percentile(firstTimes, 0.50)) ms · repeat p95 \(percentile(repeatTimes, 0.95)) ms")
                }
            }
        }
        summaryLabel.text = lines.isEmpty ? "No trials for the selected voices yet." : lines.joined(separator: "\n\n")
    }

    private func useMeasuredCharacters() {
        let samples = session.trials.filter { $0.mode == .direct && $0.source != "seed" && $0.outcome == "Played" }
        guard !samples.isEmpty else {
            showToast(text: "Play some Chirp words first.", sentiment: .negative)
            return
        }
        charactersField.text = String(format: "%.2f", Double(samples.reduce(0) { $0 + $1.characters }) / Double(samples.count))
        refreshCost()
    }

    private func refreshCost() {
        func number(_ field: UITextField) -> Double {
            guard let value = Double(field.text ?? ""), value.isFinite else { return 0 }
            return max(0, value)
        }
        let taps = number(tapsField)
        let characters = number(charactersField)
        let free = number(freeField)
        let rate = min(number(hitField), 100) / 100
        func cost(_ requests: Double) -> String { String(format: "$%.2f", max(0, requests * characters - free) * 0.00003) }
        costLabel.text = "No cache · \(cost(taps)) / mo\nDevice only · \(cost(taps * (1 - rate))) / mo"
    }

    private func confirmClear() {
        let alert = UIAlertController(title: "Clear trial history?", message: "Saved audio files will remain available.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Clear", style: .destructive) { [weak self] _ in self?.session.clearHistory() })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }

    @objc private func exportTapped() {
        let url = FileManager.default.temporaryDirectory.appending(path: "shizen-japanese-tts-\(UUID().uuidString).csv")
        do {
            try session.csv().write(to: url, atomically: true, encoding: .utf8)
            let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            activity.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
            activity.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: url) }
            present(activity, animated: true)
        } catch { showToast(text: error.localizedDescription, sentiment: .negative) }
    }

    private func setupField(_ field: UITextField, placeholder: String, style: UIFont.TextStyle) {
        field.borderStyle = .roundedRect
        field.placeholder = placeholder
        field.font = .preferredFont(forTextStyle: style)
        field.adjustsFontForContentSizeCategory = true
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.clearButtonMode = .whileEditing
        field.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    }

    private func parameter(_ title: String, _ field: UITextField) -> UIView {
        field.accessibilityLabel = title
        return horizontal([label(title, style: .subheadline), field])
    }

    private func card(_ content: UIStackView) -> UIView {
        content.backgroundColor = ExperimentPalette.cardSurface
        content.layer.cornerRadius = 20
        content.layer.cornerCurve = .continuous
        content.isLayoutMarginsRelativeArrangement = true
        content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)
        return content
    }

    private func vertical(_ views: [UIView], spacing: CGFloat) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = .vertical
        stack.spacing = spacing
        return stack
    }

    private func horizontal(_ views: [UIView]) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 8
        views.last?.setContentHuggingPriority(.required, for: .horizontal)
        views.last?.setContentCompressionResistancePriority(.required, for: .horizontal)
        return stack
    }

    private func label(_ text: String, style: UIFont.TextStyle, color: UIColor = .label) -> UILabel {
        let value = UILabel()
        value.text = text
        configureLabel(value, style: style, color: color)
        return value
    }

    private func configureLabel(_ label: UILabel, style: UIFont.TextStyle, color: UIColor = .label) {
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.numberOfLines = 0
    }

    private func button(_ title: String, symbol: String, action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        configureButton(button, title: title, symbol: symbol, primary: false)
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }

    private func configureButton(_ button: UIButton, title: String, symbol: String, primary: Bool) {
        var config = primary ? UIButton.Configuration.filled() : .gray()
        config.title = title
        config.image = UIImage(systemName: symbol)
        config.imagePadding = 7
        config.cornerStyle = .large
        if primary {
            config.baseBackgroundColor = Colors.ctaYellow
            config.baseForegroundColor = .black
        }
        config.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12)
        button.configuration = config
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    }
}
#endif
