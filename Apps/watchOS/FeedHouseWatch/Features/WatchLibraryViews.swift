import SwiftUI
import FeedHouseCore

struct WatchHomeView: View {
    let runtime: WatchRuntime
    let companion: WatchCompanion

    /// Now Playing appears only while a session is loaded on the device that would play.
    private var hasSession: Bool {
        companion.showsPhone ? companion.session.remote?.episodeID != nil : runtime.player.episodeID != nil
    }

    var body: some View {
        let episodes = runtime.library.snapshot.episodes
        let continuing = WatchEpisodeList.continuing.episodes(episodes)
        let releases = WatchEpisodeList.newReleases.episodes(episodes)
        WatchPage {
            // Library comes first so it never sits below a long list of new episodes.
            NavigationLink(value: WatchRoute.library) {
                WatchIconRow(title: "Library", symbol: "books.vertical.fill")
                    .watchPlatter(singleLine: true)
            }
            .buttonStyle(.watchRow)
            .accessibilityIdentifier("watch.library")
            if runtime.library.snapshot.podcasts.isEmpty {
                WatchStateMessage(title: "Your podcasts, here", message: "Follow shows on iPhone and they sync here.",
                                  symbol: "waveform")
            } else if continuing.isEmpty && releases.isEmpty {
                Text("All caught up").font(WatchFont.meta).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            } else {
                section(.continuing, continuing)
                section(.newReleases, releases)
            }
        }
        .watchHeader("Home", showsBack: false)
        .toolbar {
            if hasSession {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink(value: WatchRoute.player) {
                        WatchGlassIcon(symbol: "waveform", tint: WatchStyle.accent)
                    }
                    .buttonStyle(.plain)
                    .watchTrailingBarItem()
                    .accessibilityLabel("Now Playing")
                    .accessibilityIdentifier("watch.nowPlaying")
                }
            }
        }
    }

    /// A short preview; the whole list is one tap away.
    @ViewBuilder
    private func section(_ list: WatchEpisodeList, _ episodes: [StoredEpisode]) -> some View {
        if !episodes.isEmpty {
            WatchSectionHeader(list.title)
            ForEach(episodes.prefix(list.homeLimit), id: \.id) { episodeLink($0) }
            if episodes.count > list.homeLimit {
                NavigationLink(value: WatchRoute.list(list)) {
                    WatchIconRow(title: "All \(episodes.count)", symbol: "list.bullet")
                        .watchPlatter(singleLine: true)
                }
                .buttonStyle(.watchRow)
                .accessibilityIdentifier("watch.more.\(list.rawValue)")
            }
        }
    }

    private func episodeLink(_ episode: StoredEpisode) -> some View {
        NavigationLink(value: WatchRoute.episode(episode.id)) {
            WatchEpisodeRow(episode: episode,
                            podcastTitle: runtime.library.podcast(feedID: episode.id.feedID)?.title ?? "Podcast",
                            showsDownloadBadge: false)
                .watchPlatter()
        }
        .buttonStyle(.watchRow)
        .accessibilityIdentifier("watch.episode.\(episode.id.guid)")
    }
}

/// Home's episode lists, each also shown whole on its own screen.
enum WatchEpisodeList: String, Hashable {
    case continuing, newReleases

    var title: String { self == .continuing ? "Continue Listening" : "New Releases" }
    var homeLimit: Int { self == .continuing ? 3 : 5 }

    func episodes(_ all: [StoredEpisode]) -> [StoredEpisode] {
        switch self {
        case .continuing:
            all.filter { !$0.isPlayed && $0.progress > 0 }
                .sorted { ($0.lastListenedAt ?? .distantPast) > ($1.lastListenedAt ?? .distantPast) }
        case .newReleases:
            RecentEpisodeRules.newestFirst(all).map(\.element).filter { !$0.isPlayed && $0.progress == 0 }
        }
    }
}

struct WatchEpisodeListView: View {
    let list: WatchEpisodeList
    let runtime: WatchRuntime

    var body: some View {
        WatchPage {
            ForEach(list.episodes(runtime.library.snapshot.episodes).prefix(50), id: \.id) { episode in
                NavigationLink(value: WatchRoute.episode(episode.id)) {
                    WatchEpisodeRow(episode: episode,
                                    podcastTitle: runtime.library.podcast(feedID: episode.id.feedID)?.title ?? "Podcast",
                                    showsDownloadBadge: false)
                        .watchPlatter()
                }
                .buttonStyle(.watchRow)
                .accessibilityIdentifier("watch.episode.\(episode.id.guid)")
            }
        }
        .watchHeader(list.title)
    }
}

struct WatchLibraryView: View {
    let runtime: WatchRuntime
    let companion: WatchCompanion
    @Environment(WatchNavigation.self) private var navigation

    var body: some View {
        WatchPage {
            NavigationLink(value: WatchRoute.downloads) {
                WatchTitleRow(title: "On Watch",
                              subtitle: "\(WatchStyle.count(runtime.library.snapshot.downloads.count, "episode")), offline")
                    .watchPlatter()
            }
            .buttonStyle(.watchRow)
            .accessibilityIdentifier("watch.downloads")
            ForEach(runtime.library.libraryList.podcasts, id: \.feedID) { podcast in
                NavigationLink(value: WatchRoute.podcast(podcast.feedID)) {
                    WatchTitleRow(title: podcast.title, subtitle: subtitle(for: podcast.feedID))
                        .watchPlatter()
                }
                .buttonStyle(.watchRow)
                .accessibilityIdentifier("watch.podcast.\(podcast.title)")
            }
            Button {
                Task {
                    await navigation.perform {
                        await companion.sync(force: true)
                        try await runtime.refresh(force: true)
                    }
                }
            } label: {
                WatchIconRow(title: navigation.isWorking ? "Refreshing…" : "Refresh Library", symbol: "arrow.clockwise")
                    .watchPlatter(singleLine: true)
            }
            .buttonStyle(.watchRow)
            .disabled(navigation.isWorking)
            .accessibilityIdentifier("watch.refresh")
        }
        .watchHeader("Library")
    }

    /// "New" follows the iPhone rule: unplayed episodes newer than the last one listened to.
    private func subtitle(for feedID: FeedID) -> String {
        let new = runtime.library.libraryList.recentUnplayedCountByFeed[feedID] ?? 0
        if new > 0 { return WatchStyle.count(new, "new episode") }
        let unplayed = runtime.library.snapshot.episodes.filter { $0.id.feedID == feedID && !$0.isPlayed }.count
        return unplayed == 0 ? "All caught up" : WatchStyle.count(unplayed, "unplayed episode")
    }
}

struct WatchPodcastView: View {
    let feedID: FeedID
    let runtime: WatchRuntime
    let companion: WatchCompanion
    @Environment(WatchNavigation.self) private var navigation

    private var episodes: [StoredEpisode] {
        RecentEpisodeRules.newestFirst(runtime.library.snapshot.episodes)
            .map(\.element).filter { $0.id.feedID == feedID }
    }

    var body: some View {
        let newIDs = newEpisodes
        WatchPage {
            // The name lives in the content header so it never truncates in the navigation bar.
            WatchContentHeader(eyebrow: "Podcast", title: podcastTitle, meta: meta(new: newIDs.count))
                .padding(.bottom, 4)
            if episodes.isEmpty {
                Text("No episodes yet. Refresh to check the feed.")
                    .font(WatchFont.meta).foregroundStyle(.secondary)
                    .watchTextInset()
            }
            ForEach(episodes, id: \.id) { episode in
                NavigationLink(value: WatchRoute.episode(episode.id)) {
                    WatchEpisodeRow(episode: episode, podcastTitle: podcastTitle, showsPodcast: false,
                                    isNew: newIDs.contains(episode.id))
                        .watchPlatter()
                }
                .buttonStyle(.watchRow)
                .accessibilityIdentifier("watch.episode.\(episode.id.guid)")
            }
            // The watch holds the iPhone's recent episodes; reaching the end pulls older ones a page at a time.
            if companion.session.isReachable, !companion.exhaustedFeeds.contains(feedID) {
                WatchLoadMoreRow(episodeCount: episodes.count) { await companion.loadMore(feedID) }
            }
            Button("Refresh Episodes", systemImage: "arrow.clockwise") {
                Task { await navigation.perform { try await runtime.refresh(feedID: feedID) } }
            }
            .buttonStyle(.watchSecondary)
            .padding(.top, 8)
            .disabled(navigation.isWorking)
        }
        .watchHeader()
    }

    private var podcastTitle: String {
        runtime.library.podcast(feedID: feedID)?.title ?? "Podcast"
    }

    private var newEpisodes: Set<EpisodeID> {
        let snapshot = runtime.library.snapshot
        return Set(RecentEpisodeRules.newEpisodes(snapshot.episodes, excluding: snapshot.scheduledEpisodeIDs)
            .lazy.filter { $0.id.feedID == feedID }.map(\.id))
    }

    private func meta(new: Int) -> String {
        let total = WatchStyle.count(episodes.count, "episode")
        if new > 0 { return "\(total) · \(new) new" }
        let unplayed = episodes.filter { !$0.isPlayed }.count
        return unplayed == 0 ? total : "\(total) · \(unplayed) unplayed"
    }
}

/// End of a podcast's list: a spinner that asks for older episodes whenever it scrolls into view. It asks again
/// when the count changes while it is still visible, and not after a failure, so a failed request never loops.
private struct WatchLoadMoreRow: View {
    let episodeCount: Int
    let load: () async -> Void
    @State private var isVisible = false

    var body: some View {
        ProgressView()
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .onScrollVisibilityChange { isVisible = $0 }
            .task(id: Trigger(isVisible: isVisible, episodeCount: episodeCount)) {
                if isVisible { await load() }
            }
            .accessibilityIdentifier("watch.loadMore")
    }

    private struct Trigger: Hashable {
        let isVisible: Bool
        let episodeCount: Int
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
        WatchPage {
            if episodes.isEmpty {
                WatchStateMessage(title: "Nothing downloaded",
                                  message: "Download an episode from your library before going offline.",
                                  symbol: "arrow.down.circle.fill")
            }
            ForEach(episodes, id: \.id) { episode in
                let state = runtime.downloads.items[episode.id]?.state
                NavigationLink(value: WatchRoute.episode(episode.id)) {
                    // Every row here is on the Watch, so the badge would be redundant.
                    WatchEpisodeRow(episode: episode,
                                    podcastTitle: runtime.library.podcast(feedID: episode.id.feedID)?.title ?? "Podcast",
                                    showsDownloadBadge: false,
                                    status: state?.watchRowStatus)
                        .watchPlatter()
                }
                .buttonStyle(.watchRow)
                .accessibilityIdentifier("watch.episode.\(episode.id.guid)")
                // Attention color plus an explicit message, never color alone; Retry stays secondary.
                if case .failed = state {
                    Button("Retry Download", systemImage: "arrow.down.circle.fill") {
                        runtime.downloads.start(episode)
                    }
                    .buttonStyle(.watchSecondary)
                    .padding(.top, 2)
                    .accessibilityIdentifier("watch.download.retry.\(episode.id.guid)")
                }
            }
            if !episodes.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(ByteCountFormatter.string(fromByteCount: runtime.downloads.storageSummary.downloadedBytes, countStyle: .file)) on Watch")
                    Text("Downloaded episodes play without iPhone, Wi-Fi or cellular.")
                }
                .font(WatchFont.meta).foregroundStyle(.secondary)
                .watchTextInset()
                .padding(.top, 8)
            }
        }
        .watchHeader("On Watch")
    }
}
