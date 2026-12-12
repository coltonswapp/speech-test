//
//  SavedVocabularyListViewController.swift
//  shizen
//
//  Words in a saved-vocabulary folder, with a pinned yellow Review CTA and a
//  lighter "Practice recall" action underneath.
//

import UIKit

final class SavedVocabularyListViewController: UIViewController {

    private let folderID: String
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private var items: [SavedVocabularyItem] = []

    private let emptyView = UIView()
    private let emptyLabel: UILabel = {
        let label = UILabel()
        label.text = "No saved words yet.\nSave a word from the dictionary to see it here."
        label.font = .preferredFont(forTextStyle: .body)
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let actionBar = UIView()
    /// The action bar shapes the list's soft bottom edge, so rows scroll under the buttons
    /// instead of stopping at an opaque bar (clip player transport pattern).
    private let actionBarEdgeInteraction: UIScrollEdgeElementContainerInteraction = {
        let interaction = UIScrollEdgeElementContainerInteraction()
        interaction.edge = .bottom
        return interaction
    }()
    private let reviewButton = PrimaryButton()
    private let recallButton = UIButton(type: .system)

    init(folderID: String = SavedVocabularyStore.inboxID) {
        self.folderID = folderID
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = SavedVocabularyStore.shared.folder(id: folderID)?.name ?? "Saved vocabulary"
        view.backgroundColor = ExperimentPalette.pageBackground
        navigationItem.largeTitleDisplayMode = .never

        setupActionBar()
        setupTableView()
        observeStore()
        reloadItems()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadItems()
    }

    private func setupTableView() {
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = ExperimentPalette.pageBackground
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "WordCell")
        emptyView.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: emptyView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: emptyView.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: emptyView.leadingAnchor, constant: 32),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: emptyView.trailingAnchor, constant: -32),
        ])
        tableView.backgroundView = emptyView
        // Under the action bar: the list now runs full height beneath the buttons.
        view.insertSubview(tableView, at: 0)

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        tableView.bottomEdgeEffect.style = .soft
        tableView.bottomEdgeEffect.isHidden = false
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateActionBarInset()
    }

    /// The list runs under the action bar; this inset lets the last row scroll clear of it.
    private func updateActionBarInset() {
        let overlap = actionBar.isHidden ? 0 : max(0, actionBar.bounds.height - view.safeAreaInsets.bottom)
        guard tableView.contentInset.bottom != overlap else { return }
        tableView.contentInset.bottom = overlap
        tableView.verticalScrollIndicatorInsets.bottom = overlap
    }

    /// Pinned under the list: yellow Review (graded folder session) and a plain-text
    /// "Practice recall" (ungraded, meaning → Japanese) for the same folder.
    private func setupActionBar() {
        actionBar.translatesAutoresizingMaskIntoConstraints = false
        actionBar.backgroundColor = .clear
        actionBar.addInteraction(actionBarEdgeInteraction)
        actionBarEdgeInteraction.scrollView = tableView

        reviewButton.primaryStyle = .yellow
        reviewButton.setTitle("Review", for: .normal)
        reviewButton.addAction(UIAction { [weak self] _ in self?.openReview() }, for: .touchUpInside)

        var recall = UIButton.Configuration.plain()
        recall.title = "Practice recall"
        recall.baseForegroundColor = .secondaryLabel
        recall.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: 15, weight: .semibold)
            return outgoing
        }
        recallButton.configuration = recall
        recallButton.accessibilityHint = "See the meaning and say the Japanese. Doesn't change your review schedule."
        recallButton.addAction(UIAction { [weak self] _ in self?.openRecall() }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [reviewButton, recallButton])
        stack.axis = .vertical
        stack.spacing = 4
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        actionBar.addSubview(stack)
        view.addSubview(actionBar)

        let inset = PrimaryButton.horizontalInset
        NSLayoutConstraint.activate([
            actionBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            actionBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            actionBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stack.topAnchor.constraint(equalTo: actionBar.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -4),
            reviewButton.heightAnchor.constraint(equalToConstant: PrimaryButton.preferredHeight),
            recallButton.heightAnchor.constraint(equalToConstant: 40),
        ] + ContentColumn.horizontalConstraints(for: stack, in: actionBar, inset: inset))
    }

    private func observeStore() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleStoreDidChange),
            name: SavedVocabularyStore.didChangeNotification,
            object: nil
        )
    }

    @objc private func handleStoreDidChange() {
        reloadItems()
    }

    private func reloadItems() {
        title = SavedVocabularyStore.shared.folder(id: folderID)?.name ?? "Saved vocabulary"
        items = SavedVocabularyStore.shared.items(inFolderID: folderID)
        emptyView.isHidden = !items.isEmpty
        actionBar.isHidden = items.isEmpty
        updateActionBarInset()
        tableView.reloadData()
    }

    private func openReview() {
        guard !items.isEmpty else { return }
        let flashcards = FlashcardExperimentViewController(
            title: title ?? "Flashcards",
            mode: .folder(id: folderID)
        )
        navigationController?.pushViewController(flashcards, animated: true)
    }

    private func openRecall() {
        guard !items.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let flashcards = FlashcardExperimentViewController(
            title: title ?? "Practice",
            mode: .practice(folderID: folderID),
            practiceDirection: .recall
        )
        navigationController?.pushViewController(flashcards, animated: true)
    }

    private static func subtitle(for item: SavedVocabularyItem) -> String {
        var parts: [String] = []
        if let reading = item.reading, reading != item.surface {
            parts.append(reading)
        }
        if let gloss = item.primarySenseText ?? item.gloss, !gloss.isEmpty {
            parts.append(gloss)
        } else if let sentence = item.sentence, !sentence.isEmpty {
            parts.append(sentence)
        }
        return parts.joined(separator: " · ")
    }
}

extension SavedVocabularyListViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        items.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "WordCell", for: indexPath)
        let item = items[indexPath.row]
        var configuration = cell.defaultContentConfiguration()
        configuration.text = item.surface
        configuration.textProperties.font = .preferredFont(forTextStyle: .title3)
        configuration.secondaryText = Self.subtitle(for: item)
        configuration.secondaryTextProperties.color = .secondaryLabel
        configuration.secondaryTextProperties.numberOfLines = 3
        cell.contentConfiguration = configuration
        cell.accessoryType = .disclosureIndicator
        cell.backgroundColor = ExperimentPalette.cardSurface
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard items.indices.contains(indexPath.row) else { return }
        let item = items[indexPath.row]
        WordDictionaryDetailSheetPresenter.present(
            surface: item.surface,
            sentence: item.sentence,
            glossFraming: .word,
            storedContext: item.storedContext,
            sourceTitle: item.sourceTitle,
            lineEnglish: item.lineEnglish,
            fullSheet: true,
            from: self
        )
    }

    func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        let delete = UIContextualAction(style: .destructive, title: "Delete") { [weak self] _, _, completion in
            guard let self, self.items.indices.contains(indexPath.row) else {
                completion(false)
                return
            }
            SavedVocabularyStore.shared.remove(id: self.items[indexPath.row].id, fromFolderID: self.folderID)
            completion(true)
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }
}
