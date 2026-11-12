#if DEBUG
import Foundation
import FeedHouseCore

// Test launches use a separate durable store. Only --watch-reset removes it; ordinary relaunches
// retain subscriptions, downloads and listening checkpoints.
enum WatchFixtures {
    enum Scenario: String { case empty, library }

    static var scenario: Scenario? {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("--watch-ui-testing") else { return nil }
        if let index = args.firstIndex(of: "--watch-fixture"), args.indices.contains(index + 1) {
            return Scenario(rawValue: args[index + 1]) ?? .library
        }
        return .library
    }

    static var resets: Bool { ProcessInfo.processInfo.arguments.contains("--watch-reset") }
    static var offline: Bool { ProcessInfo.processInfo.arguments.contains("--watch-offline") }
    static var downloadFailure: Bool { ProcessInfo.processInfo.arguments.contains("--watch-download-failure") }
    static var noAudioRoute: Bool { ProcessInfo.processInfo.arguments.contains("--watch-no-audio-route") }
    /// `--watch-route <name>` opens a fixture directly on one screen, for design comparison captures.
    /// Returns whether a route was applied.
    @MainActor
    @discardableResult
    static func applyInitialRoute(_ runtime: WatchRuntime, to navigation: WatchNavigation) -> Bool {
        let args = ProcessInfo.processInfo.arguments
        guard scenario != nil, let index = args.firstIndex(of: "--watch-route"), args.indices.contains(index + 1),
              let feedID = runtime.library.snapshot.podcasts.first?.feedID else { return false }
        let episode = WatchRoute.episode(EpisodeID(feedID: feedID, guid: firstGUID))
        switch args[index + 1] {
        case "library": navigation.path = [.library]
        case "podcast": navigation.path = [.library, .podcast(feedID)]
        case "downloads": navigation.path = [.library, .downloads]
        case "episode": navigation.path = [episode]
        case "player":
            navigation.path = [episode]
            navigation.showPlayer()
        case "options":
            navigation.path = [episode]
            navigation.showPlayer()
            navigation.showsOptions = true
        case "speed", "upNext":
            navigation.path = [episode]
            navigation.showPlayer()
            navigation.showsOptions = true
            navigation.playerPath = [args[index + 1] == "speed" ? .speed : .upNext]
        case "headphones":
            runtime.player.presentFixtureIssue(.needsOutput(EpisodeID(feedID: feedID, guid: firstGUID)))
            navigation.path = [episode, .playbackIssue]
        case "notOnWatch":
            runtime.player.presentFixtureIssue(.notOnWatch(EpisodeID(feedID: feedID, guid: "river-trail")))
            navigation.path = [.playbackIssue]
        case "downloadFailed":
            if let river = runtime.library.episode(id: EpisodeID(feedID: feedID, guid: "river-trail")) {
                runtime.downloads.start(river)
            }
            navigation.path = [.library, .downloads]
        default: return false
        }
        return true
    }

    static let feedURL = URL(string: "https://watch-fixtures.feedhouse.example/field-atlas.xml")!
    static let firstGUID = "forest-remembers"

    static func directory() throws -> URL {
        let root = URL.applicationSupportDirectory.appendingPathComponent("WatchUITestFixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WatchFixtureURLProtocol.self]
        return config
    }

    static func rssClient() -> RSSClient {
        RSSClient(session: URLSession(configuration: configuration()))
    }

    @MainActor
    static func seed(_ scenario: Scenario, library: LibraryStore, downloads: DownloadService) async throws {
        guard scenario == .library else { return }
        let outcome = try await library.follow(podcast)
        let feedID: FeedID
        switch outcome {
        case .followed(let id), .alreadyFollowing(let id): feedID = id
        }
        let id = EpisodeID(feedID: feedID, guid: firstGUID)
        if let episode = library.episode(id: id) {
            try await downloads.applyFixture(.downloaded(audio()), to: episode)
        }
        if let selection = try await library.selectPlaybackEpisode(id) {
            try await library.enqueuePlaybackCheckpoint(
                PlaybackCheckpoint(token: selection.token, position: 30, mediaDuration: 120,
                                   occurredAt: Date(), reason: .pause),
                metadata: PlaybackSessionMetadata(queue: [], rate: 1, sleepDeadline: nil,
                                                  sleepEndEpisode: nil, pausedAt: Date())
            ).value
        }
    }

    static var podcast: Podcast {
        Podcast(requestedURL: feedURL, effectiveURL: feedURL, title: "Field Atlas",
                author: "FeedHouse", description: "Stories from landscapes near and far.",
                episodes: [
                    Episode(guid: firstGUID, title: "What the forest remembers",
                            description: "A journey through the old growth and the stories it keeps.",
                            enclosureURL: URL(string: "https://watch-fixtures.feedhouse.example/forest-remembers.wav")!,
                            publicationDate: Date(timeIntervalSince1970: 1_800_000_000), duration: 120),
                    Episode(guid: "river-trail", title: "Following the river trail",
                            description: "The river carries new stories downstream.",
                            enclosureURL: URL(string: "https://watch-fixtures.feedhouse.example/river-trail.wav")!,
                            publicationDate: Date(timeIntervalSince1970: 1_799_900_000), duration: 120)
                ])
    }

    // 8 kHz signed 16-bit PCM, 120 seconds. A quiet audible tone is playable by AVPlayer and
    // valid in both downloaded fixture state and URLSession's actual download path.
    static func audio() -> Data {
        let sampleRate = 8_000
        let sampleCount = sampleRate * 120
        let byteCount = sampleCount * 2
        var data = Data(capacity: byteCount + 44)
        func ascii(_ text: String) { data.append(contentsOf: text.utf8) }
        func word(_ value: UInt16) {
            data.append(UInt8(truncatingIfNeeded: value))
            data.append(UInt8(truncatingIfNeeded: value >> 8))
        }
        func dword(_ value: UInt32) {
            word(UInt16(truncatingIfNeeded: value))
            word(UInt16(truncatingIfNeeded: value >> 16))
        }
        ascii("RIFF"); dword(UInt32(byteCount + 36)); ascii("WAVEfmt ")
        dword(16); word(1); word(1); dword(UInt32(sampleRate)); dword(UInt32(sampleRate * 2))
        word(2); word(16); ascii("data"); dword(UInt32(byteCount))
        for sample in 0..<sampleCount {
            let amplitude = Int16((Double(sample % (sampleRate / 220)) / Double(sampleRate / 220) * 2 - 1) * 700)
            word(UInt16(bitPattern: amplitude))
        }
        return data
    }

    static let rssXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0"><channel><title>Field Atlas</title><description>Stories from landscapes near and far.</description>
        <link>https://watch-fixtures.feedhouse.example/field-atlas</link>
        <item><guid>forest-remembers</guid><title>What the forest remembers</title>
        <description>A journey through the old growth and the stories it keeps.</description>
        <enclosure url="https://watch-fixtures.feedhouse.example/forest-remembers.wav" type="audio/wav" length="1920044" />
        <itunes:duration xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">120</itunes:duration></item>
        <item><guid>river-trail</guid><title>Following the river trail</title>
        <enclosure url="https://watch-fixtures.feedhouse.example/river-trail.wav" type="audio/wav" length="1920044" />
        <itunes:duration xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">120</itunes:duration></item>
        </channel></rss>
        """
}

private final class WatchFixtureURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "watch-fixtures.feedhouse.example"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return }
        if WatchFixtures.offline {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        if WatchFixtures.downloadFailure && url.path == "/river-trail.wav" {
            let response = HTTPURLResponse(url: url, statusCode: 503, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "text/plain"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("Fixture download unavailable".utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let data: Data
        let contentType: String
        if url.path == "/field-atlas.xml" {
            data = Data(WatchFixtures.rssXML.utf8)
            contentType = "application/rss+xml"
        } else if url.pathExtension == "wav" {
            data = WatchFixtures.audio()
            contentType = "audio/wav"
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist)); return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200,
                                       httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": contentType, "Content-Length": String(data.count), "Cache-Control": "max-age=0"
        ])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
#endif
