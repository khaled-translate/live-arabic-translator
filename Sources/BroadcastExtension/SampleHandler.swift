import CoreMedia
import ReplayKit

/// Receives the system broadcast audio, including audio played by other apps.
final class SampleHandler: RPBroadcastSampleHandler {
    private let sender = AudioChunkSender()
    private var received = 0
    private var converted = 0
    private var dropped = 0
    private var lastReport = Date()
    private var lastFormat = ""
    private var lastDropReason = ""
    private var peak: Float = 0

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        sender.start()
        sender.sendDiagnostic("broadcast started")
    }

    override func broadcastPaused() {}

    override func broadcastResumed() {}

    override func broadcastFinished() {
        sender.sendDiagnostic("broadcast finished")
        sender.stop()
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        switch sampleBufferType {
        case .audioApp, .audioMic:
            received += 1
            switch PCMExtractor.convert(sampleBuffer) {
            case .success(let audio):
                converted += 1
                for sample in audio.samples { let value = abs(sample); if value > peak { peak = value } }
                if audio.description != lastFormat {
                    lastFormat = audio.description
                    sender.sendDiagnostic("format \(audio.description)")
                }
                sender.send(AudioFrame(sampleRate: audio.sampleRate, samples: audio.samples))
            case .failure(let failure):
                dropped += 1
                let reason = failure.description
                if reason != lastDropReason {
                    lastDropReason = reason
                    sender.sendDiagnostic("dropped buffer: \(reason)")
                }
            }
            if Date().timeIntervalSince(lastReport) >= 15 {
                lastReport = Date()
                sender.sendDiagnostic("buffers received \(received), converted \(converted), dropped \(dropped), peak \(String(format: "%.3f", peak))")
                peak = 0
            }
        default:
            break
        }
    }
}
