#if DEBUG
import Foundation

struct JapaneseChirpClient {
    static let benchmarkVoice = "ja-JP-Chirp3-HD-Aoede"
    static let voices = [
        "Achernar", "Achird", "Algenib", "Algieba", "Alnilam", "Aoede", "Autonoe", "Callirrhoe",
        "Charon", "Despina", "Enceladus", "Erinome", "Fenrir", "Gacrux", "Iapetus", "Kore",
        "Laomedeia", "Leda", "Orus", "Puck", "Pulcherrima", "Rasalgethi", "Sadachbia", "Sadaltager",
        "Schedar", "Sulafat", "Umbriel", "Vindemiatrix", "Zephyr", "Zubenelgenubi",
    ].map { "ja-JP-Chirp3-HD-\($0)" }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration)
    }()

    struct Response: Decodable { let audioContent: Data }
    private struct ErrorEnvelope: Decodable {
        struct Body: Decodable { let message: String? }
        let error: Body
    }

    /// Exactly what goes to Google: logged on each trial so pitch results can be traced to input.
    struct Request: Equatable {
        let text: String
        let pronunciation: String?
    }

    enum Failure: LocalizedError {
        case missingToken, invalidInput, invalidVoice, invalidResponse, emptyAudio, http(Int, String?)

        var status: Int? { if case .http(let code, _) = self { return code } else { return nil } }

        var errorDescription: String? {
            switch self {
            case .missingToken: return "Connect a temporary Google access token first."
            case .invalidInput: return "Enter a Japanese word or phrase up to 100 characters."
            case .invalidVoice: return "Select a Japanese Chirp voice."
            case .invalidResponse: return "Google returned an invalid audio response."
            case .emptyAudio: return "Google returned no audio."
            case .http(let code, let message):
                let hint: String
                switch code {
                case 401: hint = "Google access token expired or is invalid."
                case 403: hint = "Google denied access. Check the project, billing, and Text-to-Speech API."
                case 429: hint = "Google rate limited the request."
                default: hint = "Google returned HTTP \(code)."
                }
                guard let message, !message.isEmpty else { return hint }
                return "\(hint) \(message)"
            }
        }
    }

    static func validate(input: JapaneseTTSInput, voice: String, token: String) throws {
        guard !token.isEmpty else { throw Failure.missingToken }
        guard !input.expression.isEmpty, input.expression.count <= 100, input.reading.count <= 100 else {
            throw Failure.invalidInput
        }
        guard voices.contains(voice) else { throw Failure.invalidVoice }
    }

    static func request(for input: JapaneseTTSInput, mode: JapaneseTTSPronunciationMode) -> Request {
        switch mode {
        case .pitchOnly:
            return Request(text: input.expression, pronunciation: input.pitch)
        case .kanji:
            return Request(text: input.expression, pronunciation: nil)
        case .kana:
            return Request(text: input.spokenText, pronunciation: nil)
        case .reading:
            return Request(text: input.expression, pronunciation: input.pitch ?? input.readingPronunciation)
        }
    }

    static func synthesize(_ request: Request, voice: String, token: String, project: String) async throws -> Data {
        var synthesisInput: [String: Any] = ["text": request.text]
        if let pronunciation = request.pronunciation {
            synthesisInput["customPronunciations"] = ["pronunciations": [[
                "phrase": request.text,
                "phoneticEncoding": "PHONETIC_ENCODING_JAPANESE_YOMIGANA",
                "pronunciation": pronunciation,
            ]]]
        }
        let body: [String: Any] = [
            "input": synthesisInput,
            "voice": ["languageCode": "ja-JP", "name": voice],
            "audioConfig": ["audioEncoding": "LINEAR16"],
        ]
        var urlRequest = URLRequest(url: URL(string: "https://texttospeech.googleapis.com/v1/text:synthesize")!)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue(project, forHTTPHeaderField: "x-goog-user-project")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control")
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        guard (200...299).contains(http.statusCode) else {
            let message = (try? JSONDecoder().decode(ErrorEnvelope.self, from: data))?.error.message
                ?? String(data: data.prefix(300), encoding: .utf8)
            shizenLog("Chirp HTTP \(http.statusCode): \(message ?? "no body")")
            throw Failure.http(http.statusCode, message)
        }
        guard let audio = try? JSONDecoder().decode(Response.self, from: data).audioContent else { throw Failure.invalidResponse }
        guard !audio.isEmpty else { throw Failure.emptyAudio }
        return audio
    }

    static func billableCharacters(_ request: Request) -> Int {
        request.text.unicodeScalars.count
    }
}
#endif
