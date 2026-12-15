import Foundation
import FeedHouseCore

/// Finds the Megaphone session behind an enclosure; nil plays or downloads the enclosure itself, with no map.
typealias MegaphoneResolution = @Sendable (URL) async -> MegaphoneSession?

enum MegaphoneSessions {
    static let live: MegaphoneResolution = { enclosure in
        await MegaphoneResolver().resolve(enclosure)
    }
}
