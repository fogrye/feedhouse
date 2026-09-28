import PodKnotCore
import SwiftUI
enum EpisodeRowState: Equatable, Sendable {
    case available
    case inProgress(progress: Double)
    case playing(progress: Double)
    case downloading(progress: Double)
    case downloaded
    case played
    case failed
    case storageBlocked
    case queued
    var key: String {
        switch self {
        case .available: "available"
        case .inProgress: "inProgress"
        case .playing: "playing"
        case .downloading: "downloading"
        case .downloaded: "downloaded"
        case .played: "played"
        case .failed: "failed"
        case .storageBlocked: "storageBlocked"
        case .queued: "queued"
        }
    }
    var accessibilityValue: String { key }
}
@MainActor
struct EpisodeRowPresentation {
    let state: EpisodeRowState
    let subtitle: String?
    init(
        episode: StoredEpisode,
        player: PlayerProxy,
        downloads: DownloadService,
        isQueued: Bool
    ) {
        let resolution = Self.resolve(
            episode: episode,
            player: player,
            downloads: downloads,
            isQueued: isQueued
        )
        state = resolution.state
        subtitle = resolution.subtitle
    }
    private typealias Resolution = (state: EpisodeRowState, subtitle: String?)
    private static func resolve(
        episode: StoredEpisode,
        player: PlayerProxy,
        downloads: DownloadService,
        isQueued: Bool
    ) -> Resolution {
        let duration = Self.duration(episode.duration)
        let isCurrent = player.playback.identity?.episodeID == episode.id
        if isCurrent, case .playing = player.playback.state {
            return currentResolution(episode: episode, player: player, duration: duration)
        }
        if let item = downloads.items[episode.id], case .downloading = item.state,
           let resolution = downloadResolution(
               episode: episode,
               downloads: downloads,
               duration: duration
           ) {
            return resolution
        }
        let position = player.clock.identity?.episodeID == episode.id
            ? player.clock.position
            : episode.progress
        if episode.isPlayed
            || (isCurrent && ProgressRules.isComplete(position: position, duration: episode.duration)) {
            return (.played, dateAndDuration(episode, duration))
        }
        if isCurrent {
            return currentResolution(episode: episode, player: player, duration: duration)
        }
        if isQueued {
            return (.queued, dateAndDuration(episode, duration))
        }
        if let resolution = downloadResolution(
            episode: episode,
            downloads: downloads,
            duration: duration
        ) {
            return resolution
        }
        if episode.download != nil {
            return (.downloaded, dateAndDuration(episode, duration))
        }
        return libraryState(episode, duration)
    }
    private static func currentResolution(
        episode: StoredEpisode,
        player: PlayerProxy,
        duration: TimeInterval?
    ) -> Resolution {
        let position = player.clock.identity?.episodeID == episode.id ? player.clock.position : episode.progress
        let fraction = fraction(position, duration: duration)
        switch player.playback.state {
        case .playing:
            return (.playing(progress: fraction), dateAndRemaining(episode, duration, position))
        case .failed:
            return (.failed, statusAndDate("Playback failed", episode, duration))
        default:
            return (.inProgress(progress: fraction), dateAndRemaining(episode, duration, position))
        }
    }
    private static func downloadResolution(
        episode: StoredEpisode,
        downloads: DownloadService,
        duration: TimeInterval?
    ) -> Resolution? {
        guard let item = downloads.items[episode.id] else { return nil }
        switch item.state {
        case .queued:
            return (.queued, dateAndDuration(episode, duration))
        case .downloading(let progress):
            return (.downloading(progress: clamped(progress)), dateAndDuration(episode, duration))
        case .downloaded:
            return (.downloaded, dateAndDuration(episode, duration))
        case .failed(.storageFull):
            return (.storageBlocked, statusAndDate("Storage full", episode, duration))
        case .failed:
            return (.failed, statusAndDate("Download failed", episode, duration))
        case .cancelled:
            return libraryState(episode, duration)
        }
    }
    private static func libraryState(
        _ episode: StoredEpisode,
        _ duration: TimeInterval?
    ) -> Resolution {
        if episode.isPlayed {
            return (.played, dateAndDuration(episode, duration))
        }
        if episode.progress > 0 {
            return (
                .inProgress(progress: fraction(episode.progress, duration: duration)),
                dateAndRemaining(episode, duration, episode.progress)
            )
        }
        return (.available, dateAndDuration(episode, duration))
    }
    private static func duration(_ value: TimeInterval?) -> TimeInterval? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }
    private static func clamped(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : 0
    }
    private static func fraction(_ position: TimeInterval, duration: TimeInterval?) -> Double {
        guard let duration else { return 0 }
        return clamped(position / duration)
    }
    private static func dateAndRemaining(
        _ episode: StoredEpisode, _ duration: TimeInterval?, _ position: TimeInterval
    ) -> String? {
        let remaining = duration.map { "\(Int(ceil(max(0, $0 - position) / 60))) min left" }
        return [episode.publicationDate.map { relativeDate($0) }, remaining]
            .compactMap { $0 }.joined(separator: " · ")
    }
    private static func statusAndDate(
        _ status: String, _ episode: StoredEpisode, _ duration: TimeInterval?
    ) -> String {
        [status, dateAndDuration(episode, duration)].compactMap { $0 }.joined(separator: " · ")
    }
    static func dateAndDuration(_ episode: StoredEpisode, _ duration: TimeInterval?) -> String? {
        let validDuration = Self.duration(duration)
        let values = [
            episode.publicationDate.map { relativeDate($0) },
            validDuration.map { "\(Int(ceil($0 / 60))) min" }
        ].compactMap { $0 }
        return values.isEmpty ? nil : values.joined(separator: " · ")
    }
    static func relativeDate(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}
enum EpisodeRowLayout: Equatable, Sendable {
    case edgeToEdge, compact
    var leading: CGFloat { self == .edgeToEdge ? 28 : 12 }
    var trailing: CGFloat { 8 }
    var height: CGFloat { self == .edgeToEdge ? 88 : 80 }
    var contentLeading: CGFloat { self == .edgeToEdge ? 96 : 80 }
    var progressBottom: CGFloat { self == .edgeToEdge ? 8 : 7 }
}
struct EpisodeRow: View {
    let title: String
    let subtitle: String?
    let artworkURL: URL?
    let state: EpisodeRowState
    let showsAction: Bool
    let layout: EpisodeRowLayout
    init(
        title: String,
        subtitle: String? = nil,
        artworkURL: URL? = nil,
        state: EpisodeRowState = .available,
        showsAction: Bool = true,
        layout: EpisodeRowLayout = .edgeToEdge
    ) {
        self.title = title
        self.subtitle = subtitle
        self.artworkURL = artworkURL
        self.state = state
        self.showsAction = showsAction
        self.layout = layout
    }
    var body: some View {
        HStack(spacing: 12) {
            if let artworkURL {
                ArtworkView(
                    url: artworkURL,
                    size: 56,
                    accessibilityLabel: "Artwork for \(title)"
                )
            }
            VStack(alignment: .leading, spacing: 4) {
                FadingMultilineText(title: title)
                if let subtitle, !subtitle.isEmpty {
                    HStack(spacing: 4) {
                        if state.isPlaying {
                            PlayingBarsView()
                        }
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(state.subtitleColor)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if showsAction {
                stateAction
                    .foregroundStyle(state.actionColor)
                    .frame(width: 44, height: 52)
            }
        }
        .padding(.leading, layout.leading)
        .padding(.trailing, layout.trailing)
        .frame(
            maxWidth: .infinity,
            minHeight: layout.height, maxHeight: layout.height,
            alignment: .leading
        )
        .overlay(alignment: .bottomLeading) {
            if let progress = state.progress {
                progressTrack(progress)
                    .padding(.leading, artworkURL == nil ? layout.leading : layout.contentLeading)
                    .padding(.trailing, showsAction ? layout.trailing + 56 : layout.trailing)
                    .padding(.bottom, layout.progressBottom)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityValue(rowAccessibilityValue)
    }
    private var rowAccessibilityValue: String {
        [state.accessibilityValue, subtitle, showsAction ? state.actionLabel : nil]
            .compactMap { $0 }
            .joined(separator: ", ")
    }
    private func progressTrack(_ progress: Double) -> some View {
        GeometryReader { proxy in
            Capsule()
                .fill(Color(uiColor: .tertiarySystemFill))
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: proxy.size.width * progress)
                }
        }
        .frame(height: 3)
    }
    @ViewBuilder
    private var stateAction: some View {
        VStack(spacing: 3) {
            Image(systemName: state.actionSymbol)
                .font(.system(size: 21, weight: .medium))
            if let caption = state.actionCaption {
                Text(caption)
                    .font(.system(size: 10))
            }
        }
        .accessibilityLabel(state.actionLabel)
    }
}
extension EpisodeRowState {
    var progress: Double? {
        switch self {
        case .inProgress(let progress), .playing(let progress), .downloading(let progress):
            progress.isFinite ? min(max(progress, 0), 1) : 0
        default:
            nil
        }
    }
    var isPlaying: Bool {
        if case .playing = self { return true }
        return false
    }
    var actionSymbol: String {
        switch self {
        case .failed: "arrow.counterclockwise"
        case .storageBlocked: "externaldrive.badge.exclamationmark"
        case .queued: "forward.frame.fill"
        case .playing: "pause.fill"
        case .downloading: "pause.circle"
        case .played: "arrow.uturn.backward"
        case .downloaded: "play.circle"
        case .available, .inProgress: "play.fill"
        }
    }
    var actionLabel: String {
        switch self {
        case .available, .inProgress, .downloaded: "Play"
        case .playing, .downloading: "Pause"
        case .played: "Replay"
        case .failed: "Retry"
        case .storageBlocked: "Manage"
        case .queued: "Next"
        }
    }
    var actionCaption: String? {
        switch self {
        case .available, .inProgress, .playing: nil
        case .downloaded: "Play"
        case .played: "Replay"
        case .queued: "Next"
        case .downloading(let progress): "\(Int((min(max(progress, 0), 1) * 100).rounded()))%"
        case .failed: "Retry"
        case .storageBlocked: "Manage"
        }
    }
    var actionColor: Color {
        switch self {
        case .failed: .red
        case .storageBlocked: .brown
        default: .accentColor
        }
    }
    var subtitleColor: Color {
        switch self {
        case .failed: .red
        case .storageBlocked: .brown
        default: .secondary
        }
    }
}
private struct PlayingBarsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        if reduceMotion {
            bars(time: 0)
        } else {
            TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                bars(time: context.date.timeIntervalSinceReferenceDate)
            }
        }
    }
    private func bars(time: TimeInterval) -> some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<3, id: \.self) { index in
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.accentColor)
                    .frame(width: 4, height: height(for: index, time: time))
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
    private func height(for index: Int, time: TimeInterval) -> CGFloat {
        let wave = (sin(time * 4.5 + Double(index) * 2.1) + 1) / 2; return 8 + 8 * wave
    }
}

#if DEBUG
#Preview("Episode row · compact") {
    PreviewHost { context in
        EpisodeRow(
            title: context.episode.title,
            subtitle: "Today · 19 min left",
            artworkURL: context.episode.artworkURL,
            state: .playing(progress: 0.55),
            layout: .compact
        )
        .padding()
    }
}
#endif
