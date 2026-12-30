import Foundation

public enum ProgressRules {
    public static let completionThreshold = 0.95
    /// Longer than any episode. A feed or server can claim anything, and minutes are shown as integers, which a
    /// large enough number doesn't fit in.
    public static let longestDuration: TimeInterval = 30 * 24 * 3_600

    public static func hasKnownDuration(_ duration: TimeInterval?) -> Bool {
        guard let duration else { return false }
        return duration.isFinite && duration > 0 && duration <= longestDuration
    }

    public static func normalizedPosition(_ position: TimeInterval) -> TimeInterval {
        position.isFinite ? max(0, position) : 0
    }

    public static func clampedPosition(_ position: TimeInterval, duration: TimeInterval?) -> TimeInterval {
        let position = normalizedPosition(position)
        guard let duration, hasKnownDuration(duration) else { return position }
        return min(position, duration)
    }

    public static func canSeek(duration: TimeInterval?) -> Bool {
        hasKnownDuration(duration)
    }

    public static func isComplete(position: TimeInterval, duration: TimeInterval?) -> Bool {
        guard let duration, hasKnownDuration(duration), position.isFinite else { return false }
        return max(0, position) >= duration * completionThreshold
    }
}
