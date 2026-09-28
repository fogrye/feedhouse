import SwiftUI
import PodKnotCore

struct WatchEpisodeView: View {
    let episodeID: EpisodeID
    let runtime: WatchRuntime
    let companion: WatchCompanion
    @Environment(WatchNavigation.self) private var navigation
    @State private var confirmsRemoval = false
    @State private var description = ""

    private var episode: StoredEpisode? { runtime.library.episode(id: episodeID) }

    var body: some View {
        Group {
            if let episode {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(runtime.library.podcast(feedID: episodeID.feedID)?.title ?? "Podcast")
                            .font(.caption).foregroundStyle(WatchStyle.accent)
                        Text(episode.title)
                            .font(.body.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("watch.episode.title")
                        Text(WatchStyle.remaining(episode))
                            .font(.caption).foregroundStyle(.secondary)
                        if let date = episode.publicationDate {
                            Text(date, style: .date).font(.caption2).foregroundStyle(.secondary)
                        }
                        downloadControls(episode)
                        primaryAction(episode)
                        Button(episode.isPlayed ? "Mark Unplayed" : "Mark Played",
                               systemImage: episode.isPlayed ? "arrow.counterclockwise" : "checkmark.circle") {
                            Task { await navigation.setPlayed(episode, runtime: runtime) }
                        }
                        .disabled(navigation.isWorking)
                        .accessibilityIdentifier("watch.episode.played")
                        if !description.isEmpty {
                            Text(description)
                                .font(.body)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("watch.episode.description")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                }
                .task(id: episode.description) {
                    description = Self.plainDescription(episode.description ?? "")
                }
            } else {
                WatchEmptyState(title: "Episode unavailable", message: "This episode is no longer in your library.", symbol: "waveform")
            }
        }
        .navigationTitle("Episode")
        .navigationBarTitleDisplayMode(.inline)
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
                if companion.session.isReachable {
                    // Never start both players. Leave the watch paused if the phone rejects selection.
                    await runtime.player.pause()
                    await companion.session.select(episode.id)
                    guard navigation.path.last == .episode(episode.id) else { return }
                    if companion.session.commandError == nil { navigation.path.append(.player) }
                    else { navigation.error = companion.session.commandError }
                } else {
                    await runtime.player.play(episode.id)
                    guard navigation.path.last == .episode(episode.id) else { return }
                    if runtime.player.error == nil { navigation.path.append(.player) }
                }
            }
        } label: {
            Label("Play", systemImage: "play.fill")
                .frame(maxWidth: .infinity, minHeight: 28)
        }
        .buttonStyle(.borderedProminent)
        .tint(WatchStyle.primary)
        .disabled(companion.session.isReachable
                  ? companion.session.isCommandPending
                  : episode.download == nil || runtime.player.isLoading)
        .accessibilityIdentifier("watch.episode.play")
    }

    @ViewBuilder
    private func downloadControls(_ episode: StoredEpisode) -> some View {
        if episode.download != nil {
            Label("Downloaded on Watch", systemImage: "checkmark.circle.fill")
                .font(.caption).foregroundStyle(WatchStyle.accent)
                .accessibilityIdentifier("watch.download.ready")
            Button("Remove Download", systemImage: "trash", role: .destructive) {
                confirmsRemoval = true
            }
            .disabled(navigation.isWorking)
            .accessibilityIdentifier("watch.download.remove")
        } else {
            if let state = runtime.downloads.items[episode.id]?.state {
                switch state {
                case .queued, .downloading:
                    if case .downloading(let progress) = state {
                        ProgressView(value: progress) {
                            Text("Downloading \(Int(progress * 100))%").font(.caption2)
                        }
                    } else {
                        ProgressView("Waiting to download")
                    }
                    Button("Cancel Download") { runtime.downloads.cancel(episode.id) }
                        .accessibilityIdentifier("watch.download.cancel")
                case .failed(let failure):
                    Text(failure.watchMessage).font(.footnote).foregroundStyle(.orange)
                        .accessibilityIdentifier("watch.download.error")
                    downloadButton(episode, retry: true)
                case .cancelled, .downloaded:
                    downloadButton(episode)
                }
            } else {
                downloadButton(episode)
            }
            Text("Download first to listen without iPhone or internet.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func downloadButton(_ episode: StoredEpisode, retry: Bool = false) -> some View {
        Button(retry ? "Retry Download" : "Download to Watch", systemImage: "arrow.down.circle") {
            runtime.downloads.start(episode)
        }
        .accessibilityIdentifier("watch.download.start")
    }

    private static func plainDescription(_ source: String) -> String {
        let paragraphs = source.replacingOccurrences(of: #"(?i)<(?:br\s*/?|/p|/div|/li|/h[1-6])\s*>"#,
                                                       with: "\n", options: .regularExpression)
        let text = paragraphs.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        return RSSFeedText.decodeHTMLEntities(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
