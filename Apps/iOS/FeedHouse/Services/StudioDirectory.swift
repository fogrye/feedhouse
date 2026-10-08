import Foundation
import Observation
import FeedHouseCore

@MainActor
@Observable
final class StudioDirectory {
    private let client: PodcastDirectoryClient
    private var matchesByAuthor: [String: [DirectoryPodcast]] = [:]
    private var loadingAuthors: Set<String> = []

    init(client: PodcastDirectoryClient) {
        self.client = client
    }

    func podcasts(for author: String, library: [StoredPodcast]) -> [DirectoryPodcast] {
        let key = author.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return [] }
        var found: [DirectoryPodcast] = []
        var indicesByURL: [URL: Int] = [:]
        for podcast in matchesByAuthor[key] ?? [] {
            if let index = indicesByURL[podcast.feedURL] {
                if (podcast.latestReleaseDate ?? .distantPast) >
                    (found[index].latestReleaseDate ?? .distantPast) {
                    found[index] = podcast
                }
            } else {
                indicesByURL[podcast.feedURL] = found.count
                found.append(podcast)
            }
        }
        for podcast in library where
            podcast.author?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key {
            if indicesByURL[podcast.effectiveURL] == nil {
                indicesByURL[podcast.effectiveURL] = found.count
                found.append(DirectoryPodcast(
                    title: podcast.title,
                    author: podcast.author,
                    artworkURL: podcast.artworkURL,
                    feedURL: podcast.effectiveURL
                ))
            }
        }
        return found
    }

    func load(author: String) {
        let name = author.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = name.lowercased()
        guard !key.isEmpty, matchesByAuthor[key] == nil, loadingAuthors.insert(key).inserted else { return }
        let client = client
        Task { [weak self] in
            defer { self?.loadingAuthors.remove(key) }
            do {
                let outcome = try await client.search(
                    query: name,
                    country: Locale.current.region?.identifier ?? "US",
                    limit: 200
                )
                guard let self else { return }
                switch outcome {
                case .success(let podcasts):
                    self.matchesByAuthor[key] = podcasts.filter {
                        $0.author?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key
                    }
                case .noResults:
                    self.matchesByAuthor[key] = []
                case .failure:
                    break
                }
            } catch {
                // A failed directory lookup cannot establish additional podcasts.
            }
        }
    }
}
