import AVFoundation
import Foundation

/// Produces a real speech clip without a recording, so the whole pipeline can be exercised in
/// CI: text in, audio frames out, through the same framing the capture extension uses.
final class SpeechClipSynthesizer {
    private let synthesizer = AVSpeechSynthesizer()
    private var frames: [AudioFrame] = []
    private var finished = false
    private var continuation: CheckedContinuation<[AudioFrame], Never>?

    func synthesize(text: String, language: String = "en-US") async -> [AudioFrame] {
        frames = []
        finished = false

        return await withCheckedContinuation { continuation in
            self.continuation = continuation

            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = AVSpeechSynthesisVoice(language: language)
            utterance.rate = 0.5

            synthesizer.write(utterance) { [weak self] buffer in
                guard let self else { return }
                guard let pcm = buffer as? AVAudioPCMBuffer else {
                    self.finish()
                    return
                }
                if pcm.frameLength == 0 {
                    self.finish()
                    return
                }
                if let frame = SpeechClipSynthesizer.frame(from: pcm) {
                    self.frames.append(frame)
                }
            }

            // Safety net: never hang the self test if the voice is missing.
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                self?.finish()
            }
        }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        let produced = frames
        continuation?.resume(returning: produced)
        continuation = nil
    }

    static func frame(from buffer: AVAudioPCMBuffer) -> AudioFrame? {
        guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { return nil }
        let frameCount = Int(buffer.frameLength)
        let channelCount = max(1, Int(buffer.format.channelCount))

        var mono = [Float](repeating: 0, count: frameCount)
        for channel in 0..<channelCount {
            let pointer = channels[channel]
            for index in 0..<frameCount {
                mono[index] += pointer[index]
            }
        }
        if channelCount > 1 {
            let scale = 1 / Float(channelCount)
            for index in 0..<frameCount { mono[index] *= scale }
        }
        return AudioFrame(sampleRate: buffer.format.sampleRate, samples: mono)
    }
}
