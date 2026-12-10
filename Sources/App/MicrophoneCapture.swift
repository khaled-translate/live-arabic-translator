import AVFoundation
import Foundation

/// Captures the phone's own microphone.
///
/// ReplayKit's app-audio tap stays silent for protected playback, so the microphone is the source
/// that works for every app: the video plays out loud through the speaker and this hears it. The
/// cost is that it needs the volume up and no headphones.
final class MicrophoneCapture {
    var onFrame: ((AudioFrame) -> Void)?
    var onLog: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var converterInputFormat: AVAudioFormat?
    private let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)
    private(set) var isRunning = false

    func start() -> Bool {
        guard !isRunning else { return true }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker])
            try session.setActive(true)
        } catch {
            onLog?("microphone: audio session failed: \(error.localizedDescription)")
        }

        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            onLog?("microphone: the input reports no usable format")
            return false
        }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.handle(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            onLog?("microphone: could not start: \(error.localizedDescription)")
            return false
        }
        isRunning = true
        onLog?("microphone: listening at \(Int(format.sampleRate))Hz, \(format.channelCount) channel(s)")
        return true
    }

    func stop() {
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
        converter = nil
        converterInputFormat = nil
    }

    private func handle(_ buffer: AVAudioPCMBuffer) {
        guard let monoFormat else { return }
        if converter == nil || converterInputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: monoFormat)
            converterInputFormat = buffer.format
        }
        guard let converter else { return }

        let ratio = monoFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 16
        guard let output = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: capacity) else { return }

        var delivered = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if delivered {
                status.pointee = .noDataNow
                return nil
            }
            delivered = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, output.frameLength > 0, let channel = output.floatChannelData?[0] else { return }
        let samples = Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
        onFrame?(AudioFrame(sampleRate: monoFormat.sampleRate, samples: samples))
    }
}
