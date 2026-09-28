import SwiftUI
import PodKnotCore

struct WatchHomeView: View {
    let runtime: WatchRuntime
    private var continuing: [StoredEpisode] {
        runtime.library.snapshot.episodes.filter { !$0.isPlayed && $0.progress > 0 }
            .sorted { ($0.lastListenedAt ?? .distantPast) > ($1.lastListenedAt ?? .distantPast) }
    }

    private var releases: [StoredEpisode] {
        RecentEpisodeRules.newestFirst(runtime.library.snapshot.episodes)
            .map(\.element).filter { !$0.isPlayed && $0.progress == 0 }
    }

    var body: some View {
        List {
            if runtime.library.snapshot.podcasts.isEmpty {
                WatchEmptyState(title: "Your podcasts, here", message: "Open PodKnot on your iPhone to sync your followed podcasts. Download episodes here to listen without your phone.", symbol: "waveform")
                    .listRowBackground(Color.clear)
            } else {
                if !continuing.isEmpty {
                    Section("Continue Listening") {
                        ForEach(continuing.prefix(10), id: \.id) { episode in
                            episodeLink(episode)
                        }
                    }
                }
                if !releases.isEmpty {
                    Section("New Releases") {
                        ForEach(releases.prefix(12), id: \.id) { episode in
                            episodeLink(episode)
                        }
                    }
                }
                if continuing.isEmpty && releases.isEmpty {
                    Text("All caught up").foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
            }
            NavigationLink(value: WatchRoute.library) {
                Label("Library", systemImage: "square.stack")
            }
            .accessibilityIdentifier("watch.library")
        }
        .listStyle(.carousel)
        .navigationTitle("Home")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: WatchRoute.player) {
                    Image(systemName: "waveform")
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Now Playing")
                .accessibilityIdentifier("watch.nowPlaying")
            }
        }
    }

    private func episodeLink(_ episode: StoredEpisode) -> some View {
        NavigationLink(value: WatchRoute.episode(episode.id)) {
            WatchEpisodeRow(episode: episode,
                            podcastTitle: runtime.library.podcast(feedID: episode.id.feedID)?.title ?? "Podcast")
        }
        .listRowBackground(RoundedRectangle(cornerRadius: 14).fill(WatchStyle.card))
        .accessibilityIdentifier("watch.episode.\(episode.id.guid)")
    }
}

struct WatchLibraryView: View {
    let runtime: WatchRuntime
    @Environment(WatchNavigation.self) private var navigation

    var body: some View {
        List {
            NavigationLink(value: WatchRoute.downloads) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("On Watch").fontWeight(.medium)
                    Text("\(runtime.library.snapshot.downloads.count) episodes · Offline ready")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("watch.downloads")
            ForEach(runtime.library.libraryList.podcasts, id: \.feedID) { podcast in
                NavigationLink(value: WatchRoute.podcast(podcast.feedID)) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(podcast.title).lineLimit(3)
                        let count = runtime.library.snapshot.episodes.filter {
                            $0.id.feedID == podcast.feedID && !$0.isPlayed
                        }.count
                        Text(count == 0 ? "All caught up" : "\(count) unplayed episodes")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("watch.podcast.\(podcast.title)")
            }
            Button {
                Task { await navigation.perform { try await runtime.refresh() } }
            } label: {
                Label(navigation.isWorking ? "Refreshing…" : "Refresh Library", systemImage: "arrow.clockwise")
            }
            .disabled(navigation.isWorking)
            .accessibilityIdentifier("watch.refresh")
        }
        .listStyle(.carousel)
        .navigationTitle("Library")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct WatchPodcastView: View {
    let feedID: FeedID
    let runtime: WatchRuntime
    @Environment(WatchNavigation.self) private var navigation
    @State private var confirmsUnfollow = false

    var body: some View {
        List {
            let episodes = RecentEpisodeRules.newestFirst(runtime.library.snapshot.episodes)
                .map(\.element).filter { $0.id.feedID == feedID }
            if episodes.isEmpty {
                Text("No episodes yet. Refresh to check the feed.").foregroundStyle(.secondary)
            }
            ForEach(episodes, id: \.id) { episode in
                NavigationLink(value: WatchRoute.episode(episode.id)) {
                    WatchEpisodeRow(episode: episode, podcastTitle: podcastTitle, showsPodcast: false)
                }
                .accessibilityIdentifier("watch.episode.\(episode.id.guid)")
            }
            Button("Refresh Episodes", systemImage: "arrow.clockwise") {
                Task { await navigation.perform { try await runtime.refresh(feedID: feedID) } }
            }
            .disabled(navigation.isWorking)
            Button("Unfollow", role: .destructive) { confirmsUnfollow = true }
                .accessibilityIdentifier("watch.unfollow")
                .disabled(navigation.isWorking)
        }
        .listStyle(.carousel)
        .navigationTitle(podcastTitle)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Unfollow this podcast and remove its Watch downloads?", isPresented: $confirmsUnfollow,
                            titleVisibility: .visible) {
            Button("Unfollow", role: .destructive) {
                Task { await navigation.unfollow(feedID, runtime: runtime) }
            }
        }
    }

    private var podcastTitle: String {
        runtime.library.podcast(feedID: feedID)?.title ?? "Podcast"
    }
}

struct WatchDownloadsView: View {
    let runtime: WatchRuntime

    private var episodes: [StoredEpisode] {
        runtime.library.snapshot.episodes.filter {
            $0.download != nil || runtime.downloads.items[$0.id] != nil
        }
    }

    var body: some View {
        List {
            if episodes.isEmpty {
                WatchEmptyState(title: "Nothing downloaded", message: "Download an episode from your library before going offline.", symbol: "arrow.down.circle")
            }
            ForEach(episodes, id: \.id) { episode in
                NavigationLink(value: WatchRoute.episode(episode.id)) {
                    VStack(alignment: .leading, spacing: 4) {
                        WatchEpisodeRow(episode: episode,
                                        podcastTitle: runtime.library.podcast(feedID: episode.id.feedID)?.title ?? "Podcast")
                        if let item = runtime.downloads.items[episode.id] {
                            switch item.state {
                            case .downloading(let progress):
                                ProgressView(value: progress).tint(WatchStyle.accent)
                                Text("Downloading \(Int(progress * 100))%")
                                    .font(.caption2).foregroundStyle(.secondary)
                            case .queued: Text("Waiting to download").font(.caption2)
                            case .failed(let error): Text(error.watchMessage).font(.caption2).foregroundStyle(.orange)
                            case .cancelled: Text("Download cancelled").font(.caption2).foregroundStyle(.secondary)
                            case .downloaded: EmptyView()
                            }
                        }
                    }
                }
                .accessibilityIdentifier("watch.episode.\(episode.id.guid)")
            }
            if !episodes.isEmpty {
                Text("\(ByteCountFormatter.string(fromByteCount: runtime.downloads.storageSummary.downloadedBytes, countStyle: .file)) on Watch")
                    .font(.caption2).foregroundStyle(.secondary)
                Text("Downloaded episodes play without iPhone, Wi-Fi or cellular.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .listStyle(.carousel)
        .navigationTitle("On Watch")
        .navigationBarTitleDisplayMode(.inline)
    }
}
