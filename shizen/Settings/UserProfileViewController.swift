//
//  UserProfileViewController.swift
//  shizen
//
//  Signed-in account: identity, progress stats, plan, log out, and account deletion.
//

import UIKit
import RevenueCat

final class UserProfileViewController: UIViewController {

    private nonisolated enum Section: Hashable, Sendable {
        case account
        case progress
        case levels
        case library
        case study
        case membership
        case logOut
        case deleteAccount
        case hana

        var title: String? {
            switch self {
            case .account: return "Account"
            case .progress: return "Progress"
            case .levels: return "Listening Levels"
            case .library: return "Clips"
            case .study: return "Flashcards"
            case .membership: return "Membership"
            case .logOut, .deleteAccount, .hana: return nil
            }
        }
    }

    private nonisolated enum Item: Hashable, Sendable {
        case identity(title: String, subtitle: String)
        case stats(stars: Int, scenes: Int, days: Int?)
        case level(Int, completed: Int, total: Int, stars: Int)
        case feedLevel(Int?)
        case savedClips(count: Int)
        case newCardsPerDay(Int)
        case plan(isPro: Bool)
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
            selector: #selector(savedClipsDidChange),
            name: SavedClipStore.didChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(authUserDidChange),
            name: AuthService.userDidChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(membershipDidChange),
            name: ProMembership.didChangeNotification,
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

        case .feedLevel(let level):
            SettingsMenuStyle.apply(
                to: cell,
                title: "Clip Level",
                subtitle: nil,
                symbolName: "chart.bar",
                accessories: [.label(text: ClipFeedLevel.title(for: level)), .disclosureIndicator()]
            )

        case .savedClips(let count):
            SettingsMenuStyle.apply(
                to: cell,
                title: "Saved Clips",
                subtitle: nil,
                symbolName: "bookmark",
                accessories: [.label(text: "\(count)"), .disclosureIndicator()]
            )

        case .newCardsPerDay(let count):
            SettingsMenuStyle.apply(
                to: cell,
                title: "New Cards per Day",
                subtitle: nil,
                symbolName: "rectangle.stack.badge.plus",
                accessories: [.label(text: "\(count)"), .disclosureIndicator()]
            )

        case .plan(let isPro):
            SettingsMenuStyle.apply(
                to: cell,
                title: "Plan",
                subtitle: Self.canManageSubscription ? "Manage subscription" : (isPro ? nil : "Upgrade or restore"),
                symbolName: "crown",
                accessories: [.label(text: isPro ? "Pro" : "Free"), .disclosureIndicator()]
            )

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
        let levels = levelItems()
        let savedClips = SavedClipStore.shared
        var sections: [Section] = [.account, .progress]
        if !levels.isEmpty { sections.append(.levels) }
        sections += [.library, .study, .membership, .logOut, .deleteAccount, .hana]
        snapshot.appendSections(sections)
        snapshot.appendItems([.identity(title: account.title, subtitle: account.subtitle)], toSection: .account)

        let joined = UserProfileStore.shared.profile?.createdAt ?? AuthService.shared.accountCreationDate
        let scenes = levels.reduce(0) { total, item in
            guard case .level(_, let completed, _, _) = item else { return total }
            return total + completed
        }
        snapshot.appendItems([.stats(
            stars: DialogueProgressStore.shared.totalDisplayedStarCount(),
            scenes: scenes,
            days: joined.map { Self.daysSince($0) }
        )], toSection: .progress)
        if !levels.isEmpty {
            snapshot.appendItems(levels, toSection: .levels)
        }
        snapshot.appendItems([.feedLevel(ClipFeedLevel.level)], toSection: .library)
        if savedClips.isAvailable {
            snapshot.appendItems([.savedClips(count: savedClips.count)], toSection: .library)
        }
        snapshot.appendItems([.newCardsPerDay(VocabReviewSettings.newCardsPerDay)], toSection: .study)
        snapshot.appendItems([.plan(isPro: ProMembership.isPro)], toSection: .membership)
        snapshot.appendItems([.logOut], toSection: .logOut)
        snapshot.appendItems([.deleteAccount], toSection: .deleteAccount)
        snapshot.appendItems([.hana], toSection: .hana)

        dataSource.apply(snapshot, animatingDifferences: view.window != nil)
    }

    /// Uses the cached lesson index only. Tracks with no playable scenes are left out.
    private func levelItems() -> [Item] {
        guard let index = ContentCMSClient.cachedDialogueLessonIndex() else { return [] }
        return DialogueLessonTrack.allCases.compactMap { track in
            let progress = LessonUnitSectionBuilder.trackProgress(
                from: index,
                track: track,
                progress: DialogueProgressStore.shared
            )
            guard progress.totalScenes > 0 else { return nil }
            return .level(
                track.rawValue,
                completed: progress.completedScenes,
                total: progress.totalScenes,
                stars: progress.stars
            )
        }
    }

    private static func daysSince(_ date: Date, now: Date = Date()) -> Int {
        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: date),
            to: calendar.startOfDay(for: now)
        ).day ?? 0
        return max(days, 0)
    }

    // MARK: - Updates

    @objc private func progressDidChange() {
        applySnapshot()
    }

    @objc private func savedClipsDidChange() {
        applySnapshot()
    }

    @objc private func membershipDidChange() {
        // The plan row's identity doesn't change with its subtitle, so reconfigure it as well.
        guard dataSource != nil else { return }
        applySnapshot()
        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems(snapshot.itemIdentifiers(inSection: .membership))
        dataSource.apply(snapshot, animatingDifferences: false)
    }

    // MARK: - Subscription

    /// Apple's manage-subscriptions sheet (change plan, cancel) for anyone who has had Pro.
    private static var canManageSubscription: Bool {
        SubscriptionService.isConfigured && ProMembership.state != .none
    }

    /// Upgrade (no current plan), Manage (anyone who has had one), and Restore.
    private func showPlanOptions(sourceView: UIView?) {
        let sheet = UIAlertController(title: "Plan", message: nil, preferredStyle: .actionSheet)
        if !ProMembership.isEntitled {
            sheet.addAction(UIAlertAction(title: "Upgrade to Pro", style: .default) { [weak self] _ in
                guard let self else { return }
                ProGate.presentUpgrade(from: self, placement: .profile)
            })
        }
        if Self.canManageSubscription {
            sheet.addAction(UIAlertAction(title: "Manage Subscription", style: .default) { [weak self] _ in
                self?.showManageSubscriptions()
            })
        }
        sheet.addAction(UIAlertAction(title: "Restore Purchases", style: .default) { [weak self] _ in
            self?.restorePurchases()
        })
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if let popover = sheet.popoverPresentationController, let sourceView {
            popover.sourceView = sourceView
            popover.sourceRect = sourceView.bounds
        }
        present(sheet, animated: true)
    }

    private func restorePurchases() {
        Task {
            let title: String
            var message: String?
            do {
                let restored = try await PaywallProviders.live().restorePurchases()
                Analytics.track(.restoreCompleted, ["result": restored ? "restored" : "nothing", "source": "profile"])
                // RevenueCat's restore updates `ProMembership`, which refreshes the plan row.
                if restored {
                    title = "Purchases restored"
                } else {
                    title = "Nothing to restore"
                    message = "No active subscription was found for this Apple ID."
                }
            } catch {
                Analytics.track(.restoreCompleted, ["result": "failed", "source": "profile"])
                title = "Restore failed"
                message = error.localizedDescription
            }
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        }
    }

    private func showManageSubscriptions() {
        guard Self.canManageSubscription else { return }
        Task {
            do {
                try await Purchases.shared.showManageSubscriptions()
            } catch {
                let alert = UIAlertController(
                    title: "Couldn't open subscriptions",
                    message: error.localizedDescription,
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                present(alert, animated: true)
            }
            // Picks up a cancel or plan change made in the sheet.
            await SubscriptionService.refresh()
        }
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

    // MARK: - Settings

    private func chooseFeedLevel(sourceView: UIView?) {
        let current = ClipFeedLevel.level
        let sheet = UIAlertController(
            title: "Clip Level",
            message: "Your clip feed shows clips at this level first. Once you’ve watched them all, it moves on to the next level up.",
            preferredStyle: .actionSheet
        )
        let choices: [Int?] = ClipFeedLevel.options + [nil]
        for option in choices {
            let name = ClipFeedLevel.title(for: option)
            sheet.addAction(UIAlertAction(title: option == current ? "\(name) ✓" : name, style: .default) { [weak self] _ in
                ClipFeedLevel.setLevel(option, reason: "profile")
                self?.applySnapshot()
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if let popover = sheet.popoverPresentationController, let sourceView {
            popover.sourceView = sourceView
            popover.sourceRect = sourceView.bounds
        }
        present(sheet, animated: true)
    }

    private func chooseNewCardsPerDay(sourceView: UIView?) {
        let current = VocabReviewSettings.newCardsPerDay
        let sheet = UIAlertController(
            title: "New Cards per Day",
            message: "How many saved words enter review each day. Due reviews always come first.",
            preferredStyle: .actionSheet
        )
        for option in VocabReviewSettings.newCardsPerDayOptions {
            let title = option == current ? "\(option) ✓" : "\(option)"
            sheet.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                VocabReviewSettings.newCardsPerDay = option
                self?.applySnapshot()
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if let popover = sheet.popoverPresentationController, let sourceView {
            popover.sourceView = sourceView
            popover.sourceRect = sourceView.bounds
        }
        present(sheet, animated: true)
    }

    private func confirmLogOut() {
        let alert = UIAlertController(
            title: "Log out?",
            message: "You can sign in again with Apple or Google.",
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
        case nil: "your sign-in"
        }
    }

    /// RevenueCat's manage sheet when there's a plan to manage, otherwise the App Store's subscriptions page.
    private func openSubscriptionManagement() {
        if Self.canManageSubscription {
            showManageSubscriptions()
        } else if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
            UIApplication.shared.open(url)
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
        case .logOut, .deleteAccount, .savedClips, .newCardsPerDay, .feedLevel, .plan: true
        default: false
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        switch dataSource.itemIdentifier(for: indexPath) {
        case .logOut:
            confirmLogOut()
        case .deleteAccount:
            confirmDeleteAccount()
        case .newCardsPerDay:
            chooseNewCardsPerDay(sourceView: collectionView.cellForItem(at: indexPath))
        case .feedLevel:
            chooseFeedLevel(sourceView: collectionView.cellForItem(at: indexPath))
        case .plan:
            showPlanOptions(sourceView: collectionView.cellForItem(at: indexPath))
        case .savedClips:
            navigationController?.pushViewController(
                ClipQueryListViewController(query: .saved),
                animated: true
            )
        default:
            break
        }
    }
}
