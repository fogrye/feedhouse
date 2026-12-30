import SwiftUI

/// Settings' export row, with how many podcasts the file leaves out.
struct SubscriptionExportSection: View {
    @Environment(LibraryStore.self) private var library

    var body: some View {
        let leftOut = SubscriptionOPML(podcasts: library.podcasts).leftOutCount
        Section {
            ShareLink(item: SubscriptionExport(library: library), preview: SharePreview("FeedHouse Subscriptions")) {
                Label("Export Subscriptions (OPML)", systemImage: "square.and.arrow.up")
            }
            .accessibilityIdentifier("settings.subscriptions.export")
        } header: {
            Text("Subscriptions")
        } footer: {
            if leftOut > 0 {
                Text(leftOut == 1
                    ? "1 podcast isn’t exported: only your FeedHouse server provides it."
                    : "\(leftOut) podcasts aren’t exported: only your FeedHouse server provides them.")
            }
        }
    }
}
