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

        do {
            let (data, response) = try await session.data(for: URLRequest(url: components.url!))
            try Task.checkCancellation()
            guard let response = response as? HTTPURLResponse else {
                return .failure(.transport(.badServerResponse))
            }
            guard (200..<300).contains(response.statusCode) else {
                return .failure(.httpStatus(response.statusCode))
            }

            let decoded: Response
            do {
                decoded = try JSONDecoder().decode(Response.self, from: data)
            } catch {
                return .failure(.decoding)
            }

            let dateFormatter = ISO8601DateFormatter()
            let results = decoded.results.compactMap { result -> DirectoryPodcast? in
                guard let title = result.collectionName?.nonEmpty,
                      let rawFeedURL = result.feedURL,
                      let feedURL = FeedURLNormalizer.normalize(rawFeedURL)
                else {
                    return nil
                }
                var seenGenres = Set<String>()
                let genres: [String] = result.genres ?? result.primaryGenreName.map { [$0] } ?? []
                let categories: [PodcastCategory] = genres.compactMap { genre in
                    guard let name = genre.nonEmpty,
                          name.caseInsensitiveCompare("Podcasts") != .orderedSame,
                          seenGenres.insert(name.lowercased()).inserted
                    else { return nil }
                    return PodcastCategory(name: name)
                }
                return DirectoryPodcast(
                    title: title,
                    author: result.artistName?.nonEmpty,
                    artworkURL: result.artworkURL600.flatMap(URL.init(string:))
                        ?? result.artworkURL100.flatMap(URL.init(string:)),
                    feedURL: feedURL,
                    latestReleaseDate: result.releaseDate.flatMap(dateFormatter.date(from:)),
                    categories: categories
                )
            }
            return results.isEmpty ? .noResults : .success(results)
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
        let collectionName: String?
        let artistName: String?
        let artworkURL600: String?
        let artworkURL100: String?
        let feedURL: String?
        let releaseDate: String?
        let genres: [String]?
        let primaryGenreName: String?

        enum CodingKeys: String, CodingKey {
            case collectionName
            case artistName
            case artworkURL600 = "artworkUrl600"
            case artworkURL100 = "artworkUrl100"
            case feedURL = "feedUrl"
            case releaseDate
            case genres, primaryGenreName
        }
    }
}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
