import Foundation

/// When to restart the speech recogniser.
///
/// The field logs show one shape over and over: buffers keep being handed to the recogniser while
/// its partial results stop, and because the partial count is not zero the old fallback never
/// fired. The rule is therefore about time since the last result, not about the count, and it must
/// work for the microphone and for broadcast audio alike.
struct RecognizerStallPolicy {
    /// Seconds without any result before the recogniser is considered stalled.
    var threshold: TimeInterval = 6
    /// How many restarts before the app stops trying and says so in the log.
    var maxRestarts = 6

    func shouldRestart(buffersHandedOver: Int, secondsSinceLastResult: TimeInterval, attempts: Int) -> Bool {
        guard buffersHandedOver > 0 else { return false }
        guard attempts < maxRestarts else { return false }
        return secondsSinceLastResult > threshold
    }
}
