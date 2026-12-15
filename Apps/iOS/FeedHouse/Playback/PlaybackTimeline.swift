import Foundation
import FeedHouseCore

/// Translates between the timeline the app sees and the timeline of the file being played.
///
/// For a Megaphone session the app sees the ad-free timeline; the file also holds inserted ads. Without a map both
/// timelines are the same. This is the only place the two are converted: the engine reports and accepts ad-free
/// seconds, and uses the file's seconds only to talk to the player.
struct PlaybackTimeline: Equatable, Sendable {
    let map: MegaphoneAdMap?
    /// What playback does with the inserted ads; it decides whether the file starts after an opening ad.
    let insertedAds: SectionAction
    /// Inserted audio as file seconds, sorted and non-empty.
    let insertedRanges: [Range<TimeInterval>]

    init(map: MegaphoneAdMap?, insertedAds: SectionAction = .skip) {
        self.map = map
        self.insertedAds = insertedAds
        insertedRanges = map?.insertedRanges ?? []
    }

    var isMapped: Bool { map != nil }

    /// File seconds → ad-free seconds; a time inside an inserted ad is the ad-free time at which the ad was inserted.
    func adFree(session: TimeInterval) -> TimeInterval {
        map?.adFreeTime(session: session) ?? session
    }

    /// Ad-free seconds → file seconds. Ads that are skipped are never landed inside: a time at an ad's start is
    /// moved to its end. When ads aren't skipped, the start of the episode is the start of the file, so an opening
    /// ad plays or speeds up like any other.
    func session(adFree: TimeInterval) -> TimeInterval {
        guard let map else { return adFree }
        guard insertedAds == .skip else {
            return adFree <= 0 && insertedRanges.first?.lowerBound == 0 ? 0 : map.sessionTime(adFree: adFree)
        }
        let time = map.sessionTime(adFree: adFree)
        return adEnd(at: time) ?? time
    }

    /// The end of the inserted ad that file second `time` is in, or has just reached within `tolerance` seconds
    /// before it starts; nil in episode audio.
    func adEnd(at time: TimeInterval, tolerance: TimeInterval = 0) -> TimeInterval? {
        insertedRanges.first { $0.lowerBound - tolerance <= time && time < $0.upperBound }?.upperBound
    }

    /// The sections of `plan` in file seconds: the inserted ads with their action, and the promotions (ad-free
    /// seconds in the plan) converted.
    func entries(for plan: PlaybackSectionPlan) -> [SectionCursor.Entry] {
        var entries: [SectionCursor.Entry] = []
        if plan.insertedAds != .play {
            entries = insertedRanges.map { SectionCursor.Entry(range: $0, action: plan.insertedAds) }
        }
        for section in plan.sections where section.action != .play {
            let lower = map?.sessionTime(adFree: section.range.lowerBound) ?? section.range.lowerBound
            let upper = map?.sessionTime(adFree: section.range.upperBound) ?? section.range.upperBound
            guard lower < upper else { continue }
            entries.append(SectionCursor.Entry(range: lower..<upper, action: section.action))
        }
        return entries
    }
}
