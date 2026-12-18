//
//  FetchStrokeRingView.swift
//  shizen
//
//  A thin ring traced around a round button while its audio downloads. It draws
//  in a flat 200 ms; if the fetch is still running it holds there, full, until the
//  fetch ends, then fades. A fetch that ends early still lets the draw finish so the
//  ring never flickers.
//

import UIKit

final class FetchStrokeRingView: UIView {
    static let drawDuration: CFTimeInterval = 0.2
    private static let fadeDuration: TimeInterval = 0.15

    private let ring = CAShapeLayer()
    private let color: UIColor
    private let lineWidth: CGFloat
    private var drawStartedAt: CFTimeInterval?
    private var generation = 0

    init(color: UIColor, lineWidth: CGFloat = 2.5) {
        self.color = color
        self.lineWidth = lineWidth
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        translatesAutoresizingMaskIntoConstraints = false
        alpha = 0
        ring.fillColor = nil
        ring.lineWidth = lineWidth
        ring.lineCap = .round
        ring.strokeEnd = 1
        layer.addSublayer(ring)
        updateColor()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: FetchStrokeRingView, _) in
            view.updateColor()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Pins the ring over `button`'s edge.
    func attach(to button: UIView) {
        button.addSubview(self)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: button.leadingAnchor),
            trailingAnchor.constraint(equalTo: button.trailingAnchor),
            topAnchor.constraint(equalTo: button.topAnchor),
            bottomAnchor.constraint(equalTo: button.bottomAnchor),
        ])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        ring.frame = bounds
        let radius = (min(bounds.width, bounds.height) - lineWidth) / 2
        guard radius > 0 else { return }
        // Starts at 12 o'clock and runs clockwise.
        ring.path = UIBezierPath(
            arcCenter: CGPoint(x: bounds.midX, y: bounds.midY),
            radius: radius,
            startAngle: -.pi / 2,
            endAngle: .pi * 1.5,
            clockwise: true
        ).cgPath
    }

    func begin() {
        generation += 1
        layer.removeAllAnimations()
        alpha = 1
        drawStartedAt = CACurrentMediaTime()
        ring.removeAnimation(forKey: "draw")
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0
        draw.toValue = 1
        draw.duration = Self.drawDuration
        draw.timingFunction = CAMediaTimingFunction(name: .linear)
        ring.add(draw, forKey: "draw")
    }

    func end() {
        guard let startedAt = drawStartedAt else { return }
        drawStartedAt = nil
        let remaining = max(0, Self.drawDuration - (CACurrentMediaTime() - startedAt))
        let expected = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining) { [weak self] in
            guard let self, self.generation == expected else { return }
            UIView.animate(withDuration: Self.fadeDuration, delay: 0, options: [.beginFromCurrentState]) {
                self.alpha = 0
            }
        }
    }

    private func updateColor() {
        ring.strokeColor = color.resolvedColor(with: traitCollection).cgColor
    }
}
