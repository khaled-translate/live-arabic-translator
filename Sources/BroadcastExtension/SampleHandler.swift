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
        FileLog.write("ext: broadcastStarted")
        if let group = FileLog.groupURL() {
            FileLog.write("ext: group log at \(group.path)")
        } else {
            FileLog.write("ext: group container NOT available, no shared log and no ring")
        }
        // A nil writer means the App Group container was not available to the extension.
        writer = AudioRingWriter()
        FileLog.write("ext: ring writer \(writer == nil ? "FAILED to open the ring" : "opened the ring")")
    }

    private var bufferCount = 0
    private var loggedFirstAudio = false

    private func name(of type: RPSampleBufferType) -> String {
        switch type {
        case .video: return "video"
        case .audioApp: return "audioApp"
        case .audioMic: return "audioMic"
        @unknown default: return "unknown(\(type.rawValue))"
        }
    }

    override func broadcastPaused() {}

    override func broadcastResumed() {}

    override func broadcastFinished() {
        FileLog.write("ext: broadcastFinished after \(bufferCount) buffers")
        converter = nil
        writer = nil
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        // Count before every guard: a buffer that arrives and then fails to convert must not look
        // the same as a buffer that never arrived.
        bufferCount += 1
        writer?.noteBuffer(isAppAudio: sampleBufferType == .audioApp)
        if bufferCount == 1 || bufferCount % 50 == 0 {
            FileLog.write("ext: buffer #\(bufferCount) type=\(name(of: sampleBufferType))")
        }
        if !loggedFirstAudio, sampleBufferType == .audioApp,
           let description = CMSampleBufferGetFormatDescription(sampleBuffer),
           let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description) {
            loggedFirstAudio = true
            FileLog.write("ext: first app audio format \(PCMExtractor.describe(stream.pointee))")
        }
        guard sampleBufferType == .audioApp, let writer, let targetFormat else {
            if sampleBufferType == .audioApp, writer == nil {
                FileLog.write("ext: app audio arrived but the ring writer is nil")
            }
            return
        }
        // The app-side extractor already understands every format ReplayKit hands out (16 and 32
        // bit integers, float, planar or interleaved) and is covered by its own tests.
        let extracted = PCMExtractor.convert(sampleBuffer)
        guard case .success(let audio) = extracted, !audio.samples.isEmpty else {
            if case .failure(let failure) = extracted {
                FileLog.write("ext: could not read an app audio buffer: \(failure.description)")
            }
            return
        }

        let resampled = resample(audio.samples, from: audio.sampleRate, to: targetFormat)
        guard !resampled.isEmpty else {
            if bufferCount % 50 == 0 {
                FileLog.write("ext: resample produced nothing from \(audio.samples.count) samples at \(Int(audio.sampleRate))Hz")
            }
            return
        }
        resampled.withUnsafeBufferPointer { writer.write($0) }
        writer.noteFrames(resampled.count)
        if bufferCount % 50 == 0 {
            FileLog.write("ext: wrote \(resampled.count) frames at \(Int(audio.sampleRate))Hz in, ring frames now \(writer.framesWritten)")
        }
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
