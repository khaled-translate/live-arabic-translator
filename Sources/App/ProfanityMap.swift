import Foundation

/// Strong-language correction layer that sits on top of Apple's translation.
///
/// English phrases that Apple tends to soften are swapped for inert tokens before
/// the text reaches the translator, then put back as the Levantine Arabic the user
/// asked for. The translator never sees the swear word, so it cannot water it down.
///
/// The list lives in `ProfanityMap.json`. Replacing the file in the app's Documents
/// folder (visible in the Files app) changes the map without a new build.
final class ProfanityMap {
    struct Entry: Codable {
        let english: [String]
        let arabic: String
    }

    static let shared = ProfanityMap()

    private(set) var entries: [Entry] = []
    private(set) var sourceDescription = "none"

    private init() {
        load()
    }

    static var overrideURL: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("ProfanityMap.json")
    }

    func load() {
        if let url = Self.overrideURL,
           let data = try? Data(contentsOf: url),
           let parsed = try? JSONDecoder().decode([Entry].self, from: data),
           !parsed.isEmpty {
            entries = parsed
            sourceDescription = "Documents/ProfanityMap.json"
            return
        }
        if let url = Bundle.main.url(forResource: "ProfanityMap", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let parsed = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = parsed
            sourceDescription = "bundled"
        }
    }

    /// Replaces mapped English phrases with inert tokens the translator passes through.
    func mask(_ text: String) -> (text: String, tokens: [String: String]) {
        var result = text
        var tokens: [String: String] = [:]
        var counter = 0
        for entry in entries {
            for phrase in entry.english.sorted(by: { $0.count > $1.count }) {
                while let range = result.range(of: phrase, options: [.caseInsensitive]) {
                    counter += 1
                    let token = "Zq\(counter)qZ"
                    tokens[token] = entry.arabic
                    result.replaceSubrange(range, with: token)
                }
            }
        }
        return (result, tokens)
    }

    /// Puts the strong Arabic back in place of the tokens.
    func restore(_ text: String, tokens: [String: String]) -> String {
        guard !tokens.isEmpty else { return text }
        var result = text
        for (token, arabic) in tokens {
            result = result.replacingOccurrences(of: token, with: arabic)
            result = result.replacingOccurrences(of: token.lowercased(), with: arabic)
            result = result.replacingOccurrences(of: token.uppercased(), with: arabic)
        }
        return result
    }
}
