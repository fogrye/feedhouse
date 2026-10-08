import SwiftUI
import UIKit

struct AddPodcastCard<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 26, style: .continuous)
            )
    }
}

#if DEBUG
#Preview("Podcast Card") {
    AddPodcastCard {
        VStack(alignment: .leading, spacing: 8) {
            Text("Discover a podcast").font(.headline)
            Text("Search by title or paste an RSS feed URL.")
                .foregroundStyle(.secondary)
        }
    }
    .padding()
}
#endif
