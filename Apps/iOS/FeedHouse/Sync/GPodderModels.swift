import Foundation

struct GPodderConfiguration: Codable, Hashable, Sendable {
    let serverURL: URL
    let username: String
    let deviceID: String
}

enum GPodderServerKind: String, Codable, Equatable, Sendable {
    case standard
    case nextcloud
}

/// A catalogue of shows that only the FeedHouse proxy has; search asks it beside the directory.
struct ProxySearchSource: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let name: String
    /// Domains, subdomains included, whose links the source understands.
    let hosts: [String]

    init(id: String, name: String, hosts: [String] = []) {
        self.id = id
        self.name = name
        self.hosts = hosts.filter { !$0.isEmpty }.map { $0.lowercased() }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(String.self, forKey: .id), name: try container.decode(String.self, forKey: .name),
            hosts: try container.decodeIfPresent([String].self, forKey: .hosts) ?? []
        )
    }

    func understands(_ link: URL) -> Bool {
        guard let host = link.host?.lowercased() else { return false }
        return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

/// What a FeedHouse proxy reports about itself at `/api/feedhouse/v1/info.json`.
struct FeedHouseServerInfo: Codable, Equatable, Sendable {
    static let service = "feedhouse-proxy"
    let version: String?
    let capabilities: Set<String>
    let sources: [ProxySearchSource]

    func supports(_ capability: String) -> Bool { capabilities.contains(capability) }

    init(version: String?, capabilities: Set<String>, sources: [ProxySearchSource] = []) {
        self.version = version
        self.capabilities = capabilities
        self.sources = sources
    }

    /// Info stored before the server had sources has no key for them.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(String.self, forKey: .version)
        capabilities = try container.decode(Set<String>.self, forKey: .capabilities)
        sources = try container.decodeIfPresent([ProxySearchSource].self, forKey: .sources) ?? []
    }

    /// Nil unless the body names the FeedHouse proxy; unknown capabilities are kept, never rejected.
    static func decode(_ data: Data) -> FeedHouseServerInfo? {
        struct Wire: Decodable {
            let service: String?
            let version: String?
            let capabilities: [String]?
            let sources: [Source]?
        }
        struct Source: Decodable {
            let id: String?
            let name: String?
            let hosts: [String]?
        }
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data), wire.service == service else { return nil }
        var ids = Set<String>()
        let sources = (wire.sources ?? []).compactMap { source -> ProxySearchSource? in
            guard let id = source.id, !id.isEmpty, let name = source.name, !name.isEmpty,
                  ids.insert(id).inserted else { return nil }
            return ProxySearchSource(id: id, name: name, hosts: source.hosts ?? [])
        }
        return FeedHouseServerInfo(
            version: wire.version, capabilities: Set(wire.capabilities ?? []), sources: sources
        )
    }
}

struct ProxyTranscript: Codable, Equatable, Sendable {
    let url: String
    let type: String
}

/// One episode's ready artifacts from the proxy's updates feed; a missing key means no artifact.
struct ProxyEpisodeArtifacts: Codable, Equatable, Sendable {
    let feed: String
    let guid: String?
    let enclosure: String?
    let duration: Double?
    let transcripts: [ProxyTranscript]
    let chapters: String?
    let segments: String?
    /// `ad_free` (Megaphone results, times on the ad-free timeline) or `file` (times are positions in the enclosure
    /// file as served, `size` bytes long). Nil from a server that predates the field, which means `ad_free`.
    let timeline: String?
    let size: Int64?

    /// The byte length of the file the artifacts' times belong to; nil when they follow the ad-free timeline. A
    /// `file` timeline without a usable size, or one this app doesn't know, is 0: no audio is 0 bytes long.
    var fileTimelineSize: Int64? {
        switch timeline {
        case nil, "ad_free": nil
        case "file": size.flatMap { $0 > 0 ? $0 : nil } ?? 0
        default: 0
        }
    }

    init(
        feed: String, guid: String? = nil, enclosure: String? = nil, duration: Double? = nil,
        transcripts: [ProxyTranscript] = [], chapters: String? = nil, segments: String? = nil,
        timeline: String? = nil, size: Int64? = nil
    ) {
        self.feed = feed
        self.guid = guid
        self.enclosure = enclosure
        self.duration = duration
        self.transcripts = transcripts
        self.chapters = chapters
        self.segments = segments
        self.timeline = timeline
        self.size = size
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        feed = try container.decode(String.self, forKey: .feed)
        guid = try? container.decodeIfPresent(String.self, forKey: .guid)
        enclosure = try? container.decodeIfPresent(String.self, forKey: .enclosure)
        duration = try? container.decodeIfPresent(Double.self, forKey: .duration)
        transcripts = (try? container.decodeIfPresent([ProxyTranscript].self, forKey: .transcripts)) ?? []
        chapters = try? container.decodeIfPresent(String.self, forKey: .chapters)
        segments = try? container.decodeIfPresent(String.self, forKey: .segments)
        timeline = try? container.decodeIfPresent(String.self, forKey: .timeline)
        size = try? container.decodeIfPresent(Int64.self, forKey: .size)
    }
}

struct FeedHouseUpdates: Decodable, Equatable, Sendable {
    let timestamp: Int
    let episodes: [ProxyEpisodeArtifacts]
}

struct ProxyPriorityEpisode: Codable, Equatable, Sendable {
    let feed: String
    let guid: String
    let enclosure: String
}

/// What a listener's device found when the audio it played wasn't the file the proxy timed an episode's artifacts on.
struct ProxyMismatchReport: Codable, Equatable, Sendable {
    enum Source: String, Codable, Sendable { case download, stream }

    let feed: String
    let guid: String
    let enclosure: String
    /// The byte length of the audio that played.
    let size: Int64
    let source: Source
    /// Where the bytes came from after redirects; nil when not known (a download).
    let url: String?
}

/// An Up Next edit made in the FeedHouse server's web player.
struct ProxyQueueOp: Decodable, Equatable, Sendable {
    struct Target: Decodable, Equatable, Sendable {
        let feed: String
        let guid: String
    }

    /// Rises within an epoch and is never reused there.
    let id: Int
    /// `next`, `append`, `remove`, `move`, `plan` or a `group.` edit; an unknown one is counted as applied and
    /// changes nothing.
    let op: String
    var feed: String?
    var guid: String?
    /// `move`: the episode to land ahead of; nil moves to the end.
    var before: Target?
    /// `remove`: `played` when the web player started or finished the episode, `listener` for a removal.
    var reason: String?
    /// `group.`: the group's UUID; the web player picks it for `group.create`.
    var group: String?
    var name: String?
    /// `group.create`: the feeds it starts with.
    var podcasts: [String]?
    /// `plan`: every selected group, in play order.
    var groups: [String]?
}

struct ProxyQueueEpisode: Encodable, Equatable, Sendable {
    let feed: String
    let guid: String
    let enclosure: String
    /// The plan group it plays in; nil for Playing Next and everything else.
    var group: String?
}

struct ProxyGroup: Encodable, Equatable, Sendable {
    let id: String
    let name: String
    let pinned: Bool
    /// Followed podcasts only.
    let podcasts: [String]
    /// The start of what the group would play now; `count` and `remaining` (seconds) cover all of it.
    let lineup: [ProxyQueueEpisode]
    let count: Int
    var remaining: Int
}

struct ProxyPlan: Encodable, Equatable, Sendable {
    let groups: [String]
}

struct ProxyQueue: Decodable, Equatable, Sendable {
    let epoch: String
    /// Whether this device may post Up Next; true as well while no device owns it.
    let owner: Bool
    /// Whether this device owns it now; nil from a server that doesn't say.
    var claimed: Bool?
    let ops: [ProxyQueueOp]
}

struct ProxyQueuePost: Encodable, Equatable, Sendable {
    let device: String
    let epoch: String?
    let applied: Int
    let episodes: [ProxyQueueEpisode]
    /// Nil for a server that doesn't sync groups.
    var groups: [ProxyGroup]?
    let plan: ProxyPlan?
    /// Sent only when the listener asked for this device to take Up Next over.
    var takeover: Bool?
}

struct ProxyQueueAnswer: Decodable, Equatable, Sendable {
    let epoch: String
    let ops: [ProxyQueueOp]
}

enum GPodderEpisodeActionQuery: Equatable, Sendable {
    case incremental(since: Int)
    case full
}


struct GPodderEpisodeAction: Codable, Equatable, Identifiable, Sendable {
    let podcast: String
    let episode: String
    let guid: String?
    let action: String
    let timestamp: Int?
    let position: Int?
    let started: Int?
    let total: Int?
    let device: String?

    var id: String { "\(podcast)|\(episode)|\(timestamp.map(String.init) ?? "<absent>")" }

    init(
        podcast: String,
        episode: String,
        guid: String? = nil,
        action: String,
        timestamp: Int? = nil,
        position: Int? = nil,
        started: Int? = nil,
        total: Int? = nil,
        device: String? = nil
    ) {
        self.podcast = podcast
        self.episode = episode
        self.guid = guid
        self.action = action.lowercased()
        self.timestamp = timestamp
        self.position = position
        self.started = started
        self.total = total
        self.device = device
    }

    private enum CodingKeys: String, CodingKey {
        case podcast, episode, guid, action, timestamp, position, started, total, device
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        podcast = try container.decode(String.self, forKey: .podcast)
        episode = try container.decode(String.self, forKey: .episode)
        guid = try container.decodeIfPresent(String.self, forKey: .guid)
        action = try container.decode(String.self, forKey: .action).lowercased()
        timestamp = try container.decodeIfPresent(GPodderTimestamp.self, forKey: .timestamp)?.value
        position = try Self.playbackValue(.position, from: container)
        started = try Self.playbackValue(.started, from: container)
        total = try Self.playbackValue(.total, from: container, minimumValue: 1)
        device = try container.decodeIfPresent(String.self, forKey: .device)
    }

    private static let maximumExactlyRepresentableJSONInteger = (1 << 53) - 1

    private static func playbackValue(
        _ key: CodingKeys,
        from container: KeyedDecodingContainer<CodingKeys>,
        minimumValue: Int = 0
    ) throws -> Int? {
        // Servers echo whatever other clients sent (-1 for absent, 0 for an unknown total), so a value out of range
        // is unknown rather than a reason to reject the whole pull.
        guard let value = try container.decodeIfPresent(Int.self, forKey: key),
              (minimumValue...maximumExactlyRepresentableJSONInteger).contains(value) else { return nil }
        return value
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(podcast, forKey: .podcast)
        try container.encode(episode, forKey: .episode)
        try container.encodeIfPresent(guid, forKey: .guid)
        try container.encode(action, forKey: .action)
        if let timestamp {
            // goPodder stores NULL for timestamps with a zone suffix or fractional seconds; the gpodder events
            // spec example and AntennaPod send plain UTC `yyyy-MM-ddTHH:mm:ss`, which every server accepts.
            try container.encode(
                Date(timeIntervalSince1970: TimeInterval(timestamp)).formatted(Self.wireTimestamp),
                forKey: .timestamp
            )
        }
        try container.encodeIfPresent(position, forKey: .position)
        try container.encodeIfPresent(started, forKey: .started)
        try container.encodeIfPresent(total, forKey: .total)
        try container.encodeIfPresent(device, forKey: .device)
    }

    /// UTC `yyyy-MM-ddTHH:mm:ss`: no zone suffix and no fractional seconds.
    private static let wireTimestamp = Date.ISO8601FormatStyle(timeZone: .gmt)
        .year().month().day().dateSeparator(.dash).dateTimeSeparator(.standard)
        .time(includingFractionalSeconds: false).timeSeparator(.colon)
}
extension GPodderEpisodeAction {
    func with(podcast: String? = nil, device: String? = nil) -> GPodderEpisodeAction {
        GPodderEpisodeAction(
            podcast: podcast ?? self.podcast,
            episode: episode,
            guid: guid,
            action: action,
            timestamp: timestamp,
            position: position,
            started: started,
            total: total,
            device: device ?? self.device
        )
    }
}

struct GPodderURLRewrite: Codable, Equatable, Sendable {
    let oldURL: String
    let newURL: String
}

struct GPodderSubscriptionPullResult: Codable, Equatable, Sendable {
    let add: [String]
    let remove: [String]
    let timestamp: Int
}

struct GPodderSubscriptionPushResult: Codable, Equatable, Sendable {
    let rewrites: [GPodderURLRewrite]
    let serverTimestamp: Int?
}

struct GPodderEpisodeActionPullResult: Codable, Equatable, Sendable {
    let actions: [GPodderEpisodeAction]
    let serverTimestamp: Int?
    let responseServerTime: Date?

    init(actions: [GPodderEpisodeAction], serverTimestamp: Int?, responseServerTime: Date? = nil) {
        self.actions = actions
        self.serverTimestamp = serverTimestamp
        self.responseServerTime = responseServerTime
    }
}

struct GPodderEpisodeActionPushResult: Codable, Equatable, Sendable {
    let rewrites: [GPodderURLRewrite]
    let serverTimestamp: Int?

    init(rewrites: [GPodderURLRewrite], serverTimestamp: Int?) {
        self.rewrites = rewrites
        self.serverTimestamp = serverTimestamp
    }
}

enum GPodderError: Error, Equatable, LocalizedError, Sendable {
    case invalidServerURL
    case malformedResponse
    case authentication
    case rateLimited
    case retryAfter(statusCode: Int, date: Date)
    case server(Int)
    case http(Int)
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            "Invalid server URL"
        case .malformedResponse:
            "Unexpected response format"
        case .authentication:
            "Invalid username or password"
        case .rateLimited:
            "Server is temporarily limiting login attempts. Wait before trying again."
        case .retryAfter(let statusCode, _):
            "Server requested a retry later (\(statusCode))"
        case .server(let statusCode):
            "Server error (\(statusCode))"
        case .http(let statusCode):
            "Request failed (\(statusCode))"
        case .transport(let description):
            description
    }
}
}


struct GPodderTimestamp: Decodable, Sendable {
    let value: Int

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Int.self), value >= 0 {
            self.value = value
        } else if let value = try? container.decode(Double.self), value.isFinite, value >= 0,
                  value < Double(Int.max), value.rounded(.towardZero) == value {
            self.value = Int(value)
        } else if let value = try? container.decode(String.self) {
            if let timestamp = Int(value), timestamp >= 0 {
                self.value = timestamp
            } else if let date = Self.date(from: value), date.timeIntervalSince1970.isFinite,
                      date.timeIntervalSince1970 >= 0,
                      date.timeIntervalSince1970 < Double(Int.max) {
                self.value = Int(date.timeIntervalSince1970)
            } else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid gPodder timestamp")
            }
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid gPodder timestamp")
        }
    }

    private static func date(from value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: value) ?? formatter.date(from: "\(value)Z") {
            return date
        }
        formatter.formatOptions.insert(.withFractionalSeconds)
        return formatter.date(from: value) ?? formatter.date(from: "\(value)Z")
    }
}
