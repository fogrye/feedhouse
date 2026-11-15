import Foundation

public enum GroupEpisodeOrder: String, Codable, CaseIterable, Sendable { case newestFirst, oldestFirst }
public enum GroupRotation: String, Codable, CaseIterable, Sendable { case onePerPodcast, byReleaseDate, podcastByPodcast }
public enum GroupPlayedEpisodes: String, Codable, CaseIterable, Sendable { case skip, include }

public enum GroupPublishedWithin: String, Codable, CaseIterable, Sendable {
    case anyTime, pastDay, pastWeek, pastMonth, pastThreeMonths

    /// The look-back window; nil means no limit.
    public var interval: TimeInterval? {
        switch self {
        case .anyTime: nil
        case .pastDay: 86_400
        case .pastWeek: 7 * 86_400
        case .pastMonth: 30 * 86_400
        case .pastThreeMonths: 90 * 86_400
        }
    }
}

public struct GroupEpisodeFilters: Codable, Equatable, Sendable {
    public var maximumLength: TimeInterval?
    public var publishedWithin: GroupPublishedWithin
    public var skipsTrailersAndBonus: Bool
    /// `nil` plays all new episodes; otherwise only the podcast's newest N published, played or not, can play. A rank
    /// among the podcast's episodes rather than a property of one, so `GroupRules.admits` doesn't judge it: whoever
    /// lists a podcast's episodes does.
    public var perPodcastLimit: Int?

    /// What Per podcast offers besides all.
    public static let perPodcastLimitOptions = [1, 2, 3, 5, 10]

    public static let none = GroupEpisodeFilters()

    public var isActive: Bool { self != .none }

    public init(
        maximumLength: TimeInterval? = nil,
        publishedWithin: GroupPublishedWithin = .anyTime,
        skipsTrailersAndBonus: Bool = false,
        perPodcastLimit: Int? = nil
    ) {
        self.maximumLength = maximumLength
        self.publishedWithin = publishedWithin
        self.skipsTrailersAndBonus = skipsTrailersAndBonus
        self.perPodcastLimit = perPodcastLimit
    }
}

public struct GroupPlaybackRules: Codable, Equatable, Sendable {
    public var episodeOrder: GroupEpisodeOrder
    public var rotation: GroupRotation
    public var playedEpisodes: GroupPlayedEpisodes
    public var filters: GroupEpisodeFilters

    public static let standard = GroupPlaybackRules()

    public init(
        episodeOrder: GroupEpisodeOrder = .newestFirst,
        rotation: GroupRotation = .onePerPodcast,
        playedEpisodes: GroupPlayedEpisodes = .skip,
        filters: GroupEpisodeFilters = .none
    ) {
        self.episodeOrder = episodeOrder
        self.rotation = rotation
        self.playedEpisodes = playedEpisodes
        self.filters = filters
    }
}

public struct GroupCandidate<Item: Hashable & Sendable>: Equatable, Sendable {
    public let item: Item
    public let podcastKey: String
    public let publicationDate: Date?
    public let duration: TimeInterval?
    public let isPlayed: Bool
    public let episodeType: EpisodeType?

    public init(
        item: Item,
        podcastKey: String,
        publicationDate: Date?,
        duration: TimeInterval?,
        isPlayed: Bool,
        episodeType: EpisodeType?
    ) {
        self.item = item
        self.podcastKey = podcastKey
        self.publicationDate = publicationDate
        self.duration = duration
        self.isPlayed = isPlayed
        self.episodeType = episodeType
    }
}

public enum GroupRules {
    /// Filters and the played rule. Unknown duration or date passes: a filter never hides what it cannot judge.
    public static func admits<Item: Hashable & Sendable>(
        _ candidate: GroupCandidate<Item>,
        rules: GroupPlaybackRules,
        now: Date
    ) -> Bool {
        if candidate.isPlayed, rules.playedEpisodes == .skip { return false }
        let filters = rules.filters
        if let maximum = filters.maximumLength, let duration = candidate.duration, duration > maximum {
            return false
        }
        if let interval = filters.publishedWithin.interval,
           let date = candidate.publicationDate,
           date < now.addingTimeInterval(-interval) {
            return false
        }
        if filters.skipsTrailersAndBonus,
           let type = candidate.episodeType, type != .full {
            return false
        }
        return true
    }

    /// Orders without filtering. Dates sort per `episodeOrder` with undated candidates last and ties in input order.
    /// `leading` (the playing item, or an interrupted one its group resumes with) goes first in its own podcast's
    /// queue whatever its date, so it takes that podcast's turn in the rotation and a newer episode of the same
    /// podcast doesn't get a second one; by release date it simply goes first.
    public static func ordered<Item: Hashable & Sendable>(
        _ candidates: [GroupCandidate<Item>],
        podcastOrder: [String],
        rules: GroupPlaybackRules,
        leading: Item? = nil
    ) -> [Item] {
        switch rules.rotation {
        case .byReleaseDate:
            var items = sortedByDate(candidates, order: rules.episodeOrder).map(\.item)
            if let leading, let index = items.firstIndex(of: leading), index > 0 {
                items.insert(items.remove(at: index), at: 0)
            }
            return items
        case .podcastByPodcast:
            return podcastQueues(candidates, podcastOrder: podcastOrder, order: rules.episodeOrder, leading: leading)
                .flatMap { $0.map(\.item) }
        case .onePerPodcast:
            let queues = podcastQueues(
                candidates, podcastOrder: podcastOrder, order: rules.episodeOrder, leading: leading
            )
            var result = [Item]()
            result.reserveCapacity(candidates.count)
            var round = 0
            while result.count < candidates.count {
                for queue in queues where round < queue.count {
                    result.append(queue[round].item)
                }
                round += 1
            }
            return result
        }
    }

    private static func sortedByDate<Item: Hashable & Sendable>(
        _ candidates: [GroupCandidate<Item>],
        order: GroupEpisodeOrder
    ) -> [GroupCandidate<Item>] {
        // Explicit index tiebreak: the stdlib sort does not document stability.
        candidates.enumerated().sorted { lhs, rhs in
            switch (lhs.element.publicationDate, rhs.element.publicationDate) {
            case let (left?, right?):
                if left != right { return order == .newestFirst ? left > right : left < right }
                return lhs.offset < rhs.offset
            case (nil, nil): return lhs.offset < rhs.offset
            case (_?, nil): return true
            case (nil, _?): return false
            }
        }.map(\.element)
    }

    /// One date-sorted queue per podcast: listed keys first in `podcastOrder`, the rest in first-seen order.
    private static func podcastQueues<Item: Hashable & Sendable>(
        _ candidates: [GroupCandidate<Item>],
        podcastOrder: [String],
        order: GroupEpisodeOrder,
        leading: Item?
    ) -> [[GroupCandidate<Item>]] {
        var byKey = [String: [GroupCandidate<Item>]]()
        var firstSeen = [String]()
        for candidate in candidates {
            if byKey[candidate.podcastKey] == nil { firstSeen.append(candidate.podcastKey) }
            byKey[candidate.podcastKey, default: []].append(candidate)
        }
        var keys = [String]()
        var seen = Set<String>()
        for key in podcastOrder + firstSeen where byKey[key] != nil && seen.insert(key).inserted {
            keys.append(key)
        }
        return keys.map { key in
            var queue = sortedByDate(byKey[key] ?? [], order: order)
            if let leading, let index = queue.firstIndex(where: { $0.item == leading }), index > 0 {
                queue.insert(queue.remove(at: index), at: 0)
            }
            return queue
        }
    }
}

public struct PlanGroup<GroupID: Hashable & Sendable>: Sendable {
    public let id: GroupID
    public let podcastOrder: [String]
    public let rules: GroupPlaybackRules

    public init(id: GroupID, podcastOrder: [String], rules: GroupPlaybackRules) {
        self.id = id
        self.podcastOrder = podcastOrder
        self.rules = rules
    }
}

public struct PlanLayout<GroupID: Hashable & Sendable, Item: Hashable & Sendable>: Equatable, Sendable {
    public struct Section: Equatable, Sendable {
        public let groupID: GroupID
        public let items: [Item]

        public init(groupID: GroupID, items: [Item]) {
            self.groupID = groupID
            self.items = items
        }
    }

    public let sections: [Section]
    public let rest: [Item]
    private let owners: [Item: GroupID]

    public init(sections: [Section], rest: [Item]) {
        self.sections = sections
        self.rest = rest
        var owners = [Item: GroupID]()
        for section in sections {
            for item in section.items where owners[item] == nil { owners[item] = section.groupID }
        }
        self.owners = owners
    }

    public var ordered: [Item] { sections.flatMap(\.items) + rest }

    public func groupID(for item: Item) -> GroupID? { owners[item] }

    public static var empty: PlanLayout { PlanLayout(sections: [], rest: []) }

    public static func == (lhs: PlanLayout, rhs: PlanLayout) -> Bool {
        lhs.sections == rhs.sections && lhs.rest == rhs.rest
    }
}

public enum PlanRules {
    /// `leading` holds at most one item per group: the playing item if it is one of `upcoming`, and episodes their
    /// groups resume with; see `GroupRules.ordered`. The caller rotates each such group's podcast order to start at
    /// its leader's podcast.
    public static func layout<GroupID: Hashable & Sendable, Item: Hashable & Sendable>(
        upcoming: [GroupCandidate<Item>],
        plan: [PlanGroup<GroupID>],
        now: Date,
        leading: [Item] = []
    ) -> PlanLayout<GroupID, Item> {
        let memberKeys = plan.map { Set($0.podcastOrder) }
        var claimed = [[GroupCandidate<Item>]](repeating: [], count: plan.count)
        var rest = [Item]()
        for candidate in upcoming {
            let index = plan.indices.first { index in
                memberKeys[index].contains(candidate.podcastKey)
                    && GroupRules.admits(candidate, rules: plan[index].rules, now: now)
            }
            if let index {
                claimed[index].append(candidate)
            } else {
                rest.append(candidate.item)
            }
        }
        let sections = plan.indices.map { index in
            PlanLayout<GroupID, Item>.Section(
                groupID: plan[index].id,
                items: GroupRules.ordered(
                    claimed[index],
                    podcastOrder: plan[index].podcastOrder,
                    rules: plan[index].rules,
                    leading: leading.first { item in claimed[index].contains { $0.item == item } }
                )
            )
        }
        return PlanLayout(sections: sections, rest: rest)
    }
}
