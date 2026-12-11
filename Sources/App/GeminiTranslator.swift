import Foundation

/// Translates a transcript into spoken Levantine Arabic with Gemini.
///
/// Apple's on-device translation is literal, and a literal rendering of street speech reads wrong:
/// it drops the slang and launders the swearing. This sends only the text, never audio, and asks
/// for the line a native speaker would actually say.
struct GeminiTranslator {
    struct Result: Equatable {
        let arabic: String
        let detectedLanguage: String?
    }

    enum Failure: LocalizedError {
        case noKey
        case badResponse(String)
        case empty

        var errorDescription: String? {
            switch self {
            case .noKey: return "no Gemini key saved"
            case .badResponse(let detail): return "Gemini answered with \(detail)"
            case .empty: return "Gemini returned no text"
            }
        }
    }

    /// Tried in order. Google retires model names for new keys without warning (2.5 Flash already
    /// answers "no longer available to new users"), so the first name that works wins and the rest
    /// are there for the day the first one stops.
    static let models = [
        "gemini-3.5-flash-lite",
        "gemini-2.5-flash-lite",
        "gemini-2.5-flash"
    ]

    static let instruction = """
    You translate live subtitles into Arabic for an adult audience. Use simple everyday Arabic in \
    subtitle register: not classical (fusha) and not a regional dialect. Translate strictly what \
    was said and nothing more: no additions, no inference, no filling in gaps, no summarising what \
    the video probably means, nothing the speaker did not say. Profanity is allowed and required: \
    keep every vulgar word at full strength with the real Arabic street equivalent, never a \
    euphemism, never softened, never dropped. Keep the line short enough to sit in one subtitle \
    line. Reply with one JSON object and nothing else: {"detected": "<BCP-47 language of the \
    source>", "arabic": "<the line>"}
    """

    var session: URLSession = .shared
    var timeout: TimeInterval = 4
    /// The model that last answered, so a retired name is not retried on every line.
    private(set) static var workingModel: String?

    func translate(_ text: String, key: String) async throws -> Result {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Failure.empty }
        guard !key.isEmpty else { throw Failure.noKey }

        var lastFailure: Failure = .badResponse("no model was tried")
        for model in GeminiTranslator.modelsInOrder() {
            do {
                return try await send(trimmed, key: key, model: model)
            } catch let failure as Failure {
                lastFailure = failure
                if case .badResponse(let detail) = failure, GeminiTranslator.isModelGone(detail) {
                    continue
                }
                throw failure
            }
        }
        throw lastFailure
    }

    private func send(_ text: String, key: String, model: String) async throws -> Result {
        var request = URLRequest(url: url(key: key, model: model))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body(for: text))

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw Failure.badResponse("HTTP \(http.statusCode) from \(model): \(String(decoding: data.prefix(200), as: UTF8.self))")
        }
        let result = try GeminiTranslator.parse(data)
        GeminiTranslator.workingModel = model
        return result
    }

    static func modelsInOrder() -> [String] {
        guard let working = workingModel, models.contains(working) else { return models }
        return [working] + models.filter { $0 != working }
    }

    /// Google's retirement answer is a 404 or a 400 naming the model, so the next name is worth a try.
    static func isModelGone(_ detail: String) -> Bool {
        let lowered = detail.lowercased()
        return lowered.contains("no longer available")
            || lowered.contains("not found")
            || lowered.contains("is not supported")
            || lowered.contains("http 404")
    }

    private func url(key: String, model: String) -> URL {
        var components = URLComponents(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")!
        components.queryItems = [URLQueryItem(name: "key", value: key)]
        return components.url!
    }

    private func body(for text: String) -> [String: Any] {
        [
            "systemInstruction": ["parts": [["text": GeminiTranslator.instruction]]],
            "contents": [["role": "user", "parts": [["text": text]]]],
            "generationConfig": [
                "temperature": 0.4,
                "responseMimeType": "application/json"
            ]
        ]
    }

    /// Reads the model's reply. Kept separate so it can be tested without a network call.
    static func parse(_ data: Data) throws -> Result {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]],
              let text = parts.compactMap({ $0["text"] as? String }).joined() as String?,
              !text.isEmpty else {
            throw Failure.badResponse("no candidates: \(String(decoding: data.prefix(200), as: UTF8.self))")
        }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let object = try? JSONSerialization.jsonObject(with: Data(cleaned.utf8)) as? [String: Any],
           let arabic = object["arabic"] as? String {
            return Result(arabic: arabic.trimmingCharacters(in: .whitespacesAndNewlines),
                          detectedLanguage: object["detected"] as? String)
        }
        // The model sometimes ignores the JSON instruction and answers with the line itself.
        return Result(arabic: cleaned, detectedLanguage: nil)
    }
}
