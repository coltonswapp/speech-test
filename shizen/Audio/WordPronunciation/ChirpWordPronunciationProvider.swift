//
//  ChirpWordPronunciationProvider.swift
//  shizen
//
//  Google Chirp 3 HD word audio via the gateway's `POST /v1/tts` (Pro only).
//  Clips are cached on disk, so a word is fetched once per device. Any failure
//  returns `false` and the pronouncer falls back to the iOS voice; a 503 from the
//  gateway (`TTS_ENABLED=false`) turns the provider off for the rest of the session.
//

import AVFoundation
import CryptoKit
import Foundation

final class ChirpWordPronunciationProvider: WordPronunciationProvider {
    /// Longer selections stay on the device voice (multi-token spans, phrases).
    static let maxReadingLength = 24
    /// Past this, a cache miss falls back rather than leaving the tap silent.
    private static let requestTimeout: TimeInterval = 4

    private static var disabledForSession = false
    private var player: AVAudioPlayer?
    private var task: Task<Void, Never>?

    private struct Body: Encodable {
        let reading: String
        let expression: String?
    }

    let name = "chirp"

    func ineligibility(for request: WordPronunciationRequest) -> String? {
        if Self.disabledForSession { return "disabled" }
        if !ProMembership.isPro { return "not_pro" }
        if !LLMGatewayClient.isAvailable { return "signed_out" }
        if request.reading.isEmpty || !Self.isKana(request.reading) { return "no_kana_reading" }
        if request.reading.count > Self.maxReadingLength { return "too_long" }
        return nil
    }

    func speak(
        _ request: WordPronunciationRequest,
        loading: @escaping (Bool) -> Void,
        completion: @escaping (WordPronunciationOutcome) -> Void
    ) {
        stop()
        let cacheURL = Self.cacheURL(for: request)
        if let data = try? Data(contentsOf: cacheURL) {
            completion(play(data) ? .started(source: "disk") : .failed(reason: "playback"))
            return
        }
        let expression = Self.isSendableExpression(request.expression) ? request.expression : nil
        loading(true)
        task = Task { @MainActor [weak self] in
            do {
                let data = try await LLMGatewayClient.postData(
                    "v1/tts",
                    body: Body(reading: request.reading, expression: expression),
                    timeout: Self.requestTimeout
                )
                guard !Task.isCancelled, let self else { return }
                Self.store(data, at: cacheURL)
                loading(false)
                completion(self.play(data) ? .started(source: "network") : .failed(reason: "playback"))
            } catch {
                guard !Task.isCancelled else { return }
                loading(false)
                completion(.failed(reason: Self.reason(for: error)))
            }
        }
    }

    private static func reason(for error: Error) -> String {
        switch error {
        case LLMGatewayError.httpStatus(503):
            disabledForSession = true
            return "disabled"
        case LLMGatewayError.httpStatus(429): return "rate_limited"
        case LLMGatewayError.httpStatus(let status): return "http_\(status)"
        case LLMGatewayError.upstream: return "upstream"
        case LLMGatewayError.unauthorized, LLMGatewayError.notSignedIn: return "unauthorized"
        case LLMGatewayError.invalidRequest: return "invalid_request"
        case let urlError as URLError:
            switch urlError.code {
            case .timedOut: return "timeout"
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: return "offline"
            default: return "network"
            }
        default: return "other"
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        player?.stop()
        player = nil
    }

    private func play(_ data: Data) -> Bool {
        do {
            try PlaybackAudioSession.activateForPlayback()
            let audio = try AVAudioPlayer(data: data)
            player = audio
            return audio.play()
        } catch {
            shizenLog("[ChirpWordPronunciation] playback failed: \(error)")
            return false
        }
    }

    // MARK: Disk cache

    private static let cacheDirectory = URL.cachesDirectory
        .appending(path: "WordPronunciation/chirp-v1", directoryHint: .isDirectory)

    private static func cacheURL(for request: WordPronunciationRequest) -> URL {
        let digest = SHA256.hash(data: Data("\(request.expression)\n\(request.reading)".utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return cacheDirectory.appending(path: "\(name).mp3")
    }

    private static func store(_ data: Data, at url: URL) {
        guard !data.isEmpty else { return }
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    // MARK: Validation (mirrors the gateway's checks so bad input never costs a request)

    private static func isKana(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { (0x3041...0x309F).contains($0.value) || (0x30A0...0x30FF).contains($0.value) }
    }

    private static func isSendableExpression(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 32 else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            (0x3041...0x30FF).contains(scalar.value)          // kana + ー
                || (0x4E00...0x9FFF).contains(scalar.value)   // CJK unified
                || (0x3400...0x4DBF).contains(scalar.value)   // CJK ext A
                || scalar.value == 0x3005 || scalar.value == 0x3006 || scalar.value == 0x30F6  // 々 〆 ヶ
        }
    }
}
