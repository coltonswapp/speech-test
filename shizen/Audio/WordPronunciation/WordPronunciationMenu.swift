//
//  WordPronunciationMenu.swift
//  shizen
//
//  Long-press menu for a word's speaker button: hear the iPhone voice instead,
//  or report that the cloud voice got it wrong. Tap still just plays.
//

import UIKit

enum WordPronunciationMenu {
    private enum Reason: String {
        case pitch, reading, unnatural, other

        var title: String {
            switch self {
            case .pitch: return "Wrong pitch accent"
            case .reading: return "Wrong reading"
            case .unnatural: return "Sounds unnatural"
            case .other: return "Something else…"
            }
        }

        var symbol: String {
            switch self {
            case .pitch: return "waveform.path"
            case .reading: return "character.book.closed"
            case .unnatural: return "ear"
            case .other: return "ellipsis.bubble"
            }
        }
    }

    /// The menu for this word, or nil when the word plays on the device voice anyway
    /// (not Pro, offline-only, too long): there's nothing to switch or report then.
    static func make(
        expression: String,
        reading: String,
        pronouncer: WordPronouncer,
        anchor: UIView
    ) -> UIMenu? {
        let request = WordPronunciationRequest(
            expression: expression.trimmingCharacters(in: .whitespacesAndNewlines),
            reading: reading.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        guard pronouncer.usesCloudVoice(for: request) else { return nil }

        let device = UIAction(title: "Play with iPhone voice", image: UIImage(systemName: "iphone")) { _ in
            pronouncer.speakOnDevice(request)
        }
        let reasons = [Reason.pitch, .reading, .unnatural, .other].map { reason in
            UIAction(title: reason.title, image: UIImage(systemName: reason.symbol)) { [weak anchor] _ in
                guard let anchor else { return }
                if reason == .other {
                    askForNote(request, anchor: anchor)
                } else {
                    send(request, reasons: [reason.rawValue], note: nil, anchor: anchor)
                }
            }
        }
        return UIMenu(children: [
            device,
            UIMenu(title: "Sounds wrong?", options: .displayInline, children: reasons),
        ])
    }

    private static func askForNote(_ request: WordPronunciationRequest, anchor: UIView) {
        guard let presenter = anchor.menuHostViewController() else { return }
        let word = request.expression.isEmpty ? request.reading : request.expression
        let alert = UIAlertController(title: "What sounds off?", message: word, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "Optional note"
            field.autocapitalizationType = .sentences
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Send", style: .default) { [weak alert, weak anchor] _ in
            guard let anchor else { return }
            send(request, reasons: ["other"], note: alert?.textFields?.first?.text, anchor: anchor)
        })
        presenter.present(alert, animated: true)
    }

    private static func send(_ request: WordPronunciationRequest, reasons: [String], note: String?, anchor: UIView) {
        let word = request.expression.isEmpty ? request.reading : request.expression
        Analytics.track(.wordPronunciationReported, ["reasons": reasons.joined(separator: ","), "reading_length": request.reading.count])
        Task { @MainActor [weak anchor] in
            do {
                try await ChirpWordPronunciationProvider.report(request, reasons: reasons, note: note)
                anchor?.menuHostViewController()?.showToast(text: "Thanks. We'll check \(word).", sentiment: .positive)
            } catch {
                anchor?.menuHostViewController()?.showToast(text: "Couldn't send the report. Try again later.", sentiment: .negative)
            }
        }
    }
}

private extension UIView {
    func menuHostViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let current = responder {
            if let controller = current as? UIViewController { return controller }
            responder = current.next
        }
        return nil
    }
}
