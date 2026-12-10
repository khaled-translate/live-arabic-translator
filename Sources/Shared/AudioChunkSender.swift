import Foundation
import Network

/// Streams framed PCM to the containing app over loopback TCP.
final class AudioChunkSender {
    private let queue = DispatchQueue(label: "com.khaledtranslate.audio-sender")
    private let host: String
    private let port: UInt16
    private var connection: NWConnection?

    init(host: String = "127.0.0.1", port: UInt16 = SharedConfig.audioPort) {
        self.host = host
        self.port = port
    }

    func start() {
        guard connection == nil else { return }
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        connection.stateUpdateHandler = { state in
            if case .failed = state {
                connection.cancel()
            }
        }
        connection.start(queue: queue)
        self.connection = connection
    }

    func stop() {
        connection?.cancel()
        connection = nil
    }

    var isReady: Bool { connection?.state == .ready }

    func send(_ frame: AudioFrame) {
        guard let connection, connection.state == .ready else { return }
        connection.send(content: frame.encoded(), completion: .contentProcessed { _ in })
    }
}
