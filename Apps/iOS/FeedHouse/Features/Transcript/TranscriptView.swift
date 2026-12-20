import FeedHouseCore
import SwiftUI

struct TranscriptView: View {
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(DownloadService.self) private var downloads
    @Environment(TranscriptService.self) private var transcripts

    let episodeID: EpisodeID
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    private let streamSizes = StreamSizes.shared
    @State private var viewModel = TranscriptViewModel()

    init(
        episodeID: EpisodeID,
        onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }
    ) {
        self.episodeID = episodeID
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    var body: some View {
        Group {
            if let episode = libraryStore.episode(id: episodeID) {
                content(episode)
            } else {
                ContentUnavailableView(
                    "Episode Unavailable",
                    systemImage: "waveform",
                    description: Text("This episode is no longer in your library.")
                )
            }
        }
        .navigationTitle("Transcript")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func content(_ episode: StoredEpisode) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(episode.title)
                        .font(.title)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("transcript.title")
                    let metadata = viewModel.metadata(
                        for: episode,
                        podcastTitle: libraryStore.podcast(feedID: episodeID.feedID)?.title
                    )
                    if !metadata.isEmpty {
                        Text(metadata)
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .padding(.top, 6)
                    }

                    if let document = transcripts.documents[episodeID] {
                        // A publisher's transcript timed on a file follows playback only while the audio is known to
                        // be that file; a transcript made on this iPhone was timed on the audio it was made from.
                        TranscriptParagraphList(
                            episodeID: episodeID,
                            paragraphs: viewModel.paragraphs(for: document),
                            isTimed: document.isOnDevice || streamSizes.check(episode).allowsTimedArtifacts,
                            viewModel: viewModel,
                            proxy: proxy
                        )
                        .padding(.top, 24)
                        TranscriptFooter(
                            description: viewModel.sourceDescription(document),
                            isOnDevice: document.isOnDevice,
                            onDiscard: { transcripts.discard(episodeID) }
                        )
                        .padding(.top, 12)
                    } else {
                        TranscriptStatusCard(
                            state: transcripts.state(for: episodeID),
                            hasPublisherTranscript: TranscriptLink.preferred(in: episode.transcripts) != nil,
                            isDownloaded: downloads.localURL(for: episodeID) != nil,
                            episodeID: episodeID,
                            onTranscribe: {
                                if let url = downloads.localURL(for: episodeID) {
                                    transcripts.transcribe(episode, audioURL: url)
                                }
                            },
                            onRetryPublisher: { transcripts.load(episode) },
                            onCancel: { transcripts.cancel(episodeID) }
                        )
                        .padding(.top, 24)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 16)
            }
            .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
            .background(Color(uiColor: .systemGroupedBackground))
        }
        .task(id: episodeID) {
            transcripts.show(episode)
        }
        .task(id: "\(episode.enclosureURL.absoluteString)|\(episode.fileTimelineSize ?? -1)|\(episode.download != nil)") {
            await streamSizes.prepare(episode)
        }
        .onChange(of: TranscriptLink.preferred(in: episode.transcripts)?.url) {
            transcripts.load(episode)
        }
        .onDisappear {
            transcripts.hide(episodeID)
        }
    }
}

/// Reads the playback clock on its own and hands the rows only the active index, so the rows rebuild when the
/// spoken paragraph changes rather than on every clock tick.
private struct TranscriptParagraphList: View {
    @Environment(PlayerProxy.self) private var player
    let episodeID: EpisodeID
    let paragraphs: [TranscriptSegment]
    /// False when the transcript's times don't belong to the audio: it is plain text, with no highlight and no seeking.
    let isTimed: Bool
    let viewModel: TranscriptViewModel
    let proxy: ScrollViewProxy
    @State private var didScrollToActive = false

    var body: some View {
        let activeIndex = isTimed ? viewModel.activeIndex(in: paragraphs, episodeID: episodeID, player: player) : nil
        TranscriptParagraphRows(episodeID: episodeID, paragraphs: paragraphs, isTimed: isTimed,
                                viewModel: viewModel, activeIndex: activeIndex)
            .equatable()
            .onAppear {
                guard !didScrollToActive, let activeIndex, activeIndex > 0 else { return }
                didScrollToActive = true
                proxy.scrollTo(activeIndex, anchor: .center)
            }
    }
}

private struct TranscriptParagraphRows: View, Equatable {
    @Environment(PlayerProxy.self) private var player
    let episodeID: EpisodeID
    let paragraphs: [TranscriptSegment]
    let isTimed: Bool
    let viewModel: TranscriptViewModel
    let activeIndex: Int?

    nonisolated static func == (lhs: TranscriptParagraphRows, rhs: TranscriptParagraphRows) -> Bool {
        // Paragraphs are grouped once per episode and cached, so the count stands in for comparing every one.
        lhs.episodeID == rhs.episodeID && lhs.activeIndex == rhs.activeIndex && lhs.isTimed == rhs.isTimed
            && lhs.paragraphs.count == rhs.paragraphs.count
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(paragraphs.enumerated()), id: \.offset) { index, paragraph in
                let active = activeIndex == index
                if isTimed {
                    Button {
                        viewModel.play(episodeID, from: paragraph, player: player)
                    } label: {
                        TranscriptParagraphRow(paragraph: paragraph, active: active)
                    }
                    .buttonStyle(.plain)
                    .id(index)
                    .accessibilityIdentifier("transcript.paragraph.\(index)")
                    .accessibilityValue(active ? "Playing" : "")
                    .accessibilityHint("Plays from here")
                } else {
                    TranscriptParagraphRow(paragraph: paragraph, active: false, showsTime: false)
                        .id(index)
                        .accessibilityIdentifier("transcript.paragraph.\(index)")
                }
            }
        }
        .padding(.vertical, 12)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 26, style: .continuous)
        )
        .padding(.horizontal, -4)
    }
}

private struct TranscriptParagraphRow: View {
    let paragraph: TranscriptSegment
    let active: Bool
    var showsTime = true

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(active ? Color.accentColor : .clear)
                .frame(width: 3)
                .padding(.leading, 20)
                .padding(.trailing, 16)
            VStack(alignment: .leading, spacing: 6) {
                if showsTime || paragraph.displaySpeaker != nil {
                    HStack(spacing: 6) {
                        if showsTime {
                            Text(PlaybackProgressFormat.time(paragraph.start))
                                .monospacedDigit()
                        }
                        if let speaker = paragraph.displaySpeaker {
                            Text(showsTime ? "· \(speaker)" : speaker)
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(active ? Color.accentColor : .secondary)
                }
                Text(paragraph.text)
                    .font(.title3)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 20)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

private struct TranscriptFooter: View {
    let description: String
    let isOnDevice: Bool
    let onDiscard: () -> Void

    var body: some View {
        HStack {
            Text(description)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if isOnDevice {
                Button("Transcribe Again", action: onDiscard)
                    .font(.footnote.weight(.semibold))
                    .accessibilityIdentifier("transcript.discard")
            }
        }
        .padding(.horizontal, 12)
    }
}

private struct TranscriptStatusCard: View {
    let state: TranscriptService.State
    let hasPublisherTranscript: Bool
    let isDownloaded: Bool
    let episodeID: EpisodeID
    let onTranscribe: () -> Void
    let onRetryPublisher: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch state {
            case .loadingPublisher:
                progress("Loading the publisher’s transcript…", fraction: nil, cancellable: false)
            case .preparingModel(let fraction):
                progress("Getting the speech model ready…", fraction: fraction, cancellable: true)
            case .transcribing(let fraction):
                progress("Transcribing on this iPhone…", fraction: fraction, cancellable: true)
            case .failed(let message):
                Text("Couldn’t get a transcript")
                    .font(.headline)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    if hasPublisherTranscript {
                        Button("Try Again", action: onRetryPublisher)
                            .buttonStyle(.bordered)
                    }
                    transcribeButton
                }
            case .idle:
                Text("No transcript yet")
                    .font(.headline)
                Text(idleMessage)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if isDownloaded {
                    transcribeButton
                } else {
                    EpisodeDownloadMenuItem(episodeID: episodeID)
                        .buttonStyle(.bordered)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 26, style: .continuous)
        )
        .padding(.horizontal, -4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("transcript.status")
    }

    private var idleMessage: String {
        isDownloaded
            ? "The publisher didn’t include one. FeedHouse can transcribe this episode on your iPhone — the audio never leaves the device. The first time, a speech model of up to about 650 MB is downloaded, so Wi‑Fi is best."
            : "The publisher didn’t include one. Download the episode to transcribe it on your iPhone."
    }

    @ViewBuilder
    private var transcribeButton: some View {
        if isDownloaded {
            Button("Transcribe on This iPhone", systemImage: "waveform", action: onTranscribe)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("transcript.transcribe")
        }
    }

    private func progress(_ title: String, fraction: Double?, cancellable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
            if let fraction {
                ProgressView(value: fraction)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if cancellable {
                Text("You can leave this screen; transcription continues while FeedHouse is open.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Cancel", role: .cancel, action: onCancel)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("transcript.cancel")
            }
        }
    }
}

#if DEBUG
#Preview("Transcript") {
    PreviewHost { context in
        NavigationStack {
            TranscriptView(episodeID: context.episode.id)
        }
    }
}

#Preview("Paragraph") {
    VStack(spacing: 0) {
        TranscriptParagraphRow(
            paragraph: TranscriptSegment(
                start: 2_172,
                end: 2_208,
                text: "Every ring is a year of weather written in wood. Wide rings mean rain; narrow ones mean the tree was waiting."
            ),
            active: false
        )
        TranscriptParagraphRow(
            paragraph: TranscriptSegment(
                start: 2_208,
                end: 2_251,
                text: "When a fir is attacked by beetles, it sends chemical signals through the soil.",
                speaker: "Host"
            ),
            active: true
        )
    }
    .background(Color(uiColor: .secondarySystemGroupedBackground))
}
#endif
