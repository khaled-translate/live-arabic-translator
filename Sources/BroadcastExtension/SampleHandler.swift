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
    private var loggedASBD = false
    private var lastRawLog = Date(timeIntervalSince1970: 0)

    private func describeASBD(_ asbd: AudioStreamBasicDescription) -> String {
        let f = asbd.mFormatFlags
        var parts: [String] = []
        parts.append("rate \(Int(asbd.mSampleRate))")
        parts.append("channels \(asbd.mChannelsPerFrame)")
        parts.append("bits \(asbd.mBitsPerChannel)")
        parts.append("bytesPerFrame \(asbd.mBytesPerFrame)")
        parts.append("bytesPerPacket \(asbd.mBytesPerPacket)")
        parts.append("framesPerPacket \(asbd.mFramesPerPacket)")
        parts.append((f & kAudioFormatFlagIsFloat) != 0 ? "float" : ((f & kAudioFormatFlagIsSignedInteger) != 0 ? "signed-int" : "unsigned-int"))
        parts.append((f & kAudioFormatFlagIsNonInterleaved) != 0 ? "non-interleaved" : "interleaved")
        parts.append((f & kAudioFormatFlagIsBigEndian) != 0 ? "big-endian" : "little-endian")
        parts.append((f & kAudioFormatFlagIsPacked) != 0 ? "packed" : "unpacked")
        return parts.joined(separator: " ")
    }

    private func describeSamples(_ samples: [Float]) -> String {
        var peak: Float = 0
        for sample in samples { peak = max(peak, abs(sample)) }
        let head = samples.prefix(5).map { String(format: "%.4f", $0) }.joined(separator: ",")
        return String(format: "peak %.5f first5 [%@]", peak, head)
    }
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
        writer?.noteBuffer(isAppAudio: sampleBufferType == .audioApp)
        guard sampleBufferType == .audioApp, let writer, let targetFormat else { return }
        if !loggedASBD,
           let format = CMSampleBufferGetFormatDescription(sampleBuffer),
           let stream = CMAudioFormatDescriptionGetStreamBasicDescription(format) {
            loggedASBD = true
            appendLog("ASBD \(describeASBD(stream.pointee))")
        }
        // The buffer as ReplayKit hands it, before anything of ours touches it: the real buffer
        // list, its sizes, and the first 32 bytes as hex. Floats alone cannot tell "all zeros"
        // from "read through the wrong pointer".
        if Date().timeIntervalSince(lastRawLog) >= 1 {
            lastRawLog = Date()
            let list = AudioBufferList.allocate(maximumBuffers: 8)
            var block: CMBlockBuffer?
            let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
                sampleBuffer,
                bufferListSizeNeededOut: nil,
                bufferListOut: list.unsafeMutablePointer,
                bufferListSize: AudioBufferList.sizeInBytes(maximumBuffers: 8),
                blockBufferAllocator: kCFAllocatorDefault,
                blockBufferMemoryAllocator: kCFAllocatorDefault,
                flags: 0,
                blockBufferOut: &block)
            let buffers = UnsafeMutableAudioBufferListPointer(list.unsafeMutablePointer)
            var sizes: [String] = []
            var hex = ""
            for (index, buffer) in buffers.enumerated() {
                sizes.append("m\(index):\(buffer.mDataByteSize)b")
                if index == 0, let data = buffer.mData {
                    let bytes = UnsafeRawPointer(data)
                    let count = min(32, Int(buffer.mDataByteSize))
                    var out = ""
                    for i in 0..<count {
                        out += String(format: "%02x", bytes.loadUnaligned(fromByteOffset: i, as: UInt8.self))
                    }
                    hex = out
                }
            }
            appendLog("raw status \(status) buffers \(buffers.count) [\(sizes.joined(separator: " "))] hex32 \(hex)")
            free(list.unsafeMutablePointer)
        }
        // The app-side extractor already understands every format ReplayKit hands out (16 and 32
        // bit integers, float, planar or interleaved) and is covered by its own tests.
        guard case .success(let audio) = PCMExtractor.convert(sampleBuffer), !audio.samples.isEmpty else { return }

        if bufferCount <= 3 || bufferCount % 200 == 0 {
            appendLog("extracted \(audio.samples.count) samples at \(Int(audio.sampleRate))Hz: \(describeSamples(audio.samples))")
        }
        let resampled = resample(audio.samples, from: audio.sampleRate, to: targetFormat)
        guard !resampled.isEmpty else { return }
        if bufferCount <= 3 || bufferCount % 200 == 0 {
            appendLog("converted \(resampled.count) samples: \(describeSamples(resampled))")
        }
        resampled.withUnsafeBufferPointer { writer.write($0) }
        writer.noteFrames(resampled.count)
        if bufferCount % 50 == 0 {
            appendLog("wrote \(resampled.count) frames at \(Int(targetFormat.sampleRate))Hz (from \(Int(audio.sampleRate))Hz), ring frames \(writer.framesWritten)")
        }
    }

    /// One AVAudioConverter per input rate, reused for every buffer of that rate.
    ///
    /// The conversion is drained properly: the input block hands the source buffer over once and
    /// then says .noDataNow, and the output is read in a loop while the status is .haveData. A
    /// single convert() call with a short output buffer silently produces zeros.
    private func resample(_ samples: [Float], from rate: Double, to target: AVAudioFormat) -> [Float] {
        if rate == target.sampleRate { return samples }
        guard let inputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(max(1, samples.count))),
              let channel = input.floatChannelData?[0] else { return [] }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { return }
            channel.update(from: base, count: samples.count)
        }

        if converter == nil || converterInputRate != rate {
            converter = AVAudioConverter(from: inputFormat, to: target)
            converterInputRate = rate
            appendLog("converter built \(Int(rate))Hz mono float32 -> \(Int(target.sampleRate))Hz mono float32, ok=\(converter != nil)")
        }
        guard let converter else { return [] }

        let capacity = max(128, AVAudioFrameCount(Double(samples.count) * target.sampleRate / rate) + 64)
        var output: [Float] = []
        var fed = false
        while true {
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { break }
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { _, outStatus in
                if fed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                fed = true
                outStatus.pointee = .haveData
                return input
            }
            if let error {
                appendLog("converter error \(error.domain) \(error.code): \(error.localizedDescription)")
                break
            }
            if out.frameLength > 0, let samplesOut = out.floatChannelData?[0] {
                output.append(contentsOf: UnsafeBufferPointer(start: samplesOut, count: Int(out.frameLength)))
            }
            if status != .haveData { break }
        }
        return output
    }
}
