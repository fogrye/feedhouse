import Foundation
import OSLog

/// The iPhone app's bundle ID, which the watch app's extends. QA device builds use another one
/// (`FEEDHOUSE_BUNDLE_ID`), so background task and session identifiers derive from it rather than a literal.
enum AppIdentifier {
    static let base = (Bundle.main.bundleIdentifier ?? "xyz.kuvshynov.FeedHouse")
        .replacingOccurrences(of: ".watchkitapp", with: "")
}

/// State transitions for reading a device run from the Mac (Console, or Instruments' Logging template).
/// Unified log only: they'd crowd maintenance events out of the in-app Diagnostics list.
extension Logger {
    static let playback = Logger(subsystem: AppIdentifier.base, category: "playback")
    static let downloads = Logger(subsystem: AppIdentifier.base, category: "downloads")
    static let companion = Logger(subsystem: AppIdentifier.base, category: "companion")
}
