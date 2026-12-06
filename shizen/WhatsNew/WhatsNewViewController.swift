//
//  WhatsNewViewController.swift
//  shizen
//
//  Feature changelog page sheet. Continue or close records last-seen (unless preview).
//

import UIKit

final class WhatsNewViewController: UIViewController {
    var onContinue: (() -> Void)?
    var onClose: (() -> Void)?

    private let release: WhatsNewChangelog.Release
    private let version: AppVersion

    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let continueButton = PrimaryButton(type: .system)

    init(release: WhatsNewChangelog.Release, version: AppVersion) {
        self.release = release
        self.version = version
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ExperimentPalette.pageBackground
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .close,
            primaryAction: UIAction { [weak self] _ in
                self?.onClose?()
            }
        )
        navigationItem.leftBarButtonItem?.accessibilityLabel = "Close"

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        stack.axis = .vertical
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        scrollView.addSubview(stack)

        stack.addArrangedSubview(makeHeader())
        for item in release.displayItems {
            stack.addArrangedSubview(WhatsNewItemRow(item: item))
        }

        continueButton.primaryStyle = .yellow
        continueButton.setTitle("Continue", for: .normal)
        continueButton.accessibilityLabel = "Continue"
        continueButton.addAction(UIAction { [weak self] _ in
            self?.onContinue?()
        }, for: .touchUpInside)
        view.addSubview(continueButton)

        let content = scrollView.contentLayoutGuide
        let frame = scrollView.frameLayoutGuide
        NSLayoutConstraint.activate([
            continueButton.leadingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.leadingAnchor,
                constant: PrimaryButton.horizontalInset
            ),
            continueButton.trailingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.trailingAnchor,
                constant: -PrimaryButton.horizontalInset
            ),
            continueButton.bottomAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.bottomAnchor,
                constant: -12
            ),
            continueButton.heightAnchor.constraint(equalToConstant: PrimaryButton.preferredHeight),

            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: continueButton.topAnchor, constant: -16),

            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: frame.widthAnchor, constant: -40),
        ])
    }

    private func makeHeader() -> UIView {
        let title = UILabel()
        title.text = "What's New"
        title.font = UIFontMetrics(forTextStyle: .largeTitle)
            .scaledFont(for: .systemFont(ofSize: 34, weight: .bold))
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 0
        title.accessibilityTraits = .header

        let subtitle = UILabel()
        subtitle.text = "Version \(version.featureKey)"
        subtitle.font = .preferredFont(forTextStyle: .subheadline)
        subtitle.adjustsFontForContentSizeCategory = true
        subtitle.textColor = .secondaryLabel
        subtitle.numberOfLines = 0

        let wrap = UIStackView(arrangedSubviews: [title, subtitle])
        wrap.axis = .vertical
        wrap.spacing = 4
        return wrap
    }
}

private final class WhatsNewItemRow: UIView {
    /// Fits wide 20pt symbols at natural size; square ones stay centered in the column.
    private static let iconColumnWidth: CGFloat = 32

    init(item: WhatsNewChangelog.Item) {
        super.init(frame: .zero)

        let icon = UIImageView()
        let symbol = UIImage.SymbolConfiguration(pointSize: 20, weight: .bold)
        icon.image = UIImage(systemName: item.symbol, withConfiguration: symbol)
            ?? UIImage(systemName: "sparkles", withConfiguration: symbol)
        icon.tintColor = .secondaryLabel
        icon.preferredSymbolConfiguration = symbol
        // Keep each symbol's own aspect ratio (wide glyphs like bubble.left.and.bubble.right
        // were being squashed into a square). Height follows the symbol; width is a fixed
        // column so titles line up, and anything wider than the column scales down to fit.
        icon.contentMode = .scaleAspectFit
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)
        icon.translatesAutoresizingMaskIntoConstraints = false

        let title = UILabel()
        title.text = item.title
        title.font = UIFontMetrics(forTextStyle: .headline)
            .scaledFont(for: .systemFont(ofSize: 17, weight: .semibold))
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 0

        let body = UILabel()
        body.text = item.body
        body.font = .preferredFont(forTextStyle: .subheadline)
        body.adjustsFontForContentSizeCategory = true
        body.textColor = .secondaryLabel
        body.numberOfLines = 0

        let textStack = UIStackView(arrangedSubviews: [title, body])
        textStack.axis = .vertical
        textStack.spacing = 4

        let row = UIStackView(arrangedSubviews: [icon, textStack])
        row.axis = .horizontal
        row.alignment = .top
        row.spacing = 16
        row.translatesAutoresizingMaskIntoConstraints = false
        row.isAccessibilityElement = false
        addSubview(row)
        isAccessibilityElement = true
        accessibilityLabel = [item.title, item.body].filter { !$0.isEmpty }.joined(separator: ". ")

        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: Self.iconColumnWidth),

            row.topAnchor.constraint(equalTo: topAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
