import Foundation

public struct Chapter: Codable, Hashable, Sendable {
    public let title: String
    public let startTime: TimeInterval

    public init(title: String, startTime: TimeInterval) {
        self.title = title
        self.startTime = startTime
    }
}
