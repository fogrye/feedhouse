import Foundation
import Observation
import FeedHouseCore

/// The total length in bytes of the file a URL serves once its redirects are followed, and the address that served it.
struct StreamSize: Equatable, Sendable {
    let bytes: Int64
    let finalURL: URL?
}

/// Nil when the server doesn't say how long the file is.
typealias StreamSizeProbe = @Sendable (URL) async -> StreamSize?

/// An episode timed on a file whose played audio turned out to be another length.
struct TimelineMismatch: Equatable, Sendable {
    let episodeID: EpisodeID
    /// The length of the audio that played.
    let size: Int64
    let source: ProxyMismatchReport.Source
    /// The address a stream's bytes came from after redirects, when known.
    let url: URL?
}

enum StreamSizeProbes {
    /// Asks for the first byte only, so the answer is a `206` whose `Content-Range` names the total length, or a full
    /// `200` whose `Content-Length` does. Redirects are followed as the player follows them, and the body is never read.
    static let live: StreamSizeProbe = { url in
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        guard let (bytes, response) = try? await URLSession.shared.bytes(for: request) else { return nil }
        bytes.task.cancel()
        guard let http = response as? HTTPURLResponse, let total = totalBytes(of: http) else { return nil }
        return StreamSize(bytes: total, finalURL: http.url)
    }

    static func totalBytes(of response: HTTPURLResponse) -> Int64? {
        switch response.statusCode {
        case 206:
            guard let range = response.value(forHTTPHeaderField: "Content-Range"),
                  let slash = range.lastIndex(of: "/") else { return nil }
            return Int64(range[range.index(after: slash)...].trimmingCharacters(in: .whitespaces))
        case 200:
            let length = response.value(forHTTPHeaderField: "Content-Length").flatMap { Int64($0) }
                ?? (response.expectedContentLength > 0 ? response.expectedContentLength : nil)
            return length.flatMap { $0 > 0 ? $0 : nil }
        default:
            return nil
        }
    }
}

/// The lengths of the files that streamed episodes play, which an episode timed on a file needs before its chapters,
/// segments and transcript timings may be used (see `StoredEpisode.timelineCheck(audioBytes:)`). A downloaded episode
/// needs no probe: its own file has a length. A failed probe is not remembered, so the next ask tries again.
@MainActor
@Observable
final class StreamSizes {
    static let shared = StreamSizes()

    private(set) var known: [URL: StreamSize] = [:]
    @ObservationIgnored private var inFlight: [URL: Task<StreamSize?, Never>] = [:]
    @ObservationIgnored private let probe: StreamSizeProbe

    init(probe: @escaping StreamSizeProbe = StreamSizeProbes.live) {
        self.probe = probe
    }

    /// The length found for `url` this run.
    func bytes(of url: URL) -> Int64? {
        known[url]?.bytes
    }

    /// The address that served `url`'s bytes after redirects, when the probe saw it.
    func finalURL(of url: URL) -> URL? {
        known[url]?.finalURL
    }

    /// Finds the length of what `url` serves, asking the network once however many ask meanwhile.
    @discardableResult
    func resolve(_ url: URL) async -> Int64? {
        if let size = known[url] { return size.bytes }
        let task: Task<StreamSize?, Never>
        if let running = inFlight[url] {
            task = running
        } else {
            task = Task { [probe] in await probe(url) }
            inFlight[url] = task
        }
        let size = await task.value
        inFlight[url] = nil
        if let size, known[url] == nil { known[url] = size }
        return size?.bytes
    }

    /// How the episode's timed artifacts stand against the audio it would play: its download, else its stream.
    func check(_ episode: StoredEpisode) -> TimelineCheck {
        episode.timelineCheck(audioBytes: episode.download?.byteCount ?? bytes(of: episode.enclosureURL))
    }

    /// Finds the stream's length when the episode needs it to know whether its timed artifacts apply.
    func prepare(_ episode: StoredEpisode) async {
        guard episode.fileTimelineSize != nil, episode.download == nil else { return }
        await resolve(episode.enclosureURL)
    }
}
