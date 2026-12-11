import Foundation

/// A plain text log both the app and the broadcast extension append to.
///
/// The screen cannot show what a separate process is doing, and the extension has no console to
/// read, so both sides write here. The App Group copy is the one the extension can reach; the app
/// mirrors it into its own Documents folder, which iMazing can read off a Windows laptop because
/// the app declares UIFileSharingEnabled.
public enum FileLog {
    public static let groupFileName = "lat-log.txt"
    public static let documentsFileName = "lat-log.txt"
    private static let limit = 400_000

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    public static func groupURL() -> URL? {
        guard let container = AudioRing.containerURL() else { return nil }
        return container.appendingPathComponent(groupFileName)
    }

    public static func documentsURL() -> URL? {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        return documents.appendingPathComponent(documentsFileName)
    }

    /// One line, one write, appended. A single small write to an O_APPEND descriptor is the one
    /// form two processes can share without a lock and without interleaving inside a line.
    public static func write(_ line: String) {
        let text = "\(stamp.string(from: Date())) \(line)\n"
        guard let data = text.data(using: .utf8) else { return }
        for url in [groupURL(), documentsURL()].compactMap({ $0 }) {
            append(data, to: url)
        }
    }

    private static func append(_ data: Data, to url: URL) {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard fd >= 0 else { return }
        data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            _ = Darwin.write(fd, base, data.count)
        }
        Darwin.close(fd)
    }

    /// The app calls this so the extension's lines reach the Documents copy a laptop can read.
    public static func mirrorGroupLogToDocuments() {
        guard let group = groupURL(), let documents = documentsURL() else { return }
        guard let groupAttributes = try? FileManager.default.attributesOfItem(atPath: group.path),
              let size = groupAttributes[.size] as? Int, size > 0 else { return }
        if let documentAttributes = try? FileManager.default.attributesOfItem(atPath: documents.path),
           let current = documentAttributes[.size] as? Int,
           current == size {
            return
        }
        guard let data = try? Data(contentsOf: group) else { return }
        try? data.write(to: documents, options: .atomic)
    }

    /// Keep the file from growing without bound across a long session.
    public static func trimIfNeeded() {
        guard let group = groupURL() else { return }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: group.path),
              let size = attributes[.size] as? Int, size > limit else { return }
        let text = "log trimmed at \(stamp.string(from: Date()))\n"
        if let data = text.data(using: .utf8) {
            try? data.write(to: group, options: .atomic)
        }
    }
}
