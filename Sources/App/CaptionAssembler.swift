import Foundation

public struct Caption: Identifiable, Equatable {
    public let id: UUID
    public var source: String
    public var arabic: String
    public let isFinal: Bool

    public init(id: UUID = UUID(), source: String, arabic: String, isFinal: Bool) {
        self.id = id
        self.source = source
        self.arabic = arabic
        self.isFinal = isFinal
    }
}

/// Decides which slice of a live transcript is worth translating.
///
/// Speech recognition reports the same growing sentence many times per second. Translating
/// every partial result would flood the translator and flicker the caption, so this keeps the
/// last emitted line and only releases text that grew enough, or a final result.
public final class CaptionAssembler {
    public var minimumCharacters = 12
    public var minimumGrowth = 4

    private var lastEmitted = ""
    private var lastTranslated = ""

    public init() {}

    public func ingest(transcript: String, isFinal: Bool) -> String? {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if isFinal {
            defer {
                lastEmitted = trimmed
                lastTranslated = trimmed
            }
            return trimmed == lastTranslated ? nil : trimmed
        }

        if trimmed == lastEmitted { return nil }
        if trimmed == lastTranslated { return nil }

        let grew = trimmed.count - lastEmitted.count
        let isExtension = trimmed.hasPrefix(lastEmitted)
        guard trimmed.count >= minimumCharacters else { return nil }
        guard lastEmitted.isEmpty || (isExtension && grew >= minimumGrowth) else { return nil }

        lastEmitted = trimmed
        return trimmed
    }

    public func reset() {
        lastEmitted = ""
        lastTranslated = ""
    }
}
