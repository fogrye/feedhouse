import SwiftUI
import WidgetKit

/// FeedHouse's Smart Stack and watch-face entry: the app mark, which opens the Watch app.
@main
struct FeedHouseWatchWidgets: WidgetBundle {
    var body: some Widget {
        FeedHouseLauncherWidget()
    }
}

struct FeedHouseLauncherWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "xyz.kuvshynov.FeedHouse.launcher", provider: LauncherProvider()) { _ in
            LauncherView()
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("FeedHouse")
        .description("Open FeedHouse.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline])
    }
}

struct LauncherEntry: TimelineEntry {
    let date: Date
}

/// The mark never changes, so one entry with no refresh.
struct LauncherProvider: TimelineProvider {
    func placeholder(in _: Context) -> LauncherEntry { LauncherEntry(date: .now) }

    func getSnapshot(in _: Context, completion: @escaping (LauncherEntry) -> Void) {
        completion(LauncherEntry(date: .now))
    }

    func getTimeline(in _: Context, completion: @escaping (Timeline<LauncherEntry>) -> Void) {
        completion(Timeline(entries: [LauncherEntry(date: .now)], policy: .never))
    }
}

struct LauncherView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryInline:
            Label("FeedHouse", systemImage: "house")
        case .accessoryCorner:
            FeedHouseMark()
                .padding(4)
                .widgetLabel("FeedHouse")
        default:
            ZStack {
                AccessoryWidgetBackground()
                FeedHouseMark()
                    .padding(9)
            }
            .widgetAccentable()
        }
    }
}

/// The app icon's mark: the roof, the signal under it and its dot, in the icon's 1024-point space.
struct FeedHouseMark: View {
    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let scale = side / 1024
            let stroke = StrokeStyle(lineWidth: 82 * scale, lineCap: .round, lineJoin: .round)
            ZStack {
                MarkChevron(left: CGPoint(x: 204.8, y: 542.7), apex: CGPoint(x: 512, y: 256),
                            right: CGPoint(x: 819.2, y: 542.7))
                    .stroke(style: stroke)
                MarkChevron(left: CGPoint(x: 348.2, y: 645.1), apex: CGPoint(x: 512, y: 491.5),
                            right: CGPoint(x: 675.8, y: 645.1))
                    .stroke(style: stroke)
                    .widgetAccentable()
                Circle()
                    .frame(width: 122.8 * scale, height: 122.8 * scale)
                    .position(x: 512 * scale, y: 757.8 * scale)
                    .widgetAccentable()
            }
            .frame(width: side, height: side)
            .frame(width: proxy.size.width, height: proxy.size.height)
            // The mark sits low in the icon; lift it so it centres in a circle.
            .offset(y: -0.08 * side)
        }
        .accessibilityLabel("FeedHouse")
    }
}

/// One chevron of the mark, in the icon's 1024-point space scaled to the view.
private struct MarkChevron: Shape {
    let left: CGPoint
    let apex: CGPoint
    let right: CGPoint

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 1024
        var path = Path()
        path.move(to: CGPoint(x: left.x * scale, y: left.y * scale))
        path.addLine(to: CGPoint(x: apex.x * scale, y: apex.y * scale))
        path.addLine(to: CGPoint(x: right.x * scale, y: right.y * scale))
        return path
    }
}
