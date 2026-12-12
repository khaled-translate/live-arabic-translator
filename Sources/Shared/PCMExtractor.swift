import AVFoundation
import CoreMedia

/// Turns a ReplayKit audio sample buffer into mono Float32 samples.
/// ReplayKit delivers app audio as signed 16-bit integers, so integer formats must work.
enum PCMExtractor {
    struct MonoAudio {
        let samples: [Float]
        let sampleRate: Double
        let description: String
    }

    enum Failure: Error, CustomStringConvertible {
        case noFormat
        case unsupported(String)
        case readFailed(Int32)
        case empty

        var description: String {
            switch self {
            case .noFormat: return "buffer has no audio format"
            case .unsupported(let d): return "unsupported format \(d)"
            case .readFailed(let s): return "could not read buffer (status \(s))"
            case .empty: return "buffer was empty"
            }
        }
    }

    static func describe(_ asbd: AudioStreamBasicDescription) -> String {
        let flags = asbd.mFormatFlags
        let kind = (flags & kAudioFormatFlagIsFloat) != 0 ? "float" : ((flags & kAudioFormatFlagIsSignedInteger) != 0 ? "int" : "uint")
        let layout = (flags & kAudioFormatFlagIsNonInterleaved) != 0 ? "planar" : "interleaved"
        return "\(Int(asbd.mSampleRate))Hz \(asbd.mChannelsPerFrame)ch \(asbd.mBitsPerChannel)bit \(kind) \(layout)"
    }

    static func monoFloatSamples(from sampleBuffer: CMSampleBuffer) -> MonoAudio? {
        if case .success(let audio) = convert(sampleBuffer) { return audio }
        return nil
    }

    static func convert(_ sampleBuffer: CMSampleBuffer) -> Result<MonoAudio, Failure> {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription) else {
            return .failure(.noFormat)
        }
        let asbd = streamDescription.pointee
        let text = describe(asbd) + ((asbd.mFormatFlags & kAudioFormatFlagIsBigEndian) != 0 ? " big-endian" : "")
        let flags = asbd.mFormatFlags
        let isFloat = (flags & kAudioFormatFlagIsFloat) != 0
        let isSigned = (flags & kAudioFormatFlagIsSignedInteger) != 0
        let planar = (flags & kAudioFormatFlagIsNonInterleaved) != 0
        let bits = Int(asbd.mBitsPerChannel)
        guard asbd.mFormatID == kAudioFormatLinearPCM,
              (isFloat && (bits == 32 || bits == 64)) || (isSigned && (bits == 16 || bits == 32)) else {
            return .failure(.unsupported(text))
        }

        let channels = max(1, Int(asbd.mChannelsPerFrame))
        let bufferCount = planar ? channels : 1
        let list = AudioBufferList.allocate(maximumBuffers: bufferCount)
        defer { free(list.unsafeMutablePointer) }

        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: list.unsafeMutablePointer,
            bufferListSize: AudioBufferList.sizeInBytes(maximumBuffers: bufferCount),
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return .failure(.readFailed(status)) }

        let buffers = UnsafeMutableAudioBufferListPointer(list.unsafeMutablePointer)
        let bytesPerSample = bits / 8
        // ReplayKit can hand over big-endian integers. Reading those as little-endian produces
        // numbers that look like noise or silence, which is exactly the shape of the bug this
        // field log chased.
        let bigEndian = (flags & kAudioFormatFlagIsBigEndian) != 0

        func sample(_ base: UnsafeRawPointer, _ index: Int) -> Float {
            switch (isFloat, bits) {
            case (true, 32): return base.loadUnaligned(fromByteOffset: index * 4, as: Float.self)
            case (true, _): return Float(base.loadUnaligned(fromByteOffset: index * 8, as: Double.self))
            case (false, 16):
                let raw = base.loadUnaligned(fromByteOffset: index * 2, as: UInt16.self)
                let value = bigEndian ? Int16(bigEndian: raw) : Int16(bitPattern: raw)
                return Float(value) / 32768
            default:
                let raw = base.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)
                let value = bigEndian ? Int32(bigEndian: raw) : Int32(bitPattern: raw)
                return Float(value) / 2147483648
            }
        }

        var mono: [Float]
        if planar {
            guard let first = buffers.first, first.mData != nil else { return .failure(.empty) }
            let frames = Int(first.mDataByteSize) / bytesPerSample
            guard frames > 0 else { return .failure(.empty) }
            mono = [Float](repeating: 0, count: frames)
            var used = 0
            for buffer in buffers {
                guard let data = buffer.mData else { continue }
                let n = min(frames, Int(buffer.mDataByteSize) / bytesPerSample)
                for i in 0..<n { mono[i] += sample(UnsafeRawPointer(data), i) }
                used += 1
            }
            if used > 1 { let scale = 1 / Float(used); for i in 0..<frames { mono[i] *= scale } }
        } else {
            guard let first = buffers.first, let data = first.mData else { return .failure(.empty) }
            let frames = Int(first.mDataByteSize) / bytesPerSample / channels
            guard frames > 0 else { return .failure(.empty) }
            mono = [Float](repeating: 0, count: frames)
            let base = UnsafeRawPointer(data)
            for f in 0..<frames {
                var sum: Float = 0
                for c in 0..<channels { sum += sample(base, f * channels + c) }
                mono[f] = sum / Float(channels)
            }
        }
        return .success(MonoAudio(samples: mono, sampleRate: asbd.mSampleRate, description: text))
    }
}
