import Foundation
import Translation
import Speech
import SwiftUI

/// Runs one spoken sentence through the real pipeline inside the app: synthesize, frame, send
/// over the loopback socket, recognize, translate, and report what the device could and could
/// not do. Driven by the `-pipelineSelfTest` launch argument.
@MainActor
final class PipelineSelfTest: ObservableObject {
    @Published private(set) var lines: [String] = []
    @Published private(set) var finished = false

    let translator = TranslationCoordinator()

    private let server = AudioChunkServer()
    private let transcriber = SpeechTranscriber()
    private var finalText = ""
    private var partialText = ""

    private let clipText = "The weather in Munich is cold today and it will rain tonight."

    func run() async {
        translator.allowModelDownload = false
        log("pipeline self test start")
        await runPipeline()
        await reportLanguages()
        finished = true
        log("pipeline self test end")
    }

    private func runPipeline() async {
        let authorization = await SpeechTranscriber.requestAuthorization()
        log("speech permission: \(PipelineSelfTest.describe(authorization))")

        let clip = await SpeechClipSynthesizer().synthesize(text: clipText)
        let seconds = clip.reduce(0.0) { $0 + Double($1.samples.count) / max(1, $1.sampleRate) }
        log(String(format: "clip: %d frames, %.2fs of audio", clip.count, seconds))
        guard !clip.isEmpty else {
            log("clip: the device produced no audio, stopping")
            return
        }

        server.onFrame = { [weak self] frame in
            Task { @MainActor in self?.transcriber.append(frame) }
        }
        server.onStatus = { [weak self] message in
            Task { @MainActor in self?.log("server: \(message)") }
        }
        transcriber.onPartial = { [weak self] text in
            Task { @MainActor in self?.partialText = text }
        }
        transcriber.onFinal = { [weak self] text in
            Task { @MainActor in self?.finalText = text }
        }
        transcriber.onError = { [weak self] message in
            Task { @MainActor in self?.log("speech error: \(message)") }
        }

        server.start()
        do {
            try transcriber.start()
        } catch {
            log("speech: \(error.localizedDescription)")
            return
        }

        let client = AudioChunkSender()
        client.start()
        _ = await wait(until: { client.isReady }, seconds: 5)
        for frame in clip {
            client.send(frame)
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        transcriber.finishAudio()
        _ = await wait(until: { !self.finalText.isEmpty }, seconds: 40)
        client.stop()

        let transcript = finalText.isEmpty ? partialText : finalText
        log("transcript: \(transcript.isEmpty ? "(nothing recognized)" : transcript)")

        if transcript.isEmpty {
            log("translation: skipped, nothing was recognized")
        } else {
            await translate(transcript)
        }

    }

    private func translate(_ text: String) async {
        var arabic = ""
        var failure = ""
        translator.requestTranslation(of: text) { result in
            arabic = result
        } failure: { message in
            failure = message
        }
        let arrived = await wait(until: { !arabic.isEmpty || !failure.isEmpty }, seconds: 60)
        if !arabic.isEmpty {
            log("arabic: \(arabic)")
        } else if !failure.isEmpty {
            log("translation unavailable: \(failure)")
        } else if !arrived {
            log("translation unavailable: timed out waiting for the model")
        }
    }

    private func reportLanguages() async {
        let appleLanguages = await LanguageCatalog.appleSupportedLanguages()
        let codes = appleLanguages.map { $0.minimalIdentifier }.sorted()
        log("apple translation languages (\(codes.count)): \(codes.joined(separator: ","))")

        let availability = LanguageAvailability()
        func language(_ code: String) -> Locale.Language? {
            appleLanguages.first { $0.languageCode?.identifier == code }
        }
        for (from, to) in [("en", "ar"), ("en", "es"), ("es", "en"), ("de", "ar")] {
            guard let source = language(from), let target = language(to) else {
                log("pair \(from)->\(to): language missing")
                continue
            }
            let status = await availability.status(from: source, to: target)
            log("pair \(from)->\(to): \(status)")
        }
        let support = await LanguageCatalog.allSupport()
        for item in support {
            log("lang \(item.option.code): speech=\(item.speechAvailable ? "yes" : "no") onDevice=\(item.onDeviceSpeech ? "yes" : "no") toArabic=\(item.translation.rawValue)")
        }
    }

    private func wait(until condition: @escaping () -> Bool, seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return condition()
    }

    private func log(_ line: String) {
        lines.append(line)
    }

    private static func describe(_ status: SFSpeechRecognizerAuthorizationStatus) -> String {
        switch status {
        case .authorized: return "authorized"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .notDetermined: return "not determined"
        @unknown default: return "unknown"
        }
    }
}
