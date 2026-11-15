import SwiftUI
import WidgetKit

/// Episodes downloaded to the Watch and ready offline. The app reloads it when the count or the next one changes.
struct OnWatchWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.onWatch, provider: OnWatchProvider()) { entry in
            OnWatchView(entry: entry)
                .unredacted()
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("On Watch")
        .description("Episodes ready to play without your iPhone.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct OnWatchEntry: TimelineEntry {
    let date: Date
    let onWatch: WidgetSnapshot.OnWatch?
}

struct OnWatchProvider: TimelineProvider {
    func placeholder(in _: Context) -> OnWatchEntry {
        OnWatchEntry(date: .now, onWatch: WatchWidgetSamples.onWatch)
    }

    func getSnapshot(in context: Context, completion: @escaping (OnWatchEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : Self.entry())
    }

    func getTimeline(in _: Context, completion: @escaping (Timeline<OnWatchEntry>) -> Void) {
        completion(Timeline(entries: [Self.entry()], policy: .never))
    }

    private static func entry() -> OnWatchEntry {
        OnWatchEntry(date: .now, onWatch: WidgetSnapshotStore.read().onWatch)
    }
}

struct OnWatchView: View {
    let entry: OnWatchEntry
    @Environment(\.widgetFamily) private var family

    private var count: Int { entry.onWatch?.count ?? 0 }

    var body: some View {
        switch family {
        case .accessoryRectangular: rectangular
        case .accessoryInline:
            Label(count > 0 ? "\(count) on Watch" : "Nothing on Watch", systemImage: "arrow.down.circle")
        default:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Image(systemName: "arrow.down.circle.fill").font(.system(size: 12)).widgetAccentable()
                    Text("\(count)").font(.system(size: 20, weight: .semibold, design: .rounded))
                }
            }
        }
    }

    @ViewBuilder private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let onWatch = entry.onWatch {
                Label("On Watch", systemImage: "arrow.down.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .widgetAccentable()
                Text("\(onWatch.count) episode\(onWatch.count == 1 ? "" : "s") · \(WatchWidgetFormat.duration(onWatch.remaining))")
                    .font(.headline)
                    .lineLimit(1)
                if let next = onWatch.next {
                    Text(next.title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            } else {
                Label("On Watch", systemImage: "arrow.down.circle")
                    .font(.headline)
                Text("Nothing downloaded").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension WatchWidgetSamples {
    static let onWatch = WidgetSnapshot.OnWatch(count: 3, remaining: 7_200, next: episode)
}

#Preview("Circular", as: .accessoryCircular) {
    OnWatchWidget()
} timeline: {
    OnWatchEntry(date: .now, onWatch: WatchWidgetSamples.onWatch)
    OnWatchEntry(date: .now, onWatch: nil)
}

#Preview("Rectangular", as: .accessoryRectangular) {
    OnWatchWidget()
} timeline: {
    OnWatchEntry(date: .now, onWatch: WatchWidgetSamples.onWatch)
    OnWatchEntry(date: .now, onWatch: nil)
}

#Preview("Inline", as: .accessoryInline) {
    OnWatchWidget()
} timeline: {
    OnWatchEntry(date: .now, onWatch: WatchWidgetSamples.onWatch)
}
