import Foundation
import Network

/// Receives framed PCM from the broadcast extension over loopback TCP.
///
/// The port is opened once and kept open. Asking again (the app becomes active, the first audio
/// frame arrives) only opens it when it is not already open: closing and immediately reopening a
/// listening socket loses the port to "Address already in use" and leaves the capture dead.
final class AudioChunkServer {
    var onFrame: ((AudioFrame) -> Void)?
    var onStatus: ((String) -> Void)?

    private let queue = DispatchQueue(label: "com.khaledtranslate.audio-server")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var decoders: [ObjectIdentifier: AudioFrameDecoder] = [:]
    private var wantsListening = false
    private var port: UInt16 = SharedConfig.audioPort
    private var retryTask: DispatchWorkItem?
    private var retries = 0
    private let statsLock = NSLock()
    private var bytes = 0
    private var frameCount = 0
    private var peak: Float = 0
    private var maxPeak: Float = 0

    /// Live connections, so a source switch can say whether a broadcast is actually there.
    var connectionCount: Int {
        queue.sync { connections.count }
    }

    /// Bytes and frames received since the last call, so a silent socket shows as zero.
    func takeStats() -> (bytes: Int, frames: Int, connections: Int, peak: Float, maxPeak: Float) {
        statsLock.lock(); defer { statsLock.unlock() }
        let result = (bytes, frameCount, connections.count, peak, maxPeak)
        bytes = 0; frameCount = 0; peak = 0
        return result
    }

    func start(port: UInt16 = SharedConfig.audioPort) {
        queue.async {
            self.wantsListening = true
            self.port = port
            self.ensureListeningLocked()
        }
    }

    /// Opens the port only if it is not already open. Safe to call as often as the app likes.
    func ensureListening() {
        queue.async { self.ensureListeningLocked() }
    }

    func stop() {
        queue.async {
            self.wantsListening = false
            self.retryTask?.cancel()
            self.retryTask = nil
            self.listener?.cancel()
            self.listener = nil
            for connection in self.connections.values { connection.cancel() }
            self.connections.removeAll()
            self.decoders.removeAll()
        }
    }

    private func ensureListeningLocked() {
        guard wantsListening else { return }
        if let listener {
            switch listener.state {
            case .ready, .setup, .waiting:
                return
            case .cancelled, .failed:
                self.listener = nil
            @unknown default:
                self.listener = nil
            }
        }
        retryTask?.cancel()
        retryTask = nil
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            onStatus?("Invalid audio port \(port)")
            return
        }
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            let listener = try NWListener(using: parameters, on: nwPort)
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.retries = 0
                    self.onStatus?("Listening for capture on port \(self.port)")
                case .failed(let error):
                    self.onStatus?("Audio listener failed: \(error.localizedDescription)")
                    listener.cancel()
                    if self.listener === listener { self.listener = nil }
                    self.scheduleRebind()
                case .cancelled:
                    if self.listener === listener { self.listener = nil }
                default:
                    break
                }
            }
            self.listener = listener
            listener.start(queue: queue)
        } catch {
            onStatus?("Could not start the audio server: \(error.localizedDescription)")
            scheduleRebind()
        }
    }

    private func scheduleRebind() {
        guard wantsListening, retryTask == nil else { return }
        retries += 1
        let delay = min(pow(2.0, Double(retries)), 10.0)
        onStatus?("Retrying the capture port in \(Int(delay))s")
        let task = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.retryTask = nil
            self.ensureListeningLocked()
        }
        retryTask = task
        queue.asyncAfter(deadline: .now() + delay, execute: task)
    }

    private func accept(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        connections[key] = connection
        decoders[key] = AudioFrameDecoder()
        onStatus?("Capture extension connected")
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.drop(key)
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive(on: connection, key: key)
    }

    private func drop(_ key: ObjectIdentifier) {
        connections[key]?.cancel()
        connections[key] = nil
        decoders[key] = nil
    }

    private func receive(on connection: NWConnection, key: ObjectIdentifier) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                var decoder = self.decoders[key] ?? AudioFrameDecoder()
                let frames = decoder.append(data)
                let notes = decoder.takeDiagnostics()
                self.decoders[key] = decoder
                var windowPeak: Float = 0
                for frame in frames {
                    for sample in frame.samples {
                        let value = abs(sample)
                        if value > windowPeak { windowPeak = value }
                    }
                }
                self.statsLock.lock()
                self.bytes += data.count
                self.frameCount += frames.count
                if windowPeak > self.peak { self.peak = windowPeak }
                if windowPeak > self.maxPeak { self.maxPeak = windowPeak }
                self.statsLock.unlock()
                for note in notes { self.onStatus?("Extension: \(note)") }
                for frame in frames { self.onFrame?(frame) }
            }
            if isComplete || error != nil {
                self.drop(key)
                return
            }
            self.receive(on: connection, key: key)
        }
    }
}
