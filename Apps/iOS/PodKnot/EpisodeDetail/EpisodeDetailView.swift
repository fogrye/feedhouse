import Foundation
import PodKnotCore
import SwiftUI
import UIKit

struct EpisodeDetailView: View {
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(PlayerProxy.self) private var player

    let episodeID: EpisodeID
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    @State private var markingPlayedFailed = false
    @State private var showsNotes = false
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
        _showsNotes = State(initialValue: initiallyShowsNotes)
    }

    var body: some View {
        Group {
            if let episode {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        episodeHeader(episode)

                        Button {
                            primaryAction(for: episode)
                        } label: {
                            Text(primaryLabel(for: episode))
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 52)
                                .background(Color.accentColor, in: Capsule())
                                .contentShape(Capsule())
                        }
                        .accessibilityIdentifier("episode.play")
                        .buttonStyle(.plain)
                        .padding(.top, 22)

                        if let notes = episode.description, !notes.isEmpty {
                            aboutSection(notes)
                                .padding(.top, 16)
                        }

                        if episode.chapters.isEmpty {
                            chaptersUnavailable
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

    func episodeHeader(_ episode: StoredEpisode) -> some View {
        let metadata = metadata(for: episode).joined(separator: " · ")

        return VStack(alignment: .leading, spacing: 12) {
            NavigationLink {
                PodcastDetailView(
                    feedID: episode.id.feedID,
                    onPlaybackDockScroll: onPlaybackDockScroll
                )
            } label: {
                HStack(spacing: 12) {
                    episodeArtwork(episode)

                    VStack(alignment: .leading, spacing: 2) {
                        if let podcastTitle = podcast?.title, !podcastTitle.isEmpty {
                            Text(podcastTitle)
                                .font(.subheadline.weight(.semibold))
                        }
                        if let author = podcast?.author ?? episode.author, !author.isEmpty {
                            Text(author)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(.plain)

            Text(episode.title)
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

    func episodeArtwork(_ episode: StoredEpisode) -> some View {
        ArtworkView(
            url: episode.artworkURL ?? podcast?.artworkURL,
            size: 40,
            accessibilityLabel: "Artwork for \(episode.title)"
        )
    }

    func aboutSection(_ notes: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("ABOUT THIS EPISODE")
            aboutCard(notes)
                .padding(.horizontal, -4)
        }
    }

    func aboutCard(_ notes: String) -> some View {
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
    }

    @ViewBuilder
    func chapterSection(for episode: StoredEpisode) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("CHAPTERS")

            VStack(spacing: 0) {
                ForEach(Array(episode.chapters.enumerated()), id: \.offset) { index, chapter in
                    let active = activeChapterIndex(for: episode) == index
                    Button {
                        play(episode, from: chapter)
                    } label: {
                        ZStack(alignment: .leading) {
                            if active {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.accentColor.opacity(0.12))
                                    .padding(.horizontal, 8)
                                Color.accentColor
                                    .frame(width: 3, height: 20)
                                    .padding(.leading, 8)
                            }

                            HStack(alignment: .center, spacing: 10) {
                                Text(PlaybackProgressFormat.time(chapter.startTime))
                                    .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                                    .frame(width: chapterTimestampWidth, alignment: .leading)
                                Text(chapter.title)
                                    .foregroundStyle(.primary)
                                    .lineLimit(3)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                if active {
                                    Text("Playing")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 36)
                        .padding(.vertical, 6)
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

    var chaptersUnavailable: some View {
        Text("Chapters and transcript aren’t available for this episode.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("episode.noChapters")
    }

    func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
    }

    func primaryLabel(for episode: StoredEpisode) -> String {
        if isCurrent(episode), player.playback.state == .playing {
            "Pause Episode"
        } else if isPlayed(episode) {
            "Play Again"
        } else if episode.progress > 0
            || (player.clock.identity?.episodeID == episode.id && player.clock.position > 0) {
            "Resume Episode"
        } else {
            "Play Episode"
        }
    }

    func primaryAction(for episode: StoredEpisode) {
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
