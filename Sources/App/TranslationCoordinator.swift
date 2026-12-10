import Foundation
import SwiftUI
import Translation

/// On-device translation with Apple's Translation framework, then a light Levantine pass.
@MainActor
final class TranslationCoordinator: ObservableObject {
    struct PendingTranslation {
        let id = UUID()
        let text: String
        let tokens: [String: String]
        let completion: (String) -> Void
        let failure: (String) -> Void
    }

    @Published private(set) var configuration: TranslationSession.Configuration?
    @Published private(set) var availabilityText = "Arabic translation status not checked yet"
    @Published private(set) var pendingCount = 0

    /// When false (the CI self test), a missing model is reported instead of downloaded.
    var allowModelDownload = true

    private var queue: [PendingTranslation] = []
    private var prepared = false

    private var resolvedTarget: Locale.Language?

    private var sourceLanguage: Locale.Language { Locale.Language(identifier: SharedConfig.defaultSourceLanguage) }
    private var targetLanguage: Locale.Language { resolvedTarget ?? Locale.Language(identifier: SharedConfig.targetLanguage) }

    /// Apple's own value for Arabic is a regional variant, and pair checks only work with the
    /// exact values the framework publishes.
    private func resolveTargetLanguage() async {
        guard resolvedTarget == nil else { return }
        let supported = await LanguageAvailability().supportedLanguages
        resolvedTarget = supported.first { $0.languageCode?.identifier == SharedConfig.targetLanguage }
    }

    func requestTranslation(of text: String,
                            completion: @escaping (String) -> Void,
                            failure: @escaping (String) -> Void) {
        let masked = ProfanityMap.shared.mask(text)
        queue.append(PendingTranslation(text: masked.text,
                                        tokens: masked.tokens,
                                        completion: completion,
                                        failure: failure))
        pendingCount = queue.count
        if configuration == nil {
            configuration = TranslationSession.Configuration(source: sourceLanguage, target: targetLanguage)
        } else {
            configuration?.invalidate()
        }
    }

    /// Driven by the SwiftUI `.translationTask` modifier on the root view.
    func run(session: TranslationSession) async {
        if !prepared {
            prepared = true
            if !allowModelDownload {
                await resolveTargetLanguage()
                let status = await LanguageAvailability().status(from: sourceLanguage, to: targetLanguage)
                guard status == .installed else {
                    availabilityText = "Arabic models not installed here (status: \(status))"
                    failAllPending("models not installed on this device")
                    return
                }
            } else {
                do {
                    try await session.prepareTranslation()
                    availabilityText = "Arabic translation models ready"
                } catch {
                    availabilityText = "Arabic translation models unavailable: \(error.localizedDescription)"
                }
            }
        }

        while !queue.isEmpty {
            let pending = queue.removeFirst()
            pendingCount = queue.count
            do {
                let response = try await session.translate(pending.text)
                let restored = ProfanityMap.shared.restore(response.targetText, tokens: pending.tokens)
                pending.completion(LevantineGlossary.apply(to: restored))
            } catch {
                pending.failure(error.localizedDescription)
            }
        }
    }

    private func failAllPending(_ reason: String) {
        while !queue.isEmpty {
            let pending = queue.removeFirst()
            pending.failure(reason)
        }
        pendingCount = 0
    }

    func refreshAvailability() async {
        await resolveTargetLanguage()
        let status = await LanguageAvailability().status(from: sourceLanguage, to: targetLanguage)
        switch status {
        case .installed:
            availabilityText = "Arabic translation installed on this device"
        case .supported:
            availabilityText = "Arabic translation supported (downloads on first use)"
        case .unsupported:
            availabilityText = "Arabic translation is not supported for this language pair"
        @unknown default:
            availabilityText = "Arabic translation status unknown"
        }
    }
}
