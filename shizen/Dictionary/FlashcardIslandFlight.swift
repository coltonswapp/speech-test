//
//  FlashcardIslandFlight.swift
//  shizen
//
//  Flies an opaque snapshot of a view into the Dynamic Island, then shows the app's
//  glass toast from the top. Runs in its own window above everything, so it escapes
//  sheets and the view that launched it.
//

import UIKit

final class FlashcardIslandFlight {

    struct Tuning {
        var duration: TimeInterval = 0.3
        /// Sideways swing of the arc's control point, in points. Negative swings left.
        var arcSwing: CGFloat = -77
        /// Card scale when it reaches the island. Capped so the card ends inside the
        /// island's cutout and disappears behind the hardware instead of fading.
        var endScale: CGFloat = 0.09
        /// Spin over the flight, in degrees.
        var spinDegrees: CGFloat = 27
        /// Per-flight randomness for arc swing and spin, 0...1. Each flight scales both by
        /// 1 ± jitter and flips each sign on a coin toss. 0 plays the exact values above.
        var jitter: CGFloat = 0.3
        /// Lift-and-grow before the flight.
        var anticipation: TimeInterval = 0.15
        var toastHold: TimeInterval = 1.6
        /// Draws the island rect in red, to check the pill lines up with the hardware.
        var showsIslandOutline = false

        /// This tuning with arc swing and spin drawn fresh for one flight.
        func randomizedForFlight() -> Tuning {
            guard jitter > 0 else { return self }
            var flight = self
            flight.arcSwing = Self.jittered(arcSwing, by: jitter)
            flight.spinDegrees = Self.jittered(spinDegrees, by: jitter)
            return flight
        }

        /// Magnitude within ±`jitter` of `value`; sign flipped half the time.
        private static func jittered(_ value: CGFloat, by jitter: CGFloat) -> CGFloat {
            let magnitude = abs(value) * CGFloat.random(in: (1 - jitter)...(1 + jitter))
            let sign: CGFloat = Bool.random() ? 1 : -1
            return magnitude * sign
        }
    }

    static let shared = FlashcardIslandFlight()

    private var window: PassthroughWindow?
    private var activeCount = 0

    private init() {}

    /// The island (or notch) in screen coordinates. Falls back to a top-centre pill.
    static func islandFrame(in window: UIWindow?) -> CGRect {
        let frame = TopNotchManager.shared.adjustedExclusionFrame
        if frame != .zero { return frame }
        let width = window?.bounds.width ?? 0
        let top = window?.safeAreaInsets.top ?? 0
        let size = CGSize(width: 124, height: 36)
        return CGRect(x: (width - size.width) / 2, y: max(11, (top - size.height) / 2), width: size.width, height: size.height)
    }

    func launch(
        from sourceView: UIView,
        title: String,
        word: String,
        tuning baseTuning: Tuning,
        onFlightStart: (() -> Void)? = nil,
        completion: (() -> Void)? = nil
    ) {
        let tuning = baseTuning.randomizedForFlight()
        guard let scene = sourceView.window?.windowScene,
              let overlay = overlayWindow(for: scene),
              let snapshot = sourceView.snapshotView(afterScreenUpdates: false) else {
            onFlightStart?()
            completion?()
            return
        }
        activeCount += 1

        let startFrame = sourceView.convert(sourceView.bounds, to: nil)
        let island = Self.islandFrame(in: overlay)
        let root = overlay.rootViewController!.view!

        if tuning.showsIslandOutline {
            let outline = UIView(frame: island)
            outline.layer.borderColor = UIColor.systemRed.cgColor
            outline.layer.borderWidth = 1
            outline.layer.cornerRadius = island.height / 2
            root.addSubview(outline)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { outline.removeFromSuperview() }
        }

        snapshot.frame = startFrame
        snapshot.layer.cornerRadius = FlashcardPreviewCardView.cornerRadius
        snapshot.layer.cornerCurve = .continuous
        snapshot.clipsToBounds = true
        root.addSubview(snapshot)

        // The real card hides while its double flies, then comes back.
        sourceView.alpha = 0

        UIImpactFeedbackGenerator(style: .soft).impactOccurred()

        // 1. Anticipation: lift and grow a touch.
        UIView.animate(withDuration: tuning.anticipation, delay: 0, options: .curveEaseOut, animations: {
            snapshot.transform = CGAffineTransform(scaleX: 1.04, y: 1.04).translatedBy(x: 0, y: 6)
        }, completion: { _ in
            // Callers hold their own UI changes until here, so nothing moves under the card
            // while it lifts.
            onFlightStart?()
            self.fly(snapshot, from: startFrame, to: island, tuning: tuning) {
                snapshot.removeFromSuperview()
                self.arrive(title: title, word: word, tuning: tuning) {
                    self.finishOne()
                    completion?()
                }
            }
        })

        // Bring the real card back once the double is clear of it.
        DispatchQueue.main.asyncAfter(deadline: .now() + tuning.anticipation + tuning.duration * 0.6) {
            sourceView.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
            UIView.animate(withDuration: 0.45, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0.3) {
                sourceView.alpha = 1
                sourceView.transform = .identity
            }
        }
    }

    // MARK: - Flight

    /// Largest scale at which `size` fits inside the island, with a little margin.
    private static func scaleFitting(_ size: CGSize, inside island: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return 1 }
        return min(island.width * 0.8 / size.width, island.height * 0.8 / size.height)
    }

    private func fly(
        _ snapshot: UIView,
        from startFrame: CGRect,
        to island: CGRect,
        tuning: Tuning,
        completion: @escaping () -> Void
    ) {
        let start = CGPoint(x: startFrame.midX, y: startFrame.midY)
        let end = CGPoint(x: island.midX, y: island.midY)
        // Control point: up-and-sideways from the start, so the card arcs rather than shoots.
        let control = CGPoint(
            x: start.x + tuning.arcSwing,
            y: end.y + (start.y - end.y) * 0.45
        )
        let path = UIBezierPath()
        path.move(to: start)
        path.addQuadCurve(to: end, controlPoint: control)

        let position = CAKeyframeAnimation(keyPath: "position")
        position.path = path.cgPath
        position.calculationMode = .paced

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 1.04
        scale.toValue = min(tuning.endScale, Self.scaleFitting(startFrame.size, inside: island.size))

        let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
        rotation.fromValue = 0
        rotation.toValue = tuning.spinDegrees * .pi / 180

        let corner = CABasicAnimation(keyPath: "cornerRadius")
        corner.fromValue = FlashcardPreviewCardView.cornerRadius
        corner.toValue = startFrame.height / 2

        let group = CAAnimationGroup()
        group.animations = [position, scale, rotation, corner]
        group.duration = tuning.duration
        // Ease in: the island "pulls" the card.
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.55, 0, 0.75, 0.3)
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false

        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        snapshot.layer.add(group, forKey: "flight")
        CATransaction.commit()
    }

    // MARK: - Arrival

    /// The app's existing glass toast, from the top edge under the island.
    private func arrive(title: String, word: String, tuning: Tuning, completion: @escaping () -> Void) {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        ToastManager.shared.showToast(
            text: title,
            subtitle: word,
            edge: .top,
            visibleDuration: tuning.toastHold
        )
        completion()
    }

    // MARK: - Window

    private func overlayWindow(for scene: UIWindowScene) -> PassthroughWindow? {
        if let window, window.windowScene === scene {
            window.isHidden = false
            return window
        }
        let window = PassthroughWindow(windowScene: scene)
        window.windowLevel = .alert + 2
        window.backgroundColor = .clear
        window.isUserInteractionEnabled = false
        let root = UIViewController()
        root.view.backgroundColor = .clear
        window.rootViewController = root
        window.isHidden = false
        self.window = window
        return window
    }

    private func finishOne() {
        activeCount = max(0, activeCount - 1)
        guard activeCount == 0 else { return }
        window?.isHidden = true
        window = nil
    }
}
