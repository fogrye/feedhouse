import Foundation

/// What to do when playback reaches a section that isn't the episode's content.
public enum SectionAction: String, Codable, Sendable, CaseIterable {
    case play, speedUp, skip
}

public struct SectionPlaybackSettings: Equatable, Sendable {
    public var insertedAds: SectionAction = .skip
    public var promotions: SectionAction = .speedUp
    public var speedUpRate: Double = 2.0

    public static let insertedAdsKey = "playback.sections.insertedAds"
    public static let promotionsKey = "playback.sections.promotions"
    public static let speedUpRateKey = "playback.sections.speedUpRate"

    public init(insertedAds: SectionAction = .skip, promotions: SectionAction = .speedUp, speedUpRate: Double = 2.0) {
        self.insertedAds = insertedAds
        self.promotions = promotions
        self.speedUpRate = speedUpRate
    }

    /// Reads the keys, falling back to the defaults for anything missing or unreadable.
    public init(defaults: UserDefaults) {
        let fallback = SectionPlaybackSettings(insertedAds: .skip, promotions: .speedUp, speedUpRate: 2.0)
        insertedAds = defaults.string(forKey: Self.insertedAdsKey).flatMap(SectionAction.init(rawValue:))
            ?? fallback.insertedAds
        promotions = defaults.string(forKey: Self.promotionsKey).flatMap(SectionAction.init(rawValue:))
            ?? fallback.promotions
        let rate = defaults.object(forKey: Self.speedUpRateKey) as? Double
        speedUpRate = rate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? fallback.speedUpRate
    }
}

/// One podcast's own choices for the two actions; nil means the global setting applies. The speed-up rate stays global.
public struct PodcastSectionOverride: Codable, Equatable, Sendable {
    public var insertedAds: SectionAction?
    public var promotions: SectionAction?

    public init(insertedAds: SectionAction? = nil, promotions: SectionAction? = nil) {
        self.insertedAds = insertedAds
        self.promotions = promotions
    }

    public var isEmpty: Bool { insertedAds == nil && promotions == nil }

    /// Defaults key: JSON `[podcastGUID: PodcastSectionOverride]`. Synced; empty overrides are never stored.
    public static let storageKey = "playback.sections.podcastOverrides"

    public static func decode(_ data: Data?) -> [String: PodcastSectionOverride] {
        guard let data, let stored = try? JSONDecoder().decode([String: PodcastSectionOverride].self, from: data)
        else { return [:] }
        return stored.filter { !$0.value.isEmpty }
    }

    public static func encode(_ overrides: [String: PodcastSectionOverride]) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(overrides.filter { !$0.value.isEmpty })
    }

    public static func overrides(in defaults: UserDefaults) -> [String: PodcastSectionOverride] {
        decode(defaults.data(forKey: storageKey))
    }

    public static func setOverrides(_ overrides: [String: PodcastSectionOverride], in defaults: UserDefaults) {
        defaults.set(encode(overrides), forKey: storageKey)
    }

    /// The settings that apply to a podcast: its own choices over the global ones.
    public static func effective(
        settings: SectionPlaybackSettings, override: PodcastSectionOverride?
    ) -> SectionPlaybackSettings {
        var result = settings
        if let action = override?.insertedAds { result.insertedAds = action }
        if let action = override?.promotions { result.promotions = action }
        return result
    }
}

/// A section of the ad-free timeline with what to do there; built from promotions (inserted ads are session-time
/// and handled with the ad map).
public struct PlaybackSection: Equatable, Hashable, Sendable {
    public let range: Range<TimeInterval>
    public let action: SectionAction

    public init(range: Range<TimeInterval>, action: SectionAction) {
        self.range = range
        self.action = action
    }
}

public enum PlaybackSections {
    /// Promotions (`hostReadAd`, `selfPromotion`) with the promotions action; `.play` drops them. Overlapping or
    /// touching ranges merge into one section.
    public static func promotions(
        _ segments: [ListeningSegment], settings: SectionPlaybackSettings
    ) -> [PlaybackSection] {
        guard settings.promotions != .play else { return [] }
        let ranges = segments
            .filter { $0.kind == .hostReadAd || $0.kind == .selfPromotion }
            .map { $0.start..<$0.end }
        let merged = merge(ranges)
        return merged.map { PlaybackSection(range: $0, action: settings.promotions) }
    }

    /// Seconds of episode time that `sections` save when it plays on from `position`: all of a skipped section, and
    /// of a sped-up one the share its faster speed saves over `rate`. A section playback is already inside plays in
    /// full, so it saves nothing.
    public static func timeSaved(
        by sections: [PlaybackSection], from position: TimeInterval, duration: TimeInterval?,
        rate: Double, speedUpRate: Double
    ) -> TimeInterval {
        let end = duration ?? .infinity
        return sections.reduce(0) { total, section in
            guard section.range.lowerBound >= position else { return total }
            let length = max(0, min(section.range.upperBound, end) - section.range.lowerBound)
            switch section.action {
            case .play: return total
            case .skip: return total + length
            case .speedUp: return total + length * (1 - rate / max(rate, speedUpRate))
            }
        }
    }

    private static func merge(_ ranges: [Range<TimeInterval>]) -> [Range<TimeInterval>] {
        var result = [Range<TimeInterval>]()
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, range.lowerBound <= last.upperBound {
                result[result.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }
}
