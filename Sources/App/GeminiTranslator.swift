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

    /// Flash is the right model here: short lines, low latency, and the quality gap to the larger
    /// models does not show on one sentence of speech.
    static let model = "gemini-2.5-flash"

    static let instruction = """
    You translate live speech into Levantine Arabic as a native speaker from Amman or Beirut would \
    say it out loud. Keep the slang, the sarcasm and the swearing exactly as strong as the original. \
    Never soften or censor. Never explain. Never transliterate. If the line is already Arabic, \
    rewrite it in natural Levantine only when it is clearly another dialect. Reply with one JSON \
    object and nothing else: {"detected": "<BCP-47 language of the source>", "arabic": "<the line>"}
    """

    var session: URLSession = .shared
    var timeout: TimeInterval = 4

    func translate(_ text: String, key: String) async throws -> Result {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Failure.empty }
        guard !key.isEmpty else { throw Failure.noKey }

        var request = URLRequest(url: url(key: key))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body(for: trimmed))

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw Failure.badResponse("HTTP \(http.statusCode): \(String(decoding: data.prefix(200), as: UTF8.self))")
        }
        return try GeminiTranslator.parse(data)
    }

    private func url(key: String) -> URL {
        var components = URLComponents(string: "https://generativelanguage.googleapis.com/v1beta/models/\(GeminiTranslator.model):generateContent")!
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
