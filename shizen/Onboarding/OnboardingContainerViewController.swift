import NNKit
import UIKit

final class OnboardingContainerViewController: UIViewController {

    weak var coordinator: OnboardingCoordinator?

    private let onboardingNavigationController: UINavigationController
    private let backButton = OnboardingChrome.makeCircularIconButton(symbolName: "chevron.left")
    #if DEBUG
    /// Debug builds only: jumps straight to the next step, skipping the current one's animations.
    private let debugSkipButton = OnboardingChrome.makeCircularIconButton(symbolName: "forward.end.fill")
    #endif
    private let progressView = UIProgressView(progressViewStyle: .bar)
    private let containerView = UIView()
    private var progressLeadingToBack: NSLayoutConstraint!
    private var progressLeadingToEdge: NSLayoutConstraint!
    /// The centered column steps live in. Equal to the view in compact width; capped at
    /// `ContentColumn.onboardingWidth` in regular width (iPad, wide split view).
    private let columnGuide = UILayoutGuide()
    private var columnWidthCap: NSLayoutConstraint!

    init(navigationController: UINavigationController) {
        self.onboardingNavigationController = navigationController
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ExperimentPalette.pageBackground
        setupUI()
        embedChildNavigation()
        updateColumnCap()
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: Self, _: UITraitCollection) in
            self.updateColumnCap()
        }
        view.bringSubviewToFront(backButton)
        #if DEBUG
        view.bringSubviewToFront(debugSkipButton)
        #endif
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        view.bringSubviewToFront(backButton)
        #if DEBUG
        view.bringSubviewToFront(debugSkipButton)
        #endif
        applyRoundedProgressAppearance()
    }

    func setBackButtonHidden(_ hidden: Bool) {
        backButton.isHidden = hidden
        guard progressLeadingToBack != nil else { return }
        progressLeadingToBack.isActive = !hidden
        progressLeadingToEdge.isActive = hidden
    }

    func setProgressHidden(_ hidden: Bool) {
        progressView.isHidden = hidden
    }

    /// Fades the back button and progress bar together, for a step page that wants the whole
    /// screen. 1 shows them; below half, the back button stops taking taps.
    func setChromeFade(_ alpha: CGFloat) {
        let alpha = min(1, max(0, alpha))
        backButton.alpha = alpha
        progressView.alpha = alpha
        backButton.isUserInteractionEnabled = alpha > 0.5
    }

    func setProgress(_ progress: Float) {
        progressView.setProgress(min(1, max(0, progress)), animated: true)
    }

    private func setupUI() {
        containerView.translatesAutoresizingMaskIntoConstraints = false
        containerView.backgroundColor = .clear
        backButton.accessibilityLabel = "Back"
        backButton.addTarget(self, action: #selector(backTapped), for: .touchUpInside)

        progressView.translatesAutoresizingMaskIntoConstraints = false
        progressView.progressTintColor = .systemYellow
        progressView.trackTintColor = ExperimentPalette.progressBarTrack
        progressView.clipsToBounds = true
        progressView.progress = 0

        view.addSubview(containerView)
        view.addSubview(backButton)
        view.addSubview(progressView)

        let guide = view.safeAreaLayoutGuide
        view.addLayoutGuide(columnGuide)
        let columnFill = columnGuide.widthAnchor.constraint(equalTo: view.widthAnchor)
        columnFill.priority = .required - 1
        columnWidthCap = columnGuide.widthAnchor.constraint(lessThanOrEqualToConstant: ContentColumn.onboardingWidth)
        NSLayoutConstraint.activate([
            columnGuide.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            columnGuide.topAnchor.constraint(equalTo: view.topAnchor),
            columnGuide.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            columnGuide.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor),
            columnFill,
        ])

        progressLeadingToBack = progressView.leadingAnchor.constraint(
            equalTo: backButton.trailingAnchor,
            constant: 12
        )
        progressLeadingToEdge = progressView.leadingAnchor.constraint(
            equalTo: columnGuide.leadingAnchor,
            constant: 20
        )
        progressLeadingToEdge.priority = .required - 1
        progressLeadingToEdge.isActive = false

        NSLayoutConstraint.activate([
            containerView.topAnchor.constraint(equalTo: view.topAnchor),
            containerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            containerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            containerView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            backButton.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            backButton.leadingAnchor.constraint(greaterThanOrEqualTo: guide.leadingAnchor, constant: 16),
            progressView.leadingAnchor.constraint(greaterThanOrEqualTo: guide.leadingAnchor, constant: 20),

            progressLeadingToBack,
            progressView.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),
            progressView.heightAnchor.constraint(equalToConstant: 6),
        ])

        let backLeadingToColumn = backButton.leadingAnchor.constraint(
            equalTo: columnGuide.leadingAnchor,
            constant: 16
        )
        backLeadingToColumn.priority = .required - 1
        backLeadingToColumn.isActive = true

        #if DEBUG
        debugSkipButton.setSymbol("forward.end.fill", tintColor: .systemOrange)
        debugSkipButton.accessibilityLabel = "Skip step (debug)"
        debugSkipButton.addTarget(self, action: #selector(debugSkipTapped), for: .touchUpInside)
        view.addSubview(debugSkipButton)
        NSLayoutConstraint.activate([
            debugSkipButton.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),
            debugSkipButton.trailingAnchor.constraint(lessThanOrEqualTo: guide.trailingAnchor, constant: -16),
            progressView.trailingAnchor.constraint(equalTo: debugSkipButton.leadingAnchor, constant: -12),
        ])
        let debugTrailingToColumn = debugSkipButton.trailingAnchor.constraint(
            equalTo: columnGuide.trailingAnchor,
            constant: -16
        )
        debugTrailingToColumn.priority = .required - 1
        debugTrailingToColumn.isActive = true
        #else
        let progressTrailingToColumn = progressView.trailingAnchor.constraint(
            equalTo: columnGuide.trailingAnchor,
            constant: -20
        )
        progressTrailingToColumn.priority = .required - 1
        NSLayoutConstraint.activate([
            progressTrailingToColumn,
            progressView.trailingAnchor.constraint(lessThanOrEqualTo: guide.trailingAnchor, constant: -20),
        ])
        #endif

        let backHidden = backButton.isHidden
        progressLeadingToBack.isActive = !backHidden
        progressLeadingToEdge.isActive = backHidden
    }

    private func applyRoundedProgressAppearance() {
        let radius = progressView.bounds.height / 2
        progressView.layer.cornerRadius = radius
        for subview in progressView.subviews {
            subview.clipsToBounds = true
            subview.layer.cornerRadius = radius
        }
    }

    private func embedChildNavigation() {
        addChild(onboardingNavigationController)
        onboardingNavigationController.view.translatesAutoresizingMaskIntoConstraints = false
        containerView.addSubview(onboardingNavigationController.view)
        NSLayoutConstraint.activate([
            onboardingNavigationController.view.topAnchor.constraint(equalTo: containerView.topAnchor),
            onboardingNavigationController.view.leadingAnchor.constraint(equalTo: columnGuide.leadingAnchor),
            onboardingNavigationController.view.trailingAnchor.constraint(equalTo: columnGuide.trailingAnchor),
            onboardingNavigationController.view.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
        ])
        onboardingNavigationController.didMove(toParent: self)
    }

    /// Regular width caps the column; compact fills the view. Steps, the back button and
    /// the progress bar all follow `columnGuide`, so one switch moves them together.
    private func updateColumnCap() {
        columnWidthCap.isActive = traitCollection.horizontalSizeClass == .regular
    }

    @objc private func backTapped() {
        HapticsHelper.lightHaptic()
        coordinator?.back()
    }

    #if DEBUG
    @objc private func debugSkipTapped() {
        HapticsHelper.lightHaptic()
        coordinator?.next()
    }
    #endif
}
