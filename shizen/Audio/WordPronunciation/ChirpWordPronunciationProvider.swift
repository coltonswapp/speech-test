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

    func canSpeak(_ request: WordPronunciationRequest) -> Bool {
        guard !Self.disabledForSession, ProMembership.isPro, LLMGatewayClient.isAvailable else { return false }
        return !request.reading.isEmpty
            && request.reading.count <= Self.maxReadingLength
            && Self.isKana(request.reading)
    }

    func speak(_ request: WordPronunciationRequest, completion: @escaping (Bool) -> Void) {
        stop()
        let cacheURL = Self.cacheURL(for: request)
        if let data = try? Data(contentsOf: cacheURL) {
            completion(play(data))
            return
        }
        let expression = Self.isSendableExpression(request.expression) ? request.expression : nil
        task = Task { @MainActor [weak self] in
            do {
                let data = try await LLMGatewayClient.postData(
                    "v1/tts",
                    body: Body(reading: request.reading, expression: expression),
                    timeout: Self.requestTimeout
                )
                guard !Task.isCancelled, let self else { return }
                Self.store(data, at: cacheURL)
                completion(self.play(data))
            } catch {
                if case LLMGatewayError.httpStatus(503) = error { Self.disabledForSession = true }
                guard !Task.isCancelled else { return }
                completion(false)
            }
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
