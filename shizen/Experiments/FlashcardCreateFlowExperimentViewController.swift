//
//  FlashcardCreateFlowExperimentViewController.swift
//  shizen
//
//  DEBUG: dial in the create-flashcard flow. Pick a sample word, open the composer in a
//  sheet (like the dictionary) or inline, choose a form, and watch the card fly to the island.
//  Nothing is saved.
//

import UIKit

final class FlashcardCreateFlowExperimentViewController: UIViewController {

    private struct Sample {
        let surface: String
        let sentence: String
        let note: String
    }

    private static let samples: [Sample] = [
        Sample(surface: "開けて", sentence: "窓を開けてください。", note: "inflected · has intransitive pair"),
        Sample(surface: "始まった", sentence: "映画がもう始まった。", note: "inflected · has transitive pair"),
        Sample(surface: "食べました", sentence: "寿司を食べました。", note: "inflected · no pair"),
        Sample(surface: "消える", sentence: "電気が消える。", note: "dictionary form · has pair"),
        Sample(surface: "静かな", sentence: "静かな部屋が好きです。", note: "na-adjective"),
        Sample(surface: "ここ", sentence: "ここで待ってください。", note: "kana word · one option"),
    ]

    private enum Presentation: Int, CaseIterable {
        case sheet
        case inline

        var title: String {
            switch self {
            case .sheet: return "Sheet"
            case .inline: return "Inline"
            }
        }
    }

    private var tuning: FlashcardIslandFlight.Tuning = {
        var tuning = FlashcardIslandFlight.Tuning()
        tuning.showsIslandOutline = true
        return tuning
    }()
    private var presentation: Presentation = .inline
    private var swapStyle: FlashcardComposerView.OptionSwapStyle = .crossfade
    private var dismissesSheetOnCreate = false
    private var selectedSample = 0

    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let inlineComposer = FlashcardComposerView()
    private let inlineContainer = UIView()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Create flashcard flow"
        view.backgroundColor = .systemGroupedBackground

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -40),
        ])

        buildSamples()
        buildInlineComposer()
        buildControls()
        applyPresentation()
    }

    // MARK: - Samples

    private func buildSamples() {
        stack.addArrangedSubview(sectionLabel("WORD"))
        for (index, sample) in Self.samples.enumerated() {
            var config = UIButton.Configuration.gray()
            config.cornerStyle = .large
            config.title = "\(sample.surface)  ·  \(sample.sentence)"
            config.subtitle = sample.note
            config.titleAlignment = .leading
            config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14)
            let button = UIButton(configuration: config)
            button.contentHorizontalAlignment = .leading
            button.addAction(UIAction { [weak self] _ in self?.open(sampleAt: index) }, for: .touchUpInside)
            stack.addArrangedSubview(button)
        }
    }

    private func open(sampleAt index: Int) {
        selectedSample = index
        let sample = Self.samples[index]
        switch presentation {
        case .inline:
            inlineComposer.swapStyle = swapStyle
            inlineComposer.configure(surface: sample.surface, sentence: sample.sentence)
            scrollView.scrollRectToVisible(inlineContainer.convert(inlineContainer.bounds, to: scrollView), animated: true)
        case .sheet:
            let sheet = FlashcardCreateSheetViewController(surface: sample.surface, sentence: sample.sentence)
            sheet.composer.swapStyle = swapStyle
            sheet.onCreate = { [weak self, weak sheet] option, card in
                guard let self else { return }
                let dismisses = self.dismissesSheetOnCreate
                self.launchFlight(option: option, card: card) {
                    if dismisses {
                        sheet?.dismiss(animated: true)
                    } else {
                        sheet?.composer.setCreated(true, animated: true)
                    }
                }
            }
            if let controller = sheet.sheetPresentationController {
                controller.detents = [.medium(), .large()]
                controller.prefersGrabberVisible = true
                controller.applySolidNonLargeBackground(.systemGroupedBackground)
            }
            present(sheet, animated: true)
        }
    }

    private func buildInlineComposer() {
        inlineContainer.addSubview(inlineComposer)
        inlineComposer.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            inlineComposer.topAnchor.constraint(equalTo: inlineContainer.topAnchor, constant: 8),
            inlineComposer.leadingAnchor.constraint(equalTo: inlineContainer.leadingAnchor),
            inlineComposer.trailingAnchor.constraint(equalTo: inlineContainer.trailingAnchor),
            inlineComposer.bottomAnchor.constraint(equalTo: inlineContainer.bottomAnchor, constant: -8),
        ])
        inlineComposer.onCreate = { [weak self] option, _, card in
            self?.launchFlight(option: option, card: card) {
                self?.inlineComposer.setCreated(true, animated: true)
            }
        }
        let sample = Self.samples[selectedSample]
        inlineComposer.configure(surface: sample.surface, sentence: sample.sentence)
        stack.addArrangedSubview(inlineContainer)
    }

    private func launchFlight(option: FlashcardFormOption, card: UIView, onFlightStart: @escaping () -> Void) {
        FlashcardIslandFlight.shared.launch(
            from: card,
            title: "Created flashcard",
            word: option.headword,
            tuning: tuning,
            onFlightStart: onFlightStart
        )
    }

    // MARK: - Controls

    private func buildControls() {
        stack.addArrangedSubview(sectionLabel("PRESENTATION"))
        stack.addArrangedSubview(segmented(Presentation.allCases.map(\.title), selected: presentation.rawValue) { [weak self] index in
            self?.presentation = Presentation(rawValue: index) ?? .sheet
            self?.applyPresentation()
        })
        stack.addArrangedSubview(toggleRow("Dismiss sheet on create", isOn: dismissesSheetOnCreate) { [weak self] isOn in
            self?.dismissesSheetOnCreate = isOn
        })

        stack.addArrangedSubview(sectionLabel("OPTION SWAP"))
        stack.addArrangedSubview(segmented(FlashcardComposerView.OptionSwapStyle.allCases.map(\.title), selected: swapStyle.rawValue) { [weak self] index in
            guard let self else { return }
            self.swapStyle = FlashcardComposerView.OptionSwapStyle(rawValue: index) ?? .crossfade
            self.inlineComposer.swapStyle = self.swapStyle
        })

        stack.addArrangedSubview(sectionLabel("ARRIVAL"))
        stack.addArrangedSubview(toggleRow("Outline island rect", isOn: tuning.showsIslandOutline) { [weak self] isOn in
            self?.tuning.showsIslandOutline = isOn
        })

        stack.addArrangedSubview(sectionLabel("FLIGHT"))
        stack.addArrangedSubview(slider("Duration (s)", min: 0.3, max: 1.6, value: Float(tuning.duration), format: "%.2f") { [weak self] in
            self?.tuning.duration = TimeInterval($0)
        })
        stack.addArrangedSubview(slider("Anticipation (s)", min: 0, max: 0.4, value: Float(tuning.anticipation), format: "%.2f") { [weak self] in
            self?.tuning.anticipation = TimeInterval($0)
        })
        stack.addArrangedSubview(slider("Arc swing (pt)", min: -220, max: 220, value: Float(tuning.arcSwing), format: "%.0f") { [weak self] in
            self?.tuning.arcSwing = CGFloat($0)
        })
        stack.addArrangedSubview(slider("End scale", min: 0.02, max: 0.5, value: Float(tuning.endScale), format: "%.2f") { [weak self] in
            self?.tuning.endScale = CGFloat($0)
        })
        stack.addArrangedSubview(slider("Spin (°)", min: -90, max: 90, value: Float(tuning.spinDegrees), format: "%.0f") { [weak self] in
            self?.tuning.spinDegrees = CGFloat($0)
        })
        stack.addArrangedSubview(slider("Jitter (%)", min: 0, max: 100, value: Float(tuning.jitter * 100), format: "%.0f") { [weak self] in
            self?.tuning.jitter = CGFloat($0) / 100
        })
        stack.addArrangedSubview(slider("Toast hold (s)", min: 0.4, max: 3.5, value: Float(tuning.toastHold), format: "%.1f") { [weak self] in
            self?.tuning.toastHold = TimeInterval($0)
        })
    }

    private func applyPresentation() {
        inlineContainer.isHidden = presentation != .inline
    }

    // MARK: - Control helpers

    private func sectionLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .secondaryLabel
        return label
    }

    private func segmented(_ titles: [String], selected: Int, onChange: @escaping (Int) -> Void) -> UISegmentedControl {
        let control = UISegmentedControl(items: titles)
        control.selectedSegmentIndex = selected
        control.addAction(UIAction { action in
            guard let control = action.sender as? UISegmentedControl else { return }
            onChange(control.selectedSegmentIndex)
        }, for: .valueChanged)
        return control
    }

    private func toggleRow(_ title: String, isOn: Bool, onChange: @escaping (Bool) -> Void) -> UIStackView {
        let label = UILabel()
        label.text = title
        label.font = .preferredFont(forTextStyle: .subheadline)
        let toggle = UISwitch()
        toggle.isOn = isOn
        toggle.addAction(UIAction { _ in onChange(toggle.isOn) }, for: .valueChanged)
        let row = UIStackView(arrangedSubviews: [label, toggle])
        row.axis = .horizontal
        row.alignment = .center
        return row
    }

    private func slider(
        _ title: String,
        min: Float,
        max: Float,
        value: Float,
        format: String,
        onChange: @escaping (Float) -> Void
    ) -> UIStackView {
        let slider = UISlider()
        slider.minimumValue = min
        slider.maximumValue = max
        slider.value = value
        slider.addAction(UIAction { _ in onChange(slider.value) }, for: .valueChanged)
        return ExperimentSliderRow.make(title: title, slider: slider, format: format)
    }
}

// MARK: - Sheet

/// Stands in for the dictionary sheet: a sentence header with the composer below.
final class FlashcardCreateSheetViewController: UIViewController {

    let composer = FlashcardComposerView()
    var onCreate: ((FlashcardFormOption, FlashcardPreviewCardView) -> Void)?

    private let surface: String
    private let sentence: String

    init(surface: String, sentence: String) {
        self.surface = surface
        self.sentence = sentence
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground

        let sentenceLabel = UILabel()
        sentenceLabel.numberOfLines = 0
        let text = NSMutableAttributedString(string: sentence, attributes: [
            .font: UIFont.systemFont(ofSize: 20, weight: .regular),
            .foregroundColor: UIColor.secondaryLabel,
        ])
        let range = (sentence as NSString).range(of: surface)
        if range.location != NSNotFound {
            text.addAttributes([
                .foregroundColor: UIColor.label,
                .underlineStyle: NSUnderlineStyle.thick.rawValue,
                .underlineColor: UIColor.systemYellow,
            ], range: range)
        }
        sentenceLabel.attributedText = text

        composer.configure(surface: surface, sentence: sentence)
        composer.onCreate = { [weak self] option, _, card in
            self?.onCreate?(option, card)
        }

        let stack = UIStackView(arrangedSubviews: [sentenceLabel, composer])
        stack.axis = .vertical
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 28),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
        ])
    }
}
