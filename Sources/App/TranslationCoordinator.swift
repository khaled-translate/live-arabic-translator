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

    /// What the English to Arabic pair is doing on this device right now. The system download
    /// sheet can be dismissed and leave the pair half installed, so this is polled, not assumed.
    enum ModelState: String {
        case unknown
        case installed
        case needsDownload
        case downloading
        case unsupported
    }

    @Published private(set) var configuration: TranslationSession.Configuration?
    @Published private(set) var availabilityText = "Arabic translation status not checked yet"
    @Published private(set) var modelState: ModelState = .unknown
    @Published private(set) var pendingCount = 0

    /// Told to the UI whenever the pair's download state changes, so the phone never stalls silently.
    var onModelState: ((ModelState) -> Void)?

    private var monitor: Task<Void, Never>?

    /// When false (the CI self test), a missing model is reported instead of downloaded.
    var allowModelDownload = true

    /// Status lines go to the on-screen log so the phone shows what the translator did.
    var onStatus: ((String) -> Void)?

    private var notedMissingKey = false

    /// The key was saved or erased from the app screen. Nothing is cached between lines, but the
    /// one-time "no key" note has to be able to speak again.
    func keyDidChange() {
        notedMissingKey = false
    }

    private func note(_ text: String) {
        onStatus?(text)
    }

    /// The domain and code matter: a dismissed download sheet and a broken model both throw, and
    /// the message alone does not say which happened.
    private func describe(_ error: Error) -> String {
        let ns = error as NSError
        return "\(ns.localizedDescription) [\(ns.domain) \(ns.code)]"
    }

    private func setModelState(_ state: ModelState, _ line: String) {
        if state != modelState {
            modelState = state
            note("translation pair: \(state.rawValue)")
            onModelState?(state)
        }
        availabilityText = line
    }

    /// Watches the pair while the app runs: a download that was dismissed, still running, or that
    /// finished late all change the state, and the caption window needs to say which it is.
    func startMonitoringModels() {
        monitor?.cancel()
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshAvailability()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    func stopMonitoringModels() {
        monitor?.cancel()
        monitor = nil
    }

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
        let key = (try? GeminiKey.read()) ?? ""
        guard !key.isEmpty else {
            if !notedMissingKey {
                notedMissingKey = true
                note("gemini: no key saved, every caption is Apple's literal line until one is pasted")
            }
            enqueue(masked: masked, completion: completion, failure: failure)
            return
        }
        // Two passes on purpose: Apple's literal line lands first so the caption is never behind
        // the video, and Gemini's Levantine line replaces it on the same caption when it arrives.
        enqueue(masked: masked, completion: { [weak self] literal in
            completion(literal)
            Task { @MainActor in
                guard let self else { return }
                let started = Date()
                do {
                    let result = try await GeminiTranslator().translate(masked.text, key: key)
                    let seconds = Date().timeIntervalSince(started)
                    self.note(String(format: "gemini used: %.2fs for %d chars (model %@)",
                                     seconds, masked.text.count, GeminiTranslator.workingModel ?? "?"))
                    completion(ProfanityMap.shared.restore(result.arabic, tokens: masked.tokens))
                } catch {
                    self.note("gemini failed, keeping the literal line: \(error.localizedDescription)")
                }
            }
        }, failure: failure)
    }

    private func enqueue(masked: (text: String, tokens: [String: String]),
                         completion: @escaping (String) -> Void,
                         failure: @escaping (String) -> Void) {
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

    /// Starts the translation session early, so the model download prompt appears when the app
    /// opens instead of in the middle of a broadcast.
    func warmUp() {
        requestTranslation(of: "hello",
                           completion: { _ in },
                           failure: { [weak self] message in
                               Task { @MainActor in self?.note("warm up: \(message)") }
                           })
    }

    /// Driven by the SwiftUI `.translationTask` modifier on the root view.
    func run(session: TranslationSession) async {
        note("translation session: \(sourceLanguage.minimalIdentifier) -> \(targetLanguage.minimalIdentifier)")
        if !prepared {
            prepared = true
            if !allowModelDownload {
                await resolveTargetLanguage()
                let status = await LanguageAvailability().status(from: sourceLanguage, to: targetLanguage)
                guard status == .installed else {
                    setModelState(.needsDownload, "Arabic models not installed here (status: \(status))")
                    failAllPending("models not installed on this device")
                    return
                }
            } else {
                do {
                    try await session.prepareTranslation()
                    setModelState(.installed, "Arabic translation models ready")
                    note("models ready for \(targetLanguage.minimalIdentifier)")
                } catch {
                    let detail = describe(error)
                    setModelState(.needsDownload, "Arabic translation models unavailable: \(detail)")
                    note("model preparation failed: \(detail)")
                }
            }
        }

        while !queue.isEmpty {
            let pending = queue.removeFirst()
            pendingCount = queue.count
            do {
                let response = try await session.translate(pending.text)
                let output = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
                note("translated \(pending.text.count) chars -> \(output.prefix(48))")
                if output == pending.text.trimmingCharacters(in: .whitespacesAndNewlines), pending.text.count > 12 {
                    pending.failure("المترجم رجّع النص الأصلي بدون ترجمة")
                    continue
                }
                let restored = ProfanityMap.shared.restore(output, tokens: pending.tokens)
                pending.completion(LevantineGlossary.apply(to: restored))
            } catch {
                if isCancellation(error) {
                    note("translation cancelled, line put back for the next session")
                    queue.insert(pending, at: 0)
                    pendingCount = queue.count
                    return
                }
                let detail = describe(error)
                note("translation failed: \(detail)")
                pending.failure(detail)
            }
        }
    }

    /// Recreates the session configuration. Called after a recogniser restart, because the restart
    /// cancels the in-flight translation task and leaves the session unusable for the next line.
    func resetSession() {
        prepared = false
        configuration = TranslationSession.Configuration(source: sourceLanguage, target: targetLanguage)
    }

    /// A cancelled task is expected teardown when the recogniser restarts or a new line arrives.
    /// It is never something the user should see as a translation failure.
    private func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let ns = error as NSError
        if ns.domain == "Swift.CancellationError" { return true }
        if ns.domain == NSURLErrorDomain, ns.code == NSURLErrorCancelled { return true }
        return false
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
            setModelState(.installed, "Arabic translation installed on this device")
        case .supported:
            setModelState(prepared ? .needsDownload : .downloading,
                          "Arabic translation supported but not installed (downloads on first use)")
        case .unsupported:
            setModelState(.unsupported, "Arabic translation is not supported for this language pair")
        @unknown default:
            setModelState(.unknown, "Arabic translation status unknown")
        }
    }
}
