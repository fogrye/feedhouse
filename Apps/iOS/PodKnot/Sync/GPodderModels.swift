import Foundation

struct GPodderConfiguration: Codable, Hashable, Sendable {
    let serverURL: URL
    let username: String
    let deviceID: String
}

enum GPodderConnectionStrategy: Equatable, Sendable {
    case useServer
    case merge
}
struct GPodderServerCapabilities: Equatable, Sendable {
    let kind: GPodderServerKind
    let supportsPodcastActionFilter: Bool
    let supportsAggregatedActions: Bool
}

enum GPodderServerKind: String, Codable, Equatable, Sendable {
    case standard
    case nextcloud
}

enum GPodderEpisodeActionQuery: Equatable, Sendable {
    case incremental(since: Int)
    case podcast(url: String, since: Int)
    case full
}


struct GPodderEpisodeAction: Codable, Equatable, Identifiable, Sendable {
    let podcast: String
    let episode: String
    let guid: String?
    let action: String
    let timestamp: Int
    let position: Int?
    let started: Int?
    let total: Int?
    let device: String?

    var id: String { "\(podcast)|\(episode)|\(timestamp)" }

    init(
        podcast: String,
        episode: String,
        guid: String? = nil,
        action: String,
        timestamp: Int,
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
        if let value = try container.decodeIfPresent(GPodderTimestamp.self, forKey: .timestamp)?.value {
            timestamp = value
        } else if let value = decoder.userInfo[.gPodderServerTimestamp] as? Int {
            timestamp = value
        } else {
            throw DecodingError.keyNotFound(
                CodingKeys.timestamp,
                .init(codingPath: decoder.codingPath, debugDescription: "Missing action and server timestamp")
            )
        }
        position = try container.decodeIfPresent(Int.self, forKey: .position)
        started = try container.decodeIfPresent(Int.self, forKey: .started)
        total = try container.decodeIfPresent(Int.self, forKey: .total)
        device = try container.decodeIfPresent(String.self, forKey: .device)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(podcast, forKey: .podcast)
        try container.encode(episode, forKey: .episode)
        try container.encodeIfPresent(guid, forKey: .guid)
        try container.encode(action, forKey: .action)
        try container.encode(GPodderTimestamp.iso8601String(for: timestamp), forKey: .timestamp)
        try container.encodeIfPresent(position, forKey: .position)
        try container.encodeIfPresent(started, forKey: .started)
        try container.encodeIfPresent(total, forKey: .total)
        try container.encodeIfPresent(device, forKey: .device)
    }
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
    case server(Int)
    case http(Int)
    case transport(String)
    case unsupportedQueryParameter(String)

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
        case .server(let statusCode):
            "Server error (\(statusCode))"
        case .http(let statusCode):
            "Request failed (\(statusCode))"
        case .transport(let description):
            description
        case .unsupportedQueryParameter:
            "The server does not support this action query parameter"
    }
}
}

extension CodingUserInfoKey {
    static let gPodderServerTimestamp = CodingUserInfoKey(rawValue: "gPodderServerTimestamp")!
}

struct GPodderTimestamp: Decodable, Sendable {
    let value: Int

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Int.self) {
            self.value = value
        } else if let value = try? container.decode(Double.self) {
            self.value = Int(value)
        } else if let value = try? container.decode(String.self) {
            if let timestamp = Int(value) {
                self.value = timestamp
            } else if let date = Self.date(from: value) {
                self.value = Int(date.timeIntervalSince1970)
            } else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid gPodder timestamp")
            }
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid gPodder timestamp")
        }
    }

    static func iso8601String(for timestamp: Int) -> String {
        ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: TimeInterval(timestamp)))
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
