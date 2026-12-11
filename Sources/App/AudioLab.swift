import AVFoundation
import Combine
import Foundation

/// Splits the "no transcript" failure into its three possible causes, on the phone.
///
/// 1. A known-good audio file, transcribed through the same recogniser the live session uses.
///    If that produces text, the recogniser, the permission and the way we hand buffers over
///    are all fine.
/// 2. The broadcast audio captured to a file, with its duration and peak.
/// 3. That captured file decoded and transcribed inside the app.
///
/// If 1 works and 3 does not, the capture or the PCM conversion is wrong. If 1 and 3 both work
/// and the live session still shows nothing, the live speech session is the problem.
@MainActor
final class AudioLab: ObservableObject {
    struct Decoded {
        let frames: [AudioFrame]
        let rate: Double
        let seconds: Double
        let peak: Float
    }

    enum LabError: LocalizedError {
        case noAudioTrack
        case empty

        var errorDescription: String? {
            switch self {
            case .noAudioTrack: return "the file has no audio track"
            case .empty: return "the file decoded to no audio"
            }
        }
    }

    @Published private(set) var fileLine = "لم يُفحص بعد"
    @Published private(set) var capturedLine = "لم يُسجّل بعد"
    @Published private(set) var captureState = "not recording"
    @Published private(set) var capturedSeconds: Double = 0
    @Published private(set) var capturedPeak: Float = 0
    @Published private(set) var capturedRate: Double = 0
    @Published private(set) var fileName = ""
    @Published private(set) var busy = false
    @Published private(set) var notes: [String] = []

    /// The language the recogniser is asked to hear. The field test uses a clear English clip.
    var language = "en-US"

    private var wantsCapture = false
    private var captureFile: AVAudioFile?
    private var captureURL: URL?
    private var captureSamples = 0
    private var capturePeakValue: Float = 0
    private var probeFinal = ""
    private var probePartial = ""
    private var probeError = ""

    var isCapturing: Bool { wantsCapture }
    var capturedURL: URL? { captureURL }

    func note(_ line: String) {
        notes.append(line)
        if notes.count > 40 { notes.removeFirst(notes.count - 40) }
    }

    // MARK: - 2. capture the broadcast audio

    func startCapture() {
        guard !wantsCapture else { return }
        wantsCapture = true
        captureFile = nil
        captureURL = nil
        captureSamples = 0
        capturePeakValue = 0
        capturedSeconds = 0
        capturedPeak = 0
        capturedRate = 0
        capturedLine = "لم يُسجّل بعد"
        captureState = "waiting for the first broadcast frame"
        note("capture started, waiting for broadcast audio")
    }

    func stopCapture() {
        guard wantsCapture else { return }
        wantsCapture = false
        captureFile = nil
        captureState = String(format: "stopped after %.1fs at %d Hz, peak %.3f",
                              capturedSeconds, Int(capturedRate), capturedPeak)
        note(captureState)
    }

    /// Called for every broadcast frame, whether or not a session is running.
    func write(_ frame: AudioFrame) {
        guard wantsCapture, !frame.samples.isEmpty, frame.sampleRate > 0 else { return }
        if captureFile == nil {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("broadcast-capture.caf")
            try? FileManager.default.removeItem(at: url)
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: frame.sampleRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
            guard let file = try? AVAudioFile(forWriting: url, settings: settings) else {
                captureState = "could not open a file to capture into"
                wantsCapture = false
                return
            }
            captureFile = file
            captureURL = url
            capturedRate = frame.sampleRate
            captureState = "recording the broadcast at \(Int(frame.sampleRate)) Hz"
            note("capture file open at \(Int(frame.sampleRate)) Hz")
        }
        guard let file = captureFile,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(frame.samples.count)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(frame.samples.count)
        frame.samples.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { return }
            channel.update(from: base, count: frame.samples.count)
        }
        do {
            try file.write(from: buffer)
        } catch {
            captureState = "writing the capture failed: \(error.localizedDescription)"
            wantsCapture = false
            captureFile = nil
            return
        }
        captureSamples += frame.samples.count
        for sample in frame.samples {
            let value = abs(sample)
            if value > capturePeakValue { capturePeakValue = value }
        }
        capturedSeconds = Double(captureSamples) / max(1, file.processingFormat.sampleRate)
        capturedPeak = capturePeakValue
    }

    // MARK: - 1. and 3. transcribe

    func runFileTest(url: URL) async {
        guard !busy else { return }
        busy = true
        fileName = url.lastPathComponent
        fileLine = "reading \(url.lastPathComponent)…"
        defer { busy = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("lab-file-\(url.lastPathComponent)")
        try? FileManager.default.removeItem(at: copy)
        do {
            try FileManager.default.copyItem(at: url, to: copy)
            let decoded = try await AudioLab.decodeFile(copy)
            note(String(format: "file: %.1fs at %d Hz, peak %.3f, %d frames",
                        decoded.seconds, Int(decoded.rate), decoded.peak, decoded.frames.count))
            let text = await transcribe(frames: decoded.frames, label: "file")
            fileLine = String(format: "%@ (%.1fs, peak %.3f) → %@",
                              url.lastPathComponent, decoded.seconds, decoded.peak, text)
        } catch {
            fileLine = "could not read the file: \(error.localizedDescription)"
            note(fileLine)
        }
    }

    func runCapturedTest() async {
        guard !busy else { return }
        guard let url = captureURL, capturedSeconds > 0.2 else {
            capturedLine = "record the broadcast audio first"
            return
        }
        busy = true
        defer { busy = false }
        do {
            let decoded = try await AudioLab.decodeFile(url)
            note(String(format: "captured: %.1fs at %d Hz, peak %.3f, %d frames",
                        decoded.seconds, Int(decoded.rate), decoded.peak, decoded.frames.count))
            let text = await transcribe(frames: decoded.frames, label: "captured")
            capturedLine = String(format: "%.1fs, peak %.3f → %@", decoded.seconds, decoded.peak, text)
        } catch {
            capturedLine = "could not read the capture: \(error.localizedDescription)"
            note(capturedLine)
        }
    }

    /// The same recogniser the live session uses, but it does not touch the audio session: the
    /// field question is whether the recogniser works on this audio at all, not whether our
    /// session category is right.
    private func transcribe(frames: [AudioFrame], label: String) async -> String {
        probeFinal = ""
        probePartial = ""
        probeError = ""
        let transcriber = SpeechTranscriber(localeIdentifier: language)
        transcriber.managesAudioSession = false
        transcriber.onFinal = { [weak self] text in Task { @MainActor in self?.probeFinal = text } }
        transcriber.onPartial = { [weak self] text in Task { @MainActor in self?.probePartial = text } }
        transcriber.onError = { [weak self] message in Task { @MainActor in self?.probeError = message } }
        transcriber.onLog = { [weak self] line in Task { @MainActor in self?.note("\(label): \(line)") } }
        do {
            try transcriber.start()
        } catch {
            return "the recogniser would not start: \(error.localizedDescription)"
        }
        for frame in frames {
            transcriber.append(frame)
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        transcriber.finishAudio()
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline, probeFinal.isEmpty, probeError.isEmpty {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        let text = probeFinal.isEmpty ? probePartial : probeFinal
        let errorText = probeError
        transcriber.stop()
        if !text.isEmpty { return text }
        if !errorText.isEmpty { return "no text, the recogniser reported: \(errorText)" }
        return "no text, the recogniser returned nothing for this audio"
    }

    // MARK: - decoding

    static func decodeFile(_ url: URL) async throws -> Decoded {
        if let decoded = try? decodeWithAudioFile(url), !decoded.frames.isEmpty { return decoded }
        return try await decodeWithAsset(url)
    }

    static func decodeWithAudioFile(_ url: URL) throws -> Decoded {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else { throw LabError.empty }
        var frames: [AudioFrame] = []
        var seconds = 0.0
        var peak: Float = 0
        while true {
            try file.read(into: buffer)
            if buffer.frameLength == 0 { break }
            guard let frame = SpeechClipSynthesizer.frame(from: buffer) else { break }
            for sample in frame.samples {
                let value = abs(sample)
                if value > peak { peak = value }
            }
            seconds += Double(frame.samples.count) / max(1, frame.sampleRate)
            frames.append(frame)
        }
        guard !frames.isEmpty else { throw LabError.empty }
        return Decoded(frames: frames, rate: format.sampleRate, seconds: seconds, peak: peak)
    }

    /// Videos and anything AVAudioFile will not open: the system resamples to 16 kHz mono.
    static func decodeWithAsset(_ url: URL) async throws -> Decoded {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else { throw LabError.noAudioTrack }
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? LabError.empty }
        var samples: [Float] = []
        var peak: Float = 0
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var length = 0
            var pointer: UnsafeMutablePointer<Int8>?
            CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil,
                                        totalLengthOut: &length, dataPointerOut: &pointer)
            guard let pointer, length >= 2 else { continue }
            let count = length / 2
            pointer.withMemoryRebound(to: Int16.self, capacity: count) { ints in
                for index in 0..<count {
                    let value = Float(Int16(littleEndian: ints[index])) / 32768
                    samples.append(value)
                    if abs(value) > peak { peak = abs(value) }
                }
            }
        }
        guard !samples.isEmpty else { throw LabError.empty }
        var frames: [AudioFrame] = []
        var start = 0
        while start < samples.count {
            let end = min(start + 4096, samples.count)
            frames.append(AudioFrame(sampleRate: 16_000, samples: Array(samples[start..<end])))
            start = end
        }
        return Decoded(frames: frames, rate: 16_000, seconds: Double(samples.count) / 16_000, peak: peak)
    }
}
