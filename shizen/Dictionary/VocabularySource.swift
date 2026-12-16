//
//  VocabularySource.swift
//  shizen
//
//  Where a saved word came from: a label plus a link back (`shizen://clip/<id>?line=3&t=12.4`).
//  The screen that shows the line provides it; the dictionary sheet finds the nearest
//  provider at save time, so the link doesn't thread through every lookup call.
//

import UIKit

struct VocabularySource: Equatable {
    var title: String?
    var link: String

    /// A clip line. `line` and `t` ride along for when the player can open at a line.
    static func clip(id: String, title: String?, lineIndex: Int? = nil, startSec: Double? = nil) -> VocabularySource {
        var components = URLComponents()
        components.scheme = "shizen"
        components.host = "clip"
        components.path = "/" + id
        var query: [URLQueryItem] = []
        if let lineIndex { query.append(URLQueryItem(name: "line", value: String(lineIndex))) }
        if let startSec { query.append(URLQueryItem(name: "t", value: String(format: "%.1f", startSec))) }
        if !query.isEmpty { components.queryItems = query }
        return VocabularySource(title: title, link: components.string ?? "shizen://clip/\(id)")
    }
}

protocol VocabularySourceProviding: AnyObject {
    var vocabularySource: VocabularySource? { get }
}

enum VocabularySourceResolver {

    /// Nearest provider walking up from `start`: the controller itself, its navigation
    /// stack (top first), then its parent or whoever presented it.
    static func source(from start: UIViewController?) -> VocabularySource? {
        var current = start
        var hops = 0
        while let controller = current, hops < 16 {
            if let source = (controller as? VocabularySourceProviding)?.vocabularySource {
                return source
            }
            let stack = (controller as? UINavigationController)?.viewControllers
                ?? controller.navigationController?.viewControllers
                ?? []
            for sibling in stack.reversed() {
                if let source = (sibling as? VocabularySourceProviding)?.vocabularySource {
                    return source
                }
            }
            current = controller.parent ?? controller.presentingViewController
            hops += 1
        }
        return nil
    }

    /// Opens a stored source link in a sheet over `presenter`. Only clip links open today.
    static func open(_ link: String, from presenter: UIViewController) {
        guard let url = URL(string: link), let clipLink = ClipLink(url: url) else { return }
        Task { @MainActor in
            do {
                let screen = try await ClipLinkOpener.destination(for: clipLink)
                let nav = UINavigationController(rootViewController: screen)
                screen.navigationItem.leftBarButtonItem = UIBarButtonItem(
                    systemItem: .close,
                    primaryAction: UIAction { [weak nav] _ in nav?.dismiss(animated: true) }
                )
                nav.modalPresentationStyle = .pageSheet
                nav.sheetPresentationController?.prefersGrabberVisible = true
                presenter.present(nav, animated: true)
            } catch {
                let alert = UIAlertController(
                    title: "Couldn’t open clip",
                    message: error.localizedDescription,
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                presenter.present(alert, animated: true)
            }
        }
    }
}
