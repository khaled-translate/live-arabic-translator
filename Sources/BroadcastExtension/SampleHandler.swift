import CoreMedia
import ReplayKit

/// Receives the system broadcast audio, including audio played by other apps.
final class SampleHandler: RPBroadcastSampleHandler {
    private let sender = AudioChunkSender()
    private struct Channel {
        var received = 0
        var converted = 0
        var peak: Float = 0
        var loggedFormat = false
    }
    private var app = Channel()
    private var mic = Channel()
    private var dropped = 0
    private var appPeakMax: Float = 0
    private var micPeakMax: Float = 0
    private var sessionStarted = Date()
    private var reportedSilentApp = false
    private var lastReport = Date()
    private var lastFormat = ""
    private var lastDropReason = ""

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
            let isApp = sampleBufferType == .audioApp
            if isApp { app.received += 1 } else { mic.received += 1 }
            switch PCMExtractor.convert(sampleBuffer) {
            case .success(let audio):
                if isApp { app.converted += 1 } else { mic.converted += 1 }
                var windowPeak: Float = 0
                for sample in audio.samples {
                    let value = abs(sample)
                    if value > windowPeak { windowPeak = value }
                }
                if isApp {
                    if windowPeak > app.peak { app.peak = windowPeak }
                    if windowPeak > appPeakMax { appPeakMax = windowPeak }
                    if !app.loggedFormat {
                        app.loggedFormat = true
                        sender.sendDiagnostic("app audio format \(audio.description)")
                    }
                } else {
                    if windowPeak > mic.peak { mic.peak = windowPeak }
                    if windowPeak > micPeakMax { micPeakMax = windowPeak }
                    if !mic.loggedFormat {
                        mic.loggedFormat = true
                        sender.sendDiagnostic("mic audio format \(audio.description)")
                    }
                }
                if audio.description != lastFormat {
                    lastFormat = audio.description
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
                sender.sendDiagnostic(String(format: "app: %d buffers, %d converted, peak %.3f, max %.3f | mic: %d buffers, %d converted, peak %.3f, max %.3f | dropped %d",
                                             app.received, app.converted, app.peak, appPeakMax, mic.received, mic.converted, mic.peak, micPeakMax, dropped))
                app.peak = 0
                mic.peak = 0
                if !reportedSilentApp, Date().timeIntervalSince(sessionStarted) > 30, appPeakMax == 0, app.received > 0 {
                    reportedSilentApp = true
                    sender.sendDiagnostic("app audio has produced no sound this whole session (peak 0.000). A muted video, audio routed to headphones or AirPlay, or DRM-protected playback all look exactly like this.")
                }
            }
        default:
            break
        }
    }
}
