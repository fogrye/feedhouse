import Foundation
import FeedHouseCore
import SwiftUI
import UIKit

struct EpisodeDetailView: View {
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(PlayerProxy.self) private var player
    @Environment(StudioDirectory.self) private var studioDirectory
    @Environment(EpisodeActions.self) private var episodeActions
    @Environment(UpNextPlanner.self) private var planner

    let episodeID: EpisodeID
    let initiallyShowsNotes: Bool
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    private let streamSizes = StreamSizes.shared
    @State private var viewModel = EpisodeDetailViewModel()
    /// Read on appearance: the library in memory leaves show notes out.
    @State private var notes: String?
    /// Chapters from the episode's `<podcast:chapters>` file, used when the feed has none inline.
    @State private var loadedChapters: [Chapter] = []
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
            if let episode = libraryStore.episode(id: episodeID) {
                // Chapters timed on a file show only while the audio that would play is known to be that file.
                let chapters = streamSizes.check(episode).allowsTimedArtifacts
                    ? ChaptersStore.effectiveChapters(of: episode, loaded: loadedChapters) : []
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        episodeHeader(episode)
                        EpisodePrimaryButton(episode: episode, viewModel: viewModel)
                            .padding(.top, 22)

                        if let notes, !notes.isEmpty {
                            EpisodeAboutSection(notes: notes, initiallyShowsNotes: initiallyShowsNotes)
                                .padding(.top, 16)
                        }

                        if chapters.isEmpty {
                            EpisodeChaptersUnavailable()
                                .padding(.top, 20)
                        } else {
                            EpisodeChapterSection(
                                episode: episode,
                                chapters: chapters,
                                viewModel: viewModel,
                                timestampWidth: chapterTimestampWidth
                            )
                            .padding(.top, 10)
                        }

                        NavigationLink {
                            TranscriptView(episodeID: episode.id, onPlaybackDockScroll: onPlaybackDockScroll)
                        } label: {
                            EpisodeTranscriptLinkLabel()
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("episode.transcript")
                        .padding(.top, 16)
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
        .task(id: episodeID) {
            notes = await libraryStore.episodeNotes(id: episodeID)
        }
        .task(id: streamSizeTaskID) {
            if let episode = libraryStore.episode(id: episodeID) { await streamSizes.prepare(episode) }
        }
        .task(id: libraryStore.episode(id: episodeID)?.chaptersURL) {
            guard let episode = libraryStore.episode(id: episodeID), !episode.hasFeedChapters,
                  episode.chaptersURL != nil else {
                loadedChapters = []
                return
            }
            loadedChapters = ChaptersStore.shared.cachedChapters(for: episode) ?? []
            loadedChapters = await ChaptersStore.shared.chapters(for: episode)
        }
        .alert("Couldn’t Update Episode", isPresented: $viewModel.markingPlayedFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
        .task(id: podcast?.author ?? libraryStore.episode(id: episodeID)?.author) {
            if let author = podcast?.author ?? libraryStore.episode(id: episodeID)?.author {
                studioDirectory.load(author: author)
            }
        }
    }
}

private extension EpisodeDetailView {
    /// Changes when the length of the episode's stream may be needed: its address, its file timeline, or a download.
    var streamSizeTaskID: String {
        guard let episode = libraryStore.episode(id: episodeID) else { return "" }
        return "\(episode.enclosureURL.absoluteString)|\(episode.fileTimelineSize ?? -1)|\(episode.download != nil)"
    }

    var chapterTimestampWidth: CGFloat {
        EpisodeChapterCard.timestampWidth(styleRawValue: durationDisplayStyleRawValue)
    }
    var podcast: StoredPodcast? {
        libraryStore.podcast(feedID: episodeID.feedID)
    }


    func episodeHeader(_ episode: StoredEpisode) -> some View {
        EpisodeDetailHeader(
            title: episode.title,
            metadata: viewModel.metadata(for: episode).joined(separator: " · ")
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
                if viewModel.hasStudio(author, directory: studioDirectory, library: libraryStore) {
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
    func episodeActions(for episode: StoredEpisode) -> some View {
        let isQueued = player.queue.contains { $0.episodeID == episode.id }

        if !viewModel.isCurrent(episode, player: player) {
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

        Button {
            planner.startCatchUp(feedID: episode.id.feedID, from: episode.publicationDate ?? .distantPast)
        } label: {
            Label("Catch Up from Here", systemImage: "text.line.last.and.arrowtriangle.forward")
        }
        .accessibilityIdentifier("episode.catchUpFromHere")

        let played = episode.isPlayed
        Button {
            viewModel.setPlayed(episode.id, isPlayed: !played, actions: episodeActions)
        } label: {
            Label(
                played ? "Mark as Unplayed" : "Mark as Played",
                systemImage: played ? "arrow.counterclockwise" : "checkmark.circle"
            )
        }
        .accessibilityIdentifier(played ? "episode.markUnplayed" : "episode.markPlayed")
        .disabled(episodeActions.pendingPlayedMutations.contains(episode.id))

        EpisodeDownloadMenuItem(episodeID: episode.id)

        NavigationLink {
            PodcastDetailView(
                feedID: episode.id.feedID,
                onPlaybackDockScroll: onPlaybackDockScroll
            )
        } label: {
            Label("View Podcast", systemImage: "mic")
        }

        if let author = podcast?.author ?? episode.author,
           viewModel.hasStudio(author, directory: studioDirectory, library: libraryStore) {
            NavigationLink {
                StudioView(name: author, onPlaybackDockScroll: onPlaybackDockScroll)
            } label: {
                Label("View Studio", systemImage: "building.2")
            }
            .accessibilityIdentifier("episode.viewStudio")
        }
        if !viewModel.isCurrent(episode, player: player), isQueued {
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

}

/// Reads the playback clock on its own so clock ticks re-render only the button, not the whole page.
private struct EpisodePrimaryButton: View {
    @Environment(PlayerProxy.self) private var player
    let episode: StoredEpisode
    let viewModel: EpisodeDetailViewModel

    var body: some View {
        let time = viewModel.primaryTime(for: episode, player: player)
        let playing = viewModel.isPlaying(episode, player: player)

        Button {
            viewModel.primaryAction(for: episode, player: player)
        } label: {
            HStack(spacing: 12) {
                Text(time)
                    .font(.title3.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                Text(viewModel.primaryButtonTitle(for: episode, player: player))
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
                in: Capsule(style: .continuous)
            )
            .contentShape(Capsule(style: .continuous))
        }
        .accessibilityLabel(viewModel.primaryLabel(for: episode, player: player))
        .accessibilityValue(time)
        .accessibilityIdentifier("episode.play")
        .buttonStyle(.plain)
    }
}

/// Resolves the active chapter on each clock tick; the list below gets only the index, so it rebuilds when the
/// chapter changes, not twice a second.
private struct EpisodeChapterSection: View {
    @Environment(PlayerProxy.self) private var player
    let episode: StoredEpisode
    let chapters: [Chapter]
    let viewModel: EpisodeDetailViewModel
    let timestampWidth: CGFloat

    var body: some View {
        EpisodeChapterList(
            episode: episode,
            chapters: chapters,
            viewModel: viewModel,
            timestampWidth: timestampWidth,
            activeIndex: viewModel.activeChapterIndex(for: episode, chapters: chapters, player: player)
        )
    }
}

private struct EpisodeChapterList: View {
    @Environment(PlayerProxy.self) private var player
    let episode: StoredEpisode
    let chapters: [Chapter]
    let viewModel: EpisodeDetailViewModel
    let timestampWidth: CGFloat
    let activeIndex: Int?

    var body: some View {
        EpisodeChapterCard(
            chapters: chapters,
            timestampWidth: timestampWidth,
            madeFromTranscriptNote: episode.hasFeedChapters || chapters != episode.chapters
                ? nil : Self.note(for: episode.generatedChaptersOrigin),
            activeIndex: activeIndex,
            adMarks: player.prepared?.identity.episodeID == episode.id ? player.prepared?.adMarks ?? [] : [],
            duration: episode.duration,
            onSelect: { viewModel.play(episode, from: $0, player: player) }
        )
        .equatable()
    }

    /// Who made chapters the feed doesn't have, for the note under the card.
    private static func note(for origin: ChapterOrigin?) -> String {
        if case .cloud(let model) = origin { return "Made by \(model) from the transcript" }
        return "Made on this iPhone from the transcript"
    }
}

/// The chapters card on episode details and on the podcast preview's episode page. Rows are buttons only when
/// `onSelect` is set. Equatable because it sits under the clock-reading chapter section; the action only
/// uses the episode's ID, so a skipped rebuild never leaves it stale.
struct EpisodeChapterCard: View, Equatable {
    static func timestampWidth(styleRawValue: String) -> CGFloat {
        styleRawValue == DurationDisplayStyle.minutes.rawValue ? 58 : 70
    }

    let chapters: [Chapter]
    let timestampWidth: CGFloat
    /// The feed has none, so these were made from the transcript; this note under the card says by what.
    var madeFromTranscriptNote: String?
    var activeIndex: Int?
    /// Promotion sections of this episode, known only while it is the one the player has open.
    var adMarks: [AdMark] = []
    var duration: TimeInterval?
    var onSelect: ((Chapter) -> Void)?

    /// Whether rows are selectable is fixed per call site, so only what the card shows is compared.
    nonisolated static func == (lhs: EpisodeChapterCard, rhs: EpisodeChapterCard) -> Bool {
        lhs.chapters == rhs.chapters && lhs.timestampWidth == rhs.timestampWidth
            && lhs.madeFromTranscriptNote == rhs.madeFromTranscriptNote && lhs.activeIndex == rhs.activeIndex
            && lhs.adMarks == rhs.adMarks && lhs.duration == rhs.duration
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            EpisodeSectionLabel(title: "CHAPTERS")

            VStack(spacing: 0) {
                ForEach(Array(chapters.enumerated()), id: \.offset) { index, chapter in
                    let active = activeIndex == index
                    let row = ChapterRowContent(
                        chapter: chapter,
                        active: active,
                        layout: .episodeDetail(timestampWidth: timestampWidth),
                        ad: ChapterAdLabel.summary(chapters: chapters, index: index, duration: duration, marks: adMarks)
                    )
                    if let onSelect {
                        Button {
                            onSelect(chapter)
                        } label: {
                            row
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("episode.chapter.\(index)")
                        .accessibilityValue(active ? "Playing" : "")
                    } else {
                        row
                    }

                    if index < chapters.endIndex - 1 {
                        Divider()
                            .padding(.horizontal, 16)
                    }
                }
            }
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 26, style: .continuous)
            )
            .padding(.horizontal, -4)

            if let madeFromTranscriptNote {
                Text(madeFromTranscriptNote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .accessibilityIdentifier("episode.chapters.madeFromTranscript")
            }
        }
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
                in: RoundedRectangle(cornerRadius: 26, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .onTapGesture {
                showsNotes.toggle()
            }
            .padding(.horizontal, -4)
        }
    }
}

struct EpisodeChaptersUnavailable: View {
    var body: some View {
        Text("Chapters aren’t available for this episode.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("episode.noChapters")
    }
}

/// Transcripts are being tried out, so the episode page links to them from a single row.
struct EpisodeTranscriptLinkLabel: View {
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "text.quote")
                .foregroundStyle(.tint)
            Text("Transcript")
                .font(.body.weight(.semibold))
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(16)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 26, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .padding(.horizontal, -4)
    }
}

#if DEBUG
#Preview("Episode Detail") {
    PreviewHost { context in
        NavigationStack {
            EpisodeDetailView(episodeID: context.episode.id)
        }
    }
}

#Preview("Episode Header") {
    EpisodeDetailHeader(
        title: "Building a better listening experience",
        metadata: "Sep 28 · 42 min"
    ) {
        Image(systemName: "waveform")
            .font(.title)
            .frame(width: 40, height: 40)
    } podcastName: {
        Text("The Studio").font(.subheadline.weight(.semibold))
    } publisher: {
        Text("FeedHouse").font(.subheadline).foregroundStyle(.secondary)
    }
    .padding()
}

#Preview("Episode About") {
    EpisodeAboutSection(
        notes: "An in-depth conversation about making podcasts easier to discover and enjoy.",
        initiallyShowsNotes: true
    )
    .padding()
}

#Preview("No Chapters") {
    EpisodeChaptersUnavailable()
        .padding()
}
#endif
