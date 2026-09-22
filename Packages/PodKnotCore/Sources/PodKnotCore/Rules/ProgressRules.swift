import Foundation

public enum ProgressRules {
    public static let completionThreshold = 0.95

    public static func hasKnownDuration(_ duration: TimeInterval?) -> Bool {
        guard let duration else { return false }
        return duration.isFinite && duration > 0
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

    public static func restoredPosition(_ position: TimeInterval, duration: TimeInterval?) -> TimeInterval {
        let position = clampedPosition(position, duration: duration)
        return isComplete(position: position, duration: duration) ? 0 : position
    }

    public static func isComplete(position: TimeInterval, duration: TimeInterval?) -> Bool {
        guard let duration, hasKnownDuration(duration), position.isFinite else { return false }
        return max(0, position) >= duration * completionThreshold
    }
}
