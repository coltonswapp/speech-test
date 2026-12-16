//
//  DefinitionCalloutPresenter.swift
//  InteractionKit
//
//  Shows the compact or rich definition callout on the hosting view controller's root view.
//  Placement uses the scrubber's bounds (converted into host coordinates) to pick above vs below.
//

import UIKit

/// What the presenter needs from a callout bubble (compact or rich).
@MainActor
protocol DefinitionCalloutBubble: UIView {
    var onDetailTapped: (() -> Void)? { get set }
    func setPlacement(_ placement: CompactDefinitionCalloutView.Placement)
    func prepareLayout(width: CGFloat)
    func fittingSize(maxWidth: CGFloat) -> CGSize
    func updateArrowPosition(toward pointX: CGFloat)
    func showWithAnimation()
    func dismissWithAnimation(completion: (() -> Void)?)
}

extension CompactDefinitionCalloutView: DefinitionCalloutBubble {}
extension RichDefinitionCalloutView: DefinitionCalloutBubble {}

@MainActor
public final class DefinitionCalloutPresenter {

    public static let shared = DefinitionCalloutPresenter()
    private static let horizontalMargin: CGFloat = 8
    private static let maxWidthFraction: CGFloat = 0.70
    private static let richMaxWidthFraction: CGFloat = 0.88

    private var calloutView: (any DefinitionCalloutBubble)?
    private weak var hostView: UIView?
    private weak var anchorView: UIView?
    private weak var hostingViewController: UIViewController?
    private var lifecycleChild: CalloutLifecycleChild?
    private let outsideTapMonitor = CalloutOutsideTapMonitor()
    /// The caller's own dismiss (clears its selection state); nil falls back to `dismiss`.
    private var onOutsideTap: (() -> Void)?
    /// Bumped on every present and dismiss, so an outside tap that also landed on a word
    /// (which re-presented or toggled the callout) can tell and leave it alone.
    private(set) var generation = 0

    private init() {
        outsideTapMonitor.presenter = self
    }

    public func isShowingCallout(at point: CGPoint, in coordinateView: UIView) -> Bool {
        guard let callout = calloutView, let hostView else { return false }
        let pointInHost = coordinateView.convert(point, to: hostView)
        return callout.frame.contains(pointInHost)
    }

    /// Single-line gloss bubble.
    public func presentOrUpdate(
        text: String,
        surface: String,
        lineFragments: [CGRect],
        in anchorView: UIView,
        gap: CGFloat = 4,
        onOutsideTap: (() -> Void)? = nil,
        onDetailTapped: @escaping (String) -> Void
    ) {
        present(
            surface: surface,
            lineFragments: lineFragments,
            in: anchorView,
            gap: gap,
            maxWidthFraction: Self.maxWidthFraction,
            onOutsideTap: onOutsideTap,
            onDetailTapped: onDetailTapped
        ) { existing in
            if let compact = existing as? CompactDefinitionCalloutView {
                compact.setText(text)
                return compact
            }
            return CompactDefinitionCalloutView(text: text)
        }
    }

    /// Larger bubble: headword, reading, dictionary form, part of speech, and a few senses.
    /// `onLongPress` (press and hold on the bubble) gets the surface; nil leaves no gesture.
    /// `onOutsideTap` runs when a tap lands anywhere outside the bubble; pass the caller's
    /// own dismiss so its selection state clears too. The bubble is dismissed either way.
    public func presentOrUpdate(
        content: DefinitionCalloutContent,
        surface: String,
        lineFragments: [CGRect],
        in anchorView: UIView,
        gap: CGFloat = 4,
        onLongPress: ((String) -> Void)? = nil,
        onOutsideTap: (() -> Void)? = nil,
        onDetailTapped: @escaping (String) -> Void
    ) {
        var longPress: (() -> Void)?
        if let onLongPress {
            longPress = { onLongPress(surface) }
        }
        present(
            surface: surface,
            lineFragments: lineFragments,
            in: anchorView,
            gap: gap,
            maxWidthFraction: Self.richMaxWidthFraction,
            onOutsideTap: onOutsideTap,
            onDetailTapped: onDetailTapped
        ) { existing in
            if let rich = existing as? RichDefinitionCalloutView {
                rich.setContent(content)
                rich.onLongPress = longPress
                return rich
            }
            let rich = RichDefinitionCalloutView(content: content)
            rich.onLongPress = longPress
            return rich
        }
    }

    /// `makeOrReuse` gets the bubble already on screen and returns it updated, or a new one
    /// (when the kind changed). A replaced bubble is removed without animation.
    private func present(
        surface: String,
        lineFragments: [CGRect],
        in anchorView: UIView,
        gap: CGFloat,
        maxWidthFraction: CGFloat,
        onOutsideTap: (() -> Void)?,
        onDetailTapped: @escaping (String) -> Void,
        makeOrReuse: ((any DefinitionCalloutBubble)?) -> any DefinitionCalloutBubble
    ) {
        guard let firstFragment = lineFragments.first, let lastFragment = lineFragments.last else { return }
        guard let hostView = resolveHostView(from: anchorView),
              let viewController = resolveHostingViewController(from: anchorView) else { return }
        attachLifecycle(to: viewController)

        self.hostView = hostView
        self.anchorView = anchorView
        self.onOutsideTap = onOutsideTap
        generation += 1
        outsideTapMonitor.attach(to: hostView.window)

        let previous = calloutView
        let callout = makeOrReuse(previous)
        let isNew = callout !== previous
        if isNew {
            previous?.layer.removeAllAnimations()
            previous?.removeFromSuperview()
            calloutView = callout
            hostView.addSubview(callout)
        } else if callout.superview !== hostView {
            callout.removeFromSuperview()
            hostView.addSubview(callout)
        }

        callout.onDetailTapped = { onDetailTapped(surface) }

        let firstLineInHost = anchorView.convert(firstFragment, to: hostView)
        let lastLineInHost = anchorView.convert(lastFragment, to: hostView)
        let anchorBoundsInHost = lineFragments
            .map { anchorView.convert($0, to: hostView) }
            .reduce(firstLineInHost) { $0.union($1) }
        let scrubFrameInHost = anchorView.convert(anchorView.bounds, to: hostView)
        let hostWidth = hostView.bounds.width
        let anchorMidX = anchorBoundsInHost.midX
        let maxCalloutWidth = maxCalloutWidth(hostWidth: hostWidth, fraction: maxWidthFraction)
        let size = callout.fittingSize(maxWidth: maxCalloutWidth)
        let width = min(ceil(size.width), maxCalloutWidth)
        let height = ceil(size.height)

        let layout = calloutLayout(
            firstLineInHost: firstLineInHost,
            lastLineInHost: lastLineInHost,
            anchorMidX: anchorMidX,
            scrubFrameInHost: scrubFrameInHost,
            calloutSize: CGSize(width: width, height: height),
            safeFrame: hostView.safeAreaLayoutGuide.layoutFrame,
            hostWidth: hostWidth,
            gap: gap
        )

        let rich = callout as? RichDefinitionCalloutView
        if !isNew {
            // Setting `frame` mid-scale would distort it; finish any running animation first.
            rich?.settleForLayout()
        }
        callout.setPlacement(layout.placement)
        callout.prepareLayout(width: width)
        callout.frame = layout.frame
        callout.layoutIfNeeded()
        callout.updateArrowPosition(toward: anchorMidX - layout.frame.minX)
        hostView.bringSubviewToFront(callout)

        if isNew {
            callout.showWithAnimation()
        } else if let rich {
            rich.pulse()
        } else {
            UIView.animate(withDuration: 0.15) {
                callout.alpha = 1
            }
        }
    }

    public func dismiss(animated: Bool) {
        generation += 1
        onOutsideTap = nil
        outsideTapMonitor.detach()
        guard let callout = calloutView else {
            detachLifecycle()
            hostView = nil
            anchorView = nil
            return
        }

        calloutView = nil
        hostView = nil
        anchorView = nil

        if animated {
            callout.dismissWithAnimation { [weak self] in
                self?.detachLifecycle()
            }
        } else {
            callout.layer.removeAllAnimations()
            callout.removeFromSuperview()
            detachLifecycle()
        }
    }

    // MARK: - Outside tap

    fileprivate var isShowing: Bool { calloutView != nil }

    /// A tap that ended anywhere outside the bubble. Runs on the next turn of the run loop so
    /// word taps on the same touch go first: if one of them re-presented or dismissed the
    /// callout (`generation` moved since touch-down), this tap was theirs.
    fileprivate func handleOutsideTap(generationAtTouchDown: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isShowing, self.generation == generationAtTouchDown else { return }
            let callout = self.calloutView
            self.onOutsideTap?()
            // The caller's dismiss may guard on its own state; make sure the bubble goes.
            if let callout, self.calloutView === callout {
                self.dismiss(animated: true)
            }
        }
    }

    // MARK: - Layout

    private struct CalloutLayout {
        let placement: CompactDefinitionCalloutView.Placement
        let frame: CGRect
        let arrowAnchorX: CGFloat
    }

    private func maxCalloutWidth(hostWidth: CGFloat, fraction: CGFloat) -> CGFloat {
        let margin = Self.horizontalMargin
        let cap = min(hostWidth * fraction, hostWidth - margin * 2)
        return max(120, cap)
    }

    private func calloutLayout(
        firstLineInHost: CGRect,
        lastLineInHost: CGRect,
        anchorMidX: CGFloat,
        scrubFrameInHost: CGRect,
        calloutSize: CGSize,
        safeFrame: CGRect,
        hostWidth: CGFloat,
        gap: CGFloat
    ) -> CalloutLayout {
        let margin: CGFloat = 4
        let width = calloutSize.width
        let height = calloutSize.height

        let aboveY = firstLineInHost.minY - height - gap
        let belowY = lastLineInHost.maxY + gap
        let fitsAboveSafe = aboveY >= safeFrame.minY + margin
        let fitsBelowSafe = belowY + height <= safeFrame.maxY - margin

        // Prefer below when the first line sits near the top of the scrubber.
        let nearScrubTop = firstLineInHost.minY - scrubFrameInHost.minY < height + gap + margin

        let placement: CompactDefinitionCalloutView.Placement
        let originY: CGFloat

        if fitsAboveSafe && !nearScrubTop {
            placement = .above
            originY = aboveY
        } else if fitsBelowSafe {
            placement = .below
            originY = belowY
        } else if fitsAboveSafe {
            placement = .above
            originY = max(safeFrame.minY + margin, aboveY)
        } else {
            let spaceAbove = firstLineInHost.minY - safeFrame.minY
            let spaceBelow = safeFrame.maxY - lastLineInHost.maxY
            if spaceAbove >= spaceBelow {
                placement = .above
                originY = max(safeFrame.minY + margin, aboveY)
            } else {
                placement = .below
                originY = min(safeFrame.maxY - margin - height, belowY)
            }
        }

        let edgeMargin = Self.horizontalMargin
        var originX = anchorMidX - width / 2
        let minX = edgeMargin
        let maxX = max(minX, hostWidth - width - edgeMargin)
        originX = max(minX, min(maxX, originX))

        return CalloutLayout(
            placement: placement,
            frame: CGRect(x: originX, y: originY, width: width, height: height),
            arrowAnchorX: anchorMidX
        )
    }

    // MARK: - Host & lifecycle

    private func resolveHostView(from view: UIView) -> UIView? {
        var responder: UIResponder? = view
        while let current = responder {
            if let viewController = current as? UIViewController {
                return viewController.view
            }
            responder = current.next
        }
        return view.window?.rootViewController?.view
    }

    private func resolveHostingViewController(from view: UIView) -> UIViewController? {
        var responder: UIResponder? = view
        while let current = responder {
            if let viewController = current as? UIViewController {
                return viewController
            }
            responder = current.next
        }
        return nil
    }

    private func attachLifecycle(to viewController: UIViewController) {
        guard hostingViewController !== viewController else { return }
        detachLifecycle()

        hostingViewController = viewController
        let child = CalloutLifecycleChild()
        child.onHostLeaving = { [weak self] in
            self?.dismiss(animated: false)
        }
        viewController.addChild(child)
        child.view.isHidden = true
        child.view.frame = .zero
        child.view.isUserInteractionEnabled = false
        viewController.view.addSubview(child.view)
        child.didMove(toParent: viewController)
        lifecycleChild = child
    }

    private func detachLifecycle() {
        lifecycleChild?.willMove(toParent: nil)
        lifecycleChild?.view.removeFromSuperview()
        lifecycleChild?.removeFromParent()
        lifecycleChild = nil
        hostingViewController = nil
    }
}


/// Window-level tap watcher installed while a callout is up. It never cancels or delays
/// touches, so whatever was tapped (a word, a button, the video) still gets the tap.
@MainActor
private final class CalloutOutsideTapMonitor: NSObject, UIGestureRecognizerDelegate {
    weak var presenter: DefinitionCalloutPresenter?
    private lazy var tap: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        tap.delegate = self
        return tap
    }()
    private var generationAtTouchDown = 0

    func attach(to window: UIWindow?) {
        guard let window else { return }
        guard tap.view !== window else { return }
        tap.view?.removeGestureRecognizer(tap)
        window.addGestureRecognizer(tap)
    }

    func detach() {
        tap.view?.removeGestureRecognizer(tap)
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, let window = gesture.view, let presenter else { return }
        if presenter.isShowingCallout(at: gesture.location(in: window), in: window) { return }
        presenter.handleOutsideTap(generationAtTouchDown: generationAtTouchDown)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let presenter, presenter.isShowing else { return false }
        generationAtTouchDown = presenter.generation
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        true
    }
}
