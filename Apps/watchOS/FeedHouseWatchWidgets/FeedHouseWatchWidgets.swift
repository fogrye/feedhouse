import SwiftUI
import WidgetKit

/// FeedHouse's Smart Stack and watch-face entry: the app mark, which opens the Watch app.
@main
struct FeedHouseWatchWidgets: WidgetBundle {
    var body: some Widget {
        FeedHouseLauncherWidget()
        NowPlayingWidget()
        OnWatchWidget()
    }
}

struct FeedHouseLauncherWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "xyz.kuvshynov.FeedHouse.launcher", provider: LauncherProvider()) { _ in
            LauncherView()
                .unredacted()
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
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        switch family {
        case .accessoryInline:
            Label("FeedHouse", systemImage: "house")
        case .accessoryCorner:
            FeedHouseMark(isFullColor: renderingMode == .fullColor)
                .padding(4)
                .widgetLabel("FeedHouse")
        default:
            ZStack {
                if renderingMode == .fullColor {
                    FeedHouseMark(isFullColor: true)
                } else {
                    AccessoryWidgetBackground()
                    FeedHouseMark(isFullColor: false)
                        .padding(5)
                }
            }
        }
    }
}

/// The app icon's mark, drawn from vector images in the asset catalog: the system renders previews of
/// a widget without running its drawing code, and images are what it shows reliably.
/// Full colour is the icon itself; tinted faces get a template roof and an accented signal.
struct FeedHouseMark: View {
    let isFullColor: Bool

    var body: some View {
        Group {
            if isFullColor {
                Image("WidgetMarkColor").resizable().scaledToFit()
            } else {
                ZStack {
                    Image("WidgetRoof").resizable().scaledToFit()
                    Image("WidgetSignal").resizable().scaledToFit().widgetAccentable()
                }
            }
        }
        .accessibilityLabel("FeedHouse")
    }
}
