import AppIntents
import SwiftUI
import UIKit
import WidgetKit

/// Petrol only in full-colour rendering; tinted and Lock Screen modes recolour widgets themselves, so they keep the
/// system tint instead of a forced fill.
extension WidgetRenderingMode {
    private var isFullColor: Bool { self == .fullColor }

    /// Glyphs and strokes drawn without a backing fill.
    var glyphStyle: AnyShapeStyle { isFullColor ? AnyShapeStyle(AppTheme.glyphAccent) : AnyShapeStyle(.tint) }
    /// Filled discs (Play/Pause), which carry a white glyph.
    var discStyle: AnyShapeStyle { isFullColor ? AnyShapeStyle(AppTheme.primary) : AnyShapeStyle(.tint) }
    var softFillStyle: AnyShapeStyle { isFullColor ? AnyShapeStyle(AppTheme.softFill) : AnyShapeStyle(.tint.opacity(0.25)) }
    /// Progress bars; nil keeps the system tint.
    var progressTint: Color? { isFullColor ? AppTheme.glyphAccent : nil }
}

/// One timeline entry: the snapshot as the app last wrote it. Widgets never open the library store.
struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

enum WidgetTimelines {
    /// One entry now. While an episode plays, reload when it would end (its progress animates from timer dates,
    /// so nothing in between needs a reload); otherwise the app reloads on every change that matters.
    static func timeline<Entry: TimelineEntry>(_ entry: Entry, snapshot: WidgetSnapshot) -> Timeline<Entry> {
        if let end = snapshot.nowPlaying?.endDate, end > entry.date {
            return Timeline(entries: [entry], policy: .after(end))
        }
        return Timeline(entries: [entry], policy: .never)
    }
}

enum WidgetFormat {
    /// "3 h 10 m"; under a minute shows "1 m" so a non-empty lineup never reads as zero.
    static func duration(_ interval: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = [.hour, .minute]
        formatter.zeroFormattingBehavior = .dropAll
        let seconds = interval > 0 ? max(60, interval) : 0
        return formatter.string(from: seconds) ?? "0 m"
    }

    static func episodes(_ count: Int) -> String {
        count == 1 ? "1 episode" : "\(count) episodes"
    }

    /// "6 episodes · 3 h 10 m"
    static func lineup(count: Int, remaining: TimeInterval) -> String {
        "\(episodes(count)) · \(duration(remaining))"
    }

    /// "Podcast · Group" or just the podcast.
    static func subtitle(_ episode: WidgetSnapshot.Episode) -> String {
        guard let group = episode.groupName, !group.isEmpty else { return episode.podcastTitle }
        return "\(episode.podcastTitle) · \(group)"
    }
}

extension WidgetSnapshot {
    /// What the widget leads with: the current episode, else the head of Up Next.
    var lead: WidgetSnapshot.Episode? { nowPlaying?.episode ?? upNext.first }

    /// Up Next rows below the lead (the lead itself is dropped when it came from the queue).
    var rowsAfterLead: [WidgetSnapshot.Episode] { nowPlaying == nil ? Array(upNext.dropFirst()) : upNext }
}

/// Synchronous artwork load from the App Group; widgets render without waiting on I/O.
struct ArtworkView: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    let file: String?
    var cornerRadius: CGFloat = 8

    var body: some View {
        if let file, let url = WidgetSnapshotStore.artworkURL(file),
           let image = UIImage(contentsOfFile: url.path) {
            Image(uiImage: image)
                .resizable()
                .widgetAccentedRenderingMode(.fullColor)
                .aspectRatio(contentMode: .fill)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(renderingMode.softFillStyle)
                .overlay {
                    Image(systemName: "waveform")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(renderingMode.glyphStyle)
                }
        }
    }
}

/// Progress of the current episode: animated by the system from the timer dates while playing, static when paused.
/// Both bars are pinned to one height: the timer-driven one reserves room for its (empty) labels, which in a
/// fixed-height widget squeezed the title from two lines to one whenever playback started.
struct EpisodeProgress: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    let nowPlaying: WidgetSnapshot.NowPlaying
    let date: Date

    static let height: CGFloat = 4

    var body: some View {
        if let start = nowPlaying.startDate, let end = nowPlaying.endDate {
            ProgressView(timerInterval: start...end, countsDown: false, label: { EmptyView() },
                         currentValueLabel: { EmptyView() })
                .progressViewStyle(.linear)
                .labelsHidden()
                .tint(renderingMode.progressTint)
                .frame(height: Self.height)
        } else if nowPlaying.episode.duration != nil {
            ProgressView(value: nowPlaying.progress(at: date))
                .progressViewStyle(.linear)
                .tint(renderingMode.progressTint)
                .frame(height: Self.height)
        }
    }
}

/// Play/pause button: sends the state it offers (`SetPlaybackIntent`), so a click delivered twice does nothing more.
struct PlayPauseButton: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    let isPlaying: Bool
    var size: CGFloat = 32

    var body: some View {
        Button(intent: SetPlaybackIntent(play: !isPlaying)) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(renderingMode.discStyle, in: Circle())
        }
        .buttonStyle(.plain)
        .widgetAccentable()
        .accessibilityLabel(isPlaying ? "Pause" : "Play")
    }
}

/// An Up Next row: small artwork, title, podcast (and group). Without an `artworkSize` the artwork is a square as tall
/// as the row, for layouts that size rows to fill their space.
struct EpisodeRow: View {
    let episode: WidgetSnapshot.Episode
    var artworkSize: CGFloat? = 30

    var body: some View {
        HStack(spacing: 8) {
            artwork
            VStack(alignment: .leading, spacing: 1) {
                FadingText(episode.title, style: .caption1, weight: .semibold)
                FadingText(WidgetFormat.subtitle(episode), style: .caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var artwork: some View {
        if let artworkSize {
            ArtworkView(file: episode.artworkFile, cornerRadius: 6)
                .frame(width: artworkSize, height: artworkSize)
        } else {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { ArtworkView(file: episode.artworkFile, cornerRadius: 6) }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
    }
}

struct EmptyUpNextView: View {
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "text.badge.checkmark")
                .font(.title2)
                .foregroundStyle(renderingMode.glyphStyle)
            Text("Up Next is empty")
                .font(.footnote.weight(.semibold))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Sample snapshots for previews.
enum WidgetPreviewData {
    static func episode(_ index: Int, group: String? = "Mornings") -> WidgetSnapshot.Episode {
        let titles = [
            "The Long Road to Open Source", "Why Sleep Matters", "A Short History of Maps",
            "Inside the Kitchen", "Quiet Hours", "Field Notes",
        ]
        let podcasts = ["Source Code", "Deep Rest", "Cartographers", "Table Talk", "Night Shift", "Outdoors"]
        let slot = index % titles.count
        return WidgetSnapshot.Episode(
            id: "episode-\(index)", title: titles[slot], podcastTitle: podcasts[slot], groupName: group,
            duration: 3000 + Double(index) * 600, artworkFile: nil
        )
    }

    static func nowPlaying(isPlaying: Bool) -> WidgetSnapshot.NowPlaying {
        WidgetSnapshot.NowPlaying(
            episode: episode(0), position: 1200, isPlaying: isPlaying, rate: 1, updatedAt: .now, device: .phone
        )
    }

    static let groups: [WidgetSnapshot.Group] = [
        .init(id: UUID(), name: "Mornings", count: 6, remaining: 11_400, nextPodcastTitle: "Deep Rest", isInPlan: true),
        .init(id: UUID(), name: "Commute", count: 3, remaining: 5_400, nextPodcastTitle: "Cartographers", isInPlan: true),
    ]

    static func snapshot(isPlaying: Bool = true) -> WidgetSnapshot {
        WidgetSnapshot(
            nowPlaying: nowPlaying(isPlaying: isPlaying),
            upNext: (1...5).map { episode($0, group: $0.isMultiple(of: 2) ? "Commute" : "Mornings") },
            upNextCount: 9, upNextRemaining: 25_200, groups: groups, onWatch: nil
        )
    }
}
