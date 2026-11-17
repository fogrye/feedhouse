import SwiftUI
import WidgetKit

struct UpNextProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry {
        SnapshotEntry(date: .now, snapshot: WidgetPreviewData.snapshot(isPlaying: false))
    }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        let snapshot = context.isPreview ? WidgetPreviewData.snapshot() : WidgetSnapshotStore.read()
        completion(SnapshotEntry(date: .now, snapshot: snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let snapshot = WidgetSnapshotStore.read()
        completion(WidgetTimelines.timeline(SnapshotEntry(date: .now, snapshot: snapshot), snapshot: snapshot))
    }
}

/// The current episode with play/pause, then the head of Up Next (Small, Medium, Large).
struct UpNextWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.upNext, provider: UpNextProvider()) { entry in
            UpNextWidgetView(entry: entry)
                .containerBackground(for: .widget) { Color(.systemBackground) }
        }
        .configurationDisplayName("Up Next")
        .description("The current episode and what plays after it.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct UpNextWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry

    var body: some View {
        if let lead = entry.snapshot.lead {
            switch family {
            case .systemMedium: medium(lead)
            case .systemLarge: large(lead)
            default: small(lead)
            }
        } else {
            EmptyUpNextView()
        }
    }

    private var nowPlaying: WidgetSnapshot.NowPlaying? { entry.snapshot.nowPlaying }

    private func small(_ lead: WidgetSnapshot.Episode) -> some View {
        leadColumn(lead, artwork: 44)
    }

    private func medium(_ lead: WidgetSnapshot.Episode) -> some View {
        HStack(alignment: .top, spacing: 14) {
            leadColumn(lead, artwork: 52)
                .frame(maxWidth: .infinity, alignment: .leading)
            upNextColumn
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Three equal slots filling the column's height, so three rows fit exactly with no gap that's too small for a
    /// fourth. Fewer episodes leave their slots empty rather than stretching the rows.
    @ViewBuilder
    private var upNextColumn: some View {
        let rows = Array(entry.snapshot.rowsAfterLead.prefix(Self.mediumRows))
        if rows.isEmpty {
            VStack(alignment: .leading) {
                Text("Nothing after this")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(rows) { episode in
                    EpisodeRow(episode: episode, artworkSize: nil)
                        .frame(maxHeight: .infinity)
                }
                ForEach(rows.count..<Self.mediumRows, id: \.self) { _ in
                    Color.clear.frame(maxHeight: .infinity)
                }
            }
        }
    }

    private static let mediumRows = 3

    private func leadColumn(_ lead: WidgetSnapshot.Episode, artwork: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                ArtworkView(file: lead.artworkFile)
                    .frame(width: artwork, height: artwork)
                Spacer(minLength: 0)
                if let nowPlaying {
                    PlayPauseButton(isPlaying: nowPlaying.isPlaying, size: 34)
                }
            }
            Spacer(minLength: 0)
            FadingText(lead.title, style: .footnote, weight: .semibold, lines: 2)
            FadingText(lead.podcastTitle, style: .caption2)
                .foregroundStyle(.secondary)
            if let nowPlaying {
                EpisodeProgress(nowPlaying: nowPlaying, date: entry.date)
            }
        }
    }

    private func large(_ lead: WidgetSnapshot.Episode) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ArtworkView(file: lead.artworkFile)
                    .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 3) {
                    FadingText(lead.title, style: .subheadline, weight: .semibold, lines: 2)
                    FadingText(WidgetFormat.subtitle(lead), style: .caption1)
                        .foregroundStyle(.secondary)
                    if let nowPlaying {
                        EpisodeProgress(nowPlaying: nowPlaying, date: entry.date)
                    }
                }
                if let nowPlaying {
                    PlayPauseButton(isPlaying: nowPlaying.isPlaying, size: 40)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                ForEach(entry.snapshot.rowsAfterLead.prefix(WidgetSnapshot.upNextLimit)) { episode in
                    EpisodeRow(episode: episode, artworkSize: 32)
                }
            }
            Spacer(minLength: 0)
            footer
        }
    }

    @ViewBuilder
    private var footer: some View {
        let snapshot = entry.snapshot
        if snapshot.upNextCount > 0 {
            Text("\(snapshot.upNextCount) in Up Next · \(WidgetFormat.duration(snapshot.upNextRemaining))")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }
}

#Preview("Small", as: .systemSmall) {
    UpNextWidget()
} timeline: {
    SnapshotEntry(date: .now, snapshot: WidgetPreviewData.snapshot())
    SnapshotEntry(date: .now, snapshot: WidgetPreviewData.snapshot(isPlaying: false))
    SnapshotEntry(date: .now, snapshot: .empty)
}

#Preview("Medium", as: .systemMedium) {
    UpNextWidget()
} timeline: {
    SnapshotEntry(date: .now, snapshot: WidgetPreviewData.snapshot())
    SnapshotEntry(date: .now, snapshot: .empty)
}

#Preview("Large", as: .systemLarge) {
    UpNextWidget()
} timeline: {
    SnapshotEntry(date: .now, snapshot: WidgetPreviewData.snapshot())
    SnapshotEntry(date: .now, snapshot: .empty)
}
