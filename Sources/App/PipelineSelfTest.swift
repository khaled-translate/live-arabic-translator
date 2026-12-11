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
        log("default audio source: \(SessionViewModel.defaultAudioSource.rawValue)")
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

        await restartScenario()
        await labScenario()
    }

    /// The lab's own path: a known-good clip written to a file and read back must still
    /// transcribe. This is the field comparison, with a synthesized clip instead of a video.
    private func labScenario() async {
        log("lab scenario start")
        let clip = await SpeechClipSynthesizer().synthesize(text: "Please buy some bread and milk on the way home.")
        guard !clip.isEmpty else {
            log("lab: the device produced no audio")
            return
        }
        let lab = AudioLab()
        lab.language = "en-US"
        lab.startCapture()
        for frame in clip { lab.write(frame) }
        lab.stopCapture()
        log(String(format: "lab: wrote %.1fs at %d Hz, peak %.3f",
                   lab.capturedSeconds, Int(lab.capturedRate), lab.capturedPeak))
        if let url = lab.capturedURL {
            await lab.runFileTest(url: url)
            log("lab file: \(lab.fileLine)")
        }
        await lab.runCapturedTest()
        log("lab captured: \(lab.capturedLine)")
        log("lab scenario end")
    }

    /// The field failure, reproduced: buffers keep arriving but the recogniser stops answering.
    /// This proves the stall policy fires, that the restart recovers, and that the next utterance
    /// still reaches a caption.
    private func restartScenario() async {
        log("restart scenario start")
        let policy = RecognizerStallPolicy()
        let silence = AudioFrame(sampleRate: 16_000, samples: [Float](repeating: 0, count: 3_200))
        var handed = 0
        var attempts = 0
        var fired = false
        do { try transcriber.start() } catch {
            log("restart scenario: could not start the recogniser: \(error.localizedDescription)")
            return
        }
        let silenceDeadline = Date().addingTimeInterval(14)
        while Date() < silenceDeadline {
            transcriber.append(silence)
            handed += 1
            try? await Task.sleep(nanoseconds: 200_000_000)
            let age = transcriber.secondsSinceLastPartial
            if policy.shouldRestart(buffersHandedOver: handed,
                                    secondsSinceLastResult: age,
                                    attempts: attempts) {
                attempts += 1
                fired = true
                log(String(format: "restart fired: %d buffers handed over, no result for %.1fs", handed, age))
                break
            }
        }
        guard fired else {
            log("restart scenario: the policy did not fire (no result for \(String(format: "%.1f", transcriber.secondsSinceLastPartial))s after \(handed) buffers)")
            return
        }
        do { try transcriber.start() } catch {
            log("restart scenario: restart failed: \(error.localizedDescription)")
            return
        }
        log("restart scenario: recogniser restarted")

        let secondText = "Please buy some bread and milk on the way home."
        let secondClip = await SpeechClipSynthesizer().synthesize(text: secondText)
        guard !secondClip.isEmpty else {
            log("restart scenario: the device produced no second clip")
            return
        }
        finalText = ""
        partialText = ""
        let client = AudioChunkSender()
        client.start()
        _ = await wait(until: { client.isReady }, seconds: 5)
        for frame in secondClip {
            client.send(frame)
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        transcriber.finishAudio()
        _ = await wait(until: { !self.finalText.isEmpty }, seconds: 40)
        client.stop()
        let after = finalText.isEmpty ? partialText : finalText
        log("restart transcript: \(after.isEmpty ? "(nothing recognized)" : after)")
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
