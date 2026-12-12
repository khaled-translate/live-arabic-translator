import Foundation

/// Where the cursor arithmetic lives, kept pure so it can be tested without a file.
public enum RingCursor {
    /// How many frames the reader can take, and how many it lost by falling behind.
    public static func available(write: UInt64, read: UInt64, capacity: Int) -> (count: Int, skipped: Int) {
        guard capacity > 0, write >= read else { return (0, 0) }
        let distance = write - read
        if distance > UInt64(capacity) {
            // The writer lapped the reader: everything older than one capacity is gone.
            return (capacity, Int(distance - UInt64(capacity)))
        }
        return (Int(distance), 0)
    }

    /// The ring wraps, so a read is one or two contiguous runs.
    public static func segments(start: UInt64, count: Int, capacity: Int) -> [(offset: Int, length: Int)] {
        guard capacity > 0, count > 0 else { return [] }
        let begin = Int(start % UInt64(capacity))
        let first = min(count, capacity - begin)
        if first == count { return [(begin, count)] }
        return [(begin, first), (0, count - first)]
    }
}

/// A fixed ring of 16 kHz mono Float32 audio in the shared App Group container.
///
/// The broadcast extension writes into it and the app reads from it. A socket cannot do this job:
/// iOS suspends the app while the user watches another app, a suspended app accepts no
/// connections, and that is exactly the failure the field logs showed (zero connections for a
/// whole broadcast).
public final class AudioRing {
    public static let magic: UInt64 = 0x4C41_5452_494E_4732   // "LATRING2"
    public static let version: UInt64 = 2
    public static let sampleRate: Double = 16_000
    public static let capacityFrames = Int(sampleRate) * 60
    public static let headerSize = 128
    public static let fileName = "audio-ring-v2.bin"

    // Header slots, little endian UInt64.
    enum Slot {
        static let magic = 0
        static let version = 8
        static let capacity = 16
        static let write = 24
        static let read = 32
        static let heartbeat = 40
        static let sampleRate = 48
        static let reserved = 56
        // Diagnostics the extension writes and the app reads. The extension cannot log, so these
        // counters are the only way to tell "no buffers arrived" from "buffers arrived and the
        // write failed" from "the extension never opened the container at all".
        static let buffers = 64
        static let appBuffers = 72
        static let frames = 80
        static let lastErrno = 88
        static let startedAt = 96
        static let containerMissing = 104
        static let firstBufferAt = 112
        static let reserved2 = 120
    }

    static var fileSize: Int { headerSize + capacityFrames * MemoryLayout<Float>.size }

    /// The container path, or nil when the App Group entitlement is not in this build.
    public static func containerURL() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: SharedConfig.appGroupID)
    }

    static func openRing(create: Bool) -> (pointer: UnsafeMutableRawPointer, fd: Int32)? {
        guard let container = containerURL() else { return nil }
        let url = container.appendingPathComponent(fileName)
        let exists = FileManager.default.fileExists(atPath: url.path)
        if !exists, !create { return nil }
        let fd = open(url.path, O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else { return nil }
        if ftruncate(fd, off_t(fileSize)) != 0 {
            Darwin.close(fd)
            return nil
        }
        guard let pointer = mmap(nil, fileSize, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0) else {
            Darwin.close(fd)
            return nil
        }
        return (pointer, fd)
    }
}

/// The extension's side: append samples, advance the write cursor, stamp a heartbeat.
public final class AudioRingWriter {
    private let pointer: UnsafeMutableRawPointer
    private let fd: Int32
    private let samples: UnsafeMutablePointer<Float>

    public init?() {
        guard let opened = AudioRing.openRing(create: true) else { return nil }
        pointer = opened.pointer
        fd = opened.fd
        samples = pointer.advanced(by: AudioRing.headerSize).assumingMemoryBound(to: Float.self)
        // A fresh broadcast starts from zero so a previous session's audio is never read as this one's.
        memset(samples, 0, AudioRing.capacityFrames * MemoryLayout<Float>.size)
        pointer.storeBytes(of: AudioRing.magic.littleEndian, toByteOffset: AudioRing.Slot.magic, as: UInt64.self)
        pointer.storeBytes(of: AudioRing.version.littleEndian, toByteOffset: AudioRing.Slot.version, as: UInt64.self)
        pointer.storeBytes(of: UInt64(AudioRing.capacityFrames).littleEndian, toByteOffset: AudioRing.Slot.capacity, as: UInt64.self)
        pointer.storeBytes(of: UInt64(AudioRing.sampleRate).littleEndian, toByteOffset: AudioRing.Slot.sampleRate, as: UInt64.self)
        pointer.storeBytes(of: UInt64(0).littleEndian, toByteOffset: AudioRing.Slot.write, as: UInt64.self)
        pointer.storeBytes(of: UInt64(0).littleEndian, toByteOffset: AudioRing.Slot.read, as: UInt64.self)
        for slot in [AudioRing.Slot.buffers, AudioRing.Slot.appBuffers, AudioRing.Slot.frames,
                     AudioRing.Slot.lastErrno, AudioRing.Slot.containerMissing, AudioRing.Slot.firstBufferAt] {
            pointer.storeBytes(of: UInt64(0).littleEndian, toByteOffset: slot, as: UInt64.self)
        }
        pointer.storeBytes(of: UInt64(Date().timeIntervalSince1970).littleEndian, toByteOffset: AudioRing.Slot.startedAt, as: UInt64.self)
        stamp()
    }

    public func write(_ buffer: UnsafeBufferPointer<Float>) {
        guard let base = buffer.baseAddress, buffer.count > 0 else { return }
        let write = currentWrite
        var sourceOffset = 0
        for segment in RingCursor.segments(start: write, count: buffer.count, capacity: AudioRing.capacityFrames) {
            (samples + segment.offset).update(from: base.advanced(by: sourceOffset), count: segment.length)
            sourceOffset += segment.length
        }
        setWrite(write + UInt64(buffer.count))
        stamp()
    }

    private var currentWrite: UInt64 {
        UInt64(littleEndian: pointer.load(fromByteOffset: AudioRing.Slot.write, as: UInt64.self))
    }

    private func setWrite(_ value: UInt64) {
        pointer.storeBytes(of: value.littleEndian, toByteOffset: AudioRing.Slot.write, as: UInt64.self)
    }

    private func stamp() {
        let now = UInt64(Date().timeIntervalSince1970)
        pointer.storeBytes(of: now.littleEndian, toByteOffset: AudioRing.Slot.heartbeat, as: UInt64.self)
    }

    /// Every buffer ReplayKit hands over, before any format check, so a conversion failure cannot
    /// look like silence.
    public func noteBuffer(isAppAudio: Bool) {
        let buffers = UInt64(littleEndian: pointer.load(fromByteOffset: AudioRing.Slot.buffers, as: UInt64.self)) + 1
        pointer.storeBytes(of: buffers.littleEndian, toByteOffset: AudioRing.Slot.buffers, as: UInt64.self)
        if isAppAudio {
            let app = UInt64(littleEndian: pointer.load(fromByteOffset: AudioRing.Slot.appBuffers, as: UInt64.self)) + 1
            pointer.storeBytes(of: app.littleEndian, toByteOffset: AudioRing.Slot.appBuffers, as: UInt64.self)
        }
        let first = UInt64(littleEndian: pointer.load(fromByteOffset: AudioRing.Slot.firstBufferAt, as: UInt64.self))
        if first == 0 {
            pointer.storeBytes(of: UInt64(Date().timeIntervalSince1970).littleEndian, toByteOffset: AudioRing.Slot.firstBufferAt, as: UInt64.self)
        }
        stamp()
    }

    public var framesWritten: UInt64 {
        UInt64(littleEndian: pointer.load(fromByteOffset: AudioRing.Slot.frames, as: UInt64.self))
    }

    public func noteFrames(_ count: Int) {
        let frames = UInt64(littleEndian: pointer.load(fromByteOffset: AudioRing.Slot.frames, as: UInt64.self)) + UInt64(count)
        pointer.storeBytes(of: frames.littleEndian, toByteOffset: AudioRing.Slot.frames, as: UInt64.self)
    }

    public func noteError(_ code: Int32) {
        pointer.storeBytes(of: UInt64(bitPattern: Int64(code)).littleEndian, toByteOffset: AudioRing.Slot.lastErrno, as: UInt64.self)
    }

    deinit {
        munmap(pointer, AudioRing.fileSize)
        Darwin.close(fd)
    }
}

/// The app's side: take whatever is new, in whole buffers, and report how fresh the writer is.
public final class AudioRingReader {
    private let pointer: UnsafeMutableRawPointer
    private let fd: Int32
    private let samples: UnsafeMutablePointer<Float>
    private var read: UInt64 = 0
    private var started = false

    public init?() {
        guard let opened = AudioRing.openRing(create: false) else { return nil }
        pointer = opened.pointer
        fd = opened.fd
        samples = pointer.advanced(by: AudioRing.headerSize).assumingMemoryBound(to: Float.self)
        guard magic == AudioRing.magic else {
            munmap(pointer, AudioRing.fileSize)
            Darwin.close(fd)
            return nil
        }
    }

    public var magic: UInt64 {
        UInt64(littleEndian: pointer.load(fromByteOffset: AudioRing.Slot.magic, as: UInt64.self))
    }

    public var write: UInt64 {
        UInt64(littleEndian: pointer.load(fromByteOffset: AudioRing.Slot.write, as: UInt64.self))
    }

    public var secondsSinceLastWrite: TimeInterval {
        let stamp = UInt64(littleEndian: pointer.load(fromByteOffset: AudioRing.Slot.heartbeat, as: UInt64.self))
        guard stamp > 0 else { return .infinity }
        return Date().timeIntervalSince1970 - Double(stamp)
    }

    public var buffers: UInt64 { UInt64(littleEndian: pointer.load(fromByteOffset: AudioRing.Slot.buffers, as: UInt64.self)) }
    public var appBuffers: UInt64 { UInt64(littleEndian: pointer.load(fromByteOffset: AudioRing.Slot.appBuffers, as: UInt64.self)) }
    public var frames: UInt64 { UInt64(littleEndian: pointer.load(fromByteOffset: AudioRing.Slot.frames, as: UInt64.self)) }
    public var lastErrno: Int32 { Int32(bitPattern: UInt32(truncatingIfNeeded: UInt64(littleEndian: pointer.load(fromByteOffset: AudioRing.Slot.lastErrno, as: UInt64.self)))) }
    public var startedAt: UInt64 { UInt64(littleEndian: pointer.load(fromByteOffset: AudioRing.Slot.startedAt, as: UInt64.self)) }

    /// Where this reader is in the ring, for the state line.
    public var readPosition: UInt64 { read }

    /// Join at live audio. A reader that starts at the oldest audio still in the ring hands the
    /// recogniser up to a minute of the past at once, which is not what a caption should show.
    public func skipToLatest() {
        started = true
        read = write
    }

    /// New frames since the last read.
    public func readNew() -> [Float] {
        if !started {
            started = true
            read = write
        }
        let w = write
        // The extension resets the ring every time a broadcast starts, so its write offset can go
        // backwards under a reader that is still holding a cursor from the previous broadcast.
        // Without this the reader sits ahead of the writer forever and returns nothing - the exact
        // frozen "reading from ..." the field log showed.
        if read > w {
            read = w
            lastResync = "writer restarted, reader moved to \(w)"
        } else if w - read > UInt64(AudioRing.capacityFrames) {
            read = w - UInt64(AudioRing.capacityFrames)
            lastResync = "reader was more than a ring behind, moved to \(read)"
        }
        let available = RingCursor.available(write: w, read: read, capacity: AudioRing.capacityFrames)
        guard available.count > 0 else { return [] }
        var output = [Float](repeating: 0, count: available.count)
        var written = 0
        for segment in RingCursor.segments(start: read, count: available.count, capacity: AudioRing.capacityFrames) {
            output.withUnsafeMutableBufferPointer { destination in
                guard let base = destination.baseAddress else { return }
                (base + written).update(from: samples + segment.offset, count: segment.length)
            }
            written += segment.length
        }
        read += UInt64(available.count)
        pointer.storeBytes(of: read.littleEndian, toByteOffset: AudioRing.Slot.read, as: UInt64.self)
        return output
    }

    /// The read offset the header holds, as opposed to this reader's own cursor.
    public var headerRead: UInt64 {
        UInt64(littleEndian: pointer.load(fromByteOffset: AudioRing.Slot.read, as: UInt64.self))
    }

    /// Set once if the reader had to move itself to stay in step with the writer.
    public private(set) var lastResync: String?

    public func clearResyncNote() { lastResync = nil }

    deinit {
        munmap(pointer, AudioRing.fileSize)
        Darwin.close(fd)
    }
}
