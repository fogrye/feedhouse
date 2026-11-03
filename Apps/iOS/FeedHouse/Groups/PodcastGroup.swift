import FeedHouseCore
import Foundation

/// How a group keeps its podcasts' newest episodes on the device.
struct GroupDownloadSettings: Codable, Equatable, Sendable {
    /// "Auto-download new episodes".
    var autoDownload: Bool
    /// Episodes kept per podcast: 1, 2, 3, 5 or 10.
    var keepLatest: Int
    var wifiOnly: Bool
    /// Only episodes published after this moment are downloaded automatically.
    var enabledAt: Date
}

/// A named, ordered set of followed podcasts with playback rules.
struct PodcastGroup: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    /// Podcast order. May hold GUIDs of podcasts no longer followed, so readers always filter to followed ones.
    var podcastGUIDs: [String]
    /// False until the listener reorders on Podcast Order ("As added" versus "Custom").
    var hasCustomPodcastOrder: Bool
    /// Shown as a chip on the Up Next bar ("Show on Up Next bar").
    var isPinned: Bool
    var rules: GroupPlaybackRules
    var liveUpdates: Bool
    /// `nil` means the default download settings apply.
    var downloads: GroupDownloadSettings?
    var keepsOnWatch: Bool

    init(
        id: UUID = UUID(),
        name: String,
        podcastGUIDs: [String] = [],
        hasCustomPodcastOrder: Bool = false,
        isPinned: Bool = true,
        rules: GroupPlaybackRules = .standard,
        liveUpdates: Bool = false,
        downloads: GroupDownloadSettings? = nil,
        keepsOnWatch: Bool = false
    ) {
        self.id = id
        self.name = name
        self.podcastGUIDs = podcastGUIDs
        self.hasCustomPodcastOrder = hasCustomPodcastOrder
        self.isPinned = isPinned
        self.rules = rules
        self.liveUpdates = liveUpdates
        self.downloads = downloads
        self.keepsOnWatch = keepsOnWatch
    }

    /// Fields added after the first release decode to their defaults, so groups synced from an older build
    /// (or by an older build's iCloud payload) are never lost to a decoding failure.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        podcastGUIDs = try container.decode([String].self, forKey: .podcastGUIDs)
        hasCustomPodcastOrder = try container.decodeIfPresent(Bool.self, forKey: .hasCustomPodcastOrder) ?? false
        isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? true
        rules = (try? container.decodeIfPresent(LenientRules.self, forKey: .rules))?.rules ?? .standard
        liveUpdates = try container.decodeIfPresent(Bool.self, forKey: .liveUpdates) ?? false
        downloads = try container.decodeIfPresent(GroupDownloadSettings.self, forKey: .downloads)
        keepsOnWatch = try container.decodeIfPresent(Bool.self, forKey: .keepsOnWatch) ?? false
    }
}

/// `GroupPlaybackRules` that never fail to decode: a field that is missing or holds a value this build doesn't
/// know (an enum case written by a newer build) takes its default, so the rest of the group survives.
private struct LenientRules: Decodable {
    let rules: GroupPlaybackRules

    private enum Keys: String, CodingKey { case episodeOrder, rotation, playedEpisodes, filters }
    private enum FilterKeys: String, CodingKey { case maximumLength, publishedWithin, skipsTrailersAndBonus }

    init(from decoder: Decoder) throws {
        var rules = GroupPlaybackRules.standard
        if let container = try? decoder.container(keyedBy: Keys.self) {
            rules.episodeOrder = (try? container.decodeIfPresent(GroupEpisodeOrder.self, forKey: .episodeOrder))
                .flatMap { $0 } ?? rules.episodeOrder
            rules.rotation = (try? container.decodeIfPresent(GroupRotation.self, forKey: .rotation))
                .flatMap { $0 } ?? rules.rotation
            rules.playedEpisodes = (try? container.decodeIfPresent(GroupPlayedEpisodes.self, forKey: .playedEpisodes))
                .flatMap { $0 } ?? rules.playedEpisodes
            if let filters = try? container.nestedContainer(keyedBy: FilterKeys.self, forKey: .filters) {
                rules.filters.maximumLength = (try? filters.decodeIfPresent(TimeInterval.self, forKey: .maximumLength))
                    .flatMap { $0 }
                rules.filters.publishedWithin = (
                    try? filters.decodeIfPresent(GroupPublishedWithin.self, forKey: .publishedWithin)
                ).flatMap { $0 } ?? rules.filters.publishedWithin
                rules.filters.skipsTrailersAndBonus = (
                    try? filters.decodeIfPresent(Bool.self, forKey: .skipsTrailersAndBonus)
                ).flatMap { $0 } ?? rules.filters.skipsTrailersAndBonus
            }
        }
        self.rules = rules
    }
}

/// A group element that decodes to nil instead of failing, so one bad record doesn't take the others with it.
private struct FailableGroup: Decodable {
    let group: PodcastGroup?

    init(from decoder: Decoder) throws {
        group = try? PodcastGroup(from: decoder)
    }
}

/// What happens when the last group of the plan has played.
enum AfterPlan: String, Codable, Sendable {
    case playEverythingElse
    case stop
}

/// The ordered groups Up Next plays, then what follows them. Device-local.
struct UpNextPlan: Codable, Equatable, Sendable {
    var groupIDs: [UUID] = []
    var afterPlan: AfterPlan = .playEverythingElse
    /// Episodes the listener placed next while the plan is active (Play Next), most recent first. They play ahead
    /// of the plan's sections; entries no longer queued are ignored and pruned on the next write.
    var headEpisodeIDs: [EpisodeID] = []
    /// Plan-group episodes the listener left to play another, most recent first. Each goes back into its group and
    /// leads it while another group's episode or one outside the plan plays, so the group resumes where it was.
    /// Pruned like the head.
    var interruptedEpisodeIDs: [EpisodeID] = []

    init(
        groupIDs: [UUID] = [], afterPlan: AfterPlan = .playEverythingElse, headEpisodeIDs: [EpisodeID] = [],
        interruptedEpisodeIDs: [EpisodeID] = []
    ) {
        self.groupIDs = groupIDs
        self.afterPlan = afterPlan
        self.headEpisodeIDs = headEpisodeIDs
        self.interruptedEpisodeIDs = interruptedEpisodeIDs
    }

    /// Every field falls back to its default, so a plan written by a newer build never fails to load.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        groupIDs = (try? container.decodeIfPresent([UUID].self, forKey: .groupIDs)).flatMap { $0 } ?? []
        afterPlan = (try? container.decodeIfPresent(AfterPlan.self, forKey: .afterPlan)).flatMap { $0 }
            ?? .playEverythingElse
        headEpisodeIDs = (try? container.decodeIfPresent([EpisodeID].self, forKey: .headEpisodeIDs))
            .flatMap { $0 } ?? []
        interruptedEpisodeIDs = (try? container.decodeIfPresent([EpisodeID].self, forKey: .interruptedEpisodeIDs))
            .flatMap { $0 } ?? []
    }
}

/// User-default keys for groups and the Up Next plan, with their JSON coding.
enum GroupPreferences {
    /// JSON `[PodcastGroup]`; synced.
    static let groupsKey = "groups.list"
    /// JSON `[String]` of top-level categories; synced.
    static let dismissedSuggestionsKey = "groups.dismissedSuggestions"
    /// JSON `[String]` of `PodcastGUID`s; synced.
    static let dismissedBannersKey = "groups.dismissedBanners"
    /// JSON `UpNextPlan`; stays on this device because the queue it orders does.
    static let planKey = "upNext.plan"

    static let syncedKeys: Set<String> = [groupsKey, dismissedSuggestionsKey, dismissedBannersKey]
    static let allKeys: Set<String> = syncedKeys.union([planKey])

    /// The stored groups, skipping an element that doesn't decode. `isReadable` is false when a value was stored
    /// but isn't an array of records at all; writing then would overwrite what a newer build or iCloud holds.
    struct StoredGroups {
        let groups: [PodcastGroup]
        let isReadable: Bool
    }

    static func decodeStoredGroups(_ data: Data?) -> StoredGroups {
        guard let data else { return StoredGroups(groups: [], isReadable: true) }
        guard let elements = try? JSONDecoder().decode([FailableGroup].self, from: data) else {
            return StoredGroups(groups: [], isReadable: false)
        }
        return StoredGroups(groups: elements.compactMap(\.group), isReadable: true)
    }

    static func decodeGroups(_ data: Data?) -> [PodcastGroup] {
        decodeStoredGroups(data).groups
    }

    static func encode(_ groups: [PodcastGroup]) -> Data? {
        try? encoder.encode(groups)
    }

    static func decodePlan(_ data: Data?) -> UpNextPlan {
        data.flatMap { try? JSONDecoder().decode(UpNextPlan.self, from: $0) } ?? UpNextPlan()
    }

    static func encode(_ plan: UpNextPlan) -> Data? {
        try? encoder.encode(plan)
    }

    static func decodeStrings(_ data: Data?) -> Set<String> {
        Set(data.flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? [])
    }

    /// Sorted so equal sets produce equal bytes and an unchanged write never touches iCloud.
    static func encode(_ strings: Set<String>) -> Data? {
        try? encoder.encode(strings.sorted())
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}
