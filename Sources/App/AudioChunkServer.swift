import Foundation
import Network

/// Receives framed PCM from the broadcast extension over loopback TCP.
final class AudioChunkServer {
    var onFrame: ((AudioFrame) -> Void)?
    var onStatus: ((String) -> Void)?

    private let queue = DispatchQueue(label: "com.khaledtranslate.audio-server")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var decoders: [ObjectIdentifier: AudioFrameDecoder] = [:]
    private var wantsListening = false

    func start(port: UInt16 = SharedConfig.audioPort) {
        wantsListening = true
        stopListener()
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
                switch state {
                case .ready:
                    self?.onStatus?("Listening for capture on port \(port)")
                case .failed(let error):
                    self?.onStatus?("Audio listener failed: \(error.localizedDescription)")
                    // The port can be torn down while the app is suspended; reopen it so the
                    // broadcast extension can reconnect.
                    if self?.wantsListening == true {
                        self?.queue.asyncAfter(deadline: .now() + 2) { self?.start(port: port) }
                    }
                default:
                    break
                }
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            onStatus?("Could not start the audio server: \(error.localizedDescription)")
        }
    }

    func stop() {
        wantsListening = false
        stopListener()
    }

    private func stopListener() {
        listener?.cancel()
        listener = nil
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        decoders.removeAll()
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
                self.decoders[key] = decoder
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
