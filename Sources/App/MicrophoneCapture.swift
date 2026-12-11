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

    /// Real level of the audio the microphone is handing over. Without this the log could not
    /// tell "the mic hears nothing" from "the recogniser ignores real sound".
    private let levelLock = NSLock()
    private var peak: Float = 0
    private var maxPeak: Float = 0
    private var bufferCount = 0

    /// Peak since the last call, the session high-water mark, and buffers since the last call.
    func takeLevel() -> (peak: Float, maxPeak: Float, buffers: Int) {
        levelLock.lock(); defer { levelLock.unlock() }
        let result = (peak, maxPeak, bufferCount)
        peak = 0
        bufferCount = 0
        return result
    }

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
        levelLock.lock(); peak = 0; maxPeak = 0; bufferCount = 0; levelLock.unlock()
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
        var windowPeak: Float = 0
        for sample in samples {
            let value = abs(sample)
            if value > windowPeak { windowPeak = value }
        }
        levelLock.lock()
        if windowPeak > peak { peak = windowPeak }
        if windowPeak > maxPeak { maxPeak = windowPeak }
        bufferCount += 1
        levelLock.unlock()
        onFrame?(AudioFrame(sampleRate: monoFormat.sampleRate, samples: samples))
    }
}
