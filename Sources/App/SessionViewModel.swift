import AVFoundation
import Combine
import Foundation
import SwiftUI
import UIKit

@MainActor
final class SessionViewModel: ObservableObject {
    @Published var captions: [Caption] = []
    @Published var isRunning = false
    @Published var statusLines: [String] = []
    @Published var framesReceived = 0
    @Published var speechAuthorization = "Not requested"
    @Published var onDeviceSpeech = false
    @Published var pipActive = false
    /// What he asked for with the switch. The window itself only opens when the app goes away,
    /// because a floating window over our own screens covers the controls he needs.
    @Published var floatingEnabled = false
    @Published var pipError: String?
    @Published var sourceLanguage = SharedConfig.defaultSourceLanguage
    @Published var activeLanguage = SharedConfig.defaultSourceLanguage
    @Published var languageSupport: [LanguageSupport] = []
    /// The capture source is decided once when the session starts. Only an explicit tap in the
    /// picker changes it, and a change that arrives too soon after the last one is refused, so a
    /// re-rendering view can never flip the source out from under the recogniser mid-session.
    @Published private(set) var audioSource: AudioSource = SessionViewModel.defaultAudioSource
    /// Live capture-extension connections, so the screen can say whether a broadcast is attached.
    @Published private(set) var broadcastConnections = 0
    /// What the screen-capture source is doing, in Arabic, so the state is visible on screen.
    @Published private(set) var screenCaptureLine = ""
    private var lastSourceChangeAt = Date.distantPast

    let translator = TranslationCoordinator()
    let pip = PiPManager()

    private let server = AudioChunkServer()
    private let transcriber = SpeechTranscriber()
    private let assembler = CaptionAssembler()
    private let autoDetector = LanguageAutoDetector()
    private let captureSelfTest = CaptureSelfTest()
    private let microphone = MicrophoneCapture()
    private var broadcastFrames = 0
    private var microphoneRestarts = 0
    private let isUITesting = ProcessInfo.processInfo.arguments.contains("-uiTesting")
    private var subscriptions: Set<AnyCancellable> = []
    private var watchdog: Task<Void, Never>?
    private var startedAt = Date()
    private var lastFrameAt: Date?
    private var warnedAboutSilence = false
    private var speechFallbackTried = false
    private var sessionReleaseTried = false
    private var silentWindows = 0
    private var firstPartialLogged = false
    private var recognizerStalls = 0
    private var lastHandedCount = 0
    private let stallPolicy = RecognizerStallPolicy()
    /// The field diagnosis: file transcript against captured-sample transcript.
    let lab = AudioLab()
    /// The iOS 27 capture path, or a stub that says it is unavailable.
    private lazy var screenAudio: ScreenAudioSource = {
        let source = makeScreenAudioSource()
        source.onFrame = { [weak self] frame in
            Task { @MainActor in self?.handle(frame: frame, from: .screen) }
        }
        source.onLog = { [weak self] message in
            Task { @MainActor in self?.log(message) }
        }
        return source
    }()

    /// The broadcast path: the extension writes into the shared ring and this reads it out.
    private var ringReader: AudioRingReader?
    /// Peak of the ring audio since the last watchdog tick. The silence check used to read the
    /// socket's counter, which is always zero now, so it decided live audio was silent and handed
    /// the session to Playback in the middle of a broadcast.
    private var ringPeakWindow: Float = 0
    private var heardRealAudio = false
    /// Opened even when the app is not reading the ring, so the app can tell a live broadcast
    /// from a dead one without the user choosing anything.
    private var ringProbe: AudioRingReader?
    private var ringTask: Task<Void, Never>?

    private func startRingReader() {
        guard ringReader == nil else { return }
        guard let reader = AudioRingReader() else {
            log("broadcast ring: no ring file yet; it appears the first time a broadcast starts")
            return
        }
        reader.skipToLatest()
        ringReader = reader
        log("broadcast ring: reading from the shared container")
        ringTask?.cancel()
        ringTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard let self else { return }
                let samples = reader.readNew()
                if let note = reader.lastResync {
                    reader.clearResyncNote()
                    await MainActor.run { self.log("ring reader resynced: \(note)") }
                }
                if !samples.isEmpty {
                    let frame = AudioFrame(sampleRate: AudioRing.sampleRate, samples: samples)
                    await MainActor.run { self.ingestRing(frame) }
                }
            }
        }
    }

    /// Straight from the ring into the recogniser. No source guard, no fallback: the ring is the
    /// only audio this product has, and a frame that was read must reach speech recognition.
    private func ingestRing(_ frame: AudioFrame) {
        framesReceived += 1
        lastFrameAt = Date()
        lab.write(frame)
        if framesReceived == 1 {
            log("First ring frame: \(frame.samples.count) samples at \(Int(frame.sampleRate))Hz")
            if !pip.isActive {
                armFloatingWindow(reason: "audio arrived")
            }
            if pip.isActive { pip.show("وصل الصوت. عم يسمع…") }
        }
        let accepted = transcriber.append(frame)
        if !accepted, framesReceived % 25 == 1 {
            log("speech: the recogniser refused a ring frame (frames read \(framesReceived))")
        }
    }

    private func stopRingReader() {
        ringTask?.cancel()
        ringTask = nil
        ringReader = nil
    }

    private func startScreenCapture() {
        screenAudio.start()
    }

    private func stopScreenCapture() {
        screenAudio.stop()
    }

    /// The field fallback: the sheet appears, sharing starts, and nothing reaches us.
    func tryScreenCaptureWithoutPicker() {
        screenAudio.startWithoutPicker()
    }

    /// On iOS the picker has to be presented from inside the app.
    func presentScreenCapturePicker() {
        screenAudio.presentPicker()
    }

    /// Broadcast app audio is the product; the microphone is the fallback for apps that cannot be
    /// broadcast or when the user does not want to start system capture.
    /// The microphone, because it is the only source that has actually produced a transcript on
    /// his phone. Screen capture and broadcast stay in the app behind the capture settings.
    static var defaultAudioSource: AudioSource { .broadcast }

    enum AudioSource: String, CaseIterable, Identifiable {
        case screen
        case broadcast
        case microphone

        var id: String { rawValue }
        var title: String {
            switch self {
            case .screen: return "Screen capture (app audio)"
            case .broadcast: return "بث النظام — كل التطبيقات"
            case .microphone: return "Microphone (fallback)"
            }
        }

        /// Every path this build can take. Broadcast is first because it is the one that hears
        /// other apps; screen capture is the picker path and the microphone is the fallback.
        static var captureSources: [AudioSource] { [.broadcast] }
    }

    init() {
        pip.onLog = { [weak self] message in
            Task { @MainActor in self?.log(message) }
        }
        server.onFrame = { [weak self] frame in
            Task { @MainActor in self?.handle(frame: frame, from: .broadcast) }
        }
        microphone.onFrame = { [weak self] frame in
            Task { @MainActor in self?.handle(frame: frame, from: .microphone) }
        }
        microphone.onLog = { [weak self] message in
            Task { @MainActor in self?.log(message) }
        }
        server.onStatus = { [weak self] message in
            Task { @MainActor in self?.log(message) }
        }
        autoDetector.minimumCharacters = 30
        autoDetector.minimumConfidence = 0.85
        autoDetector.confirmationsNeeded = 3
        transcriber.onPartial = { [weak self] text in
            Task { @MainActor in
                guard let self else { return }
                if !self.firstPartialLogged, !text.isEmpty {
                    self.firstPartialLogged = true
                    self.log("First partial: \(text.prefix(80))")
                }
                self.handleTranscript(text, isFinal: false)
            }
        }
        transcriber.onFinal = { [weak self] text in
            Task { @MainActor in
                self?.handleTranscript(text, isFinal: true)
                self?.restartRecognition(reason: nil)
            }
        }
        transcriber.onLog = { [weak self] message in
            Task { @MainActor in self?.log(message) }
        }
        transcriber.onError = { [weak self] message in
            Task { @MainActor in
                self?.log("Speech error: \(message)")
                self?.restartRecognition(reason: message)
            }
        }
        translator.onStatus = { [weak self] message in
            Task { @MainActor in self?.log(message) }
        }
        // A half-installed language pair must never look like a dead pipeline: say it in Arabic
        // in the caption window, and keep saying which state it is in.
        translator.onModelState = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                self.log("translation pair: \(state.rawValue)")
                guard self.pip.isActive else { return }
                switch state {
                case .downloading:
                    self.pip.show("جاري تنزيل اللغة العربية… خلي التطبيق مفتوح")
                case .needsDownload:
                    self.pip.show("الترجمة بدها تنزيل اللغة. اضغط تنزيل لما يطلع الطلب")
                case .unsupported:
                    self.pip.show("الترجمة غير مدعومة لهاللغة")
                case .installed:
                    if !self.pip.hasCaption { self.pip.show(self.placeholderText) }
                case .unknown:
                    break
                }
            }
        }
        // The translator publishes its session configuration on its own object; without this the
        // view never re-renders when a translation is queued and the session may never start.
        translator.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.objectWillChange.send() }
        }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.isRunning else { return }
                    // Only opens the port if it is not open already.
                    self.server.ensureListening()
                }
            }
            .store(in: &subscriptions)
        pip.onStoppedBySystem = { [weak self] in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                if UIApplication.shared.applicationState == .active {
                    // Restarting it here would put it back on top of the app, which is the bug he
                    // hit. It is armed, so it opens again the next time he leaves the app.
                    self.log("Floating window stopped while the app was in front; it stays closed until you leave the app")
                } else {
                    self.log("Floating window was stopped by the system while the app was in the background; not asking from here")
                }
            }
        }
        pip.onStoppedByUser = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                // He closed it with its own close button: honour that and do not reopen it.
                self.floatingEnabled = false
                self.pipActive = false
                self.log("Floating window closed from its own close button; switch is off")
            }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.floatingEnabled, self.isRunning, !self.pip.isActive else { return }
                self.log("Leaving the app; opening the floating window")
                self.pip.start(placeholder: self.placeholderText)
                self.pipActive = self.pip.isActive
                self.pipError = self.pip.lastError
                if let error = self.pip.lastError { self.log("Floating window: \(error)") }
            }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.pip.isActive {
                    self.pip.stop()
                    self.log("Back in the app; closed the floating window so it cannot cover the app")
                }
                self.pipActive = self.pip.isActive
            }
        }
        pip.$isActive
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] active in
                guard let self else { return }
                self.pipActive = active
                self.log(active ? "Floating window is up" : "Floating window stopped")
            }
            .store(in: &subscriptions)
    }

    var usableLanguages: [LanguageOption] {
        languageSupport.filter(\.isUsable).map(\.option)
    }

    func prepare() async {
        if isUITesting {
            statusLines = ["UI testing mode: capture and permissions are skipped"]
            return
        }

        let speechStatus = await SpeechTranscriber.requestAuthorization()
        switch speechStatus {
        case .authorized: speechAuthorization = "Authorized"
        case .denied: speechAuthorization = "Denied - enable it in Settings"
        case .restricted: speechAuthorization = "Restricted on this device"
        case .notDetermined: speechAuthorization = "Not determined"
        @unknown default: speechAuthorization = "Unknown"
        }

        let mic = await CaptureSelfTest.requestMicrophone()
        log("Microphone permission: \(mic)")
        onDeviceSpeech = transcriber.supportsOnDeviceRecognition
        languageSupport = await LanguageCatalog.allSupport()
        await translator.refreshAvailability()
        translator.startMonitoringModels()
        translator.warmUp()
        start()
        // Picture in Picture needs the caption layer on screen and the app in the foreground to
        // start. Starting it here means it is already running before the first broadcast.
        if !pip.isActive {
            // Prepared here, opened when he leaves the app: a window opened now would sit on top
            // of this screen.
            armFloatingWindow(reason: "broadcast started")
        }
    }

    func setSourceLanguage(_ code: String) {
        sourceLanguage = code
        autoDetector.reset()
        guard code != "auto" else { return }
        apply(language: code)
    }

    private func apply(language code: String) {
        guard code != activeLanguage else { return }
        guard isRunning else {
            activeLanguage = code
            return
        }
        do {
            try transcriber.switchLanguage(to: code)
            activeLanguage = code
            log("Source language: \(code)")
        } catch {
            log("Could not switch to \(code): \(error.localizedDescription)")
        }
    }

    func start() {
        guard !isRunning else { return }
        startedAt = Date()
        lastFrameAt = nil
        warnedAboutSilence = false
        speechFallbackTried = false
        sessionReleaseTried = false
        silentWindows = 0
        recognizerStalls = 0
        lastHandedCount = 0
        firstPartialLogged = false
        server.start()
        do {
            try transcriber.start()
            isRunning = true
            if audioSource == .microphone {
                transcriber.managesAudioSession = true
                _ = microphone.start()
            } else if audioSource == .broadcast {
                // The extension writes into the shared ring, so the app only has to read it, and a
                // playback session keeps the app alive long enough to do that in the background.
                log("audio session: \(transcriber.holdPlaybackSession())")
                if let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
                    log("log file: \(documents.appendingPathComponent("lat-log.txt").path)")
                }
                if let container = AudioRing.containerURL() {
                    log("app group container: \(container.path)")
                } else {
                    log("app group container: missing in this build (the entitlement is not in the app's signature)")
                }
                startRingReader()
            } else {
                // Screen capture does not need a record session either, and the field log showed
                // PlayAndRecord while capturing, which can take the route the capture needs.
                log("audio session: \(transcriber.stopManagingAudioSession())")
                startScreenCapture()
            }
            log("Audio source: \(audioSource.title)")
            lab.language = activeLanguage
            onDeviceSpeech = transcriber.usesOnDeviceRecognition
            log("Source language: \(activeLanguage) (\(sourceLanguage == "auto" ? "auto-detect on" : "fixed by you"))")
            log("Listening for broadcast audio in \(activeLanguage)")
            log("ring diagnosis: \(ringDiagnosis)")
            startWatchdog()
        } catch {
            log("Could not start transcription: \(error.localizedDescription)")
        }
    }

    /// The only way the capture source changes. Every call is logged with its reason, and a call
    /// that would flip the source again within two seconds is refused: the first field log showed
    /// the source being re-asserted every couple of seconds while the socket had no connection at
    /// all, which starves the recogniser and freezes it.
    func setAudioSource(_ source: AudioSource, reason: String = "view") {
        guard source != audioSource else { return }
        let since = Date().timeIntervalSince(lastSourceChangeAt)
        if since < 2 {
            log("ignored audio source change to \(source.title) after \(String(format: "%.1f", since))s (from \(reason)); the source stays \(audioSource.title)")
            return
        }
        lastSourceChangeAt = Date()
        audioSource = source
        broadcastFrames = 0
        microphoneRestarts = 0
        framesReceived = 0
        lastFrameAt = nil
        if source == .microphone {
            stopScreenCapture()
            transcriber.managesAudioSession = true
            _ = microphone.start()
            log("Audio source switched to the microphone (from \(reason))")
        } else if source == .screen {
            microphone.stop()
            log("audio session: \(transcriber.stopManagingAudioSession())")
            startScreenCapture()
            log("Audio source switched to screen capture (from \(reason))")
        } else {
            stopScreenCapture()
            microphone.stop()
            log("audio session: \(transcriber.holdPlaybackSession())")
            startRingReader()
            let connections = server.connectionCount
            log("Audio source switched to broadcast app audio (from \(reason)); the socket has \(connections) connection(s)")
            if connections == 0 {
                log("broadcast selected but no capture extension is connected: start the broadcast from Control Center first")
                pip.show("البث مش واصل. شغّل البث من مركز التحكم أول")
            }
        }
        recognizerStalls = 0
        // A source change leaves the recogniser holding a request that stopped receiving audio.
        if isRunning {
            do { try transcriber.start() } catch {
                log("speech restart after the source change failed: \(error.localizedDescription)")
            }
        }
        refreshPlaceholder()
    }

    func stop() {
        microphone.stop()
        stopScreenCapture()
        stopRingReader()
        isRunning = false
        watchdog?.cancel()
        watchdog = nil
        transcriber.stop()
        translator.stopMonitoringModels()
        server.stop()
        assembler.reset()
        log("Stopped")
    }

    /// Called when the key is saved or erased on the app screen.
    func keyDidChange() {
        translator.keyDidChange()
        log(GeminiKey.exists ? "gemini key saved from the app screen" : "gemini key erased from the app screen")
    }

    func setFloatingEnabled(_ on: Bool) {
        floatingEnabled = on
        guard on else {
            pip.stop()
            pipActive = false
            pipError = nil
            log("Floating window off")
            return
        }
        // Arm it now: build the controller and put a frame in the layer, but do not open a window
        // while he is in the app. The window opens when the app goes to the background.
        _ = pip.prepare(placeholder: placeholderText)
        pipError = pip.lastError
        log("Floating window armed; it opens when you leave the app")
        if let error = pip.lastError { log("Floating window: \(error)") }
    }

    /// Readies the window without opening it. Called when audio arrives or a broadcast starts, so
    /// the window can open the instant he leaves the app and never while he is in it.
    func armFloatingWindow(reason: String) {
        guard !pip.isActive else { return }
        floatingEnabled = true
        _ = pip.prepare(placeholder: placeholderText)
        pipError = pip.lastError
        log("Floating window armed (\(reason)); it opens when you leave the app")
    }

    /// Tells him what the floating window is waiting for instead of sitting there with a placeholder.
    /// A recognition task ends after each final result or error; start a new one so audio is not ignored.
    private func restartRecognition(reason: String?) {
        guard isRunning else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard self.isRunning else { return }
            do { try self.transcriber.start() } catch {
                self.log("Could not restart speech recognition: \(error.localizedDescription)")
            }
        }
    }

    private var statsTick = 0

    /// What the ring itself says. The socket counters that used to sit here described a path the
    /// app no longer uses, and reading "0 frames" while the microphone was working confused
    /// everyone who saw it.
    private var ringStateLine: String {
        guard let reader = ringReader ?? ringProbe else { return "ring: no ring file yet" }
        let bytes = reader.write * UInt64(MemoryLayout<Float>.size)
        let age = reader.secondsSinceLastWrite
        let attached: String
        if age.isFinite {
            attached = age < 2 ? "extension attached, wrote \(Int(age))s ago" : "extension quiet for \(Int(age))s"
        } else {
            attached = "extension never wrote"
        }
        let position = ringReader == nil
            ? "not reading"
            : "header write \(reader.write), header read \(reader.headerRead), our read \(reader.readPosition)"
        return "ring: \(bytes) bytes, buffers \(reader.buffers) (app audio \(reader.appBuffers)), frames \(reader.frames), errno \(reader.lastErrno), \(position), \(attached)"
    }

    /// The extension writes the ring whether or not the app is listening. A ring stamped within
    /// the last two seconds means a broadcast is live right now, so the app should be reading it
    /// instead of waiting for someone to pick the source by hand.
    private func checkRingAttachment() {
        if ringProbe == nil { ringProbe = AudioRingReader() }
        guard let probe = ringProbe else { broadcastConnections = 0; return }
        let age = probe.secondsSinceLastWrite
        let attached = age.isFinite && age < 2
        // The state row under the picker now reports the ring, not a socket connection that no
        // longer exists.
        broadcastConnections = attached ? 1 : 0
        if attached, audioSource != .broadcast {
            // Say it, but never move the source behind his back.
            log("ring: the broadcast extension is writing right now (last write \(Int(age))s ago), but the source is \(audioSource.title)")
        }
    }

    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard let self, self.isRunning else { return }
                self.updateAudioNotice()
                self.checkRingAttachment()
                self.copySharedLogToDocuments()
                self.surfaceExtensionLog()
                if self.audioSource == .screen { self.screenCaptureLine = self.screenAudio.stateLine }
                self.pip.keepAlive()
                self.statsTick += 1
                if self.statsTick % 3 == 0 {
                    let mic = self.microphone.takeLevel()
                    let handed = self.transcriber.appendedFrames
                    let handedDelta = max(0, handed - self.lastHandedCount)
                    self.lastHandedCount = handed
                    self.noteWindowPeak(self.ringPeakWindow)
                    self.ringPeakWindow = 0
                    self.log("\(self.ringStateLine) | mic: \(mic.buffers) buffers, peak \(String(format: "%.3f", mic.peak)) | source \(self.audioSource.title), session \(self.transcriber.sessionCategory) | speech: \(self.transcriber.appendedFrames) handed, \(self.transcriber.partialCount) partials, last result \(Int(self.transcriber.secondsSinceLastPartial))s ago, task \(self.transcriber.isRunning ? "running" : "stopped")")
                    self.restartStalledRecognizer(handedDelta: handedDelta)
                }
                self.retryWithoutOnDeviceIfSilent()
            }
        }
    }

    /// Buffers are still being handed to the recogniser but it has stopped answering. This is the
    /// freeze the field logs show: handed keeps climbing while partials sit at 28 or 31 forever.
    /// An existing partial count must never block the restart, and it must work for either source.
    private func restartStalledRecognizer(handedDelta: Int) {
        guard isRunning else { return }
        let age = transcriber.secondsSinceLastPartial
        guard stallPolicy.shouldRestart(buffersHandedOver: handedDelta,
                                        secondsSinceLastResult: age,
                                        attempts: recognizerStalls) else {
            if handedDelta > 0, age > stallPolicy.threshold, recognizerStalls >= stallPolicy.maxRestarts {
                log("speech: still no result after \(recognizerStalls) restarts; leaving the recogniser alone")
            }
            return
        }
        recognizerStalls += 1
        log("speech: \(handedDelta) buffers handed over on \(audioSource.title) but no result for \(Int(age))s (partials \(transcriber.partialCount)), restarting recognition (attempt \(recognizerStalls))")
        if recognizerStalls >= 2, transcriber.preferOnDevice {
            transcriber.preferOnDevice = false
            log("speech: on-device recognition is not answering, switching to the server recogniser")
        }
        do {
            try transcriber.start()
            lastHandedCount = 0
            // The restart cancels whatever translation was in flight, so the session that served
            // it has to be recreated or the next utterance has nothing to translate in.
            translator.resetSession()
            log("speech: recognition restarted and the translation session was recreated")
        } catch {
            log("speech restart failed: \(error.localizedDescription)")
        }
    }

    /// A background app can lose its audio engine without an error. If the microphone is the
    /// source and nothing has arrived for a while, start it again.
    private func restartMicrophoneIfSilent() {
        guard audioSource == .microphone, isRunning, microphoneRestarts < 3 else { return }
        let silentFor = lastFrameAt.map { Date().timeIntervalSince($0) } ?? Date().timeIntervalSince(startedAt)
        guard silentFor > 5 else { return }
        microphoneRestarts += 1
        log("microphone: nothing for \(Int(silentFor))s, restarting the engine (attempt \(microphoneRestarts))")
        microphone.stop()
        _ = microphone.start()
    }

    /// Ten seconds of digital silence with frames arriving: give the audio route back to the
    /// system and watch the peak. If it turns real, our own record session was starving the
    /// capture; if it stays zero, the capture was silent before this build too.
    private func noteWindowPeak(_ peak: Float) {
        // The socket peak says nothing about the microphone, so in mic mode this watchdog would
        // read an empty socket as silence and hand the session to playback, starving the mic.
        guard audioSource == .broadcast else { return }
        if peak < 0.001 { silentWindows += 1 } else { silentWindows = 0 }
        guard !sessionReleaseTried, framesReceived > 0, silentWindows >= 2,
              Date().timeIntervalSince(startedAt) > 10 else { return }
        sessionReleaseTried = true
        // Alert only. Nothing in the capture path may touch AVAudioSession while a broadcast is
        // running; reconfiguring it mid-capture was killing the audio ourselves.
        log("ring audio has been silent for \(silentWindows) windows (peak under 0.001); not touching the audio session during a broadcast")
    }

    /// Audio is flowing and the recogniser has said nothing. Before blaming the capture, feed the
    /// recogniser a clip the phone synthesises itself: that separates "the recogniser is not
    /// working" from "the captured audio is not speech". Then retry with on-device off.
    private func retryWithoutOnDeviceIfSilent() {
        guard !speechFallbackTried, transcriber.appendedFrames > 100,
              transcriber.secondsSinceLastPartial > 25,
              Date().timeIntervalSince(startedAt) > 25 else { return }
        if sessionReleaseTried {
            speechFallbackTried = true
            log("speech: not restarting while the session is released for the capture test")
            return
        }
        speechFallbackTried = true
        log("speech: \(transcriber.appendedFrames) frames handed over and no result for \(Int(transcriber.secondsSinceLastPartial))s; checking the recogniser")
        transcriber.stop()
        Task { @MainActor in
            let check = await self.speechSelfCheck()
            self.log("speech check: \(check)")
            guard self.isRunning else { return }
            self.transcriber.preferOnDevice = false
            do {
                try self.transcriber.start()
                self.log("speech: restarted with on-device off")
            } catch {
                self.log("speech retry failed: \(error.localizedDescription)")
            }
        }
    }

    /// Feeds the recogniser a spoken sentence the device synthesises, with no microphone involved.
    private func speechSelfCheck() async -> String {
        let probe = SpeechTranscriber()
        var finalText = ""
        var partialText = ""
        var errorText = ""
        probe.onFinal = { finalText = $0 }
        probe.onPartial = { partialText = $0 }
        probe.onError = { errorText = $0 }
        do { try probe.start() } catch {
            return "could not start (\(error.localizedDescription))"
        }
        let clip = await SpeechClipSynthesizer().synthesize(text: "The weather in Munich is cold today.")
        guard !clip.isEmpty else {
            probe.stop()
            return "the device produced no audio"
        }
        for frame in clip { probe.append(frame) }
        probe.finishAudio()
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, finalText.isEmpty, errorText.isEmpty {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        probe.stop()
        let text = finalText.isEmpty ? partialText : finalText
        if !text.isEmpty { return "recognized \"\(text)\"" }
        return errorText.isEmpty ? "nothing recognized" : "error \(errorText)"
    }

    private var placeholderText: String {
        switch audioSource {
        case .microphone: return "عم يسمع من المايك… شغّل الفيديو بصوت عالي"
        case .screen: return "بانتظار صوت التطبيق… شغّل مشاركة الشاشة من مركز التحكم"
        case .broadcast: return "بانتظار الصوت… ابدأ البث من زر التطبيق (مش من مركز التحكم)"
        }
    }

    /// What the ring says, in one sentence, in the words a person can act on. The extension
    /// cannot log, so every branch here is a fact the extension wrote into the shared header.
    private var ringDiagnosis: String {
        guard let reader = ringReader ?? ringProbe else {
            return "ما في ملف ring: الإضافة ما فتحت مجلد المجموعة أو ما اشتغلت"
        }
        if reader.buffers == 0 {
            return "الإضافة شغالة وما استلمت ولا بافر من النظام"
        }
        if reader.appBuffers == 0 {
            return "الإضافة استلمت \(reader.buffers) بافر بس ولا واحد صوت تطبيق"
        }
        if reader.frames == 0 {
            return "الإضافة استلمت \(reader.appBuffers) بافر صوت وما كتبت ولا فريم (التحويل فشل، errno \(reader.lastErrno))"
        }
        let age = reader.secondsSinceLastWrite
        let since = age.isFinite ? "\(Int(age))s" : "أبداً"
        return "الإضافة كتبت \(reader.frames) فريم من \(reader.appBuffers) بافر، آخر كتابة قبل \(since)"
    }

    private var silentLine: String {
        switch audioSource {
        case .microphone: return "لا يصل صوت. ارفع الصوت وشغّل الفيديو"
        case .screen: return "لا يصل صوت. شغّل مشاركة الشاشة من مركز التحكم واختار التطبيق"
        case .broadcast: return "لا يصل صوت. \(ringDiagnosis)"
        }
    }

    private var silentLog: String {
        switch audioSource {
        case .microphone: return "No sound has reached the microphone. Turn the volume up and play the video."
        case .screen: return "No audio has arrived from screen capture. Start it from Control Center and pick the app."
        case .broadcast: return "No audio has arrived on the ring (\(ringStateLine)). Start the broadcast from the app's own start button, not Control Center."
        }
    }

    private var waitingLine: String {
        switch audioSource {
        case .microphone: return "بانتظار الصوت… شغّل الفيديو بصوت عالي"
        case .screen: return "لازم تشغّل مشاركة الشاشة من مركز التحكم أول"
        case .broadcast: return "بانتظار الصوت… \(ringDiagnosis)"
        }
    }

    private var stoppedLine: String {
        switch audioSource {
        case .microphone: return "توقف الصوت. شغّل الفيديو من جديد"
        case .screen: return "توقف صوت التطبيق. أوقف مشاركة الشاشة وشغّلها من جديد"
        case .broadcast: return "توقف صوت البث. أوقف البث وأعد تشغيله"
        }
    }

    /// The window's waiting line must describe the source in use, not always the broadcast.
    private func refreshPlaceholder() {
        guard pip.isActive, !pip.hasCaption else { return }
        pip.show(placeholderText)
    }

    private func updateAudioNotice() {
        guard pip.isActive else { return }
        let now = Date()
        if framesReceived == 0 {
            let waited = now.timeIntervalSince(startedAt)
            if waited > 15 {
                pip.show(silentLine)
                if !warnedAboutSilence {
                    warnedAboutSilence = true
                    log(silentLog)
                }
            } else if waited > 3 {
                pip.show(waitingLine)
            }
        } else if let last = lastFrameAt, now.timeIntervalSince(last) > 8 {
            pip.show(stoppedLine)
        } else if !pip.hasCaption {
            // Audio is arriving and there is no caption yet. Say it is listening, never "waiting
            // for the broadcast" while a broadcast is plainly delivering frames.
            pip.show(heardRealAudio ? "عم يسمع… بانتظار أول جملة" : placeholderText)
        }
    }

    private func handle(frame: AudioFrame, from source: AudioSource) {
        // The audio lab records the broadcast whether or not a session is running.
        if source != .microphone { lab.write(frame) }
        guard isRunning else { return }
        // The ring is the product's only source, so its frames always reach the recogniser. The
        // old guard dropped them whenever the source row said something else, which is how a full
        // ring produced zero handed-over frames.
        guard source == audioSource || source == .broadcast else { return }
        framesReceived += 1
        lastFrameAt = Date()
        if source == .broadcast {
            var peak: Float = 0
            for sample in frame.samples where abs(sample) > peak { peak = abs(sample) }
            ringPeakWindow = max(ringPeakWindow, peak)
        if peak > 0.0001, !heardRealAudio {
            heardRealAudio = true
            pip.show("عم يسمع. رح يطلع النص العربي")
            log("ring audio is real (peak \(String(format: "%.4f", peak))); the banner is live")
        }
        }
        if framesReceived == 1 {
            let head = frame.samples.prefix(5).map { String(format: "%.4f", $0) }.joined(separator: ",")
            log("First frame from \(source.title): \(frame.samples.count) samples at \(Int(frame.sampleRate))Hz, first5 [\(head)]")
            if !pip.isActive {
                armFloatingWindow(reason: "audio arrived")
            }
            if pip.isActive { pip.show("وصل الصوت. عم يسمع…") }
        }
        transcriber.append(frame)
    }

    private func handleTranscript(_ text: String, isFinal: Bool) {
        guard isRunning else { return }

        if sourceLanguage == "auto",
           let detected = autoDetector.observe(text: text, currentLanguage: activeLanguage) {
            log("Language auto-detect wants to switch \(activeLanguage) -> \(detected) based on: \(text.prefix(60))")
            apply(language: detected)
        }

        guard let toTranslate = assembler.ingest(transcript: text, isFinal: isFinal) else { return }

        let caption = Caption(source: toTranslate, arabic: "", isFinal: isFinal)
        captions.append(caption)
        if captions.count > 40 {
            captions.removeFirst(captions.count - 40)
        }

        let id = caption.id
        translator.requestTranslation(of: toTranslate) { [weak self] arabic in
            Task { @MainActor in self?.updateCaption(id: id, arabic: arabic) }
        } failure: { [weak self] message in
            Task { @MainActor in
                self?.log("translation failure: \(message)")
                // Never render a raw system error in the middle of the captions.
                self?.updateCaption(id: id, arabic: "الترجمة ما زبطت هالمرة")
            }
        }
    }

    private func updateCaption(id: UUID, arabic: String) {
        guard let index = captions.firstIndex(where: { $0.id == id }) else { return }
        captions[index].arabic = arabic
        pip.showCaption(arabic)
        pipActive = pip.isActive
    }

    /// The app's half of the shared log: the same line goes to the App Group file the extension
    /// writes, and to this app's Documents folder, which a laptop can read.
    private func appendLog(_ text: String) {
        guard let data = "\(Date().timeIntervalSince1970) app: \(text)\n".data(using: .utf8) else { return }
        var urls: [URL] = []
        if let container = AudioRing.containerURL() { urls.append(container.appendingPathComponent("lat-log.txt")) }
        if let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            urls.append(documents.appendingPathComponent("lat-log.txt"))
        }
        for url in urls {
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
    }

    /// The extension writes only into the group container, so copy that file into Documents
    /// whenever it has grown.
    /// The extension's lines belong on screen too. He should not have to hand us a file to show
    /// what the other process said.
    private var shownExtensionLines: [String] = []

    private func surfaceExtensionLog() {
        guard let container = AudioRing.containerURL() else { return }
        let url = container.appendingPathComponent("lat-log.txt")
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else { return }
        let extLines = text.split(separator: "\n").filter { $0.contains(" ext: ") }.suffix(40).map(String.init)
        let fresh = extLines.filter { !shownExtensionLines.contains($0) }
        guard !fresh.isEmpty else { return }
        shownExtensionLines = Array(extLines)
        for line in fresh.suffix(8) {
            guard let range = line.range(of: " ext: ") else { continue }
            statusLines.append("EXT " + String(line[range.upperBound...]))
        }
        if statusLines.count > 40 {
            statusLines.removeFirst(statusLines.count - 40)
        }
    }

    private func copySharedLogToDocuments() {
        guard let container = AudioRing.containerURL(),
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let source = container.appendingPathComponent("lat-log.txt")
        let target = documents.appendingPathComponent("lat-log-ext.txt")
        guard let data = try? Data(contentsOf: source) else { return }
        try? data.write(to: target)
    }

    private func log(_ message: String) {
        appendLog(message)
        statusLines.append(message)
        if statusLines.count > 30 {
            statusLines.removeFirst(statusLines.count - 30)
        }
    }
}
