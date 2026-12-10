import AVFoundation
import CoreMedia

/// Turns a ReplayKit audio sample buffer into mono Float32 samples.
enum PCMExtractor {
    struct MonoAudio {
        let samples: [Float]
        let sampleRate: Double
    }

    static func monoFloatSamples(from sampleBuffer: CMSampleBuffer) -> MonoAudio? {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription) else {
            return nil
        }
        let asbd = streamDescription.pointee
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        guard isFloat, asbd.mBitsPerChannel == 32 else { return nil }

        let channelCount = max(1, Int(asbd.mChannelsPerFrame))
        let bufferCount = isNonInterleaved ? channelCount : 1
        let audioBufferList = AudioBufferList.allocate(maximumBuffers: bufferCount)
        defer { free(audioBufferList.unsafeMutablePointer) }

        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: audioBufferList.unsafeMutablePointer,
            bufferListSize: AudioBufferList.sizeInBytes(maximumBuffers: bufferCount),
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return nil }

        let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList.unsafeMutablePointer)
        guard let firstBuffer = buffers.first, firstBuffer.mData != nil else { return nil }
        let frameCount = Int(firstBuffer.mDataByteSize) / MemoryLayout<Float>.size
        guard frameCount > 0 else { return nil }

        var mono = [Float](repeating: 0, count: frameCount)

        if isNonInterleaved {
            var contributing = 0
            for buffer in buffers {
                guard let data = buffer.mData else { continue }
                let pointer = data.assumingMemoryBound(to: Float.self)
                let count = min(frameCount, Int(buffer.mDataByteSize) / MemoryLayout<Float>.size)
                for index in 0..<count { mono[index] += pointer[index] }
                contributing += 1
            }
            if contributing > 1 {
                let scale = 1 / Float(contributing)
                for index in 0..<mono.count { mono[index] *= scale }
            }
        } else {
            guard let data = firstBuffer.mData else { return nil }
            let pointer = data.assumingMemoryBound(to: Float.self)
            let usableFrames = Int(firstBuffer.mDataByteSize) / MemoryLayout<Float>.size / channelCount
            guard usableFrames > 0 else { return nil }
            mono = [Float](repeating: 0, count: usableFrames)
            for frame in 0..<usableFrames {
                var sum: Float = 0
                for channel in 0..<channelCount {
                    sum += pointer[frame * channelCount + channel]
                }
                mono[frame] = sum / Float(channelCount)
            }
        }

        return MonoAudio(samples: mono, sampleRate: asbd.mSampleRate)
    }
}
