#if canImport(ScreenCaptureKit) && !targetEnvironment(simulator)
import AVFoundation
import Foundation
import ScreenCaptureKit

/// Captures another app's audio with ScreenCaptureKit instead of a ReplayKit broadcast.
///
/// The field result that made this the primary path: the broadcast extension delivered nothing at
/// all (0.0 s recorded, peak 0.000) while the same recogniser transcribed the same clip perfectly
/// from a file. So the capture was the broken link, not speech recognition.
///
/// iOS 27 only. ReplayKit stays as the fallback for older systems.
@available(iOS 27.0, *)
final class ScreenCaptureAudio: NSObject, SCStreamOutput, SCStreamDelegate, SCContentSharingPickerObserver {
    var onFrame: ((AudioFrame) -> Void)?
    var onLog: ((String) -> Void)?

    private let queue = DispatchQueue(label: "com.khaledtranslate.screencapture")
    private var stream: SCStream?
    private var pickerIsActive = false
    private(set) var frameCount = 0
    private(set) var peak: Float = 0
    private(set) var lastFormat = ""
    private(set) var isRunning = false

    func start() {
        let picker = SCContentSharingPicker.shared
        guard picker.isAvailable else {
            onLog?("screen capture: this device does not allow capturing another app")
            return
        }
        let configuration = SCContentSharingPickerConfiguration()
        configuration.showsMicrophoneControl = false
        picker.defaultConfiguration = configuration
        picker.add(self)
        picker.isActive = true
        pickerIsActive = true
        onLog?("screen capture: ready. Open Control Center, start screen capture, then pick the app.")
    }

    func stop() {
        if pickerIsActive {
            SCContentSharingPicker.shared.isActive = false
            SCContentSharingPicker.shared.remove(self)
            pickerIsActive = false
        }
        stopStream()
    }

    private func stopStream() {
        guard let stream else { return }
        self.stream = nil
        isRunning = false
        stream.stopCapture { [weak self] error in
            if let error {
                self?.onLog?("screen capture: stop failed: \(error.localizedDescription)")
            }
        }
    }

    private func begin(filter: SCContentFilter) {
        stopStream()
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 1
        configuration.width = 16
        configuration.height = 16
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        } catch {
            onLog?("screen capture: could not add the audio output: \(error.localizedDescription)")
            return
        }
        self.stream = stream
        stream.startCapture { [weak self] error in
            guard let self else { return }
            if let error {
                self.onLog?("screen capture: start failed: \(error.localizedDescription)")
            } else {
                self.isRunning = true
                self.onLog?("screen capture: running, waiting for app audio")
            }
        }
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        switch PCMExtractor.convert(sampleBuffer) {
        case .success(let audio):
            frameCount += 1
            var windowPeak: Float = 0
            for sample in audio.samples {
                let value = abs(sample)
                if value > windowPeak { windowPeak = value }
            }
            if windowPeak > peak { peak = windowPeak }
            if audio.description != lastFormat {
                lastFormat = audio.description
                onLog?("screen capture: audio format \(audio.description)")
            }
            onFrame?(AudioFrame(sampleRate: audio.sampleRate, samples: audio.samples))
        case .failure(let failure):
            onLog?("screen capture: dropped a buffer: \(failure.description)")
        }
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        isRunning = false
        onLog?("screen capture: stopped by the system: \(error.localizedDescription)")
    }

    // MARK: - SCContentSharingPickerObserver

    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        onLog?("screen capture: the picker chose a source, starting the stream")
        begin(filter: filter)
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        onLog?("screen capture: the picker was cancelled")
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        onLog?("screen capture: the picker could not start: \(error.localizedDescription)")
    }
}
#else

// The iOS Simulator ships no ScreenCaptureKit, so the real capture path cannot even be
// imported there. CI builds and tests the simulator target, so this stub keeps the app
// compiling and says plainly that capture is unavailable in that environment.
@available(iOS 27.0, *)
final class ScreenCaptureAudio {
    var onFrame: ((AudioFrame) -> Void)?
    var onLog: ((String) -> Void)?
    private(set) var isRunning = false
    private(set) var frameCount = 0
    private(set) var peak: Float = 0
    private(set) var lastFormat = ""

    func start() { onLog?("screen capture: not available in the simulator") }
    func stop() {}
}
#endif
