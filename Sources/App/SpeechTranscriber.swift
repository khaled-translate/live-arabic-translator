import AVFoundation
import Foundation
import Speech

/// On-device speech recognition. Audio comes in as mono Float32 frames from the capture extension.
final class SpeechTranscriber {
    enum TranscriptionError: LocalizedError {
        case recognizerUnavailable
        case authorizationDenied

        var errorDescription: String? {
            switch self {
            case .recognizerUnavailable:
                return "Speech recognition is not available for this language on this device."
            case .authorizationDenied:
                return "Speech recognition permission was not granted."
            }
        }
    }

    var onPartial: ((String) -> Void)?
    var onFinal: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private(set) var languageCode: String
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private(set) var usesOnDeviceRecognition = false
    private var generation = 0

    init(localeIdentifier: String = SharedConfig.defaultSourceLanguage) {
        languageCode = localeIdentifier
        recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier))
    }

    var isAvailable: Bool { recognizer?.isAvailable ?? false }
    var supportsOnDeviceRecognition: Bool { recognizer?.supportsOnDeviceRecognition ?? false }

    /// Asks for speech permission, but never blocks the caller forever: the system prompt can sit
    /// unanswered, and a pipeline that waits on it silently looks broken.
    static func requestAuthorization(timeout: TimeInterval = 8) async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        guard current == .notDetermined else { return current }

        return await withTaskGroup(of: SFSpeechRecognizerAuthorizationStatus?.self) { group in
            group.addTask {
                await withCheckedContinuation { continuation in
                    SFSpeechRecognizer.requestAuthorization { status in
                        continuation.resume(returning: status)
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? SFSpeechRecognizer.authorizationStatus()
        }
    }

    /// Restarts recognition in another language, keeping the same callbacks.
    func switchLanguage(to code: String) throws {
        guard code != languageCode else { return }
        languageCode = code
        recognizer = SFSpeechRecognizer(locale: Locale(identifier: code))
        guard let recognizer, recognizer.isAvailable else { throw TranscriptionError.recognizerUnavailable }
        try start()
    }

    func start() throws {
        guard let recognizer, recognizer.isAvailable else { throw TranscriptionError.recognizerUnavailable }
        stop()

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        usesOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        if usesOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        self.request = request
        generation += 1
        let mine = generation

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self, self.generation == mine else { return }
            if let result {
                let text = result.bestTranscription.formattedString
                if result.isFinal {
                    self.onFinal?(text)
                } else {
                    self.onPartial?(text)
                }
            }
            if let error {
                let e = error as NSError
                self.onError?("\(e.localizedDescription) [\(e.domain) \(e.code)]")
            }
        }
    }

    func append(_ frame: AudioFrame) {
        guard let request else { return }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                         sampleRate: frame.sampleRate,
                                         channels: 1,
                                         interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frame.samples.count)),
              let channel = buffer.floatChannelData?[0] else {
            return
        }
        buffer.frameLength = AVAudioFrameCount(frame.samples.count)
        frame.samples.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { return }
            channel.update(from: base, count: frame.samples.count)
        }
        request.append(buffer)
    }

    /// Ends the audio stream but keeps the task alive so the final result still arrives.
    func finishAudio() {
        request?.endAudio()
    }

    func stop() {
        generation += 1
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
    }
}
