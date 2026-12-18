//
//  FetchStrokeRingView.swift
//  shizen
//
//  A thin ring traced around a round button while its audio downloads. It draws
//  part of the way round and waits there, so a full circle always means "done".
//  When the fetch ends it closes from wherever it is, then fades. Timing lives in
//  `FetchStrokeRingStyle`; Debug builds can tune it live from the Fetch ring playground.
//

import UIKit

struct FetchStrokeRingStyle: Codable, Equatable {
    enum Curve: String, CaseIterable, Codable {
        case linear, easeIn, easeOut, easeInOut

        var timingFunction: CAMediaTimingFunction {
            switch self {
            case .linear: return CAMediaTimingFunction(name: .linear)
            case .easeIn: return CAMediaTimingFunction(name: .easeIn)
            case .easeOut: return CAMediaTimingFunction(name: .easeOut)
            case .easeInOut: return CAMediaTimingFunction(name: .easeInEaseOut)
            }
        }
    }

    /// Seconds a full circle would take; the draw and the close share this speed.
    var fullCircleDuration: Double = 0.5
    /// Where the ring waits while the fetch is still running (0–1).
    var holdFraction: Double = 0.9
    /// Fetches that finish sooner than this never show the ring.
    var appearDelay: Double = 0
    var fadeDuration: Double = 0.44
    /// Multiplies each button's own line width.
    var lineWidthScale: Double = 1.4
    var drawCurve: Curve = .easeInOut
    var closeCurve: Curve = .easeInOut
    /// Breathes the ring's opacity while it waits at the hold point.
    var holdPulse = true

    static let standard = FetchStrokeRingStyle()

    #if DEBUG
    private static let defaultsKey = "debug.fetchStrokeRingStyle"
    static var current: FetchStrokeRingStyle = {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let saved = try? JSONDecoder().decode(FetchStrokeRingStyle.self, from: data) else { return .standard }
        return saved
    }() {
        didSet {
            if let data = try? JSONEncoder().encode(current) {
                UserDefaults.standard.set(data, forKey: defaultsKey)
            }
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }
    static let didChange = Notification.Name("FetchStrokeRingStyle.didChange")
    #else
    static let current = FetchStrokeRingStyle.standard
    #endif
}

final class FetchStrokeRingView: UIView {
    private let ring = CAShapeLayer()
    private let color: UIColor
    private let baseLineWidth: CGFloat
    private var isActive = false
    private var isShown = false
    private var generation = 0
    private var style = FetchStrokeRingStyle.current

    init(color: UIColor, lineWidth: CGFloat = 2.5) {
        self.color = color
        self.baseLineWidth = lineWidth
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        translatesAutoresizingMaskIntoConstraints = false
        alpha = 0
        ring.fillColor = nil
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

    private var lineWidth: CGFloat { baseLineWidth * CGFloat(style.lineWidthScale) }

    override func layoutSubviews() {
        super.layoutSubviews()
        updatePath()
    }

    private func updatePath() {
        ring.frame = bounds
        ring.lineWidth = lineWidth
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
        isShown = false
        style = FetchStrokeRingStyle.current
        layer.removeAllAnimations()
        ring.removeAllAnimations()
        alpha = 0
        updatePath()
        guard style.appearDelay > 0 else { show(); return }
        let expected = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + style.appearDelay) { [weak self] in
            guard let self, self.generation == expected, self.isActive else { return }
            self.show()
        }
    }

    private func show() {
        isShown = true
        alpha = 1
        let hold = CGFloat(style.holdFraction)
        setStrokeEnd(hold)
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let drawDuration = style.fullCircleDuration * style.holdFraction
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0
        draw.toValue = hold
        draw.duration = drawDuration
        draw.timingFunction = style.drawCurve.timingFunction
        ring.add(draw, forKey: "draw")
        if style.holdPulse {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.35
            pulse.duration = 0.5
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.beginTime = ring.convertTime(CACurrentMediaTime(), from: nil) + drawDuration
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            ring.add(pulse, forKey: "pulse")
        }
    }

    func end() {
        guard isActive else { return }
        isActive = false
        guard isShown else { return }   // finished inside the appear delay: never shown
        let expected = generation
        let current = CGFloat(ring.presentation()?.strokeEnd ?? CGFloat(style.holdFraction))
        ring.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.generation == expected else { return }
            UIView.animate(withDuration: self.style.fadeDuration, delay: 0, options: [.beginFromCurrentState]) {
                self.alpha = 0
            }
        }
        setStrokeEnd(1)
        if !UIAccessibility.isReduceMotionEnabled {
            let close = CABasicAnimation(keyPath: "strokeEnd")
            close.fromValue = current
            close.toValue = 1
            close.duration = style.fullCircleDuration * Double(1 - current)
            close.timingFunction = style.closeCurve.timingFunction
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
