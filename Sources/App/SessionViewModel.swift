import AVFoundation
import Combine
import Foundation
import SwiftUI

@MainActor
final class SessionViewModel: ObservableObject {
    @Published var captions: [Caption] = []
    @Published var isRunning = false
    @Published var statusLines: [String] = []
    @Published var framesReceived = 0
    @Published var speechAuthorization = "Not requested"
    @Published var onDeviceSpeech = false
    @Published var pipActive = false
    @Published var pipError: String?

    let translator = TranslationCoordinator()
    let pip = PiPManager()

    private let server = AudioChunkServer()
    private let transcriber = SpeechTranscriber()
    private let assembler = CaptionAssembler()
    private let isUITesting = ProcessInfo.processInfo.arguments.contains("-uiTesting")

    init() {
        server.onFrame = { [weak self] frame in
            Task { @MainActor in self?.handle(frame: frame) }
        }
        server.onStatus = { [weak self] message in
            Task { @MainActor in self?.log(message) }
        }
        transcriber.onPartial = { [weak self] text in
            Task { @MainActor in self?.handleTranscript(text, isFinal: false) }
        }
        transcriber.onFinal = { [weak self] text in
            Task { @MainActor in self?.handleTranscript(text, isFinal: true) }
        }
        transcriber.onError = { [weak self] message in
            Task { @MainActor in self?.log("Speech: \(message)") }
        }
    }

    func prepare() async {
        if isUITesting {
            statusLines = ["UI testing mode: capture and permissions are skipped"]
            return
        }

        let speechStatus = await SpeechTranscriber.requestAuthorization()
        switch speechStatus {
        case .authorized:
            speechAuthorization = "Authorized"
        case .denied:
            speechAuthorization = "Denied - enable it in Settings"
        case .restricted:
            speechAuthorization = "Restricted on this device"
        case .notDetermined:
            speechAuthorization = "Not determined"
        @unknown default:
            speechAuthorization = "Unknown"
        }

        onDeviceSpeech = transcriber.supportsOnDeviceRecognition
        await translator.refreshAvailability()
        start()
    }

    func start() {
        guard !isRunning else { return }
        server.start()
        do {
            try transcriber.start()
            isRunning = true
            onDeviceSpeech = transcriber.usesOnDeviceRecognition
            log("Listening for broadcast audio")
        } catch {
            log("Could not start transcription: \(error.localizedDescription)")
        }
    }

    func stop() {
        isRunning = false
        transcriber.stop()
        server.stop()
        assembler.reset()
        log("Stopped")
    }

    func toggleFloatingCaptions() {
        if pip.isActive {
            pip.stop()
            pipActive = false
            return
        }
        pip.start()
        pipActive = pip.isActive
        pipError = pip.lastError
    }

    private func handle(frame: AudioFrame) {
        guard isRunning else { return }
        framesReceived += 1
        transcriber.append(frame)
    }

    private func handleTranscript(_ text: String, isFinal: Bool) {
        guard isRunning else { return }
        guard let toTranslate = assembler.ingest(transcript: text, isFinal: isFinal) else { return }

        let caption = Caption(source: toTranslate, arabic: "", isFinal: isFinal)
        captions.append(caption)
        if captions.count > 40 {
            captions.removeFirst(captions.count - 40)
        }

        let id = caption.id
        translator.requestTranslation(of: toTranslate) { [weak self] arabic in
            Task { @MainActor in self?.updateCaption(id: id, arabic: arabic) }
        } failure: { [weak self] message in
            Task { @MainActor in self?.updateCaption(id: id, arabic: "خطأ: \(message)") }
        }
    }

    private func updateCaption(id: UUID, arabic: String) {
        guard let index = captions.firstIndex(where: { $0.id == id }) else { return }
        captions[index].arabic = arabic
        pip.show(arabic)
        pipActive = pip.isActive
    }

    private func log(_ message: String) {
        statusLines.append(message)
        if statusLines.count > 30 {
            statusLines.removeFirst(statusLines.count - 30)
        }
    }
}
