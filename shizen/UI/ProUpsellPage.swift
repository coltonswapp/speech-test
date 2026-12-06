//
//  ProUpsellPage.swift
//  shizen
//
//  A full-page "go Pro" card. The clip feed pages to it after the free clip of the week; a clip
//  link shows it when that clip isn't the free one. One screen tall, like the feed's end page,
//  so a drag on it hands back to the feed.
//

import UIKit

final class ProUpsellPage: UIScrollView {
    /// Tapped "Upgrade to Pro".
    var onUpgrade: (() -> Void)?

    private let messageLabel = UILabel()

    init() {
        super.init(frame: .zero)
        alwaysBounceVertical = true
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never

        let icon = UIImageView(image: UIImage(
            systemName: "crown",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 44, weight: .light)
        ))
        icon.tintColor = .secondaryLabel
        icon.contentMode = .scaleAspectFit

        let title = UILabel()
        title.text = "Keep Watching with Pro"
        let titleStyle = UIFont.preferredFont(forTextStyle: .title2).fontDescriptor
        title.font = UIFont(descriptor: titleStyle.withSymbolicTraits(.traitBold) ?? titleStyle, size: 0)
        title.adjustsFontForContentSizeCategory = true
        title.textAlignment = .center
        title.numberOfLines = 0
        title.accessibilityTraits = .header

        messageLabel.font = .preferredFont(forTextStyle: .body)
        messageLabel.adjustsFontForContentSizeCategory = true
        messageLabel.textColor = .secondaryLabel
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0
        refreshMessage()

        var config: UIButton.Configuration = .prominentGlass()
        config.title = "Upgrade to Pro"
        config.image = UIImage(systemName: "sparkles")
        config.imagePadding = 8
        config.buttonSize = .large
        config.cornerStyle = .capsule
        let upgrade = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            self?.onUpgrade?()
        })

        let stack = UIStackView(arrangedSubviews: [icon, title, messageLabel, upgrade])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        stack.setCustomSpacing(16, after: icon)
        stack.setCustomSpacing(28, after: messageLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            contentLayoutGuide.widthAnchor.constraint(equalTo: frameLayoutGuide.widthAnchor),
            contentLayoutGuide.heightAnchor.constraint(equalTo: frameLayoutGuide.heightAnchor),
            stack.centerYAnchor.constraint(equalTo: contentLayoutGuide.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: contentLayoutGuide.leadingAnchor, constant: 40),
            stack.trailingAnchor.constraint(equalTo: contentLayoutGuide.trailingAnchor, constant: -40),
            upgrade.widthAnchor.constraint(equalTo: stack.widthAnchor),
            title.widthAnchor.constraint(equalTo: stack.widthAnchor),
            messageLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Says when the next free clip arrives, once this week's is spent.
    func refreshMessage() {
        var text = "Upgrade for unlimited clips in the feed, every lesson and scene, and much more."
        if let renewsAt = FreeClipAllowance.currentGrant?.renewsAt {
            let day = renewsAt.formatted(.dateTime.weekday(.wide))
            text += "\n\nYour next free clip arrives \(day)."
        }
        messageLabel.text = text
    }
}

/// A clip that isn't the free one, opened on its own (a link): the upsell, with the paywall a tap
/// away. Upgrading swaps in the clip itself.
final class ProLockedClipViewController: UIViewController {
    private let page = ProUpsellPage()
    private let makeContent: () -> UIViewController

    init(makeContent: @escaping () -> UIViewController) {
        self.makeContent = makeContent
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ExperimentPalette.pageBackground
        page.translatesAutoresizingMaskIntoConstraints = false
        page.onUpgrade = { [weak self] in
            guard let self else { return }
            ProGate.presentPaywall(from: self, placement: .clip)
        }
        view.addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            page.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(membershipDidChange),
            name: ProMembership.didChangeNotification,
            object: nil
        )
    }

    @objc private func membershipDidChange() {
        guard ProGate.isUnlocked, page.superview != nil else { return }
        page.removeFromSuperview()
        let content = makeContent()
        addChild(content)
        content.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content.view)
        NSLayoutConstraint.activate([
            content.view.topAnchor.constraint(equalTo: view.topAnchor),
            content.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            content.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            content.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        content.didMove(toParent: self)
        navigationItem.title = content.navigationItem.title
        navigationItem.rightBarButtonItems = content.navigationItem.rightBarButtonItems
    }
}
