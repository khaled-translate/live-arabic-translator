import Foundation
import NaturalLanguage

/// Guesses the spoken language from recognized text, so the recognizer can follow a video that
/// is not in the language it started with.
///
/// This is a heuristic: it can only read text a recognizer already produced, so a badly wrong
/// starting language still produces poor text. It requires the same different language to be
/// detected confidently several times in a row before it asks for a switch.
public final class LanguageAutoDetector {
    public var minimumCharacters = 12
    public var minimumConfidence: Double = 0.5
    public var confirmationsNeeded = 2

    private var candidate: String?
    private var confirmations = 0

    public init() {}

    public func reset() {
        candidate = nil
        confirmations = 0
    }

    /// Returns a language code to switch to, or nil to stay where we are.
    public func observe(text: String, currentLanguage: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= minimumCharacters else { return nil }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        guard let dominant = recognizer.dominantLanguage else { return nil }

        let confidence = recognizer.languageHypotheses(withMaximum: 1)[dominant] ?? 0
        let code = LanguageAutoDetector.primarySubtag(dominant.rawValue)

        guard confidence >= minimumConfidence, code != currentLanguage else {
            candidate = nil
            confirmations = 0
            return nil
        }

        if candidate == code {
            confirmations += 1
        } else {
            candidate = code
            confirmations = 1
        }

        guard confirmations >= confirmationsNeeded else { return nil }
        candidate = nil
        confirmations = 0
        return code
    }

    public static func primarySubtag(_ identifier: String) -> String {
        String(identifier.split(separator: "-").first ?? Substring(identifier))
    }
}
