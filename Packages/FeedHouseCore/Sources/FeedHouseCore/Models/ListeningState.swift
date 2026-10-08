import Foundation

/// Durable listening state for a single pass through an episode. Position is an exact
/// resume point; furthestPosition is evidence and need not fall when the user seeks back.
public struct ListeningState: Codable, Equatable, Sendable {
    public let passID: UUID
    public let passStartedAt: Date?
    public let position: TimeInterval
    public let furthestPosition: TimeInterval
    public let isPlayed: Bool
    public let completedAt: Date?
    public let updatedAt: Date?
    public let lastLocalSeekAt: Date?
    public let lastLocalExplicitAt: Date?

    public init(
        passID: UUID,
        passStartedAt: Date? = nil,
        position: TimeInterval = 0,
        furthestPosition: TimeInterval = 0,
        isPlayed: Bool = false,
        completedAt: Date? = nil,
        updatedAt: Date? = nil,
        lastLocalSeekAt: Date? = nil,
        lastLocalExplicitAt: Date? = nil
    ) {
        self.passID = passID
        self.passStartedAt = passStartedAt
        self.position = position
        self.furthestPosition = furthestPosition
        self.isPlayed = isPlayed
        self.completedAt = completedAt
        self.updatedAt = updatedAt
        self.lastLocalSeekAt = lastLocalSeekAt
        self.lastLocalExplicitAt = lastLocalExplicitAt
    }

    public var isListened: Bool { isPlayed || furthestPosition > 0 }
}
