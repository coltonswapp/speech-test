//
//  ImmersionHanaGuideView.swift
//  shizen
//
//  Hana's one-bubble-at-a-time directions along the bottom of the immersion flow's
//  Method 1 (lessons) and Method 2 (clips) screens, with a compact Next button.
//

import InteractionKit
import NNKit
import UIKit

/// Hana along the bottom of the Method 1 and 2 screens, saying one thing at a time: each new
/// direction replaces the last. A compact Next button joins her once the screen can be left;
/// it stands in for the full-width CTA so the players keep that height.
///
/// At least `minimumHeight` tall; a longer line grows the bubble upward rather than being cut
/// off. The players above stop at her minimum height, so they don't move when she does. Keep lines short.
final class ImmersionHanaGuideView: UIView {

    static let minimumHeight: CGFloat = 68

    private static let saidExpression = MascotExpression([.lookX: 0.55, .lookY: 0.1])

    private let mascot = TutorChatView.makeMascot()
    private let bubbleHost = UIView()
    private weak var bubble: UIView?
    private let nextButton = PrimaryButton(type: .system)
    private var bubbleToNext: NSLayoutConstraint!
    private var bubbleToEdge: NSLayoutConstraint!
    private(set) var text: String?

    var onNext: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false

        let size = TutorChatView.mascotSize
        mascot.frame = CGRect(x: 0, y: 0, width: size, height: size)
        mascot.alpha = 0
        mascot.translatesAutoresizingMaskIntoConstraints = false

        bubbleHost.translatesAutoresizingMaskIntoConstraints = false

        nextButton.primaryStyle = .yellow
        nextButton.setTitle("Next", for: .normal)
        nextButton.addTarget(self, action: #selector(nextTapped), for: .touchUpInside)
        nextButton.translatesAutoresizingMaskIntoConstraints = false
        nextButton.isHidden = true
        nextButton.alpha = 0

        [mascot, bubbleHost, nextButton].forEach { addSubview($0) }
        bubbleToNext = bubbleHost.trailingAnchor.constraint(equalTo: nextButton.leadingAnchor, constant: -10)
        bubbleToEdge = bubbleHost.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumHeight),
            {
                // Hug the bubble: as short as the current line allows.
                let hug = heightAnchor.constraint(equalToConstant: Self.minimumHeight)
                hug.priority = .defaultLow
                return hug
            }(),

            mascot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            mascot.bottomAnchor.constraint(equalTo: bottomAnchor),
            mascot.widthAnchor.constraint(equalToConstant: size),
            mascot.heightAnchor.constraint(equalToConstant: size),

            bubbleHost.leadingAnchor.constraint(equalTo: mascot.trailingAnchor, constant: 4),
            bubbleHost.topAnchor.constraint(equalTo: topAnchor),
            bubbleHost.bottomAnchor.constraint(equalTo: bottomAnchor),
            bubbleToEdge,

            nextButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            nextButton.bottomAnchor.constraint(equalTo: bottomAnchor),
            nextButton.widthAnchor.constraint(equalToConstant: 92),
            nextButton.heightAnchor.constraint(equalToConstant: 48),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Replaces whatever Hana was saying with `text`. Her first line pops her in.
    func say(_ text: String) {
        guard text != self.text else { return }
        self.text = text

        let new = TutorChatView.textBubble(text, side: .leading)
        new.translatesAutoresizingMaskIntoConstraints = false
        bubbleHost.addSubview(new)
        NSLayoutConstraint.activate([
            new.leadingAnchor.constraint(equalTo: bubbleHost.leadingAnchor),
            new.trailingAnchor.constraint(lessThanOrEqualTo: bubbleHost.trailingAnchor),
            new.bottomAnchor.constraint(equalTo: bubbleHost.bottomAnchor),
            new.topAnchor.constraint(greaterThanOrEqualTo: bubbleHost.topAnchor),
        ])

        if let old = bubble {
            UIView.animate(withDuration: AnimationDefaults.fastDuration, delay: 0, options: [.beginFromCurrentState]) {
                old.alpha = 0
                old.transform = CGAffineTransform(translationX: 0, y: -TutorStepViewController.slideDistance(10))
            } completion: { _ in
                old.removeFromSuperview()
            }
        }
        bubble = new
        new.prepareForSlideIn(slideDistance: TutorStepViewController.slideDistance(10))
        new.animateSlideIn(duration: 0.45)

        mascot.set(Self.saidExpression)
        if mascot.alpha == 0 {
            mascot.transform = CGAffineTransform(scaleX: 0.5, y: 0.5)
            UIView.animate(springDuration: 0.5, bounce: 0.35) {
                self.mascot.alpha = 1
                self.mascot.transform = .identity
            }
        } else if !TutorStepViewController.reducesMotion {
            // A small hop, so a new direction reads as her speaking again.
            mascot.transform = CGAffineTransform(translationX: 0, y: -6)
            UIView.animate(springDuration: 0.45, bounce: 0.45) {
                self.mascot.transform = .identity
            }
        }
        HapticsHelper.superLightHaptic()
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement, argument: BubbleHighlightMarkup.plain(text))
        }
    }

    /// Brings in the Next button beside Hana. Once shown it stays.
    func showNext() {
        guard nextButton.isHidden else { return }
        nextButton.isHidden = false
        bubbleToEdge.isActive = false
        bubbleToNext.isActive = true
        nextButton.prepareForSlideIn(slideDistance: TutorStepViewController.slideDistance(18))
        UIView.animate(springDuration: 0.45, bounce: 0.15) {
            self.layoutIfNeeded()
        }
        nextButton.animateSlideIn(duration: 0.5)
    }

    @objc private func nextTapped() {
        onNext?()
    }
}
