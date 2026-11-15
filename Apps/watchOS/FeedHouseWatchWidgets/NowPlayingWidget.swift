import SwiftUI
import WidgetKit

/// The current episode, from the iPhone or the Watch. Progress animates from the snapshot's start and end dates,
/// so the app reloads this only when the episode, play/pause or rate changes.
struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.nowPlaying, provider: NowPlayingProvider()) { entry in
            NowPlayingView(entry: entry)
                .unredacted()
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Now Playing")
        .description("The episode playing on your iPhone or Apple Watch.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryCorner, .accessoryInline])
    }
}

struct NowPlayingEntry: TimelineEntry {
    let date: Date
    let nowPlaying: WidgetSnapshot.NowPlaying?

    /// The Smart Stack lifts the widget while something plays, and keeps a paused episode above nothing.
    var relevance: TimelineEntryRelevance? {
        guard let nowPlaying else { return TimelineEntryRelevance(score: 0) }
        return TimelineEntryRelevance(score: nowPlaying.isPlaying ? 100 : 10, duration: nowPlaying.endDate.map {
            max(60, $0.timeIntervalSince(date))
        } ?? 0)
    }
}

/// One entry: the layout animates by itself, so the timeline reloads only when playing ends.
struct NowPlayingProvider: TimelineProvider {
    func placeholder(in _: Context) -> NowPlayingEntry {
        NowPlayingEntry(date: .now, nowPlaying: WatchWidgetSamples.playing)
    }

    func getSnapshot(in context: Context, completion: @escaping (NowPlayingEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : Self.entry())
    }

    func getTimeline(in _: Context, completion: @escaping (Timeline<NowPlayingEntry>) -> Void) {
        let entry = Self.entry()
        let policy: TimelineReloadPolicy = entry.nowPlaying?.endDate.map { .after($0) } ?? .never
        completion(Timeline(entries: [entry], policy: policy))
    }

    private static func entry() -> NowPlayingEntry {
        NowPlayingEntry(date: .now, nowPlaying: WidgetSnapshotStore.read().nowPlaying)
    }
}

struct NowPlayingView: View {
    let entry: NowPlayingEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if let nowPlaying = entry.nowPlaying {
            switch family {
            case .accessoryRectangular: NowPlayingRectangular(nowPlaying: nowPlaying, date: entry.date)
            case .accessoryCorner: NowPlayingCorner(nowPlaying: nowPlaying)
            case .accessoryInline: Label(nowPlaying.episode.title, systemImage: nowPlaying.glyph)
            default: NowPlayingCircular(nowPlaying: nowPlaying)
            }
        } else {
            LauncherView()
        }
    }
}

private extension WidgetSnapshot.NowPlaying {
    /// The playing range for `ProgressView(timerInterval:)`; nil when paused or the length is unknown.
    var interval: ClosedRange<Date>? {
        guard let startDate, let endDate, endDate > startDate else { return nil }
        return startDate...endDate
    }

    var glyph: String { isPlaying ? "pause.fill" : "play.fill" }
}

private struct NowPlayingGlyph: View {
    let nowPlaying: WidgetSnapshot.NowPlaying

    var body: some View {
        if nowPlaying.device == .phone {
            VStack(spacing: 1) {
                Image(systemName: "iphone").font(.system(size: 9))
                Image(systemName: nowPlaying.glyph).font(.system(size: 13))
            }
        } else {
            Image(systemName: nowPlaying.glyph).font(.system(size: 18))
        }
    }
}

private struct NowPlayingCircular: View {
    let nowPlaying: WidgetSnapshot.NowPlaying

    var body: some View {
        if let interval = nowPlaying.interval {
            ProgressView(timerInterval: interval, countsDown: false) {
                EmptyView()
            } currentValueLabel: {
                NowPlayingGlyph(nowPlaying: nowPlaying)
            }
            .progressViewStyle(.circular)
        } else {
            Gauge(value: nowPlaying.progress(at: .now)) {
                EmptyView()
            } currentValueLabel: {
                NowPlayingGlyph(nowPlaying: nowPlaying)
            }
            .gaugeStyle(.accessoryCircularCapacity)
        }
    }
}

private struct NowPlayingCorner: View {
    let nowPlaying: WidgetSnapshot.NowPlaying

    var body: some View {
        NowPlayingGlyph(nowPlaying: nowPlaying)
            .widgetLabel {
                if let interval = nowPlaying.interval {
                    ProgressView(timerInterval: interval, countsDown: false) {
                        Text(nowPlaying.episode.title)
                    } currentValueLabel: {
                        EmptyView()
                    }
                } else {
                    ProgressView(value: nowPlaying.progress(at: .now)) {
                        Text(nowPlaying.episode.title)
                    }
                }
            }
    }
}

private struct NowPlayingRectangular: View {
    let nowPlaying: WidgetSnapshot.NowPlaying
    let date: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Image(systemName: nowPlaying.device == .phone ? "iphone" : "applewatch")
                Text(nowPlaying.episode.podcastTitle).lineLimit(1)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            Text(nowPlaying.episode.title)
                .font(.headline)
                .lineLimit(2)
                .widgetAccentable()
            remaining
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var remaining: some View {
        if let end = nowPlaying.endDate, end > date {
            Label {
                Text(timerInterval: date...end, countsDown: true).monospacedDigit()
            } icon: {
                Image(systemName: "play.fill")
            }
        } else if let left = nowPlaying.remaining(at: date) {
            Label {
                Text("\(WatchWidgetFormat.duration(left)) left")
            } icon: {
                Image(systemName: "pause.fill")
            }
        }
    }
}

enum WatchWidgetFormat {
    /// "1h 5m" or "12m": whole minutes, since a widget doesn't tick seconds.
    static func duration(_ seconds: TimeInterval) -> String {
        Duration.seconds(max(60, seconds.rounded())).formatted(.units(allowed: [.hours, .minutes], width: .narrow))
    }
}

enum WatchWidgetSamples {
    static let episode = WidgetSnapshot.Episode(
        id: "sample-1", title: "The Long Way Around", podcastTitle: "Field Notes", groupName: nil,
        duration: 2_700, artworkFile: nil
    )
    static let nextEpisode = WidgetSnapshot.Episode(
        id: "sample-2", title: "Small Hours", podcastTitle: "Night Shift", groupName: nil,
        duration: 1_800, artworkFile: nil
    )
    static let playing = WidgetSnapshot.NowPlaying(
        episode: episode, position: 600, isPlaying: true, rate: 1, updatedAt: .now, device: .watch
    )
    static let paused = WidgetSnapshot.NowPlaying(
        episode: episode, position: 600, isPlaying: false, rate: 1, updatedAt: .now, device: .watch
    )
    static let onPhone = WidgetSnapshot.NowPlaying(
        episode: episode, position: 1_500, isPlaying: true, rate: 1.25, updatedAt: .now, device: .phone
    )
}

#Preview("Circular", as: .accessoryCircular) {
    NowPlayingWidget()
} timeline: {
    NowPlayingEntry(date: .now, nowPlaying: WatchWidgetSamples.playing)
    NowPlayingEntry(date: .now, nowPlaying: WatchWidgetSamples.onPhone)
    NowPlayingEntry(date: .now, nowPlaying: WatchWidgetSamples.paused)
    NowPlayingEntry(date: .now, nowPlaying: nil)
}

#Preview("Rectangular", as: .accessoryRectangular) {
    NowPlayingWidget()
} timeline: {
    NowPlayingEntry(date: .now, nowPlaying: WatchWidgetSamples.playing)
    NowPlayingEntry(date: .now, nowPlaying: WatchWidgetSamples.paused)
    NowPlayingEntry(date: .now, nowPlaying: nil)
}

#Preview("Corner", as: .accessoryCorner) {
    NowPlayingWidget()
} timeline: {
    NowPlayingEntry(date: .now, nowPlaying: WatchWidgetSamples.playing)
    NowPlayingEntry(date: .now, nowPlaying: WatchWidgetSamples.paused)
}

#Preview("Inline", as: .accessoryInline) {
    NowPlayingWidget()
} timeline: {
    NowPlayingEntry(date: .now, nowPlaying: WatchWidgetSamples.playing)
    NowPlayingEntry(date: .now, nowPlaying: nil)
}
