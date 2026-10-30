import FeedHouseCore
import SwiftUI
import UIKit
enum EpisodeRowState: Equatable, Sendable {
    case available
    /// `isDownloaded` carries the on-device glyph alongside the listening bar: a row shows one status glyph.
    case inProgress(progress: Double, isDownloaded: Bool = false)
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
        case .inProgress(_, let isDownloaded): isDownloaded ? "inProgress.downloaded" : "inProgress"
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
    /// Priority follows the design: playing, failed, waiting, downloading, Up Next, played, downloaded.
    /// A row shows one status glyph, so the first match wins and later facts drop out.
    private static func resolve(
        episode: StoredEpisode,
        player: PlayerProxy,
        downloads: DownloadService,
        isQueued: Bool
    ) -> Resolution {
        let duration = Self.duration(episode.duration)
        let isCurrent = player.playback.identity?.episodeID == episode.id
        // Loading counts as playing, as in the mini player: the listener asked for it to play.
        if isCurrent, [.loading, .playing, .buffering].contains(player.playback.state) {
            return currentResolution(episode: episode, player: player, duration: duration)
        }
        if isCurrent, case .failed = player.playback.state {
            return currentResolution(episode: episode, player: player, duration: duration)
        }
        if let item = downloads.items[episode.id],
           let resolution = downloadResolution(item, episode: episode, duration: duration) {
            return resolution
        }
        if isQueued {
            return (.queued, statusAndDate("Up Next", episode, duration))
        }
        // Only the current row may read the clock: every row that reads it re-renders on each tick.
        let position = isCurrent && player.clock.identity?.episodeID == episode.id
            ? player.clock.position
            : episode.progress
        if episode.isPlayed
            || (isCurrent && ProgressRules.isComplete(position: position, duration: episode.duration)) {
            return (.played, statusAndDate("Played", episode, duration))
        }
        if isCurrent {
            return currentResolution(episode: episode, player: player, duration: duration)
        }
        let isDownloaded = episode.download != nil
        if episode.progress > 0 {
            return (
                .inProgress(progress: fraction(episode.progress, duration: duration), isDownloaded: isDownloaded),
                dateAndRemaining(episode, duration, episode.progress)
            )
        }
        if isDownloaded {
            return (.downloaded, dateAndDuration(episode, duration))
        }
        return (.available, dateAndDuration(episode, duration))
    }
    private static func currentResolution(
        episode: StoredEpisode,
        player: PlayerProxy,
        duration: TimeInterval?
    ) -> Resolution {
        let position = player.clock.identity?.episodeID == episode.id ? player.clock.position : episode.progress
        let fraction = fraction(position, duration: duration)
        switch player.playback.state {
        case .loading, .playing, .buffering:
            return (.playing(progress: fraction), dateAndRemaining(episode, duration, position))
        case .failed:
            return (.failed, statusAndDate("Playback failed", episode, duration))
        default:
            return (
                .inProgress(progress: fraction, isDownloaded: episode.download != nil),
                dateAndRemaining(episode, duration, position)
            )
        }
    }
    /// Only the download facts that outrank the rest: a transfer or a problem. A finished or cancelled
    /// download falls through to the episode's own state.
    private static func downloadResolution(
        _ item: DownloadSnapshot,
        episode: StoredEpisode,
        duration: TimeInterval?
    ) -> Resolution? {
        switch item.state {
        case .queued:
            return (.downloading(progress: 0), statusAndDuration("Waiting to download", duration))
        case .downloading(let progress):
            // No bytes yet: the transfer waits its turn (or for Wi-Fi), as on the Downloads screen.
            guard item.bytesWritten > 0 else {
                return (.downloading(progress: 0), statusAndDuration("Waiting to download", duration))
            }
            let value = clamped(progress)
            let percent = Int((value * 100).rounded())
            return (.downloading(progress: value), statusAndDuration("Downloading \(percent)%", duration))
        case .failed(.storageFull):
            return (.storageBlocked, statusAndDuration("Waiting for space", duration))
        case .failed:
            return (.failed, statusAndDate("Download failed", episode, duration))
        case .downloaded, .cancelled:
            return nil
        }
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
        return rowFraction(clamped(position / duration))
    }

    /// Rounded to a 500th, about half a point of a row's bar, so the playing row's content stays equal
    /// between most clock ticks and isn't rebuilt twice a second.
    static func rowFraction(_ fraction: Double) -> Double {
        (fraction * 500).rounded() / 500
    }
    private static func dateAndRemaining(
        _ episode: StoredEpisode, _ duration: TimeInterval?, _ position: TimeInterval
    ) -> String? {
        let remaining = duration.map { minutesLeft($0 - position) }
        return [episode.publicationDate.map { relativeDate($0) }, remaining]
            .compactMap { $0 }.joined(separator: " · ")
    }
    /// "12 min left", rounded up; negative remainders read as 0.
    nonisolated static func minutesLeft(_ remaining: TimeInterval) -> String {
        "\(Int(ceil(max(0, remaining) / 60))) min left"
    }
    private static func statusAndDate(
        _ status: String, _ episode: StoredEpisode, _ duration: TimeInterval?
    ) -> String {
        [status, dateAndDuration(episode, duration)].compactMap { $0 }.joined(separator: " · ")
    }
    private static func statusAndDuration(_ status: String, _ duration: TimeInterval?) -> String {
        [status, duration.map { "\(Int(ceil($0 / 60))) min" }].compactMap { $0 }.joined(separator: " · ")
    }
    /// "58 min", rounded up; `nil` when the length is unknown.
    static func durationLabel(_ duration: TimeInterval?) -> String? {
        Self.duration(duration).map { "\(Int(ceil($0 / 60))) min" }
    }
    static func dateAndDuration(_ episode: StoredEpisode, _ duration: TimeInterval?) -> String? {
        let values = [
            episode.publicationDate.map { relativeDate($0) },
            durationLabel(duration)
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
/// Resolves an episode's row presentation in its own body. The current episode's presentation follows
/// the playback clock, so resolving it here keeps ticks from rebuilding the enclosing row, its context
/// menu and its NavigationLink destination.
struct EpisodeRowPresentationReader<Content: View>: View {
    @Environment(PlayerProxy.self) private var player
    @Environment(DownloadService.self) private var downloads
    let episode: StoredEpisode
    let isQueued: Bool
    @ViewBuilder let content: (EpisodeRowPresentation) -> Content

    var body: some View {
        content(EpisodeRowPresentation(
            episode: episode,
            player: player,
            downloads: downloads,
            isQueued: isQueued
        ))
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
                        } else if let statusSymbol {
                            Image(systemName: statusSymbol)
                                .font(.subheadline)
                                .foregroundStyle(state.statusColor)
                                .accessibilityHidden(true)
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
                EpisodeRowActionLabel(state: state)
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
    /// The compact layout is the Downloads list, where progress lives in the trailing ring and waiting reads
    /// as plain words, so only problems keep a glyph there.
    private var statusSymbol: String? {
        layout == .compact && !state.isProblem ? nil : state.statusSymbol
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
}
/// The one trailing action of an episode row: Play, Pause while it plays, or Play from Beginning once
/// played. The same size and place on every row; the row's status lives in its subtitle.
struct EpisodeRowActionLabel: View {
    let state: EpisodeRowState
    var body: some View {
        Image(systemName: state.actionSymbol)
            .font(.system(size: state == .played ? 24 : 21, weight: .medium))
            .foregroundStyle(Color.accentColor)
            .frame(width: 44, height: 44)
            .accessibilityLabel(state.actionLabel)
    }
}
extension EpisodeRowState {
    /// Listening progress for the row's bar. Download progress is words in the subtitle instead.
    var progress: Double? {
        switch self {
        case .inProgress(let progress, _), .playing(let progress):
            progress.isFinite ? min(max(progress, 0), 1) : 0
        default:
            nil
        }
    }
    var isPlaying: Bool {
        if case .playing = self { return true }
        return false
    }
    var isProblem: Bool {
        switch self {
        case .failed, .storageBlocked: true
        default: false
        }
    }
    var actionSymbol: String {
        switch self {
        case .playing: "pause.fill"
        case .played: "arrow.counterclockwise"
        default: "play.fill"
        }
    }
    var actionLabel: String {
        switch self {
        case .playing: "Pause"
        case .played: "Play from beginning"
        default: "Play"
        }
    }
    /// The glyph before the subtitle; the playing equalizer replaces it for `.playing`.
    var statusSymbol: String? {
        switch self {
        case .failed, .storageBlocked: "exclamationmark.triangle"
        case .downloading: "arrow.down.circle"
        case .downloaded, .inProgress(_, isDownloaded: true): "arrow.down.circle.fill"
        case .played: "checkmark"
        case .queued: "list.bullet"
        case .available, .playing, .inProgress: nil
        }
    }
    var statusColor: Color {
        switch self {
        case .failed: .red
        case .storageBlocked: .brown
        case .downloading: .accentColor
        default: .secondary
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
/// The bars animate in Core Animation rather than a SwiftUI TimelineView: a per-frame timeline
/// kept the lazy stack around the row re-measuring every title for as long as an episode played.
private struct PlayingBarsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        PlayingBarsLayer(animates: !reduceMotion)
            .frame(width: 16, height: 16)
            .accessibilityHidden(true)
    }
}

private struct PlayingBarsLayer: UIViewRepresentable {
    let animates: Bool

    func makeUIView(context _: Context) -> PlayingBarsUIView {
        PlayingBarsUIView()
    }

    func updateUIView(_ view: PlayingBarsUIView, context: Context) {
        view.update(color: Color.accentColor.resolve(in: context.environment), animates: animates)
    }
}

private final class PlayingBarsUIView: UIView {
    private static let barWidth: CGFloat = 4
    private static let spacing: CGFloat = 2
    /// Matches the original sin(t * 4.5 + index * 2.1) wave between half and full height.
    private static let angularSpeed = 4.5
    private static let phaseStep = 2.1

    private let bars = (0..<3).map { _ in CALayer() }
    private var animates: Bool?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        for bar in bars {
            bar.cornerRadius = 2
            layer.addSublayer(bar)
        }
    }

    required init?(coder: NSCoder) {
        nil
    }

    func update(color: Color.Resolved, animates: Bool) {
        let cgColor = UIColor(Color(color)).cgColor
        for bar in bars {
            bar.backgroundColor = cgColor
        }
        guard animates != self.animates else { return }
        self.animates = animates
        applyAnimations()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let height = bounds.height
        for (index, bar) in bars.enumerated() {
            bar.bounds = CGRect(x: 0, y: 0, width: Self.barWidth, height: height)
            bar.position = CGPoint(
                x: CGFloat(index) * (Self.barWidth + Self.spacing) + Self.barWidth / 2,
                y: height / 2
            )
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // Core Animation drops animations when a layer leaves the window (e.g. lazy row reuse).
        if window != nil { applyAnimations() }
    }

    private func applyAnimations() {
        let period = 2 * Double.pi / Self.angularSpeed
        for (index, bar) in bars.enumerated() {
            bar.removeAnimation(forKey: "wave")
            guard animates == true else {
                let wave = (sin(Double(index) * Self.phaseStep) + 1) / 2
                bar.transform = CATransform3DMakeScale(1, 0.5 + 0.5 * wave, 1)
                continue
            }
            bar.transform = CATransform3DIdentity
            let wave = CABasicAnimation(keyPath: "transform.scale.y")
            wave.fromValue = 0.5
            wave.toValue = 1
            wave.duration = period / 2
            wave.autoreverses = true
            wave.repeatCount = .infinity
            wave.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            // The animation starts at the wave's minimum (phase -π/2); offset each bar to its phase.
            let phase = (Double(index) * Self.phaseStep + Double.pi / 2)
                .truncatingRemainder(dividingBy: 2 * Double.pi)
            wave.timeOffset = phase / Self.angularSpeed
            wave.isRemovedOnCompletion = false
            bar.add(wave, forKey: "wave")
        }
    }
}

/// Trailing swipe for episode rows outside the queue, mirroring the queue's own trailing swipe.
struct EpisodeQueueSwipeAction: View {
    @Environment(PlayerProxy.self) private var player
    let episodeID: EpisodeID
    let isQueued: Bool

    var body: some View {
        if isQueued {
            Button(role: .destructive) {
                player.removeQueue(episodeID)
            } label: {
                Label("Remove", systemImage: "text.badge.minus")
            }
            .accessibilityLabel("Remove from Queue")
            .accessibilityIdentifier("episode.swipe.removeFromQueue")
            .tint(.red)
        } else {
            Button {
                player.addToQueue(episodeID)
            } label: {
                Label("Queue", systemImage: "text.badge.plus")
            }
            .accessibilityLabel("Add to Queue")
            .accessibilityIdentifier("episode.swipe.addToQueue")
            .tint(.blue)
        }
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
