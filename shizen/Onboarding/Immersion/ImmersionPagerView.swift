//
//  ImmersionPagerView.swift
//  shizen
//
//  Full-width pages swiped sideways, with page dots above them. The immersion flow's
//  Method 1 (lesson scenes) and Method 2 (clips) screens host one player per page in it.
//

import NNKit
import UIKit

final class ImmersionPagerView: UIView, UIScrollViewDelegate {

    private static let dotsHeight: CGFloat = 20

    /// One container per page, for the host to fill.
    let pages: [UIView]
    /// Nearest page; changes mid-swipe.
    private(set) var focusedPage = 0

    /// The nearest page changed mid-swipe (the host stops the page leaving).
    var onFocusChanged: ((Int) -> Void)?
    /// A swipe came to rest on a page (it may be the page it started on).
    var onSettled: ((Int) -> Void)?

    private let pageControl = UIPageControl()
    private let scrollView = UIScrollView()

    init(pageCount: Int) {
        pages = (0 ..< max(pageCount, 1)).map { _ in UIView() }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        pageControl.numberOfPages = pages.count
        pageControl.currentPage = 0
        pageControl.hidesForSinglePage = true
        pageControl.isUserInteractionEnabled = false
        pageControl.currentPageIndicatorTintColor = .label
        pageControl.pageIndicatorTintColor = .tertiaryLabel

        scrollView.isPagingEnabled = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceVertical = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.delegate = self

        let stack = UIStackView(arrangedSubviews: pages)
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.alignment = .fill

        for subview in [pageControl, scrollView, stack] as [UIView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
        }
        addSubview(pageControl)
        addSubview(scrollView)
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            pageControl.topAnchor.constraint(equalTo: topAnchor),
            pageControl.centerXAnchor.constraint(equalTo: centerXAnchor),
            pageControl.heightAnchor.constraint(equalToConstant: pages.count > 1 ? Self.dotsHeight : 0),

            scrollView.topAnchor.constraint(equalTo: pageControl.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
            stack.widthAnchor.constraint(
                equalTo: scrollView.frameLayoutGuide.widthAnchor,
                multiplier: CGFloat(pages.count)
            ),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Puts `child`'s view in page `index`, filling it.
    func host(_ child: UIViewController, at index: Int, in parent: UIViewController) {
        guard pages.indices.contains(index) else { return }
        parent.addChild(child)
        child.view.translatesAutoresizingMaskIntoConstraints = false
        let page = pages[index]
        page.addSubview(child.view)
        NSLayoutConstraint.activate([
            child.view.topAnchor.constraint(equalTo: page.topAnchor),
            child.view.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            child.view.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            child.view.bottomAnchor.constraint(equalTo: page.bottomAnchor),
        ])
        child.didMove(toParent: parent)
    }

    // MARK: UIScrollViewDelegate

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let width = scrollView.bounds.width
        guard width > 0 else { return }
        let nearest = min(max(Int((scrollView.contentOffset.x / width).rounded()), 0), pages.count - 1)
        guard nearest != focusedPage else { return }
        focusedPage = nearest
        pageControl.currentPage = nearest
        HapticsHelper.superLightHaptic()
        onFocusChanged?(nearest)
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        onSettled?(focusedPage)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { onSettled?(focusedPage) }
    }
}
