//
//  ChirpWordPronunciationProvider.swift
//  shizen
//
//  Google Chirp 3 HD word audio via the gateway's `POST /v1/tts` (Pro only).
//  Clips are cached on disk with the server's ETag. A cached clip plays at once;
//  when it's older than `revalidateAfter` the phone asks the gateway in the
//  background whether it changed (a bodiless 304 if not), so a word fixed in
//  Studio reaches phones that already had the old clip. Any failure falls back
//  to the iOS voice; a 503 (`TTS_ENABLED=false`) turns Chirp off for the session.
//

import AVFoundation
import CryptoKit
import Foundation
import UIKit

final class ChirpWordPronunciationProvider: WordPronunciationProvider {
    /// Longer selections stay on the device voice (multi-token spans, phrases).
    static let maxReadingLength = 24
    /// Past this, a cache miss falls back rather than leaving the tap silent.
    private static let requestTimeout: TimeInterval = 4
    #if DEBUG
    private static let revalidateAfter: TimeInterval = 0
    #else
    private static let revalidateAfter: TimeInterval = 24 * 60 * 60
    #endif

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
        let entry = Self.entry(for: request)
        if let data = try? Data(contentsOf: entry.audio) {
            completion(play(data) ? .started(source: "disk") : .failed(reason: "playback"))
            if entry.isStale { Self.revalidate(request, entry: entry) }
            return
        }
        loading(true)
        task = Task { @MainActor [weak self] in
            do {
                let (data, response) = try await LLMGatewayClient.postConditional(
                    "v1/tts", body: Self.body(for: request), ifNoneMatch: nil, timeout: Self.requestTimeout
                )
                guard !Task.isCancelled, let self else { return }
                Self.store(data, etag: response.value(forHTTPHeaderField: "ETag"), in: entry)
                loading(false)
                completion(self.play(data) ? .started(source: "network") : .failed(reason: "playback"))
            } catch {
                guard !Task.isCancelled else { return }
                loading(false)
                completion(.failed(reason: Self.reason(for: error)))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        player?.stop()
        player = nil
    }

    /// Drops this word's clip so the next tap fetches it fresh (e.g. right after a report).
    static func forget(_ request: WordPronunciationRequest) {
        let entry = entry(for: request)
        try? FileManager.default.removeItem(at: entry.audio)
        try? FileManager.default.removeItem(at: entry.etag)
    }

    private struct ReportBody: Encodable {
        let reportId: String
        let reading: String
        let expression: String?
        let reasons: [String]
        let note: String?
        let appVersion: String?
        let osVersion: String
    }

    /// "Sounds wrong". Groups into one Studio issue per word; also forgets the local clip.
    static func report(_ request: WordPronunciationRequest, reasons: [String], note: String?) async throws {
        let body = ReportBody(
            reportId: UUID().uuidString.lowercased(),
            reading: request.reading,
            expression: isSendableExpression(request.expression) ? request.expression : nil,
            reasons: reasons,
            note: note.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : String($0.prefix(500)) },
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            osVersion: UIDevice.current.systemVersion
        )
        _ = try await LLMGatewayClient.postData("v1/tts/report", body: body, timeout: 10)
        forget(request)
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

    private static func body(for request: WordPronunciationRequest) -> Body {
        Body(reading: request.reading, expression: isSendableExpression(request.expression) ? request.expression : nil)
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

    // MARK: Disk cache

    private struct Entry {
        let audio: URL
        let etag: URL
        /// Last time the server confirmed this clip (the audio file's modification date).
        var isStale: Bool {
            let modified = (try? audio.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return Date().timeIntervalSince(modified ?? .distantPast) >= revalidateAfter
        }
    }

    private static let cacheDirectory = URL.cachesDirectory
        .appending(path: "WordPronunciation/chirp-v1", directoryHint: .isDirectory)
    private static var revalidating = Set<URL>()

    private static func entry(for request: WordPronunciationRequest) -> Entry {
        let digest = SHA256.hash(data: Data("\(request.expression)\n\(request.reading)".utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return Entry(audio: cacheDirectory.appending(path: "\(name).mp3"), etag: cacheDirectory.appending(path: "\(name).etag"))
    }

    private static func store(_ data: Data, etag: String?, in entry: Entry) {
        guard !data.isEmpty else { return }
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? data.write(to: entry.audio, options: .atomic)
        if let etag { try? Data(etag.utf8).write(to: entry.etag, options: .atomic) }
        else { try? FileManager.default.removeItem(at: entry.etag) }
    }

    /// Background check after a cached play. 304 → mark fresh; 200 → replace for the next tap.
    private static func revalidate(_ request: WordPronunciationRequest, entry: Entry) {
        guard !revalidating.contains(entry.audio) else { return }
        revalidating.insert(entry.audio)
        let etag = (try? String(contentsOf: entry.etag, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
            defer { revalidating.remove(entry.audio) }
            do {
                let (data, response) = try await LLMGatewayClient.postConditional(
                    "v1/tts", body: body(for: request), ifNoneMatch: etag, timeout: 10
                )
                if response.statusCode == 304 {
                    try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: entry.audio.path)
                } else {
                    store(data, etag: response.value(forHTTPHeaderField: "ETag"), in: entry)
                }
            } catch {
                // Keep the old clip; try again on a later tap.
            }
        }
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
