import Foundation

/// One block of mono Float32 PCM, tagged with its sample rate.
public struct AudioFrame: Equatable {
    public static let headerSize = 16

    public let sampleRate: Double
    public let samples: [Float]

    public init(sampleRate: Double, samples: [Float]) {
        self.sampleRate = sampleRate
        self.samples = samples
    }

    public func encoded() -> Data {
        var data = Data(capacity: AudioFrame.headerSize + samples.count * MemoryLayout<Float>.size)
        appendUInt32(SharedConfig.frameMagic, to: &data)
        appendUInt32(UInt32(truncatingIfNeeded: samples.count), to: &data)
        appendUInt64(sampleRate.bitPattern, to: &data)
        samples.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress, !buffer.isEmpty {
                data.append(UnsafeBufferPointer(start: base, count: buffer.count).withMemoryRebound(to: UInt8.self) { Data(buffer: $0) })
            }
        }
        return data
    }
}

/// Reassembles frames from a byte stream that may arrive in arbitrary pieces.
public struct AudioFrameDecoder {
    private var buffer = Data()
    private var pendingDiagnostics: [String] = []

    public init() {}

    /// Text notes sent by the extension since the last call.
    public mutating func takeDiagnostics() -> [String] {
        let notes = pendingDiagnostics
        pendingDiagnostics = []
        return notes
    }

    public static func encodeDiagnostic(_ text: String) -> Data {
        let bytes = Array(text.utf8.prefix(1000))
        var data = Data()
        appendUInt32(SharedConfig.diagnosticMagic, to: &data)
        appendUInt32(UInt32(bytes.count), to: &data)
        appendUInt64(0, to: &data)
        data.append(contentsOf: bytes)
        return data
    }

    public mutating func append(_ data: Data) -> [AudioFrame] {
        buffer.append(data)
        var frames: [AudioFrame] = []

        while buffer.count >= AudioFrame.headerSize {
            let magic = readUInt32(buffer, at: 0)
            if magic == SharedConfig.diagnosticMagic {
                let length = Int(readUInt32(buffer, at: 4))
                guard length <= 1000 else { buffer.removeAll(); break }
                let total = AudioFrame.headerSize + length
                guard buffer.count >= total else { break }
                let start = buffer.startIndex + AudioFrame.headerSize
                pendingDiagnostics.append(String(decoding: buffer.subdata(in: start..<(start + length)), as: UTF8.self))
                buffer.removeFirst(total)
                continue
            }
            guard magic == SharedConfig.frameMagic else {
                buffer.removeAll()
                break
            }
            let sampleCount = Int(readUInt32(buffer, at: 4))
            let sampleRate = Double(bitPattern: readUInt64(buffer, at: 8))
            guard sampleCount > 0, sampleCount <= 4_000_000 else {
                buffer.removeAll()
                break
            }
            let totalSize = AudioFrame.headerSize + sampleCount * MemoryLayout<Float>.size
            guard buffer.count >= totalSize else { break }

            let start = buffer.startIndex + AudioFrame.headerSize
            let payload = buffer.subdata(in: start..<(start + sampleCount * MemoryLayout<Float>.size))
            var samples = [Float](repeating: 0, count: sampleCount)
            _ = samples.withUnsafeMutableBytes { payload.copyBytes(to: $0) }
            frames.append(AudioFrame(sampleRate: sampleRate, samples: samples))
            buffer.removeFirst(totalSize)
        }

        return frames
    }
}

func appendUInt32(_ value: UInt32, to data: inout Data) {
    var little = value.littleEndian
    withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
}

func appendUInt64(_ value: UInt64, to data: inout Data) {
    var little = value.littleEndian
    withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
}

private func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
    var value: UInt32 = 0
    for index in 0..<4 {
        value |= UInt32(data[data.startIndex + offset + index]) << (8 * UInt32(index))
    }
    return value
}

private func readUInt64(_ data: Data, at offset: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<8 {
        value |= UInt64(data[data.startIndex + offset + index]) << (8 * UInt64(index))
    }
    return value
}
