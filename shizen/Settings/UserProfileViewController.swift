//
//  UserProfileViewController.swift
//  shizen
//
//  Signed-in account: identity, Dialogue level, progress stats, log out, and account deletion.
//  The plan, Clip Level, Saved Clips, and New Cards per Day live one level up, in Settings.
//

import UIKit

final class UserProfileViewController: UIViewController {

    private nonisolated enum Section: Hashable, Sendable {
        case account
        case progress
        case levels
        case logOut
        case deleteAccount
        case hana

        var title: String? {
            switch self {
            case .account: return "Account"
            case .progress: return "Progress"
            case .levels: return "Listening Levels"
            case .logOut, .deleteAccount, .hana: return nil
            }
        }
    }

    private nonisolated enum Item: Hashable, Sendable {
        case identity(title: String, subtitle: String)
        /// The Dialogue tab's lesson track (N5–N3). Tap to change it.
        case dialogueLevel(title: String)
        case stats(stars: Int, scenes: Int, days: Int?)
        case level(Int, completed: Int, total: Int, stars: Int)
        case logOut
        case deleteAccount
        case hana
    }

    /// Cell margin (16), extra row inset, badge (44) and gap (14), so level separators start under the text.
    private static let levelSeparatorInset: CGFloat = 16 + ProfileProgressStyle.levelRowExtraInset + 44 + 14

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    private var deletionOverlay: UIView?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Profile"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemGroupedBackground
        configureCollectionView()
        configureDataSource()
        applySnapshot()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(progressDidChange),
            name: DialogueProgressStore.didChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(dialogueLevelDidChange),
            name: DialogueLessonTrack.didChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(authUserDidChange),
            name: AuthService.userDidChangeNotification,
            object: nil
        )
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applySnapshot()
    }

    // MARK: - Collection view

    private func configureCollectionView() {
        let layout = UICollectionViewCompositionalLayout { [weak self] index, environment in
            var config = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
            let sectionID = self?.dataSource?.sectionIdentifier(for: index)
            let hasHeader = sectionID?.title != nil
            config.headerMode = hasHeader ? .supplementary : .none
            switch sectionID {
            case .progress, .hana:
                config.backgroundColor = .clear
                config.showsSeparators = false
            case .levels:
                config.itemSeparatorHandler = { _, separator in
                    var separator = separator
                    separator.topSeparatorInsets.leading = Self.levelSeparatorInset
                    separator.bottomSeparatorInsets.leading = Self.levelSeparatorInset
                    return separator
                }
            default:
                break
            }
            let section = NSCollectionLayoutSection.list(using: config, layoutEnvironment: environment)
            guard hasHeader else { return section }
            let header = NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1.0),
                    heightDimension: .absolute(32)
                ),
                elementKind: UICollectionView.elementKindSectionHeader,
                alignment: .top
            )
            section.boundarySupplementaryItems = [header]
            return section
        }

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .systemGroupedBackground
        collectionView.delegate = self
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func configureDataSource() {
        let cellRegistration = UICollectionView.CellRegistration<UICollectionViewListCell, Item> {
            [weak self] cell, _, item in
            self?.configure(cell: cell, for: item)
        }

        let headerRegistration = UICollectionView.SupplementaryRegistration<SettingsSectionHeaderView>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] header, _, indexPath in
            guard let title = self?.dataSource.sectionIdentifier(for: indexPath.section)?.title else { return }
            header.configure(title: title)
        }

        dataSource = UICollectionViewDiffableDataSource<Section, Item>(
            collectionView: collectionView
        ) { collectionView, indexPath, item in
            collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: item)
        }

        dataSource.supplementaryViewProvider = { collectionView, kind, indexPath in
            guard kind == UICollectionView.elementKindSectionHeader else { return nil }
            return collectionView.dequeueConfiguredReusableSupplementary(
                using: headerRegistration,
                for: indexPath
            )
        }
    }

    private func configure(cell: UICollectionViewListCell, for item: Item) {
        switch item {
        case .identity(let title, let subtitle):
            SettingsMenuStyle.apply(
                to: cell,
                title: title,
                subtitle: subtitle,
                symbolName: "person.crop.circle",
                accessories: []
            )

        case .dialogueLevel(let title):
            SettingsMenuStyle.apply(
                to: cell,
                title: "Dialogue Level",
                subtitle: nil,
                symbolName: "bubble.left.and.bubble.right",
                accessories: [.label(text: title), .disclosureIndicator()]
            )

        case .stats(let stars, let scenes, let days):
            cell.contentConfiguration = ProfileStatsContentConfiguration(
                stars: stars,
                scenesCompleted: scenes,
                daysSinceJoining: days
            )
            cell.accessories = []
            cell.backgroundConfiguration = .clear()

        case .level(let level, let completed, let total, let stars):
            cell.contentConfiguration = ProfileLevelContentConfiguration(
                level: level,
                completed: completed,
                total: total,
                stars: stars
            )
            cell.accessories = []
            cell.backgroundConfiguration = UIBackgroundConfiguration.listGroupedCell()

        case .logOut:
            SettingsMenuStyle.apply(
                to: cell,
                title: "Log Out",
                subtitle: nil,
                symbolName: "rectangle.portrait.and.arrow.right",
                accessories: []
            )
            if var content = cell.contentConfiguration as? UIListContentConfiguration {
                content.textProperties.color = .systemRed
                content.imageProperties.tintColor = .systemRed
                cell.contentConfiguration = content
            }

        case .deleteAccount:
            SettingsMenuStyle.apply(
                to: cell,
                title: "Delete Account",
                subtitle: nil,
                symbolName: "trash",
                accessories: []
            )
            if var content = cell.contentConfiguration as? UIListContentConfiguration {
                content.textProperties.color = .systemRed
                content.imageProperties.tintColor = .systemRed
                cell.contentConfiguration = content
            }

        case .hana:
            cell.contentConfiguration = ProfileHanaContentConfiguration()
            cell.accessories = []
            cell.backgroundConfiguration = .clear()
        }
    }

    private func applySnapshot() {
        guard dataSource != nil else { return }
        let account = AuthService.shared.account

        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        let tracks = ProfileProgressSummary.tracks()
        var sections: [Section] = [.account, .progress]
        if !tracks.isEmpty { sections.append(.levels) }
        sections += [.logOut, .deleteAccount, .hana]
        snapshot.appendSections(sections)
        snapshot.appendItems(
            [
                .identity(title: account.title, subtitle: account.subtitle),
                .dialogueLevel(title: DialogueLessonTrack.current.title),
            ],
            toSection: .account
        )

        let stats = ProfileProgressSummary.stats(tracks: tracks)
        snapshot.appendItems([.stats(
            stars: stats.stars,
            scenes: stats.scenesCompleted,
            days: stats.daysSinceJoining
        )], toSection: .progress)
        if !tracks.isEmpty {
            snapshot.appendItems(
                tracks.map { .level($0.level, completed: $0.completed, total: $0.total, stars: $0.stars) },
                toSection: .levels
            )
        }
        snapshot.appendItems([.logOut], toSection: .logOut)
        snapshot.appendItems([.deleteAccount], toSection: .deleteAccount)
        snapshot.appendItems([.hana], toSection: .hana)

        dataSource.apply(snapshot, animatingDifferences: view.window != nil)
    }

    // MARK: - Updates

    @objc private func progressDidChange() {
        applySnapshot()
    }

    @objc private func dialogueLevelDidChange() {
        applySnapshot()
    }

    @objc private func authUserDidChange() {
        if AuthService.shared.account.isSignedIn {
            applySnapshot()
        } else {
            popIfVisible()
        }
    }

    private func popIfVisible() {
        guard navigationController?.topViewController === self else { return }
        navigationController?.popViewController(animated: true)
    }

    // MARK: - Dialogue level

    private func chooseDialogueLevel(sourceView: UIView?) {
        let current = DialogueLessonTrack.current
        let sheet = UIAlertController(
            title: "Dialogue Level",
            message: "The lessons your Dialogue tab shows.",
            preferredStyle: .actionSheet
        )
        for track in DialogueLessonTrack.allCases {
            let title = track == current ? "\(track.title) ✓" : track.title
            sheet.addAction(UIAlertAction(title: title, style: .default) { _ in
                // `DialogueLessonTrack.didChangeNotification` refreshes the row.
                DialogueLessonTrack.current = track
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if let popover = sheet.popoverPresentationController, let sourceView {
            popover.sourceView = sourceView
            popover.sourceRect = sourceView.bounds
        }
        present(sheet, animated: true)
    }

    // MARK: - Log out

    private func confirmLogOut() {
        let alert = UIAlertController(
            title: "Log out?",
            message: "You can sign in again anytime.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Log Out", style: .destructive) { [weak self] _ in
            do {
                try AuthService.shared.signOut()
                self?.popIfVisible()
            } catch {
                let failure = UIAlertController(
                    title: "Couldn’t log out",
                    message: error.localizedDescription,
                    preferredStyle: .alert
                )
                failure.addAction(UIAlertAction(title: "OK", style: .default))
                self?.present(failure, animated: true)
            }
        })
        present(alert, animated: true)
    }

    // MARK: - Delete account

    private func confirmDeleteAccount() {
        let alert = UIAlertController(
            title: "Delete your account?",
            message: "This permanently deletes your account and everything saved to it, including your progress, flashcards, and saved clips. It can’t be undone. You’ll confirm with \(Self.providerName) first.\n\nDeleting your account doesn’t cancel your subscription. To stop being charged, cancel it in your App Store subscriptions.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Manage Subscription", style: .default) { [weak self] _ in
            self?.openSubscriptionManagement()
        })
        alert.addAction(UIAlertAction(title: "Delete Account", style: .destructive) { [weak self] _ in
            self?.deleteAccount()
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }

    private static var providerName: String {
        switch AuthService.shared.signInProvider {
        case .apple: "Apple"
        case .google: "Google"
        case .email: "your password"
        case nil: "your sign-in"
        }
    }

    /// Apple's manage-subscriptions sheet, or the App Store's subscriptions page without RevenueCat.
    private func openSubscriptionManagement() {
        Task {
            do {
                try await SubscriptionService.showManageSubscriptions()
            } catch {
                let alert = UIAlertController(
                    title: "Couldn't open subscriptions",
                    message: error.localizedDescription,
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                present(alert, animated: true)
            }
        }
    }

    private func deleteAccount() {
        setDeletionInProgress(true)
        Task {
            do {
                try await AuthService.shared.deleteAccount(presenting: self)
                setDeletionInProgress(false)
                popIfVisible()
            } catch AuthServiceError.canceled {
                setDeletionInProgress(false)
            } catch {
                setDeletionInProgress(false)
                let failure = UIAlertController(
                    title: "Couldn’t delete account",
                    message: error.localizedDescription,
                    preferredStyle: .alert
                )
                failure.addAction(UIAlertAction(title: "OK", style: .default))
                present(failure, animated: true)
            }
        }
    }

    /// Blocks the screen, back button included, while deletion runs. A subview rather than a
    /// presented alert, so the Apple or Google sign-in sheet can still present from here.
    private func setDeletionInProgress(_ inProgress: Bool) {
        navigationController?.isModalInPresentation = inProgress
        guard inProgress else {
            deletionOverlay?.removeFromSuperview()
            deletionOverlay = nil
            return
        }
        guard deletionOverlay == nil else { return }
        let host: UIView = navigationController?.view ?? view

        let overlay = UIView()
        overlay.translatesAutoresizingMaskIntoConstraints = false
        overlay.backgroundColor = UIColor.black.withAlphaComponent(0.35)

        let spinner = UIActivityIndicatorView(style: .large)
        spinner.color = .white
        spinner.startAnimating()
        let label = UILabel()
        label.text = "Deleting account…"
        label.font = .preferredFont(forTextStyle: .headline)
        label.textColor = .white
        let stack = UIStackView(arrangedSubviews: [spinner, label])
        stack.axis = .vertical
        stack.spacing = 12
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(stack)
        overlay.isAccessibilityElement = true
        overlay.accessibilityLabel = label.text
        overlay.accessibilityTraits = .updatesFrequently

        host.addSubview(overlay)
        NSLayoutConstraint.activate([
            overlay.topAnchor.constraint(equalTo: host.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            overlay.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            stack.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: overlay.centerYAnchor),
        ])
        deletionOverlay = overlay
        UIAccessibility.post(notification: .screenChanged, argument: overlay)
    }
}

extension UserProfileViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        switch dataSource.itemIdentifier(for: indexPath) {
        case .dialogueLevel, .logOut, .deleteAccount: true
        default: false
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        switch dataSource.itemIdentifier(for: indexPath) {
        case .dialogueLevel:
            chooseDialogueLevel(sourceView: collectionView.cellForItem(at: indexPath))
        case .logOut:
            confirmLogOut()
        case .deleteAccount:
            confirmDeleteAccount()
        default:
            break
        }
    }
}
