import AVFoundation
import Foundation

/// Plays a short spoken sentence out of the phone so the capture chain can be exercised without
/// an outside video. Whatever the broadcast extension hears - app audio or microphone - shows up
/// as a real peak in the log.
final class CaptureSelfTest {
    static let sentence = "This is a test of the live Arabic translator."

    private let voice = AVSpeechSynthesizer()

    func play() {
        let utterance = AVSpeechUtterance(string: CaptureSelfTest.sentence)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = 0.45
        utterance.volume = 1.0
        voice.speak(utterance)
    }

    /// Microphone access belongs to the app; a broadcast extension cannot ask for it.
    static func requestMicrophone() async -> String {
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted:
            return "granted"
        case .denied:
            return "denied"
        case .undetermined:
            let granted = await withCheckedContinuation { continuation in
                session.requestRecordPermission { continuation.resume(returning: $0) }
            }
            return granted ? "granted now" : "denied now"
        @unknown default:
            return "unknown"
        }
    }
}
