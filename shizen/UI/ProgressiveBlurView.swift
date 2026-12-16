//
//  ProgressiveBlurView.swift
//  shizen
//
//  A blur that weakens from the top edge down to nothing at the bottom.
//
//  `steps` ultra-thin material layers stacked, each masked to reach a little less far down
//  than the one before.
//

import UIKit

final class ProgressiveBlurView: UIView {

    /// Kept for source compatibility; the stacked blur has no radius to tune.
    var maxRadius: CGFloat = 8

    private let style: UIBlurEffect.Style
    private let steps: Int
    private var stackedLayers: [(view: UIVisualEffectView, mask: CAGradientLayer)] = []

    init(style: UIBlurEffect.Style = .systemUltraThinMaterial, steps: Int = 4) {
        self.style = style
        self.steps = max(1, steps)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        installStackedBlur()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutStackedMasks()
    }

    // MARK: - Stacked blur

    private func installStackedBlur() {
        stackedLayers = (0 ..< steps).map { _ in
            let view = UIVisualEffectView(effect: UIBlurEffect(style: style))
            let mask = CAGradientLayer()
            mask.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
            view.layer.mask = mask
            view.frame = bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(view)
            return (view, mask)
        }
    }

    /// Layer i is solid down to band i and fades out across band i + 1, so the overlap
    /// (and the blur) thins one band at a time toward the bottom.
    private func layoutStackedMasks() {
        let count = CGFloat(stackedLayers.count)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, entry) in stackedLayers.enumerated() {
            entry.mask.frame = bounds
            let solidEnd = CGFloat(index) / count
            let fadeEnd = CGFloat(index + 1) / count
            entry.mask.locations = [0, NSNumber(value: Double(solidEnd)), NSNumber(value: Double(fadeEnd))]
        }
        CATransaction.commit()
    }
}
