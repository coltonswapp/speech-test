//
//  WordPronouncer.swift
//  shizen
//
//  Speaks a single tapped word through the first provider that can take it,
//  falling back to the on-device voice. Providers are swappable: to pull a
//  cloud voice out, drop it from `remoteProviders` (or switch it off server-side).
//

import Foundation

struct WordPronunciationRequest: Equatable {
    /// Written form as shown (may be kanji, may be empty).
    let expression: String
    /// Kana reading; what the on-device voice speaks.
    let reading: String

    var spokenText: String { reading.isEmpty ? expression : reading }
}

protocol WordPronunciationProvider: AnyObject {
    /// Cheap, synchronous check; false means "skip me" with no network work done.
    func canSpeak(_ request: WordPronunciationRequest) -> Bool
    /// Calls `completion(true)` once audio starts, or `completion(false)` if nothing played
    /// so the caller can fall back. Not called after `stop()`.
    func speak(_ request: WordPronunciationRequest, completion: @escaping (Bool) -> Void)
    func stop()
}

final class WordPronouncer {
    private let device = DeviceWordPronunciationProvider()
    private let remoteProviders: [WordPronunciationProvider] = [
        ChirpWordPronunciationProvider(),
    ]
    private var currentRequestID: UUID?

    func speak(expression: String, reading: String) {
        stop()
        let request = WordPronunciationRequest(
            expression: expression.trimmingCharacters(in: .whitespacesAndNewlines),
            reading: reading.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        guard !request.spokenText.isEmpty else { return }
        guard let remote = remoteProviders.first(where: { $0.canSpeak(request) }) else {
            device.speak(request) { _ in }
            return
        }
        let id = UUID()
        currentRequestID = id
        remote.speak(request) { [weak self] started in
            guard let self, self.currentRequestID == id else { return }
            self.currentRequestID = nil
            if !started { self.device.speak(request) { _ in } }
        }
    }

    func stop() {
        currentRequestID = nil
        remoteProviders.forEach { $0.stop() }
        device.stop()
    }
}

/// The built-in iOS voice. Always available, works offline.
final class DeviceWordPronunciationProvider: WordPronunciationProvider {
    private let speaker = WordUtteranceSpeaker()

    func canSpeak(_ request: WordPronunciationRequest) -> Bool { !request.spokenText.isEmpty }

    func speak(_ request: WordPronunciationRequest, completion: @escaping (Bool) -> Void) {
        speaker.speak(request.spokenText, onStarted: { completion(true) })
    }

    func stop() { speaker.stop() }
}
