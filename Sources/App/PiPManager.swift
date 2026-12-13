import AVFoundation
import AVKit
import Combine
import SwiftUI
import UIKit

/// Floats Arabic captions over whatever app is on screen, using a Picture in Picture window.
///
/// An iPhone app cannot draw on top of another app. A PiP window is the one surface iOS allows
/// to stay visible over other apps, so the caption line is rendered into video frames and played
/// there.
final class PiPManager: NSObject, ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var lastError: String?

    let displayLayer = AVSampleBufferDisplayLayer()

    private var controller: AVPictureInPictureController?
    private var timebase: CMTimebase?
    private var isPaused = false
    private var lastCaption = ""
    private var lastPixelBuffer: CVPixelBuffer?
    /// Called when the system stops the window while the app did not ask for it.
    var onStoppedBySystem: (() -> Void)?
    /// Called when he closed the window with its own close button.
    var onStoppedByUser: (() -> Void)?
    /// True while the app itself is taking the window down, so the delegate can tell the two apart.
    private var stoppingByUs = false
    /// The outcome of a start attempt, so the app log says what actually happened instead of
    /// reporting the state a millisecond after asking.
    var onLog: ((String) -> Void)?

    override init() {
        super.init()
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = UIColor.black.cgColor
    }

    func makeHostView() -> UIView {
        let view = CaptionHostView(displayLayer: displayLayer)
        view.backgroundColor = .black
        return view
    }

    var isSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    /// True once a real caption has been rendered, so a placeholder never overwrites one and a
    /// waiting line is only refreshed while the window has nothing real to show.
    private(set) var hasCaption = false

    /// Renders a translated caption, as opposed to the window's waiting line.
    func showCaption(_ text: String) {
        hasCaption = true
        show(text)
    }

    /// Builds the controller and puts a frame in the layer without opening a window, so the
    /// window can be asked for the instant the app leaves the foreground.
    @discardableResult
    func prepare(placeholder: String? = nil) -> Bool {
        guard isSupported else {
            lastError = "Picture in Picture is not available here."
            return false
        }
        configureAudioSession()
        setupTimebaseIfNeeded()

        if controller == nil {
            let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: displayLayer,
                                                                    playbackDelegate: self)
            let controller = AVPictureInPictureController(contentSource: source)
            controller.delegate = self
            // Off on purpose: with it on, iOS reopens the window after every close, which is
            // why the small x looked like it did nothing.
            controller.canStartPictureInPictureAutomaticallyFromInline = false
            self.controller = controller
        }

        if lastCaption.isEmpty {
            // Never leave the window looking idle: say what the current source is waiting for.
            show(placeholder ?? "بانتظار الصوت…")
        }
        refreshLastFrame()
        return controller != nil
    }

    func start(placeholder: String? = nil) {
        lastError = nil
        guard prepare(placeholder: placeholder) else {
            if lastError == nil { lastError = "Picture in Picture could not be created." }
            return
        }
        guard let controller else {
            lastError = "Picture in Picture could not be created."
            return
        }
        beginStart(controller, attempt: 1)
    }

    /// Asks for the window only once the system says it can have one, and says out loud what it
    /// saw each time. AVKit answers a start it does not like with -1001 and no reason, so the
    /// three things it checks (app in front, layer ready, window possible) are logged instead.
    private func beginStart(_ controller: AVPictureInPictureController, attempt: Int) {
        let inFront = UIApplication.shared.applicationState == .active
        let ready = displayLayer.isReadyForDisplay
        let possible = controller.isPictureInPicturePossible
        onLog?("pip: ask #\(attempt) appInFront=\(inFront) layerReady=\(ready) possible=\(possible)")

        guard inFront else {
            lastError = "The floating window has to be started while the app is in front."
            onLog?("pip: not asking, the app is not in front")
            return
        }
        guard ready, possible else {
            guard attempt < 12 else {
                lastError = "The caption view never became ready for the floating window (layerReady=\(ready), possible=\(possible))."
                onLog?("pip: \(lastError ?? "")")
                return
            }
            // Keep a frame moving through the layer: it only reports ready once it has rendered one.
            refreshLastFrame()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self else { return }
                self.beginStart(controller, attempt: attempt + 1)
            }
            return
        }
        controller.startPictureInPicture()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, !self.isActive, self.lastError == nil else { return }
            self.lastError = "Picture in Picture did not start (possible=\(controller.isPictureInPicturePossible))."
            self.onLog?("pip: \(self.lastError ?? "")")
        }
    }

    /// Re-enqueues the last rendered frame so the layer has something to show while we wait.
    private func refreshLastFrame() {
        if let buffer = lastPixelBuffer {
            enqueue(buffer)
        } else if let buffer = CaptionFrameRenderer.pixelBuffer(text: lastCaption.isEmpty ? "بانتظار الصوت…" : lastCaption) {
            lastPixelBuffer = buffer
            enqueue(buffer)
        }
    }

    /// Takes the window down for real: the controller is told to stop, the layer is emptied so no
    /// stale frame is left playing, and the state is cleared whatever the controller answers.
    func stop() {
        let wasUp = controller?.isPictureInPictureActive ?? false
        if let controller, wasUp {
            stoppingByUs = true
            controller.stopPictureInPicture()
        }
        isActive = false
        // The frame stays in the layer on purpose: the same layer is the caption preview inside
        // the app, and emptying it would blank the screen he is looking at.
        onLog?("pip: stop requested; window was up=\(wasUp)")
    }

    /// Re-enqueues the last frame. A Picture in Picture window with no frames for a long stretch
    /// can be stopped by the system, which is what "Floating window stopped" was after a restart.
    func keepAlive() {
        guard isActive, !lastCaption.isEmpty, let buffer = lastPixelBuffer else { return }
        enqueue(buffer)
    }

    func show(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != lastCaption else { return }
        lastCaption = trimmed
        guard let pixelBuffer = CaptionFrameRenderer.pixelBuffer(text: trimmed) else {
            lastError = "Could not render the caption frame."
            return
        }
        lastPixelBuffer = pixelBuffer
        enqueue(pixelBuffer)
    }

    private func enqueue(_ pixelBuffer: CVPixelBuffer) {
        var formatDescription: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault,
                                                     imageBuffer: pixelBuffer,
                                                     formatDescriptionOut: &formatDescription)
        guard let formatDescription else { return }

        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault,
                                                 imageBuffer: pixelBuffer,
                                                 formatDescription: formatDescription,
                                                 sampleTiming: &timing,
                                                 sampleBufferOut: &sampleBuffer)
        guard let sampleBuffer else { return }

        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed {
            renderer.flush()
        }
        renderer.enqueue(sampleBuffer)
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            // Recording is included on purpose: the speech recogniser produces nothing on a
            // playback-only session, and the caption window must not take that away from it.
            try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker])
            try session.setActive(true)
        } catch {
            lastError = "Audio session for Picture in Picture failed: \(error.localizedDescription)"
        }
    }

    private func setupTimebaseIfNeeded() {
        guard timebase == nil else { return }
        var created: CMTimebase?
        CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault,
                                        sourceClock: CMClockGetHostTimeClock(),
                                        timebaseOut: &created)
        guard let created else { return }
        CMTimebaseSetTime(created, time: .zero)
        CMTimebaseSetRate(created, rate: 1)
        displayLayer.controlTimebase = created
        timebase = created
    }
}

extension PiPManager: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        isActive = true
        onLog?("pip: started")
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        let ours = stoppingByUs
        stoppingByUs = false
        isActive = false
        hasCaption = false
        lastCaption = ""
        onLog?("pip: stopped (asked by us=\(ours), app was \(UIApplication.shared.applicationState == .active ? "active" : "in the background"))")
        guard !ours else { return }
        if UIApplication.shared.applicationState == .active {
            // He pressed the window's own close button.
            onStoppedByUser?()
        } else {
            onStoppedBySystem?()
        }
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        onLog?("pip: the system asked us to restore the window")
        completionHandler(true)
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        isActive = false
        let ns = error as NSError
        lastError = "\(ns.domain) \(ns.code): \(ns.localizedDescription)"
        onLog?("pip: failed to start \(lastError ?? "")")
    }
}

extension PiPManager: AVPictureInPictureSampleBufferPlaybackDelegate {
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    setPlaying playing: Bool) {
        isPaused = !playing
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        isPaused
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    skipByInterval skipInterval: CMTime,
                                    completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}

/// Hosts the caption display layer and keeps it the same size as the view.
final class CaptionHostView: UIView {
    private let displayLayer: AVSampleBufferDisplayLayer

    init(displayLayer: AVSampleBufferDisplayLayer) {
        self.displayLayer = displayLayer
        super.init(frame: .zero)
        layer.addSublayer(displayLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = bounds
        CATransaction.commit()
    }
}
