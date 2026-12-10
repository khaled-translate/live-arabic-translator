import CoreMedia
import ReplayKit

/// Receives the system broadcast audio, including audio played by other apps.
final class SampleHandler: RPBroadcastSampleHandler {
    private let sender = AudioChunkSender()
    private var unsupportedBuffers = 0

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        sender.start()
    }

    override func broadcastPaused() {}

    override func broadcastResumed() {}

    override func broadcastFinished() {
        sender.stop()
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        switch sampleBufferType {
        case .audioApp, .audioMic:
            guard let audio = PCMExtractor.monoFloatSamples(from: sampleBuffer) else {
                unsupportedBuffers += 1
                return
            }
            sender.send(AudioFrame(sampleRate: audio.sampleRate, samples: audio.samples))
        default:
            break
        }
    }
}
