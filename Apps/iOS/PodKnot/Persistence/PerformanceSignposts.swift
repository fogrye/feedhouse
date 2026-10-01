import Foundation
import os

/// Intervals for Instruments' Points of Interest track: every library operation (named after the store
/// method) and the time from asking to play until audio plays. They cost nothing unless a trace is recording.
enum PerformanceSignposts {
    static let signposter = OSSignposter(
        subsystem: Bundle.main.bundleIdentifier ?? "PodKnot", category: .pointsOfInterest
    )
}
