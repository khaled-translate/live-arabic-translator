import Foundation
import Speech
import Translation

public struct LanguageOption: Identifiable, Hashable {
    public let code: String
    public let name: String
    public var id: String { code }

    public init(code: String, name: String) {
        self.code = code
        self.name = name
    }
}

public struct LanguageSupport: Identifiable, Hashable {
    public enum TranslationState: String {
        case installed
        case supported
        case unsupported
        case unknown
    }

    public let option: LanguageOption
    public let speechAvailable: Bool
    public let onDeviceSpeech: Bool
    public let translation: TranslationState

    public var id: String { option.code }

    /// A language is offered only when the phone can both hear it and translate it to Arabic.
    public var isUsable: Bool {
        speechAvailable && translation != .unsupported && translation != .unknown
    }
}

/// What this iPhone can actually do, asked at runtime instead of hard coded.
public enum LanguageCatalog {
    public static let target = SharedConfig.targetLanguage

    public static let candidates: [LanguageOption] = [
        LanguageOption(code: "en", name: "English"),
        LanguageOption(code: "es", name: "Spanish"),
        LanguageOption(code: "fr", name: "French"),
        LanguageOption(code: "de", name: "German"),
        LanguageOption(code: "it", name: "Italian"),
        LanguageOption(code: "pt", name: "Portuguese"),
        LanguageOption(code: "nl", name: "Dutch"),
        LanguageOption(code: "tr", name: "Turkish"),
        LanguageOption(code: "ru", name: "Russian"),
        LanguageOption(code: "uk", name: "Ukrainian"),
        LanguageOption(code: "pl", name: "Polish"),
        LanguageOption(code: "hi", name: "Hindi"),
        LanguageOption(code: "id", name: "Indonesian"),
        LanguageOption(code: "ja", name: "Japanese"),
        LanguageOption(code: "ko", name: "Korean"),
        LanguageOption(code: "zh", name: "Chinese"),
        LanguageOption(code: "th", name: "Thai"),
        LanguageOption(code: "vi", name: "Vietnamese")
    ]

    /// Apple documents that callers should use the exact language values this returns, not
    /// hand made identifiers, or pair checks report unsupported for pairs that actually work.
    public static func appleSupportedLanguages() async -> [Locale.Language] {
        await LanguageAvailability().supportedLanguages
    }

    public static func arabicLanguage(in supported: [Locale.Language]) -> Locale.Language? {
        supported.first { $0.languageCode?.identifier == target }
    }

    public static func match(code: String, in supported: [Locale.Language]) -> Locale.Language? {
        supported.first { $0.languageCode?.identifier == code }
    }

    public static func support(for option: LanguageOption, appleLanguages: [Locale.Language]) async -> LanguageSupport {
        let locale = Locale(identifier: option.code)
        let recognizer = SFSpeechRecognizer(locale: locale)
        let speechAvailable = SFSpeechRecognizer.supportedLocales().contains { candidate in
            candidate.identifier == locale.identifier || candidate.identifier.hasPrefix(option.code + "-")
        } && recognizer != nil

        let availability = LanguageAvailability()
        guard let arabic = arabicLanguage(in: appleLanguages),
              let sourceLanguage = match(code: option.code, in: appleLanguages) else {
            return LanguageSupport(option: option,
                                   speechAvailable: speechAvailable,
                                   onDeviceSpeech: recognizer?.supportsOnDeviceRecognition ?? false,
                                   translation: .unsupported)
        }

        let status = await availability.status(from: sourceLanguage, to: arabic)
        let translation: LanguageSupport.TranslationState
        switch status {
        case .installed: translation = .installed
        case .supported: translation = .supported
        case .unsupported: translation = .unsupported
        @unknown default: translation = .unknown
        }

        return LanguageSupport(option: option,
                               speechAvailable: speechAvailable,
                               onDeviceSpeech: recognizer?.supportsOnDeviceRecognition ?? false,
                               translation: translation)
    }

    public static func allSupport() async -> [LanguageSupport] {
        let appleLanguages = await appleSupportedLanguages()
        var result: [LanguageSupport] = []
        for option in candidates {
            result.append(await support(for: option, appleLanguages: appleLanguages))
        }
        return result
    }
}
