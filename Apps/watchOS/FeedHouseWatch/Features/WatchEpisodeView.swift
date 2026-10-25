import SwiftUI
import FeedHouseCore

struct WatchEpisodeView: View {
    let episodeID: EpisodeID
    let runtime: WatchRuntime
    let companion: WatchCompanion
    @Environment(WatchNavigation.self) private var navigation
    @State private var confirmsRemoval = false
    @State private var description = ""
    @State private var titleTruncated = false

    private var episode: StoredEpisode? { runtime.library.episode(id: episodeID) }

    var body: some View {
        Group {
            if let episode {
                // Header, then Play 12pt below it; actions 8pt apart (design 05/06).
                WatchPage(spacing: 8) {
                        WatchContentHeader(eyebrow: runtime.library.podcast(feedID: episodeID.feedID)?.title ?? "Podcast",
                                           title: episode.title, meta: meta(episode), titleLineLimit: 4,
                                           titleIdentifier: "watch.episode.title",
                                           onTruncationChange: { titleTruncated = $0 })
                            .padding(.bottom, 4)
                        primaryAction(episode)
                        downloadControls(episode)
                        // A clamped header title keeps Play on the first screen; the full title opens the description.
                        if titleTruncated {
                            Text(episode.title)
                                .font(WatchFont.title)
                                .fixedSize(horizontal: false, vertical: true)
                                .watchTextInset()
                                .padding(.top, 4)
                                .accessibilityHidden(true)
                        }
                        if !description.isEmpty {
                            Text(description)
                                .font(WatchFont.body)
                                .fixedSize(horizontal: false, vertical: true)
                                .watchTextInset()
                                .padding(.vertical, 4)
                                .accessibilityIdentifier("watch.episode.description")
                        }
                        Button(episode.isPlayed ? "Mark Unplayed" : "Mark Played",
                               systemImage: episode.isPlayed ? "arrow.counterclockwise" : "checkmark") {
                            Task { await navigation.setPlayed(episode, runtime: runtime) }
                        }
                        .buttonStyle(.watchSecondary)
                        .disabled(navigation.isWorking)
                        .accessibilityIdentifier("watch.episode.played")
                }
                .task(id: episodeID) {
                    // The library in memory leaves show notes out, so they are read on appearance.
                    description = Self.plainDescription(await runtime.library.episodeNotes(id: episodeID) ?? "")
                }
            } else {
                WatchStateMessage(title: "Episode unavailable", message: "This episode is no longer in your library.", symbol: "waveform")
            }
        }
        .watchHeader("Episode")
        .confirmationDialog("Remove this download from your Watch?", isPresented: $confirmsRemoval,
                            titleVisibility: .visible) {
            Button("Remove Download", role: .destructive) {
                Task { await navigation.removeDownload(episodeID, runtime: runtime) }
            }
        }
    }

    private func primaryAction(_ episode: StoredEpisode) -> some View {
        Button {
            Task {
                let onPhone = companion.session.isReachable
                if onPhone {
                    // A tap while a command is in flight is ignored. Otherwise the player opens at once on the
                    // chosen episode; never start both players, and if the phone can't take it, fall back to the Watch.
                    guard !companion.session.isCommandPending else { return }
                    navigation.path.append(.player)
                    await runtime.player.pause()
                    if await companion.selectOnPhone(episode.id) { return }
                    // Dropped because another command is in flight; nothing to do.
                    guard companion.session.commandError != nil else { return }
                    companion.session.clearCommandError()
                }
                await runtime.player.play(episode.id)
                if onPhone {
                    if runtime.player.error != nil || runtime.player.issue != nil, navigation.path.last == .player {
                        navigation.path.removeLast()
                    }
                } else {
                    guard navigation.path.last == .episode(episode.id) else { return }
                    if runtime.player.error == nil && runtime.player.issue == nil { navigation.path.append(.player) }
                }
            }
        } label: {
            Label("Play", systemImage: "play.fill")
        }
        .buttonStyle(.watchPrimary)
        // Without a download the Watch streams; offline it explains the block instead of disabling Play.
        .disabled(!companion.session.isReachable && runtime.player.isLoading)
        .accessibilityIdentifier("watch.episode.play")
    }

    private func meta(_ episode: StoredEpisode) -> String {
        let length = episode.progress > 0 || episode.isPlayed || episode.duration == nil
            ? WatchStyle.remaining(episode) : WatchStyle.minutes(episode.duration ?? 0)
        guard let date = episode.publicationDate else { return length }
        return "\(length) · \(date.formatted(.dateTime.month(.abbreviated).day()))"
    }

    @ViewBuilder
    private func downloadControls(_ episode: StoredEpisode) -> some View {
        if episode.download != nil {
            Button("Remove", systemImage: "trash", role: .destructive) {
                confirmsRemoval = true
            }
            .buttonStyle(.watchDestructive)
            .disabled(navigation.isWorking)
            .accessibilityIdentifier("watch.download.remove")
            Label("Downloaded on Watch", systemImage: "arrow.down.circle.fill")
                .font(WatchFont.metaMedium).foregroundStyle(WatchStyle.accent)
                .watchTextInset()
                .accessibilityIdentifier("watch.download.ready")
        } else {
            if let state = runtime.downloads.items[episode.id]?.state {
                switch state {
                case .queued, .downloading:
                    VStack(alignment: .leading, spacing: 2) {
                        if case .downloading(let progress) = state {
                            Text("Downloading · \(Int(progress * 100))%")
                            WatchProgressBar(value: progress)
                        } else {
                            Text("Waiting to download")
                        }
                    }
                    .font(WatchFont.meta).foregroundStyle(.secondary)
                    .watchTextInset()
                    Button("Cancel Download", systemImage: "xmark") { runtime.downloads.cancel(episode.id) }
                        .buttonStyle(.watchSecondary)
                        .accessibilityIdentifier("watch.download.cancel")
                case .failed(let failure):
                    // Attention color plus an explicit message, never color alone.
                    Text(failure.watchMessage).font(WatchFont.meta).foregroundStyle(WatchStyle.attention)
                        .fixedSize(horizontal: false, vertical: true)
                        .watchTextInset()
                        .accessibilityIdentifier("watch.download.error")
                    downloadButton(episode, retry: true)
                case .cancelled, .downloaded:
                    downloadButton(episode)
                }
            } else {
                downloadButton(episode)
            }
            Text("Download to listen without iPhone or internet.")
                .font(WatchFont.meta).foregroundStyle(.secondary)
                .watchTextInset()
        }
    }

    private func downloadButton(_ episode: StoredEpisode, retry: Bool = false) -> some View {
        Button(retry ? "Retry Download" : "Download", systemImage: "arrow.down.circle.fill") {
            runtime.downloads.start(episode)
        }
        .buttonStyle(.watchSecondary)
        .accessibilityIdentifier("watch.download.start")
    }

    private static func plainDescription(_ source: String) -> String {
        let paragraphs = source.replacingOccurrences(of: #"(?i)<(?:br\s*/?|/p|/div|/li|/h[1-6])\s*>"#,
                                                       with: "\n", options: .regularExpression)
        return RSSFeedText.decodeHTMLEntities(RSSFeedText.strippingTags(paragraphs))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
