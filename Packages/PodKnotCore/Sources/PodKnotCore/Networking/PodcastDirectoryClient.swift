import Foundation
#if canImport(FoundationNetworking)
@preconcurrency import FoundationNetworking
#endif

public struct PodcastDirectoryClient: Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func search(
        query: String,
        country: String = "US",
        limit: Int = 25
    ) async throws -> DirectorySearchOutcome {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let country = country.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !country.isEmpty else {
            return .failure(.invalidInput)
        }

        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: query),
            URLQueryItem(name: "media", value: "podcast"),
            URLQueryItem(name: "entity", value: "podcast"),
            URLQueryItem(name: "country", value: country.uppercased()),
            URLQueryItem(name: "limit", value: String(min(max(limit, 1), 200))),
        ]

        let data: Data
        switch try await fetch(components.url!) {
        case .success(let body): data = body
        case .failure(let failure): return .failure(failure)
        }
        guard let decoded = try? JSONDecoder().decode(Response.self, from: data) else {
            return .failure(.decoding)
        }
        let results = decoded.results.compactMap(\.directoryPodcast)
        return results.isEmpty ? .noResults : .success(results)
    }

    /// Ranked entries from Apple's keyless top-podcasts chart for a storefront, optionally narrowed to a genre.
    public func topPodcasts(
        country: String,
        genreID: Int? = nil,
        limit: Int = 25
    ) async throws -> Result<[ChartPodcast], LoadingFailure> {
        let country = country.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard country.count == 2, country.allSatisfy(\.isLetter) else {
            return .failure(.invalidInput)
        }
        var path = "/\(country)/rss/toppodcasts/limit=\(min(max(limit, 1), 100))"
        if let genreID { path += "/genre=\(genreID)" }
        let data: Data
        switch try await fetch(URL(string: "https://itunes.apple.com\(path)/json")!) {
        case .success(let body): data = body
        case .failure(let failure): return .failure(failure)
        }
        guard let chart = try? JSONDecoder().decode(ChartResponse.self, from: data) else {
            return .failure(.decoding)
        }
        return .success(chart.feed.entries.compactMap { entry in
            guard let id = Int(entry.id.attributes.id), let title = entry.name.label.nonEmpty else { return nil }
            return ChartPodcast(
                appleID: id,
                title: title,
                author: entry.artist?.label.nonEmpty,
                summary: entry.summary?.label.nonEmpty
            )
        })
    }

    /// Resolves Apple podcast IDs to directory entries; IDs without a usable feed are omitted.
    public func lookup(
        ids: [Int],
        country: String = "US"
    ) async throws -> Result<[Int: DirectoryPodcast], LoadingFailure> {
        var seen = Set<Int>()
        let ids = ids.filter { seen.insert($0).inserted }
        var podcasts: [Int: DirectoryPodcast] = [:]
        for start in stride(from: 0, to: ids.count, by: Self.lookupBatchSize) {
            let batch = ids[start ..< min(start + Self.lookupBatchSize, ids.count)]
            var components = URLComponents(string: "https://itunes.apple.com/lookup")!
            components.queryItems = [
                URLQueryItem(name: "id", value: batch.map(String.init).joined(separator: ",")),
                URLQueryItem(name: "country", value: country.uppercased()),
            ]
            let data: Data
            switch try await fetch(components.url!) {
            case .success(let body): data = body
            case .failure(let failure): return .failure(failure)
            }
            guard let decoded = try? JSONDecoder().decode(Response.self, from: data) else {
                return .failure(.decoding)
            }
            for result in decoded.results {
                if let id = result.collectionID, let podcast = result.directoryPodcast {
                    podcasts[id] = podcast
                }
            }
        }
        return .success(podcasts)
    }

    private static let lookupBatchSize = 150

    private func fetch(_ url: URL) async throws -> Result<Data, LoadingFailure> {
        do {
            let (data, response) = try await session.data(for: URLRequest(url: url))
            try Task.checkCancellation()
            guard let response = response as? HTTPURLResponse else {
                return .failure(.transport(.badServerResponse))
            }
            guard (200..<300).contains(response.statusCode) else {
                return .failure(.httpStatus(response.statusCode))
            }
            return .success(data)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled || Task.isCancelled {
            throw CancellationError()
        } catch let error as URLError {
            return .failure(.transport(error.code))
        } catch {
            return .failure(.transport(.unknown))
        }
    }
}

private struct Response: Decodable {
    let results: [Result]

    struct Result: Decodable {
        let collectionID: Int?
        let collectionName: String?
        let artistName: String?
        let artworkURL600: String?
        let artworkURL100: String?
        let feedURL: String?
        let releaseDate: String?
        let genres: [String]?
        let primaryGenreName: String?

        enum CodingKeys: String, CodingKey {
            case collectionID = "collectionId"
            case collectionName
            case artistName
            case artworkURL600 = "artworkUrl600"
            case artworkURL100 = "artworkUrl100"
            case feedURL = "feedUrl"
            case releaseDate
            case genres, primaryGenreName
        }

        var directoryPodcast: DirectoryPodcast? {
            guard let title = collectionName?.nonEmpty,
                  let rawFeedURL = feedURL,
                  let feedURL = FeedURLNormalizer.normalize(rawFeedURL)
            else {
                return nil
            }
            var seenGenres = Set<String>()
            let genres: [String] = self.genres ?? primaryGenreName.map { [$0] } ?? []
            let categories: [PodcastCategory] = genres.compactMap { genre in
                guard let name = genre.nonEmpty,
                      name.caseInsensitiveCompare("Podcasts") != .orderedSame,
                      seenGenres.insert(name.lowercased()).inserted
                else { return nil }
                return PodcastCategory(name: name)
            }
            return DirectoryPodcast(
                title: title,
                author: artistName?.nonEmpty,
                artworkURL: artworkURL600.flatMap(URL.init(string:))
                    ?? artworkURL100.flatMap(URL.init(string:)),
                feedURL: feedURL,
                latestReleaseDate: releaseDate.flatMap { ISO8601DateFormatter().date(from: $0) },
                categories: categories
            )
        }
    }
}

// The legacy chart feed nests every value in `label`, and a single entry arrives as an object rather than an array.
private struct ChartResponse: Decodable {
    let feed: Feed

    struct Feed: Decodable {
        let entries: [Entry]

        enum CodingKeys: String, CodingKey {
            case entry
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let entries = try? container.decode([Entry].self, forKey: .entry) {
                self.entries = entries
            } else {
                entries = try container.decodeIfPresent(Entry.self, forKey: .entry).map { [$0] } ?? []
            }
        }
    }

    struct Entry: Decodable {
        let name: Label
        let artist: Label?
        let summary: Label?
        let id: Identifier

        enum CodingKeys: String, CodingKey {
            case name = "im:name"
            case artist = "im:artist"
            case summary, id
        }
    }

    struct Label: Decodable {
        let label: String
    }

    struct Identifier: Decodable {
        let attributes: Attributes

        struct Attributes: Decodable {
            let id: String

            enum CodingKeys: String, CodingKey {
                case id = "im:id"
            }
        }
    }
}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
