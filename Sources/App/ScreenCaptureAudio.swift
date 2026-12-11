import AVFoundation
import Foundation

/// What the session talks to, so the iOS 27 capture type never appears in a stored property
/// (Swift does not allow a stored property marked potentially unavailable).
protocol ScreenAudioSource: AnyObject {
    var onFrame: ((AudioFrame) -> Void)? { get set }
    var onLog: ((String) -> Void)? { get set }
    /// A short line for the screen, so the state is visible without reading the log.
    var stateLine: String { get }
    func start()
    func stop()
    /// Show the system picker from inside the app: on iOS the picker has to be presented, marking
    /// the app active alone only makes it available to Control Center.
    func presentPicker()
    /// Start capturing without the system picker, for when the picker never answers.
    func startWithoutPicker()
}

/// The capture path for this system: ScreenCaptureKit on iOS 27, a stub that says so anywhere else.
func makeScreenAudioSource() -> ScreenAudioSource {
    #if canImport(ScreenCaptureKit) && !targetEnvironment(simulator)
    if #available(iOS 27.0, *) { return ScreenCaptureAudio() }
    #endif
    return UnavailableScreenAudio()
}

/// Used below iOS 27, and in the simulator where ScreenCaptureKit does not exist at all.
final class UnavailableScreenAudio: ScreenAudioSource {
    var onFrame: ((AudioFrame) -> Void)?
    var onLog: ((String) -> Void)?

    func start() {
        onLog?("screen capture: not available on this system, use the broadcast instead")
    }

    var stateLine: String { "مشاركة الشاشة مش متاحة على هذا النظام" }

    func stop() {}

    func presentPicker() {
        onLog?("screen capture: not available on this system")
    }

    func startWithoutPicker() {
        onLog?("screen capture: not available on this system")
    }
}

#if canImport(ScreenCaptureKit) && !targetEnvironment(simulator)
import ScreenCaptureKit

/// Captures another app's audio with ScreenCaptureKit instead of a ReplayKit broadcast.
///
/// The field result that made this the primary path: the broadcast extension delivered nothing at
/// all (0.0 s recorded, peak 0.000) while the same recogniser transcribed the same clip perfectly
/// from a file. So the capture was the broken link, not speech recognition.
@available(iOS 27.0, *)
final class ScreenCaptureAudio: NSObject, ScreenAudioSource, SCStreamOutput, SCStreamDelegate, SCContentSharingPickerObserver {
    var onFrame: ((AudioFrame) -> Void)?
    var onLog: ((String) -> Void)?

    private let queue = DispatchQueue(label: "com.khaledtranslate.screencapture")
    private var stream: SCStream?
    private var pickerIsActive = false
    private(set) var frameCount = 0
    private(set) var peak: Float = 0
    private(set) var lastFormat = ""
    private(set) var isRunning = false
    private var lastLine = "مشاركة الشاشة ما بلشت"

    var stateLine: String { lastLine }

    private func say(_ line: String) {
        lastLine = line
        onLog?(line)
    }

    func start() {
        let picker = SCContentSharingPicker.shared
        guard picker.isAvailable else {
            say("هذا الجهاز ما بيسمح بتسجيل تطبيق تاني")
            return
        }
        var configuration = SCContentSharingPickerConfiguration()
        configuration.showsMicrophoneControl = false
        picker.defaultConfiguration = configuration
        picker.add(self)
        picker.isActive = true
        pickerIsActive = true
        say("جاهز. اضغط زر اختيار التطبيق تحت")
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

    private var attempt = 0
    private var lastFilter: SCContentFilter?

    private func begin(filter: SCContentFilter) {
        stopStream()
        lastFilter = filter
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        if attempt == 0 {
            configuration.sampleRate = 48_000
            configuration.channelCount = 1
        } else {
            configuration.sampleRate = 44_100
            configuration.channelCount = 2
        }
        configuration.width = 16
        configuration.height = 16
        say("إعداد التسجيل: \(Int(configuration.sampleRate))Hz، \(configuration.channelCount) قناة، صوت=\(configuration.capturesAudio)، استبعاد تطبيقنا=\(configuration.excludesCurrentProcessAudio)")
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        } catch {
            say("ما قدر يضيف مخرج الصوت: \(error.localizedDescription)")
            return
        }
        self.stream = stream
        stream.startCapture { [weak self] error in
            guard let self else { return }
            if let error {
                self.say("التسجيل ما زبط: \(error.localizedDescription)")
            } else {
                self.isRunning = true
                self.say("التسجيل شغال، بانتظار صوت التطبيق")
                self.scheduleNoAudioRetry()
            }
        }
    }

    /// Presenting is the part that was missing: `present` is available on iOS 27 even though
    /// `presentPickerForStream:` is not, and without it the app only waits for Control Center.
    func presentPicker() {
        let picker = SCContentSharingPicker.shared
        guard picker.isActive else {
            say("لازم تبلش التسجيل أول")
            return
        }
        say("عم يفتح منتقي الشاشة")
        picker.present()
    }

    /// There is no way around the system picker on iOS: SCShareableContent is unavailable there,
    /// so the picker is the only source of a filter. Kept so the UI can say so plainly.
    func startWithoutPicker() {
        say("iOS ما بيسمح بالتسجيل بدون منتقي الشاشة")
    }

    /// If the stream runs and not one buffer arrives, try the other format once before blaming
    /// the capture: 44.1 kHz stereo is what the broadcast path produced, 48 kHz mono is the
    /// configuration the headers recommend for audio-only streams.
    private func scheduleNoAudioRetry() {
        // Silence and nothing at all are different failures, and the line has to say which:
        // a source app that blocks capture delivers either no buffers or buffers of zeros, and
        // that is not something our own code can fix.
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self else { return }
            if self.frameCount > 0, self.peak < 0.001 {
                self.say("الصوت واصل بس ساكت. يمكن التطبيق يمنع مشاركة صوته")
                return
            }
            guard self.frameCount == 0, self.attempt < 1, let filter = self.lastFilter else {
                if self.frameCount == 0 {
                    self.say("التطبيق ما بعت ولا صوت. يمكن يمنع مشاركة صوته أو الصوت مقفول")
                }
                return
            }
            self.attempt += 1
            self.say("ما وصل ولا بفر خلال ٨ ثواني، بجرب ٤٤١٠٠ ستيريو")
            self.begin(filter: filter)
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
        say("اختار المصدر، عم يشغّل التسجيل")
        begin(filter: filter)
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        onLog?("screen capture: the picker was cancelled")
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        onLog?("screen capture: the picker could not start: \(error.localizedDescription)")
    }
}
#endif
