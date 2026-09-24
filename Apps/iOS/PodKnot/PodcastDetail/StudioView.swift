import Observation
import PodKnotCore
import SwiftUI
import UIKit

struct StudioRoute: Hashable, Identifiable {
    let name: String
    var id: String { name }
}

@MainActor
@Observable
final class StudioDirectory {
    private let client: PodcastDirectoryClient
    private var matchesByAuthor: [String: [DirectoryPodcast]] = [:]
    private var loadingAuthors: Set<String> = []

    init() {
#if DEBUG
        if let scenario = UITestFixtureCatalog.currentScenario {
            client = UITestFixtureCatalog.directoryClient(for: scenario)
        } else {
            client = PodcastDirectoryClient()
        }
#else
        client = PodcastDirectoryClient()
#endif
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

struct StudioView: View {
    let name: String
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(StudioDirectory.self) private var studioDirectory
    @State private var titleMinY = CGFloat.infinity
    @State private var toolbarBottomY: CGFloat = 0

    init(
        name: String,
        onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }
    ) {
        self.name = name
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    private let columns = [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]

    var body: some View {
        let latestByURL = libraryStore.snapshot.podcasts.reduce(into: [URL: Date]()) { dates, podcast in
            guard let latestID = libraryStore.libraryList.latestEpisodeByFeed[podcast.feedID],
                  let date = libraryStore.episode(id: latestID)?.publicationDate
            else { return }
            dates[podcast.effectiveURL] = date
        }
        let podcasts = studioDirectory.podcasts(for: name, library: libraryStore.snapshot.podcasts).sorted {
            let firstDate = max($0.latestReleaseDate ?? .distantPast, latestByURL[$0.feedURL] ?? .distantPast)
            let secondDate = max($1.latestReleaseDate ?? .distantPast, latestByURL[$1.feedURL] ?? .distantPast)
            return firstDate == secondDate
                ? $0.title.localizedStandardCompare($1.title) == .orderedAscending
                : firstDate > secondDate
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(name)
                    .font(.largeTitle.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: {
                        titleMinY = $0
                    }
                    .accessibilityIdentifier("studio.title")
                Text("\(podcasts.count) \(podcasts.count == 1 ? "podcast" : "podcasts")")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .padding(.top, 12)
                    .accessibilityIdentifier("studio.count")

                LazyVGrid(columns: columns, alignment: .leading, spacing: 32) {
                    ForEach(podcasts, id: \.feedURL) { podcast in
                        NavigationLink {
                            if let followed = libraryStore.podcast(url: podcast.feedURL) {
                                PodcastDetailView(
                                    feedID: followed.feedID,
                                    onPlaybackDockScroll: onPlaybackDockScroll
                                )
                            } else {
                                StudioPodcastPreviewView(
                                    feedURL: podcast.feedURL,
                                    onPlaybackDockScroll: onPlaybackDockScroll
                                )
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                GeometryReader { geometry in
                                    ArtworkView(
                                        url: podcast.artworkURL,
                                        size: geometry.size.width,
                                        accessibilityLabel: "Artwork for \(podcast.title)"
                                    )
                                }
                                .aspectRatio(1, contentMode: .fit)
                                Text(podcast.title)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("studio.podcast.\(podcast.feedURL.absoluteString)")
                        .accessibilityLabel(podcast.title)
                    }
                }
                .padding(.top, 28)
            }
            .frame(maxWidth: 620, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 36)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(name)
                    .font(.headline)
                    .lineLimit(1)
                    .opacity(titleMinY < toolbarBottomY ? 1 : 0)
                    .accessibilityHidden(titleMinY >= toolbarBottomY)
                    .accessibilityIdentifier(
                        titleMinY < toolbarBottomY ? "studio.collapsedTitle" : "studio.collapsedTitle.hidden"
                    )
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: {
                        toolbarBottomY = $0
                    }
            }
        }
        .task(id: name) {
            studioDirectory.load(author: name)
        }
    }
}

private struct StudioPodcastPreviewView: View {
    let feedURL: URL
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @State private var outcome: FeedPreviewOutcome?
    @State private var destination: FeedRoute?
    private struct FeedRoute: Hashable, Identifiable {
        let id: FeedID
    }

    private let client: RSSClient

    init(feedURL: URL, onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void) {
        self.feedURL = feedURL
        self.onPlaybackDockScroll = onPlaybackDockScroll
#if DEBUG
        if let scenario = UITestFixtureCatalog.currentScenario {
            client = UITestFixtureCatalog.rssClient(for: scenario)
        } else {
            client = RSSClient()
        }
#else
        client = RSSClient()
#endif
    }

    var body: some View {
        Group {
            if let preview = outcome {
                switch preview {
                case .success(let podcast):
                    PodcastDetailView(
                        podcast: podcast,
                        onFollow: { feedID in destination = FeedRoute(id: feedID) },
                        onPlaybackDockScroll: onPlaybackDockScroll
                    )
                case .failure:
                    ContentUnavailableView {
                        Label("Couldn’t Load Podcast", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text("Try again to preview this podcast.")
                    } actions: {
                        Button("Try Again") {
                            outcome = nil
                            Task { await load() }
                        }
                    }
                }
            } else {
                ProgressView("Loading Podcast")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationDestination(item: $destination) { route in
            PodcastDetailView(feedID: route.id, onPlaybackDockScroll: onPlaybackDockScroll)
        }
        .task(id: feedURL) {
            await load()
        }
    }

    private func load() async {
        do {
            let result = try await client.preview(url: feedURL)
            guard !Task.isCancelled else { return }
            if case .success(let podcast) = result,
               let followed = libraryStore.podcast(url: podcast.requestedURL)
                    ?? libraryStore.podcast(url: podcast.effectiveURL) {
                destination = FeedRoute(id: followed.feedID)
            } else {
                outcome = result
            }
        } catch is CancellationError {
            return
        } catch {
            outcome = .failure(.transport(.unknown))
        }
    }
}
