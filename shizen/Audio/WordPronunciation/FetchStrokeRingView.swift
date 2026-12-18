//
//  FetchStrokeRingView.swift
//  shizen
//
//  A thin ring traced around a round button while its audio downloads. It draws
//  at a flat speed but stops 80% of the way round and waits there, so a full
//  circle always means "done". When the fetch ends it closes from wherever it is
//  at the same speed, then fades.
//

import UIKit

final class FetchStrokeRingView: UIView {
    /// Time a full circle would take; every segment moves at this one speed.
    static let fullCircleDuration: CFTimeInterval = 0.4
    /// Where the ring waits while the fetch is still running.
    static let holdFraction: CGFloat = 0.8
    private static let fadeDuration: TimeInterval = 0.15

    private let ring = CAShapeLayer()
    private let color: UIColor
    private let lineWidth: CGFloat
    private var isActive = false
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
        isActive = true
        layer.removeAllAnimations()
        alpha = 1
        ring.removeAllAnimations()
        setStrokeEnd(Self.holdFraction)
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0
        draw.toValue = Self.holdFraction
        draw.duration = Self.fullCircleDuration * Double(Self.holdFraction)
        draw.timingFunction = CAMediaTimingFunction(name: .linear)
        ring.add(draw, forKey: "draw")
    }

    func end() {
        guard isActive else { return }
        isActive = false
        let expected = generation
        let current = CGFloat(ring.presentation()?.strokeEnd ?? Self.holdFraction)
        ring.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.generation == expected else { return }
            UIView.animate(withDuration: Self.fadeDuration, delay: 0, options: [.beginFromCurrentState]) {
                self.alpha = 0
            }
        }
        setStrokeEnd(1)
        if !UIAccessibility.isReduceMotionEnabled {
            let close = CABasicAnimation(keyPath: "strokeEnd")
            close.fromValue = current
            close.toValue = 1
            close.duration = Self.fullCircleDuration * Double(1 - current)
            close.timingFunction = CAMediaTimingFunction(name: .linear)
            ring.add(close, forKey: "close")
        }
        CATransaction.commit()
    }

    private func setStrokeEnd(_ value: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.strokeEnd = value
        CATransaction.commit()
    }

    private func updateColor() {
        ring.strokeColor = color.resolvedColor(with: traitCollection).cgColor
    }
}
