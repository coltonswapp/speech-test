#if DEBUG
import AVFoundation
import Network
import QuartzCore
import UIKit

enum JapaneseTTSMode: String, CaseIterable, Codable {
    case current = "Current voice"
    case direct = "Chirp direct"
    case device = "Device hit"
}

struct JapaneseTTSTrial: Codable, Identifiable {
    let id: UUID
    let date: Date
    let mode: JapaneseTTSMode
    let source: String
    let fixtureID: String?
    let expression: String
    let reading: String
    let voice: String
    let network: String
    let firstTap: Bool
    var route: String
    let device: String
    let os: String
    let timingEndpoint: String
    var bytesReadyMS: Double?
    var preparedMS: Double?
    var playbackMS: Double?
    var requestMS: Double?
    var totalMS: Double?
    var bytes: Int?
    var characters: Int = 0
    var attempts: Int = 0
    var outcome = "Pending"
    var quality: String?
    // Optional so history saved by earlier builds still decodes.
    var pronunciationMode: String?
    var sentText: String?
    var sentPronunciation: String?
    var note: String?
}

struct JapaneseTTSReview: Codable {
    enum Verdict: String, Codable {
        case correct = "Correct"
        case pitchFixed = "Pitch wrong · mark fixed it"
        case pitchUnfixed = "Pitch wrong · no mark fixed it"
        case reading = "Reading wrong"
    }

    let fixtureID: String
    let expression: String
    let reading: String
    let voice: String
    let verdict: Verdict
    let chosenPitch: String?
    let date: Date
}

/// One debug session shared by the playground and real dictionary word buttons.
/// The access token is intentionally memory-only. Trial history contains timing data and inputs only.
final class JapaneseTTSTestSession {
    static let shared = JapaneseTTSTestSession()
    static let changed = Notification.Name("JapaneseTTSTestSession.changed")

    var mode: JapaneseTTSMode = .current { didSet { publish() } }
    var useForDictionary = false { didSet { publish() } }
    var chirpVoice = JapaneseChirpClient.benchmarkVoice { didSet { publish() } }
    var pronunciationMode: JapaneseTTSPronunciationMode = .pitchOnly { didSet { publish() } }
    var appleVoiceID: String? { didSet { publish() } }
    private(set) var project = "shizen-studio"
    private var token = ""
    var hasToken: Bool { !token.isEmpty }
    private(set) var trials: [JapaneseTTSTrial] = []
    private(set) var network = "Unknown"
    private(set) var status = "Ready"
    private(set) var seedProgress: String?
    private(set) var isSeeding = false
    private var firstTap = true
    private let monitor = NWPathMonitor()
    private let speaker = WordUtteranceSpeaker()
    private var player: AVAudioPlayer?
    private var pending: JapaneseTTSTrial?
    private var startedAt = 0.0
    private var operation: Task<Void, Never>?
    private var seedOperation: Task<Void, Never>?
    private var lastAudio: (fixture: JapaneseTTSFixture, voice: String, data: Data)?

    var currentAppleVoice: AVSpeechSynthesisVoice? {
        appleVoiceID.flatMap(AVSpeechSynthesisVoice.init(identifier:))
            ?? WordUtteranceSpeaker.resolvedVoice(identifier: "ja-JP")
    }

    var canSaveLast: Bool { lastAudio != nil }

    private init() {
        // `simctl launch` can pass a temporary token as a child-process environment value.
        // Nothing is written to the Xcode scheme or a preferences file.
        let environment = ProcessInfo.processInfo.environment
        if let accessToken = environment["SHIZEN_TTS_ACCESS_TOKEN"], !accessToken.isEmpty {
            token = accessToken
            project = environment["SHIZEN_TTS_PROJECT"] ?? project
            mode = .direct
            status = "Token loaded for this session"
        }
        if let data = try? Data(contentsOf: Self.historyURL),
           let saved = try? JSONDecoder().decode([JapaneseTTSTrial].self, from: data) {
            trials = saved
        }
        if let data = try? Data(contentsOf: Self.reviewsURL),
           let saved = try? JSONDecoder().decode([JapaneseTTSReview].self, from: data) {
            reviews = saved
        }
        monitor.pathUpdateHandler = { [weak self] path in
            let label: String
            if path.status != .satisfied { label = "Offline" }
            else if path.usesInterfaceType(.wifi) { label = "Wi-Fi" }
            else if path.usesInterfaceType(.cellular) { label = "Cellular" }
            else if path.usesInterfaceType(.wiredEthernet) { label = "Wired" }
            else { label = "Other" }
            Task { @MainActor [weak self] in
                self?.network = label
                self?.publish()
            }
        }
        monitor.start(queue: DispatchQueue(label: "JapaneseTTSTest.network"))
    }

    func connect(token: String, project: String) {
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedProject = project.trimmingCharacters(in: .whitespacesAndNewlines)
        self.project = trimmedProject.isEmpty ? "shizen-studio" : trimmedProject
        if hasToken {
            mode = .direct
            status = "Token loaded for this session"
        } else {
            status = "Token cleared"
        }
        publish()
    }

    func disconnect() {
        stop()
        cancelSeed()
        token = ""
        status = "Token cleared"
        publish()
    }

    func play(_ input: JapaneseTTSInput, source: String, mode override: JapaneseTTSMode? = nil, pronunciation: JapaneseTTSPronunciationMode? = nil, onOutcome: ((String) -> Void)? = nil) {
        let tap = CACurrentMediaTime()
        stop()
        let mode = override ?? self.mode
        let pronunciationMode = pronunciation ?? self.pronunciationMode
        startedAt = tap
        let id = UUID()
        let voice = mode == .current ? (currentAppleVoice?.identifier ?? "ja-JP default") : chirpVoice
        pending = trial(id: id, input: input, mode: mode, source: source, voice: voice, first: firstTap)
        firstTap = false
        status = "Preparing…"
        publish()
        if mode == .direct { lastAudio = nil }
        if isSeeding {
            finish(id, outcome: "Wait for device seeding to finish", callback: onOutcome)
            return
        }
        if input.expression.isEmpty {
            finish(id, outcome: "Enter Japanese text", callback: onOutcome)
            return
        }
        if mode == .current {
            status = "Starting iOS speech…"
            operation = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                self?.finish(id, outcome: "Speech start timeout", callback: onOutcome)
                self?.speaker.stop()
            }
            speaker.speak(input.spokenText, voice: currentAppleVoice, onStarted: { [weak self] in
                guard let self, self.pending?.id == id else { return }
                self.pending?.playbackMS = self.elapsed
                self.pending?.route = Self.audioRoute
                self.finish(id, outcome: "Played", callback: onOutcome)
            })
            return
        }
        let requestToken = token
        let requestProject = project
        operation = Task { [weak self] in
            guard let self else { return }
            do {
                let data: Data
                if mode == .direct {
                    try JapaneseChirpClient.validate(input: input, voice: voice, token: requestToken)
                    let request = JapaneseChirpClient.request(for: input, mode: pronunciationMode)
                    self.record(request, mode: pronunciationMode, into: id)
                    self.status = "Requesting Chirp…"
                    self.publish()
                    let requestStart = CACurrentMediaTime()
                    defer { if self.pending?.id == id { self.pending?.requestMS = (CACurrentMediaTime() - requestStart) * 1000 } }
                    do {
                        data = try await JapaneseChirpClient.synthesize(request, voice: voice, token: requestToken, project: requestProject)
                    } catch let failure as JapaneseChirpClient.Failure where failure.status == 400 && request.pronunciation != nil {
                        // Google rejected the Yomigana override. Retry once as plain text so the tap
                        // still plays, and keep the rejection message on the trial.
                        guard self.pending?.id == id else { return }
                        let fallback = JapaneseChirpClient.Request(text: request.text, pronunciation: nil)
                        self.pending?.note = "Override rejected, played plain text: \(failure.localizedDescription)"
                        self.pending?.attempts += 1
                        self.pending?.characters += JapaneseChirpClient.billableCharacters(fallback)
                        self.status = "Override rejected, retrying as plain text…"
                        self.publish()
                        data = try await JapaneseChirpClient.synthesize(fallback, voice: voice, token: requestToken, project: requestProject)
                    }
                    guard self.pending?.id == id else { return }
                } else {
                    guard let fixture = input.fixture else { throw StorageFailure.fixtureRequired }
                    let url = Self.cacheURL(fixture: fixture, voice: voice)
                    guard FileManager.default.fileExists(atPath: url.path) else { throw StorageFailure.missingFile }
                    data = try Data(contentsOf: url)
                }
                try Task.checkCancellation()
                guard self.pending?.id == id else { return }
                self.pending?.bytesReadyMS = self.elapsed
                self.pending?.bytes = data.count
                try PlaybackAudioSession.activateForPlayback()
                let audio = try AVAudioPlayer(data: data)
                guard audio.prepareToPlay() else { throw StorageFailure.prepareFailed }
                self.pending?.preparedMS = self.elapsed
                self.player = audio
                guard audio.play() else { throw StorageFailure.playFailed }
                self.pending?.playbackMS = self.elapsed
                self.pending?.route = Self.audioRoute
                if mode == .direct, let fixture = input.fixture {
                    self.lastAudio = (fixture, voice, data)
                }
                self.finish(id, outcome: "Played", callback: onOutcome)
            } catch {
                guard self.pending?.id == id else { return }
                let result = (error as? URLError)?.code == .timedOut ? "Request timeout" : error.localizedDescription
                self.finish(id, outcome: result, callback: onOutcome)
            }
        }
    }

    private func trial(id: UUID, input: JapaneseTTSInput, mode: JapaneseTTSMode, source: String, voice: String, first: Bool) -> JapaneseTTSTrial {
        JapaneseTTSTrial(
            id: id, date: Date(), mode: mode, source: source, fixtureID: input.fixture?.id,
            expression: input.expression, reading: input.reading, voice: voice, network: network, firstTap: first,
            route: Self.audioRoute, device: Self.deviceIdentifier, os: UIDevice.current.systemVersion,
            timingEndpoint: mode == .current ? "AVSpeechSynthesizer.didStart" : "AVAudioPlayer.play returned true"
        )
    }

    private func record(_ request: JapaneseChirpClient.Request, mode: JapaneseTTSPronunciationMode, into id: UUID) {
        guard pending?.id == id else { return }
        pending?.pronunciationMode = mode.rawValue
        pending?.sentText = request.text
        pending?.sentPronunciation = request.pronunciation
        pending?.characters = JapaneseChirpClient.billableCharacters(request)
        pending?.attempts = 1
    }

    private var elapsed: Double { (CACurrentMediaTime() - startedAt) * 1000 }

    private func finish(_ id: UUID, outcome: String, callback: ((String) -> Void)? = nil) {
        guard var row = pending, row.id == id else { return }
        row.outcome = outcome
        row.totalMS = elapsed
        pending = nil
        operation?.cancel()
        operation = nil
        append(row)
        if outcome == "Played" {
            status = String(format: "Playback started in %.0f ms", row.playbackMS ?? 0)
            if row.note != nil { status += " · override rejected" }
        } else {
            status = outcome
        }
        publish()
        callback?(outcome)
    }

    func stop() {
        if let id = pending?.id { finish(id, outcome: "Cancelled by another action") }
        operation?.cancel()
        operation = nil
        speaker.stop()
        player?.stop()
        player = nil
    }

    private enum StorageFailure: LocalizedError {
        case fixtureRequired, missingFile, prepareFailed, playFailed
        var errorDescription: String? {
            switch self {
            case .fixtureRequired: return "Choose a benchmark fixture for device replay."
            case .missingFile: return "Device file missing. Seed this fixture first."
            case .prepareFailed: return "Could not prepare audio."
            case .playFailed: return "Could not start audio playback."
            }
        }
    }

    private static var cacheDirectory: URL {
        URL.cachesDirectory.appending(path: "JapaneseTTSTest-v1", directoryHint: .isDirectory)
    }

    private static func cacheURL(fixture: JapaneseTTSFixture, voice: String) -> URL {
        cacheDirectory.appending(path: voice, directoryHint: .isDirectory)
            .appending(path: "\(fixture.id).wav")
    }

    private static func save(_ audio: Data, fixture: JapaneseTTSFixture, voice: String) throws {
        let url = cacheURL(fixture: fixture, voice: voice)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try audio.write(to: url, options: .atomic)
    }

    func savedCount(voice: String) -> Int {
        JapaneseTTSFixture.all.filter { FileManager.default.fileExists(atPath: Self.cacheURL(fixture: $0, voice: voice).path) }.count
    }

    func saveLastAudio() throws {
        guard let lastAudio else { throw StorageFailure.fixtureRequired }
        try Self.save(lastAudio.data, fixture: lastAudio.fixture, voice: lastAudio.voice)
        status = "Saved \(lastAudio.fixture.expression) to device"
        publish()
    }

    func removeFile(for input: JapaneseTTSInput) throws {
        guard let fixture = input.fixture else { throw StorageFailure.fixtureRequired }
        let url = Self.cacheURL(fixture: fixture, voice: chirpVoice)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        status = "Device file removed"
        publish()
    }

    func seedMissingFixtures() {
        guard !isSeeding, hasToken else { return }
        stop()
        let voice = chirpVoice
        let seedToken = token
        let seedProject = project
        isSeeding = true
        seedProgress = "Preparing fixtures…"
        publish()
        seedOperation = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isSeeding = false
                self.seedOperation = nil
                self.publish()
            }
            for fixture in JapaneseTTSFixture.all {
                if Task.isCancelled { break }
                if FileManager.default.fileExists(atPath: Self.cacheURL(fixture: fixture, voice: voice).path) { continue }
                self.seedProgress = "Seeding \(self.savedCount(voice: voice) + 1)/30 · \(fixture.expression)"
                self.publish()
                let input = JapaneseTTSInput(fixture: fixture)
                var row = self.trial(id: UUID(), input: input, mode: .direct, source: "seed", voice: voice, first: false)
                let request = JapaneseChirpClient.request(for: input, mode: self.pronunciationMode)
                let start = CACurrentMediaTime()
                row.attempts = 1
                row.characters = JapaneseChirpClient.billableCharacters(request)
                row.pronunciationMode = self.pronunciationMode.rawValue
                row.sentText = request.text
                row.sentPronunciation = request.pronunciation
                do {
                    let data = try await JapaneseChirpClient.synthesize(request, voice: voice, token: seedToken, project: seedProject)
                    row.requestMS = (CACurrentMediaTime() - start) * 1000
                    row.bytes = data.count
                    try Task.checkCancellation()
                    // Verify the clip is playable before persisting it.
                    _ = try AVAudioPlayer(data: data)
                    try Self.save(data, fixture: fixture, voice: voice)
                    row.outcome = "Seeded"
                } catch {
                    row.requestMS = (CACurrentMediaTime() - start) * 1000
                    row.outcome = error.localizedDescription
                    row.totalMS = (CACurrentMediaTime() - start) * 1000
                    self.append(row)
                    self.seedProgress = "Stopped · \(row.outcome)"
                    return
                }
                row.totalMS = (CACurrentMediaTime() - start) * 1000
                self.append(row)
            }
            self.seedProgress = "\(self.savedCount(voice: voice))/30 files on device"
        }
    }

    func cancelSeed() { seedOperation?.cancel() }

    func rateLatest(_ quality: String) {
        guard let index = trials.lastIndex(where: { $0.source != "seed" }), trials[index].outcome == "Played" else { return }
        trials[index].quality = quality
        persist()
        publish()
    }

    // MARK: Review verdicts (one per fixture and voice)

    private(set) var reviews: [JapaneseTTSReview] = []

    func review(for fixture: JapaneseTTSFixture, voice: String) -> JapaneseTTSReview? {
        reviews.first { $0.fixtureID == fixture.id && $0.voice == voice }
    }

    func saveReview(_ fixture: JapaneseTTSFixture, voice: String, verdict: JapaneseTTSReview.Verdict, chosenPitch: String? = nil) {
        reviews.removeAll { $0.fixtureID == fixture.id && $0.voice == voice }
        reviews.append(JapaneseTTSReview(fixtureID: fixture.id, expression: fixture.expression, reading: fixture.reading,
                                         voice: voice, verdict: verdict, chosenPitch: chosenPitch, date: Date()))
        persistReviews()
        publish()
    }

    func clearReviews(voice: String) {
        reviews.removeAll { $0.voice == voice }
        persistReviews()
        publish()
    }

    private static var reviewsURL: URL {
        URL.applicationSupportDirectory.appending(path: "JapaneseTTSTest-reviews.json")
    }

    private func persistReviews() {
        do {
            try FileManager.default.createDirectory(at: Self.reviewsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(reviews).write(to: Self.reviewsURL, options: .atomic)
        } catch {
            shizenLog("Japanese TTS reviews could not be saved")
        }
    }

    func reviewCSV() -> String {
        func quote(_ value: String) -> String { "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let formatter = ISO8601DateFormatter()
        let header = "date,voice,fixture_id,expression,reading,verdict,chosen_pitch,reference_pitch"
        let lines = reviews.sorted { $0.date < $1.date }.map { row in
            let reference = JapaneseTTSFixture.all.first { $0.id == row.fixtureID }?.pitch ?? ""
            return [formatter.string(from: row.date), row.voice, row.fixtureID, row.expression, row.reading,
                    row.verdict.rawValue, row.chosenPitch ?? "", reference].map(quote).joined(separator: ",")
        }
        return ([header] + lines).joined(separator: "\r\n") + "\r\n"
    }

    func clearHistory() {
        trials.removeAll()
        persist()
        publish()
    }

    private func append(_ row: JapaneseTTSTrial) {
        trials.append(row)
        persist()
    }

    private static var historyURL: URL {
        URL.applicationSupportDirectory.appending(path: "JapaneseTTSTest-trials.json")
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(at: Self.historyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(trials).write(to: Self.historyURL, options: .atomic)
        } catch {
            shizenLog("Japanese TTS history could not be saved")
        }
    }

    func csv() -> String {
        let fields = ["date", "mode", "source", "fixture_id", "expression", "reading", "voice", "network", "first_repeat", "route", "device", "ios", "timing_endpoint", "bytes_ready_ms", "prepared_ms", "playback_ms", "request_roundtrip_ms", "total_ms", "bytes", "billable_characters_estimate", "synthesis_attempts", "outcome", "quality", "pronunciation_mode", "sent_text", "sent_yomigana", "note"]
        func quote(_ value: String) -> String { "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        func number(_ value: Double?) -> String { value.map { String(format: "%.3f", $0) } ?? "" }
        let formatter = ISO8601DateFormatter()
        let lines = trials.map { row -> String in
            let values = [formatter.string(from: row.date), row.mode.rawValue, row.source, row.fixtureID ?? "", row.expression, row.reading,
                          row.voice, row.network, row.firstTap ? "first" : "repeat", row.route, row.device, row.os, row.timingEndpoint,
                          number(row.bytesReadyMS), number(row.preparedMS), number(row.playbackMS), number(row.requestMS), number(row.totalMS),
                          row.bytes.map(String.init) ?? "", String(row.characters), String(row.attempts), row.outcome, row.quality ?? "",
                          row.pronunciationMode ?? "", row.sentText ?? "", row.sentPronunciation ?? "", row.note ?? ""]
            return values.map(quote).joined(separator: ",")
        }
        return ([fields.joined(separator: ",")] + lines).joined(separator: "\r\n") + "\r\n"
    }

    private static var audioRoute: String {
        AVAudioSession.sharedInstance().currentRoute.outputs.map { "\($0.portType.rawValue): \($0.portName)" }.joined(separator: " / ")
    }

    private static var deviceIdentifier: String {
        if let simulator = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return "Simulator \(simulator)" }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    private func publish() { NotificationCenter.default.post(name: Self.changed, object: self) }
}
#endif
