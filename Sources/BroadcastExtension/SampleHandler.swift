import AVFoundation
import CoreMedia
import ReplayKit

/// The broadcast extension: a thin forwarder and nothing else.
///
/// It takes the app audio, turns it into 16 kHz mono Float32 and copies it into the shared ring.
/// No networking, no logging, no decisions: a socket to the app looked fine and delivered nothing,
/// because iOS suspends the app while the user watches something else. The app reads the ring.
final class SampleHandler: RPBroadcastSampleHandler {
    private var writer: AudioRingWriter?
    private var converter: AVAudioConverter?
    private var converterInputRate: Double = 0
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                             sampleRate: AudioRing.sampleRate,
                                             channels: 1,
                                             interleaved: false)

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        appendLog("broadcastStarted")
        writer = AudioRingWriter()
        appendLog("ring writer \(writer == nil ? "FAILED" : "opened")")
    }

    private var bufferCount = 0
    private var loggedFirstAudio = false

    /// One line into the shared container. The extension cannot log anywhere else and the app
    /// cannot see inside it, so this file is the only place the two can meet.
    private func appendLog(_ text: String) {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SharedConfig.appGroupID) else { return }
        let url = container.appendingPathComponent("lat-log.txt")
        guard let data = "\(Date().timeIntervalSince1970) ext: \(text)\n".data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    override func broadcastPaused() {}

    override func broadcastResumed() {}

    override func broadcastFinished() {
        appendLog("broadcastFinished after \(bufferCount) buffers")
        converter = nil
        writer = nil
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        // Count before every guard: a buffer that arrives and then fails to convert must not look
        // the same as a buffer that never arrived.
        bufferCount += 1
        writer?.noteBuffer(isAppAudio: sampleBufferType == .audioApp)
        guard sampleBufferType == .audioApp, let writer, let targetFormat else { return }
        // The app-side extractor already understands every format ReplayKit hands out (16 and 32
        // bit integers, float, planar or interleaved) and is covered by its own tests.
        let extracted = PCMExtractor.convert(sampleBuffer)
        guard case .success(let audio) = extracted, !audio.samples.isEmpty else {
            if case .failure(let failure) = extracted, bufferCount <= 10 {
                appendLog("could not read a buffer: \(failure.description)")
            }
            return
        }

        let resampled = resample(audio.samples, from: audio.sampleRate, to: targetFormat)
        guard !resampled.isEmpty else {
            appendLog("resample produced nothing from \(audio.samples.count) samples at \(Int(audio.sampleRate))Hz")
            return
        }
        // Where the silence is born: the buffer as ReplayKit handed it, and the same buffer after
        // our conversion. Loud before and zero after means the converter did it.
        var prePeak: Float = 0
        for sample in audio.samples { prePeak = max(prePeak, abs(sample)) }
        var postPeak: Float = 0
        for sample in resampled { postPeak = max(postPeak, abs(sample)) }
        if bufferCount <= 10 || bufferCount % 200 == 0 {
            appendLog(String(format: "peak pre %.4f post %.4f (%d -> %d samples, in %.0fHz out %.0fHz)",
                             prePeak, postPeak, audio.samples.count, resampled.count,
                             audio.sampleRate, targetFormat.sampleRate))
        }
        if prePeak > 0.001, postPeak == 0 {
            appendLog("conversion zeroed a buffer that was not silent")
        }
        resampled.withUnsafeBufferPointer { writer.write($0) }
        writer.noteFrames(resampled.count)
    }

    /// One AVAudioConverter per input rate, reused for every buffer of that rate.
    private func resample(_ samples: [Float], from rate: Double, to target: AVAudioFormat) -> [Float] {
        if rate == target.sampleRate { return samples }
        guard let inputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false) else {
            return []
        }
        if converter == nil || converterInputRate != rate {
            converter = AVAudioConverter(from: inputFormat, to: target)
            converterInputRate = rate
            appendLog("converter built \(Int(rate))Hz mono float32 -> \(Int(target.sampleRate))Hz mono float32, ok=\(converter != nil)")
        }
        guard let converter,
              let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = input.floatChannelData?[0] else { return [] }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { return }
            channel.update(from: base, count: samples.count)
        }
        let capacity = AVAudioFrameCount(Double(samples.count) * target.sampleRate / rate) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return [] }
        var fed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return input
        }
        guard error == nil, let channel = output.floatChannelData?[0], output.frameLength > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }
}
