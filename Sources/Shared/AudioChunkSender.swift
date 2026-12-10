import Foundation
import Network

/// Streams framed PCM to the containing app over loopback TCP.
final class AudioChunkSender {
    private let queue = DispatchQueue(label: "com.khaledtranslate.audio-sender")
    private let host: String
    private let port: UInt16
    private var connection: NWConnection?
    private var wantsConnection = false
    private var retryDelay: TimeInterval = 0.25

    init(host: String = "127.0.0.1", port: UInt16 = SharedConfig.audioPort) {
        self.host = host
        self.port = port
    }

    /// Keeps trying for as long as the broadcast runs. The app can be suspended, or reopening its
    /// port, when the broadcast starts, so a refused connection has to be dropped and retried
    /// rather than left sitting in a waiting state.
    func start() {
        queue.async {
            self.wantsConnection = true
            self.connectIfNeeded()
        }
    }

    private func connectIfNeeded() {
        guard wantsConnection, connection == nil else { return }
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.retryDelay = 0.25
            case .waiting, .failed:
                self.discard(connection)
            case .cancelled:
                if self.connection === connection { self.connection = nil }
            default:
                break
            }
        }
        self.connection = connection
        connection.start(queue: queue)
    }

    private func discard(_ connection: NWConnection) {
        connection.cancel()
        if self.connection === connection { self.connection = nil }
        scheduleRetry()
    }

    private func scheduleRetry() {
        guard wantsConnection else { return }
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 2.0)
        queue.asyncAfter(deadline: .now() + delay) { self.connectIfNeeded() }
    }

    func stop() {
        queue.async {
            self.wantsConnection = false
            self.connection?.cancel()
            self.connection = nil
        }
    }

    var isReady: Bool { connection?.state == .ready }

    /// A short text note for the app's activity log. Dropped silently if not connected.
    func sendDiagnostic(_ text: String) {
        guard let connection, connection.state == .ready else { return }
        connection.send(content: AudioFrameDecoder.encodeDiagnostic(text), completion: .contentProcessed { _ in })
    }

    func send(_ frame: AudioFrame) {
        guard let connection, connection.state == .ready else { return }
        connection.send(content: frame.encoded(), completion: .contentProcessed { _ in })
    }
}
