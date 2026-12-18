//
//  WordPronouncer.swift
//  shizen
//
//  Speaks a single tapped word through the first provider that can take it,
//  falling back to the on-device voice. Providers are swappable: to pull a
//  cloud voice out, drop it from `remoteProviders` (or switch it off server-side).
//

import Foundation
import QuartzCore

struct WordPronunciationRequest: Equatable {
    /// Written form as shown (may be kanji, may be empty).
    let expression: String
    /// Kana reading; what the on-device voice speaks.
    let reading: String

    var spokenText: String { reading.isEmpty ? expression : reading }
}

enum WordPronunciationOutcome {
    /// Audio started. `source` is where it came from: disk, network, device.
    case started(source: String)
    /// Nothing played; `reason` is a short analytics slug (timeout, offline, disabled, …).
    case failed(reason: String)
}

protocol WordPronunciationProvider: AnyObject {
    /// Analytics name (chirp, device).
    var name: String { get }
    /// Cheap, synchronous check; nil means "go ahead", otherwise why it was skipped.
    func ineligibility(for request: WordPronunciationRequest) -> String?
    /// `loading(true)` when a network fetch starts, `loading(false)` when it ends.
    /// `completion` runs once, on the main queue. Neither is called after `stop()`.
    func speak(
        _ request: WordPronunciationRequest,
        loading: @escaping (Bool) -> Void,
        completion: @escaping (WordPronunciationOutcome) -> Void
    )
    func stop()
}

final class WordPronouncer {
    private let device = DeviceWordPronunciationProvider()
    private let remoteProviders: [WordPronunciationProvider] = [
        ChirpWordPronunciationProvider(),
    ]
    private var currentRequestID: UUID?
    private var loadingHandler: ((Bool) -> Void)?

    /// `onLoading` drives a fetch indicator; it always gets a closing `false`.
    func speak(expression: String, reading: String, onLoading: ((Bool) -> Void)? = nil) {
        stop()
        let request = WordPronunciationRequest(
            expression: expression.trimmingCharacters(in: .whitespacesAndNewlines),
            reading: reading.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        guard !request.spokenText.isEmpty else { return }
        let id = UUID()
        currentRequestID = id
        let tappedAt = CACurrentMediaTime()

        var skipped: String?
        let remote = remoteProviders.first { provider in
            skipped = provider.ineligibility(for: request)
            return skipped == nil
        }
        guard let remote else {
            speakOnDevice(request, id: id, tappedAt: tappedAt, fallbackReason: skipped ?? "no_provider")
            return
        }

        loadingHandler = onLoading
        remote.speak(request, loading: { [weak self] isLoading in
            guard let self, self.currentRequestID == id else { return }
            self.loadingHandler?(isLoading)
            if !isLoading { self.loadingHandler = nil }
        }, completion: { [weak self] outcome in
            guard let self, self.currentRequestID == id else { return }
            self.endLoading()
            switch outcome {
            case .started(let source):
                self.track(provider: remote.name, source: source, tappedAt: tappedAt, fallbackReason: nil, request: request)
            case .failed(let reason):
                self.speakOnDevice(request, id: id, tappedAt: tappedAt, fallbackReason: "\(remote.name)_\(reason)")
            }
        })
    }

    /// True when a tap on this word would use a cloud voice (drives the long-press menu).
    func usesCloudVoice(for request: WordPronunciationRequest) -> Bool {
        remoteProviders.contains { $0.ineligibility(for: request) == nil }
    }

    /// Long-press "Play with iPhone voice".
    func speakOnDevice(_ request: WordPronunciationRequest) {
        stop()
        let id = UUID()
        currentRequestID = id
        speakOnDevice(request, id: id, tappedAt: CACurrentMediaTime(), fallbackReason: "user_choice")
    }

    func stop() {
        currentRequestID = nil
        endLoading()
        remoteProviders.forEach { $0.stop() }
        device.stop()
    }

    private func endLoading() {
        let handler = loadingHandler
        loadingHandler = nil
        handler?(false)
    }

    private func speakOnDevice(_ request: WordPronunciationRequest, id: UUID, tappedAt: CFTimeInterval, fallbackReason: String) {
        device.speak(request, loading: { _ in }) { [weak self] outcome in
            guard let self, self.currentRequestID == id, case .started(let source) = outcome else { return }
            self.track(provider: self.device.name, source: source, tappedAt: tappedAt, fallbackReason: fallbackReason, request: request)
        }
    }

    private func track(provider: String, source: String, tappedAt: CFTimeInterval, fallbackReason: String?, request: WordPronunciationRequest) {
        var properties: [String: Any] = [
            "provider": provider,
            "source": source,
            "latency_ms": Int((CACurrentMediaTime() - tappedAt) * 1000),
            "reading_length": request.reading.count,
        ]
        if let fallbackReason { properties["fallback_reason"] = fallbackReason }
        Analytics.track(.wordPronounced, properties)
    }
}

/// The built-in iOS voice. Always available, works offline.
final class DeviceWordPronunciationProvider: WordPronunciationProvider {
    let name = "device"
    private let speaker = WordUtteranceSpeaker()

    func ineligibility(for request: WordPronunciationRequest) -> String? {
        request.spokenText.isEmpty ? "empty" : nil
    }

    func speak(
        _ request: WordPronunciationRequest,
        loading: @escaping (Bool) -> Void,
        completion: @escaping (WordPronunciationOutcome) -> Void
    ) {
        speaker.speak(request.spokenText, onStarted: { completion(.started(source: "device")) })
    }

    func stop() { speaker.stop() }
}
