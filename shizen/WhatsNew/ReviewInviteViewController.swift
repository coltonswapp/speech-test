//
//  ReviewInviteViewController.swift
//  shizen
//
//  Review invite page sheet. First visit: Continue triggers StoreKit requestReview
//  (a no-op in TestFlight) and the button becomes Write a review in-session.
//  Later feature updates still show this screen unless they tapped Write a review.
//  Write a review opens the App Store product page when an ID is configured.
//  No star control; quotes render only when provided.
//

import StoreKit
import UIKit

final class ReviewInviteViewController: UIViewController {
    var onClose: (() -> Void)?

    private let quotes: [WhatsNewChangelog.ReviewQuote]
    private let isPreview: Bool

    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    private let quotesScroll = UIScrollView()
    private let quotesStack = UIStackView()
    private let primaryButton = PrimaryButton(type: .system)

    private var hasRequestedReviewThisSession = false
    private var didMarkShown = false
    /// Captured before incrementing `shownCount`, so the first visit stays on Continue.
    private var sawReviewBeforeThisAppearance = false

    init(quotes: [WhatsNewChangelog.ReviewQuote], isPreview: Bool) {
        self.quotes = quotes
        self.isPreview = isPreview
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
                self?.closeTapped()
            }
        )
        navigationItem.leftBarButtonItem?.accessibilityLabel = "Close"
        sawReviewBeforeThisAppearance = !isPreview && WhatsNewStore.shownCount > 0

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        stack.axis = .vertical
        stack.spacing = 24
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        scrollView.addSubview(stack)

        stack.addArrangedSubview(makeHeader())
        if !quotes.isEmpty {
            stack.addArrangedSubview(makeHanaRow())
            stack.setCustomSpacing(16, after: stack.arrangedSubviews.last!)
            stack.addArrangedSubview(makeQuotesSection())
        }

        primaryButton.primaryStyle = .yellow
        primaryButton.addAction(UIAction { [weak self] _ in
            self?.primaryTapped()
        }, for: .touchUpInside)

        let actions = UIStackView(arrangedSubviews: [primaryButton])
        actions.axis = .vertical
        actions.spacing = 8
        actions.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(actions)

        let content = scrollView.contentLayoutGuide
        let frame = scrollView.frameLayoutGuide
        NSLayoutConstraint.activate([
            actions.leadingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.leadingAnchor,
                constant: PrimaryButton.horizontalInset
            ),
            actions.trailingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.trailingAnchor,
                constant: -PrimaryButton.horizontalInset
            ),
            actions.bottomAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.bottomAnchor,
                constant: -12
            ),
            primaryButton.heightAnchor.constraint(equalToConstant: PrimaryButton.preferredHeight),

            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: actions.topAnchor, constant: -16),

            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: frame.widthAnchor, constant: -40),
        ])

        applyPrimaryKind()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didMarkShown else { return }
        didMarkShown = true
        if !isPreview {
            WhatsNewStore.markReviewShown()
        }
    }

    // MARK: - Header / quotes

    private func makeHeader() -> UIView {
        let title = UILabel()
        title.text = "How's it going?"
        title.font = UIFontMetrics(forTextStyle: .title1)
            .scaledFont(for: .systemFont(ofSize: 28, weight: .bold))
        title.adjustsFontForContentSizeCategory = true
        title.textAlignment = .center
        title.numberOfLines = 0
        title.accessibilityTraits = .header

        let subtitle = UILabel()
        subtitle.text = "If you have a moment, we'd love to hear how Shizen is working for you."
        subtitle.font = .preferredFont(forTextStyle: .subheadline)
        subtitle.adjustsFontForContentSizeCategory = true
        subtitle.textColor = .secondaryLabel
        subtitle.textAlignment = .center
        subtitle.numberOfLines = 0

        let wrap = UIStackView(arrangedSubviews: [title, subtitle])
        wrap.axis = .vertical
        wrap.spacing = 8
        wrap.alignment = .fill
        return wrap
    }

    /// Hana from onboarding, introducing the quotes in a chat bubble.
    private func makeHanaRow() -> UIView {
        let hana = TutorChatView.makeMascot()
        hana.set(MascotPreset.happy.expression, animated: false)
        hana.isAccessibilityElement = false
        hana.translatesAutoresizingMaskIntoConstraints = false

        // Two lines, stacked like consecutive messages in the onboarding chat.
        let bubbles = UIStackView(arrangedSubviews: Self.hanaLines.map {
            TutorChatView.textBubble($0, side: .leading)
        })
        bubbles.axis = .vertical
        bubbles.alignment = .leading
        bubbles.spacing = 6

        let row = UIStackView(arrangedSubviews: [hana, bubbles])
        row.axis = .horizontal
        row.alignment = .bottom
        row.spacing = 8
        NSLayoutConstraint.activate([
            hana.widthAnchor.constraint(equalToConstant: TutorChatView.mascotSize),
            hana.heightAnchor.constraint(equalToConstant: TutorChatView.mascotSize),
        ])

        // Keep the bubble its natural width instead of stretching to the trailing edge.
        let wrap = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: wrap.topAnchor),
            row.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
            row.trailingAnchor.constraint(lessThanOrEqualTo: wrap.trailingAnchor),
        ])
        wrap.isAccessibilityElement = true
        wrap.accessibilityLabel = "Hana: " + Self.hanaLines.joined(separator: " ")
        return wrap
    }

    private static let hanaLines = [
        "Other learners have been leaving the sweetest reviews. Would you add yours?",
        "A quick review helps other learners find us. It'd mean a lot! 🌸",
    ]

    /// The carousel runs edge to edge: it overhangs the 20pt page margin on both sides, and the
    /// cards start inset by that margin, so nothing is cut off at the sheet's padding.
    private func makeQuotesSection() -> UIView {
        let margin: CGFloat = 20
        let container = OverhangContainerView()

        quotesScroll.translatesAutoresizingMaskIntoConstraints = false
        quotesScroll.showsHorizontalScrollIndicator = false
        quotesScroll.alwaysBounceHorizontal = true
        quotesScroll.clipsToBounds = false
        quotesStack.axis = .horizontal
        quotesStack.spacing = 12
        quotesStack.alignment = .fill
        quotesStack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(quotesScroll)
        quotesScroll.addSubview(quotesStack)

        for quote in quotes {
            quotesStack.addArrangedSubview(ReviewQuoteCard(quote: quote))
        }

        let content = quotesScroll.contentLayoutGuide
        let frame = quotesScroll.frameLayoutGuide
        NSLayoutConstraint.activate([
            quotesScroll.topAnchor.constraint(equalTo: container.topAnchor),
            quotesScroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            quotesScroll.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: -margin),
            quotesScroll.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: margin),

            quotesStack.topAnchor.constraint(equalTo: content.topAnchor),
            quotesStack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: margin),
            quotesStack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -margin),
            quotesStack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            quotesStack.heightAnchor.constraint(equalTo: frame.heightAnchor),
            quotesScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
        ])
        quotesScroll.accessibilityLabel = "Reviews from other people"
        return container
    }

    // MARK: - Primary CTA

    private enum PrimaryKind {
        case requestReview
        case writeReview(URL)
        case dismiss
    }

    private var primaryKind: PrimaryKind {
        let writeURL = AppStoreProduct.writeReviewURL
        if hasRequestedReviewThisSession || sawReviewBeforeThisAppearance {
            if let writeURL { return .writeReview(writeURL) }
            return .dismiss
        }
        return .requestReview
    }

    private func applyPrimaryKind() {
        switch primaryKind {
        case .requestReview, .dismiss:
            primaryButton.setTitle("Continue", for: .normal)
            primaryButton.accessibilityLabel = "Continue"
            primaryButton.isHidden = false
        case .writeReview:
            primaryButton.setTitle("Write a review", for: .normal)
            primaryButton.accessibilityLabel = "Write a review"
            primaryButton.isHidden = false
        }
    }

    private func primaryTapped() {
        switch primaryKind {
        case .requestReview:
            requestReview()
        case .writeReview(let url):
            writeReview(url: url)
        case .dismiss:
            if !isPreview {
                WhatsNewStore.markContinueTapped()
            }
            onClose?()
        }
    }

    private func requestReview() {
        if !isPreview {
            WhatsNewStore.markContinueTapped()
        }
        hasRequestedReviewThisSession = true
        if let scene = view.window?.windowScene {
            AppStore.requestReview(in: scene)
        }
        applyPrimaryKind()
    }

    private func writeReview(url: URL) {
        if !isPreview {
            WhatsNewStore.markWriteReviewTapped()
        }
        UIApplication.shared.open(url)
        onClose?()
    }

    private func closeTapped() {
        onClose?()
    }
}

/// Card for an App Store quote. Not instantiated while `reviewQuotes` is empty.
private final class ReviewQuoteCard: UIView {
    init(quote: WhatsNewChangelog.ReviewQuote) {
        super.init(frame: .zero)

        backgroundColor = ExperimentPalette.cardSurface
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = ExperimentPalette.cardBorder.cgColor

        let stars = ReviewStarsView(rating: quote.rating ?? 0)
        stars.isHidden = quote.rating == nil

        let title = UILabel()
        title.text = quote.title
        title.font = UIFontMetrics(forTextStyle: .headline)
            .scaledFont(for: .systemFont(ofSize: 16, weight: .semibold))
        title.adjustsFontForContentSizeCategory = true
        title.numberOfLines = 0
        title.isHidden = (quote.title?.isEmpty ?? true)

        let body = UILabel()
        body.text = quote.body
        body.font = .preferredFont(forTextStyle: .subheadline)
        body.adjustsFontForContentSizeCategory = true
        body.textColor = .secondaryLabel
        body.numberOfLines = 0

        let author = UILabel()
        let source = quote.source.map { " · \($0)" } ?? ""
        author.text = "\(quote.author)\(source)"
        author.font = .preferredFont(forTextStyle: .caption1)
        author.adjustsFontForContentSizeCategory = true
        author.textColor = .tertiaryLabel
        author.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [stars, title, body, author])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 260),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        layer.borderColor = ExperimentPalette.cardBorder.resolvedColor(with: traitCollection).cgColor
    }
}

/// Five stars, `rating` of them filled.
private final class ReviewStarsView: UIStackView {
    static let maxRating = 5

    init(rating: Int) {
        super.init(frame: .zero)
        let filled = min(max(rating, 0), Self.maxRating)
        axis = .horizontal
        spacing = 2
        alignment = .leading
        let config = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        for index in 0..<Self.maxRating {
            let star = UIImageView(image: UIImage(systemName: index < filled ? "star.fill" : "star", withConfiguration: config))
            star.tintColor = index < filled ? .systemYellow : .tertiaryLabel
            star.contentMode = .scaleAspectFit
            star.setContentHuggingPriority(.required, for: .horizontal)
            addArrangedSubview(star)
        }
        // Hug the stars so they don't stretch across the card.
        addArrangedSubview(UIView())
        isAccessibilityElement = true
        accessibilityLabel = "\(filled) out of \(Self.maxRating) stars"
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// Lets touches land on subviews that hang outside its bounds (the edge-to-edge carousel).
private final class OverhangContainerView: UIView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) { return true }
        return subviews.contains { !$0.isHidden && $0.point(inside: convert(point, to: $0), with: event) }
    }
}
