import AVFoundation
import CoreMedia
import ReplayKit

/// The broadcast extension: a thin forwarder and nothing else.
///
/// It converts the app audio to 16 kHz mono Float32 and copies it into the shared ring. It does no
/// networking, keeps no per-buffer allocations, writes no logs and never decides anything: a
/// socket to the app looked fine and delivered nothing, because iOS suspends the app while the
/// user watches something else. The app reads the ring whenever it is running.
final class SampleHandler: RPBroadcastSampleHandler {
    private var writer: AudioRingWriter?
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var outputBuffer: AVAudioPCMBuffer?
    private var scratch: UnsafeMutablePointer<Float>?
    private static let outputFrames = 8_192

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        writer = AudioRingWriter()
        guard let output = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                         sampleRate: AudioRing.sampleRate,
                                         channels: 1,
                                         interleaved: false) else { return }
        outputBuffer = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(SampleHandler.outputFrames))
        scratch = UnsafeMutablePointer<Float>.allocate(capacity: SampleHandler.outputFrames)
    }

    override func broadcastPaused() {}

    override func broadcastResumed() {}

    override func broadcastFinished() {
        scratch?.deallocate()
        scratch = nil
        outputBuffer = nil
        converter = nil
        writer = nil
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .audioApp, let writer, let scratch else { return }
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              let input = AVAudioFormat(streamDescription: &asbd) else { return }

        if converter == nil || inputFormat != input {
            converter = AVAudioConverter(from: input, to: outputBuffer!.format)
            inputFormat = input
        }
        guard let converter, let outputBuffer else { return }
        outputBuffer.frameLength = 0

        var consumed = false
        var error: NSError?
        let status = converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return sampleBuffer
        }
        guard status != .error, outputBuffer.frameLength > 0,
              let channel = outputBuffer.floatChannelData?[0] else { return }
        let frames = Int(outputBuffer.frameLength)
        writer.write(UnsafeBufferPointer(start: channel, count: frames))
    }
}
