import SwiftUI
import WidgetKit

/// Lock Screen progress of the current episode (circular, rectangular, inline).
struct NowPlayingAccessoryWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.nowPlaying, provider: UpNextProvider()) { entry in
            NowPlayingAccessoryView(entry: entry)
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Now Playing")
        .description("Progress of the current episode.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct NowPlayingAccessoryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry

    var body: some View {
        switch family {
        case .accessoryRectangular: rectangular
        case .accessoryInline: inline
        default: circular
        }
    }

    private var snapshot: WidgetSnapshot { entry.snapshot }

    // MARK: Circular

    @ViewBuilder
    private var circular: some View {
        if let nowPlaying = snapshot.nowPlaying {
            Button(intent: TogglePlaybackIntent()) {
                ring(nowPlaying)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(nowPlaying.isPlaying ? "Pause" : "Play")
        } else {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "headphones")
                    .font(.title3)
                    .widgetAccentable()
            }
        }
    }

    @ViewBuilder
    private func ring(_ nowPlaying: WidgetSnapshot.NowPlaying) -> some View {
        let glyph = Image(systemName: nowPlaying.isPlaying ? "pause.fill" : "play.fill")
        if let start = nowPlaying.startDate, let end = nowPlaying.endDate {
            ProgressView(timerInterval: start...end, countsDown: false, label: { EmptyView() },
                         currentValueLabel: { glyph })
                .progressViewStyle(.circular)
                .widgetAccentable()
        } else {
            Gauge(value: nowPlaying.progress(at: entry.date)) {
                EmptyView()
            } currentValueLabel: {
                glyph
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .widgetAccentable()
        }
    }

    // MARK: Rectangular

    @ViewBuilder
    private var rectangular: some View {
        if let nowPlaying = snapshot.nowPlaying {
            VStack(alignment: .leading, spacing: 1) {
                Label {
                    Text(nowPlaying.episode.title)
                        .font(.headline)
                        .lineLimit(1)
                } icon: {
                    Image(systemName: nowPlaying.isPlaying ? "play.fill" : "pause.fill")
                }
                .widgetAccentable()
                Text(nowPlaying.episode.podcastTitle)
                    .font(.caption)
                    .lineLimit(1)
                remaining(nowPlaying)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if let lead = snapshot.lead {
            VStack(alignment: .leading, spacing: 1) {
                Text(lead.title)
                    .font(.headline)
                    .lineLimit(1)
                    .widgetAccentable()
                Text(lead.podcastTitle)
                    .font(.caption)
                    .lineLimit(1)
                Text("\(snapshot.upNextCount) in Up Next · \(WidgetFormat.duration(snapshot.upNextRemaining))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text("Up Next is empty")
                .font(.headline)
                .widgetAccentable()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func remaining(_ nowPlaying: WidgetSnapshot.NowPlaying) -> some View {
        if let start = nowPlaying.startDate, let end = nowPlaying.endDate {
            // The timer text counts down on its own; no reload per second.
            Text(timerInterval: start...end, countsDown: true)
                .monospacedDigit()
        } else if let remaining = nowPlaying.remaining(at: entry.date) {
            Text("\(WidgetFormat.duration(remaining)) left")
        }
    }

    // MARK: Inline

    @ViewBuilder
    private var inline: some View {
        if let nowPlaying = snapshot.nowPlaying {
            Label(nowPlaying.episode.title, systemImage: nowPlaying.isPlaying ? "play.fill" : "pause.fill")
        } else if snapshot.upNextCount > 0 {
            Text("\(WidgetFormat.duration(snapshot.upNextRemaining)) Up Next")
        } else {
            Text("Up Next is empty")
        }
    }
}

#Preview("Circular", as: .accessoryCircular) {
    NowPlayingAccessoryWidget()
} timeline: {
    SnapshotEntry(date: .now, snapshot: WidgetPreviewData.snapshot())
    SnapshotEntry(date: .now, snapshot: WidgetPreviewData.snapshot(isPlaying: false))
    SnapshotEntry(date: .now, snapshot: .empty)
}

#Preview("Rectangular", as: .accessoryRectangular) {
    NowPlayingAccessoryWidget()
} timeline: {
    SnapshotEntry(date: .now, snapshot: WidgetPreviewData.snapshot())
    SnapshotEntry(date: .now, snapshot: WidgetPreviewData.snapshot(isPlaying: false))
    SnapshotEntry(date: .now, snapshot: .empty)
}

#Preview("Inline", as: .accessoryInline) {
    NowPlayingAccessoryWidget()
} timeline: {
    SnapshotEntry(date: .now, snapshot: WidgetPreviewData.snapshot())
    SnapshotEntry(date: .now, snapshot: {
        var snapshot = WidgetPreviewData.snapshot()
        snapshot.nowPlaying = nil
        return snapshot
    }())
    SnapshotEntry(date: .now, snapshot: .empty)
}
