import UIKit

#if DEBUG
/// Debug-only popover with a slider for the clip player's transcript text scale.
final class ClipTextSizeSliderViewController: UIViewController, UIPopoverPresentationControllerDelegate {

    private static let step: CGFloat = 0.10

    /// `isFinal` is true when a drag ends (or Reset), so the host can finish heavier work then.
    private let onChange: (CGFloat, _ isFinal: Bool) -> Void
    private let slider = UISlider()
    private let titleLabel = UILabel()
    private var lastValue: CGFloat

    init(onChange: @escaping (CGFloat, _ isFinal: Bool) -> Void) {
        self.onChange = onChange
        let range = ExperimentSettings.clipTranscriptScaleRange
        let stored = ExperimentSettings.clipTranscriptScale
        lastValue = min(range.upperBound, max(range.lowerBound, stored))
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private static func snapped(_ value: CGFloat) -> CGFloat {
        let range = ExperimentSettings.clipTranscriptScaleRange
        let rounded = (value / step).rounded() * step
        return min(range.upperBound, max(range.lowerBound, rounded))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        titleLabel.font = .preferredFont(forTextStyle: .subheadline)
        titleLabel.textColor = .secondaryLabel

        slider.minimumValue = Float(ExperimentSettings.clipTranscriptScaleRange.lowerBound)
        slider.maximumValue = Float(ExperimentSettings.clipTranscriptScaleRange.upperBound)
        slider.value = Float(lastValue)
        // The thumb tracks the finger. The transcript only hears a new size on a 10% step.
        slider.isContinuous = true
        slider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)
        slider.addTarget(self, action: #selector(sliderReleased), for: [.touchUpInside, .touchUpOutside, .touchCancel])

        let small = UIImageView(image: UIImage(systemName: "textformat.size.smaller"))
        let large = UIImageView(image: UIImage(systemName: "textformat.size.larger"))
        [small, large].forEach {
            $0.tintColor = .secondaryLabel
            $0.setContentHuggingPriority(.required, for: .horizontal)
        }
        let sliderRow = UIStackView(arrangedSubviews: [small, slider, large])
        sliderRow.axis = .horizontal
        sliderRow.alignment = .center
        sliderRow.spacing = 10

        var resetConfig = UIButton.Configuration.plain()
        resetConfig.title = "Reset"
        let reset = UIButton(configuration: resetConfig, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            self.slider.setValue(1, animated: true)
            self.apply(1, isFinal: true)
        })

        let header = UIStackView(arrangedSubviews: [titleLabel, UIView(), reset])
        header.axis = .horizontal
        header.alignment = .center

        let column = UIStackView(arrangedSubviews: [header, sliderRow])
        column.axis = .vertical
        column.spacing = 8
        column.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            column.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            column.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        updateTitle()
    }

    @objc private func sliderChanged() {
        apply(CGFloat(slider.value), isFinal: !slider.isTracking)
    }

    /// Always reports on release, even if the 10% step matches the last live one.
    @objc private func sliderReleased() {
        apply(CGFloat(slider.value), isFinal: true)
    }

    private func apply(_ raw: CGFloat, isFinal: Bool) {
        let value = Self.snapped(raw)
        if isFinal {
            slider.setValue(Float(value), animated: false)
        }
        let changed = abs(value - lastValue) > 0.0001
        guard changed || isFinal else { return }
        lastValue = value
        updateTitle()
        onChange(value, isFinal)
    }

    private func updateTitle() {
        titleLabel.text = "Transcript size · \(Int((lastValue * 100).rounded()))%"
    }

    func adaptivePresentationStyle(
        for controller: UIPresentationController,
        traitCollection: UITraitCollection
    ) -> UIModalPresentationStyle { .none }
}
#endif
