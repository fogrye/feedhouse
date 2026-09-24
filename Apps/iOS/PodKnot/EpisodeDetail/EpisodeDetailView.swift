import Foundation
import PodKnotCore
import SwiftUI
import UIKit

struct EpisodeDetailView: View {
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(PlayerProxy.self) private var player
    @Environment(StudioDirectory.self) private var studioDirectory

    let episodeID: EpisodeID
    let initiallyShowsNotes: Bool
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    @State private var markingPlayedFailed = false
    @State private var pendingPlayedMutations: Set<EpisodeID> = []
    @AppStorage(DurationDisplayStyle.storageKey)
    private var durationDisplayStyleRawValue = DurationDisplayStyle.hoursMinutesSeconds.rawValue

    init(
        episodeID: EpisodeID,
        initiallyShowsNotes: Bool = false,
        onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }
    ) {
        self.episodeID = episodeID
        self.onPlaybackDockScroll = onPlaybackDockScroll
        self.initiallyShowsNotes = initiallyShowsNotes
    }

    var body: some View {
        Group {
            if let episode {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        episodeHeader(episode)
                        let time = primaryTime(for: episode)
                        let playing = isPlaying(episode)

                        Button {
                            primaryAction(for: episode)
                        } label: {
                            HStack(spacing: 12) {
                                Text(time)
                                    .font(.title3.weight(.medium))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                Spacer(minLength: 8)
                                Text(primaryButtonTitle(for: episode))
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(playing ? Color.primary : .white)
                                    .frame(minWidth: 108)
                                    .frame(height: 48)
                                    .padding(.horizontal, 12)
                                    .background(
                                        playing ? Color(uiColor: .systemGroupedBackground) : Color.accentColor,
                                        in: Capsule()
                                    )
                            }
                            .frame(maxWidth: .infinity)
                            .padding(16)
                            .background(
                                Color(uiColor: .secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        }
                        .accessibilityLabel(primaryLabel(for: episode))
                        .accessibilityValue(time)
                        .accessibilityIdentifier("episode.play")
                        .buttonStyle(.plain)
                        .padding(.top, 22)

                        if let notes = episode.description, !notes.isEmpty {
                            EpisodeAboutSection(notes: notes, initiallyShowsNotes: initiallyShowsNotes)
                                .padding(.top, 16)
                        }

                        if episode.chapters.isEmpty {
                            EpisodeChaptersUnavailable()
                                .padding(.top, 20)
                        } else {
                            chapterSection(for: episode)
                                .padding(.top, 10)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 2)
                    .padding(.bottom, 16)
                }
                .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
                .background(Color(uiColor: .systemGroupedBackground))
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            episodeActions(for: episode)
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .accessibilityLabel("More")
                        .accessibilityIdentifier("episode.more")
                    }
                }
            } else {
                ContentUnavailableView(
                    "Episode Unavailable",
                    systemImage: "waveform",
                    description: Text("This episode is no longer in your library.")
                )
                .navigationTitle("")
            }
        }
        .alert("Couldn’t Update Episode", isPresented: $markingPlayedFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
        .task(id: podcast?.author ?? episode?.author) {
            if let author = podcast?.author ?? episode?.author {
                studioDirectory.load(author: author)
            }
        }
    }
}

private extension EpisodeDetailView {
    var chapterTimestampWidth: CGFloat {
        durationDisplayStyleRawValue == DurationDisplayStyle.minutes.rawValue ? 58 : 70
    }

    var episode: StoredEpisode? {
        libraryStore.episode(id: episodeID)
    }

    var podcast: StoredPodcast? {
        libraryStore.podcast(feedID: episodeID.feedID)
    }
    func hasStudio(_ author: String) -> Bool {
        studioDirectory.podcasts(for: author, library: libraryStore.snapshot.podcasts).count > 1
    }

    func episodeHeader(_ episode: StoredEpisode) -> some View {
        EpisodeDetailHeader(
            title: episode.title,
            metadata: metadata(for: episode).joined(separator: " · ")
        ) {
            NavigationLink {
                PodcastDetailView(
                    feedID: episode.id.feedID,
                    onPlaybackDockScroll: onPlaybackDockScroll
                )
            } label: {
                ArtworkView(
                    url: episode.artworkURL ?? podcast?.artworkURL,
                    size: 40,
                    accessibilityLabel: "Artwork for \(episode.title)"
                )
            }
            .buttonStyle(.plain)
        } podcastName: {
            if let podcastTitle = podcast?.title, !podcastTitle.isEmpty {
                NavigationLink {
                    PodcastDetailView(
                        feedID: episode.id.feedID,
                        onPlaybackDockScroll: onPlaybackDockScroll
                    )
                } label: {
                    Text(podcastTitle)
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.plain)
            }
        } publisher: {
            if let author = podcast?.author ?? episode.author, !author.isEmpty {
                if hasStudio(author) {
                    NavigationLink {
                        StudioView(name: author, onPlaybackDockScroll: onPlaybackDockScroll)
                    } label: {
                        Text(author)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("episode.studio")
                } else {
                    Text(author)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }


    @ViewBuilder
    func chapterSection(for episode: StoredEpisode) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            EpisodeSectionLabel(title: "CHAPTERS")

            VStack(spacing: 0) {
                ForEach(Array(episode.chapters.enumerated()), id: \.offset) { index, chapter in
                    let active = activeChapterIndex(for: episode) == index
                    Button {
                        play(episode, from: chapter)
                    } label: {
                        ChapterRowContent(
                            chapter: chapter,
                            active: active,
                            layout: .episodeDetail(timestampWidth: chapterTimestampWidth)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("episode.chapter.\(index)")
                    .accessibilityValue(active ? "Playing" : "")

                    if index < episode.chapters.endIndex - 1 {
                        Divider()
                            .padding(.horizontal, 16)
                    }
                }
            }
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .padding(.horizontal, -4)
        }
    }


    func isPlaying(_ episode: StoredEpisode) -> Bool {
        isCurrent(episode) && player.playback.state == .playing
    }
    func hasProgress(_ episode: StoredEpisode) -> Bool {
        episode.progress > 0
            || (player.clock.identity?.episodeID == episode.id && player.clock.position > 0)
    }

    func primaryButtonTitle(for episode: StoredEpisode) -> String {
        if isPlaying(episode) {
            "Pause"
        } else if isPlayed(episode) {
            "Play again"
        } else if hasProgress(episode) {
            "Resume"
        } else {
            "Play"
        }
    }

    func primaryTime(for episode: StoredEpisode) -> String {
        let displayedDuration = isCurrent(episode) ? (player.playback.duration ?? episode.duration) : episode.duration
        guard let duration = displayedDuration, duration.isFinite, duration > 0 else { return "—" }
        if !isPlaying(episode) && (isPlayed(episode) || !hasProgress(episode)) {
            return "\(Int(ceil(duration / 60))) min"
        }
        let position = player.clock.identity?.episodeID == episode.id
            ? player.clock.position : episode.progress
        let remaining = max(0, duration - (position.isFinite ? position : 0))
        return "\(Int(ceil(remaining / 60))) min left"
    }

    func primaryLabel(for episode: StoredEpisode) -> String {
        if isCurrent(episode), player.playback.state == .playing {
            "Pause Episode"
        } else if isPlayed(episode) {
            "Play Again"
        } else if hasProgress(episode) {
            "Resume Episode"
        } else {
            "Play Episode"
        }
    }

    func primaryAction(for episode: StoredEpisode) {
        if isPlaying(episode) {
            player.togglePlayPause()
            return
        }
        if isPlayed(episode) {
            player.playEpisode(episode.id)
            return
        }
        guard isCurrent(episode) else {
            player.playEpisode(episode.id)
            return
        }

        switch player.playback.state {
        case .playing:
            player.togglePlayPause()
        case .paused, .buffering:
            player.resumePlayback()
        case .idle, .loading, .failed:
            player.playEpisode(episode.id)
        }
    }
    @ViewBuilder
    func episodeActions(for episode: StoredEpisode) -> some View {
        let isQueued = player.queue.contains { $0.episodeID == episode.id }

        if !isCurrent(episode) {
            Button {
                player.playNext(episode.id)
            } label: {
                Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            .accessibilityIdentifier("episode.playNext")

            if !isQueued {
                Button {
                    player.addToQueue(episode.id)
                } label: {
                    Label("Add to Queue", systemImage: "text.badge.plus")
                }
                .accessibilityIdentifier("episode.addToUpNext")
            }
        }

        let played = ProgressRules.isComplete(position: episode.progress, duration: episode.duration)
        Button {
            setPlayed(episode.id, isPlayed: !played)
        } label: {
            Label(
                played ? "Mark as Unplayed" : "Mark as Played",
                systemImage: played ? "arrow.counterclockwise" : "checkmark.circle"
            )
        }
        .accessibilityIdentifier(played ? "episode.markUnplayed" : "episode.markPlayed")
        .disabled(pendingPlayedMutations.contains(episode.id))

        NavigationLink {
            PodcastDetailView(
                feedID: episode.id.feedID,
                onPlaybackDockScroll: onPlaybackDockScroll
            )
        } label: {
            Label("View Podcast", systemImage: "mic")
        }

        if let author = podcast?.author ?? episode.author, hasStudio(author) {
            NavigationLink {
                StudioView(name: author, onPlaybackDockScroll: onPlaybackDockScroll)
            } label: {
                Label("View Studio", systemImage: "building.2")
            }
            .accessibilityIdentifier("episode.viewStudio")
        }
        if !isCurrent(episode), isQueued {
            Divider()

            Button(role: .destructive) {
                player.removeQueue(episode.id)
            } label: {
                Label("Remove from Queue", systemImage: "text.badge.minus")
            }
            .tint(.red)
            .accessibilityIdentifier("episode.removeFromUpNext")
        }
    }

    func setPlayed(_ episodeID: EpisodeID, isPlayed: Bool) {
        guard pendingPlayedMutations.insert(episodeID).inserted else { return }
        Task { @MainActor in
            defer { pendingPlayedMutations.remove(episodeID) }
            do {
                try await libraryStore.setPlayed(episodeID, isPlayed: isPlayed)
                if isPlayed {
                    player.removeQueue(episodeID)
                }
            } catch {
                markingPlayedFailed = true
            }
        }
    }

    func play(_ episode: StoredEpisode, from chapter: Chapter) {
        if player.prepared?.identity.episodeID == episode.id {
            player.seek(to: chapter.startTime)
        } else {
            player.playEpisode(episode.id)
        }
    }

    func activeChapterIndex(for episode: StoredEpisode) -> Int? {
        guard player.prepared?.identity.episodeID == episode.id,
              player.clock.identity?.episodeID == episode.id
        else {
            return nil
        }
        return episode.chapters.lastIndex { $0.startTime <= player.clock.position }
    }

    func isPlayed(_ episode: StoredEpisode) -> Bool {
        ProgressRules.isComplete(position: episode.progress, duration: episode.duration)
    }

    func isCurrent(_ episode: StoredEpisode) -> Bool {
        player.playback.identity?.episodeID == episode.id
    }

    func metadata(for episode: StoredEpisode) -> [String] {
        [
            episode.publicationDate?.formatted(date: .abbreviated, time: .omitted),
            episode.duration.map(PlaybackProgressFormat.time)
        ].compactMap { $0 }
    }
}

struct EpisodeDetailHeader<Artwork: View, PodcastName: View, Publisher: View>: View {
    let title: String
    let metadata: String
    @ViewBuilder let artwork: Artwork
    @ViewBuilder let podcastName: PodcastName
    @ViewBuilder let publisher: Publisher

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                artwork
                VStack(alignment: .leading, spacing: 2) {
                    podcastName
                    publisher
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Text(title)
                .font(.title3.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("episode.detail.title")

            if !metadata.isEmpty {
                Text(metadata)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct EpisodeSectionLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
    }
}

struct EpisodeAboutSection: View {
    let notes: String
    @State private var showsNotes: Bool

    init(notes: String, initiallyShowsNotes: Bool = false) {
        self.notes = notes
        _showsNotes = State(initialValue: initiallyShowsNotes)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            EpisodeSectionLabel(title: "ABOUT THIS EPISODE")
            VStack(alignment: .leading, spacing: 12) {
                EpisodeNotesText(notes: notes, accessibilityIdentifier: "episode.notes")
                    .lineLimit(showsNotes ? nil : 4)
                    .fixedSize(horizontal: false, vertical: showsNotes)
                    .textSelection(.enabled)
                Button(showsNotes ? "Show less" : "Show more") {
                    showsNotes.toggle()
                }
                .font(.subheadline.weight(.semibold))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .onTapGesture {
                showsNotes.toggle()
            }
            .padding(.horizontal, -4)
        }
    }
}

struct EpisodeChaptersUnavailable: View {
    var body: some View {
        Text("Chapters and transcript aren’t available for this episode.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("episode.noChapters")
    }
}
