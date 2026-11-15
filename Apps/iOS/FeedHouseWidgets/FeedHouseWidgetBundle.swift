import SwiftUI
import WidgetKit

@main
struct FeedHouseWidgetBundle: WidgetBundle {
    var body: some Widget {
        UpNextWidget()
        GroupWidget()
        NowPlayingAccessoryWidget()
        PlayPauseControl()
        PlayGroupControl()
    }
}
