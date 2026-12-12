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
    /// Stage notes for the on-screen activity log, so a silent pipeline says where it stopped.
    var onLog: ((String) -> Void)?

    private let counterLock = NSLock()
    private var handedFrames = 0
    private var partials = 0
    private var ended = false
    private var lastPartialAt: Date?
    private var startedAt = Date()

    var appendedFrames: Int { counterLock.lock(); defer { counterLock.unlock() }; return handedFrames }
    var partialCount: Int { counterLock.lock(); defer { counterLock.unlock() }; return partials }
    /// Seconds since the recogniser last returned anything. Counted from the start when it has
    /// returned nothing yet, so a stalled recogniser cannot hide behind an old count.
    var secondsSinceLastPartial: TimeInterval {
        counterLock.lock(); defer { counterLock.unlock() }
        return Date().timeIntervalSince(lastPartialAt ?? startedAt)
    }
    var isRunning: Bool { counterLock.lock(); defer { counterLock.unlock() }; return task != nil && !ended }

    /// Set false to fall back to server-based recognition when the on-device one stays silent.
    var preferOnDevice = true
    /// The audio lab transcribes audio it already has, so it must not touch the live session.
    var managesAudioSession = true
    /// Set once the session has been handed back to the system for a capture test.
    private(set) var sessionReleasedForCapture = false

    private(set) var languageCode: String
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private(set) var usesOnDeviceRecognition = false
    private var generation = 0
    private var droppedFrames = 0
    private var lastRMSLog = Date(timeIntervalSince1970: 0)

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

        // Install the new request and bump the generation BEFORE the old task is cancelled: a
        // cancelled task reports an error, and with the old generation still current that error
        // was taken as a real failure and started another restart.
        let previousTask = task
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        usesOnDeviceRecognition = preferOnDevice && recognizer.supportsOnDeviceRecognition
        if usesOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        self.request = request
        generation += 1
        let mine = generation
        previousTask?.cancel()
        task = nil
        counterLock.lock(); handedFrames = 0; partials = 0; ended = false
        lastPartialAt = nil; startedAt = Date(); counterLock.unlock()
        // Buffer-fed recognition needs no audio session of its own; touching one during a
        // broadcast is what let the watchdog reconfigure it mid-capture.
        onLog?("speech: listening in \(languageCode), on-device \(usesOnDeviceRecognition ? "yes" : "no"), permission \(SpeechTranscriber.describe(SFSpeechRecognizer.authorizationStatus())), audio session untouched")

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self, self.generation == mine else { return }
            if let result {
                self.counterLock.lock(); self.partials += 1; self.lastPartialAt = Date(); self.counterLock.unlock()
                let text = result.bestTranscription.formattedString
                if result.isFinal {
                    self.onFinal?(text)
                } else {
                    self.onPartial?(text)
                }
            }
            if let error {
                let e = error as NSError
                // 216 is "cancelled" in the assistant domain and 3072 in the URL domain: neither
                // is a failure, and treating them as one is what made the restart carousel.
                if e.code == 216 || e.code == 3072 { return }
                self.counterLock.lock(); self.ended = true; self.counterLock.unlock()
                self.onError?("\(e.localizedDescription) [\(e.domain) \(e.code)]")
            }
        }
    }

    /// Gives the audio route back to the system, to test whether our record-capable session is
    /// what keeps the captured app's audio silent.
    /// Keeps the app alive in the background while a broadcast runs: a deactivated session lets
    /// iOS suspend the app, and a suspended app cannot hold the socket the extension sends to.
    /// Playback with mixing does not touch the capture and keeps the process running.
    func holdPlaybackSession() -> String {
        managesAudioSession = false
        let session = AVAudioSession.sharedInstance()
        let before = session.category.rawValue
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            return "playback session held (was \(before))"
        } catch {
            return "session stayed \(before), could not hold playback: \(error.localizedDescription)"
        }
    }

    /// Hands the audio session back before capturing another app's audio: a record-category
    /// session can take the route the capture needs, and buffer-based recognition does not need it.
    func stopManagingAudioSession() -> String {
        managesAudioSession = false
        let session = AVAudioSession.sharedInstance()
        let before = session.category.rawValue
        do {
            try session.setActive(false, options: .notifyOthersOnDeactivation)
            return "session deactivated (was \(before))"
        } catch {
            return "session stayed \(before), could not deactivate it: \(error.localizedDescription)"
        }
    }

    func releaseSessionForCapture() -> String {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            sessionReleasedForCapture = true
            return "session released for capture, now \(session.category.rawValue)"
        } catch {
            return "session could not be released: \(error.localizedDescription)"
        }
    }

    var sessionCategory: String { AVAudioSession.sharedInstance().category.rawValue }

    /// Speech recognition needs a session that allows recording. The floating window sets a
    /// playback-only session, and a playback session leaves the recogniser producing nothing.
    private func activateAudioSession() -> String {
        guard managesAudioSession else { return "session left alone (audio lab)" }
        let session = AVAudioSession.sharedInstance()
        if sessionReleasedForCapture {
            return "session kept at \(session.category.rawValue) for the capture test"
        }
        let before = session.category.rawValue
        if before == AVAudioSession.Category.playAndRecord.rawValue {
            // Already ours: re-activating the session can interrupt a running broadcast, which is
            // what happened when the recogniser restarted mid-broadcast.
            return "session kept at \(before), not re-activated"
        }
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker])
            try session.setActive(true)
            return "session \(before) -> \(session.category.rawValue)"
        } catch {
            return "session stayed \(before), could not change it: \(error.localizedDescription)"
        }
    }

    static func describe(_ status: SFSpeechRecognizerAuthorizationStatus) -> String {
        switch status {
        case .authorized: return "authorized"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .notDetermined: return "not determined"
        @unknown default: return "unknown"
        }
    }

    @discardableResult
    func append(_ frame: AudioFrame) -> Bool {
        guard let request else {
            counterLock.lock(); droppedFrames += 1; counterLock.unlock()
            onLog?("speech: dropped a frame, no recognition request")
            return false
        }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                         sampleRate: frame.sampleRate,
                                         channels: 1,
                                         interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frame.samples.count)),
              let channel = buffer.floatChannelData?[0] else {
            onLog?("speech: dropped a frame, no audio format for \(Int(frame.sampleRate))Hz")
            return false
        }
        buffer.frameLength = AVAudioFrameCount(frame.samples.count)
        frame.samples.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { return }
            channel.update(from: base, count: frame.samples.count)
        }
        request.append(buffer)
        counterLock.lock()
        handedFrames += 1
        let now = Date()
        let due = now.timeIntervalSince(lastRMSLog) >= 2
        if due { lastRMSLog = now }
        let fed = handedFrames
        let droppedNow = droppedFrames
        counterLock.unlock()
        if due {
            // The one number that separates "the audio is silence" from "the recogniser is not
            // answering": RMS of exactly the buffer that was just appended.
            var sum: Double = 0
            for sample in frame.samples { sum += Double(sample) * Double(sample) }
            let rms = frame.samples.isEmpty ? 0 : (sum / Double(frame.samples.count)).squareRoot()
            onLog?(String(format: "append: fed %d, dropped %d, %d Hz, frameLength %d, rms %.4f",
                          fed, droppedNow, Int(frame.sampleRate), frame.samples.count, rms))
        }
        return true
    }

    /// Ends the audio stream but keeps the task alive so the final result still arrives.
    func finishAudio() {
        request?.endAudio()
    }

    func stop() {
        // Any callback still in flight belongs to the request being torn down.
        generation += 1
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        counterLock.lock(); ended = true; counterLock.unlock()
    }
}
