import SwiftUI
import UIKit

struct PodcastRow: View {
    let title: String
    let subtitle: String?
    let artworkURL: URL?
    let hasNewEpisodes: Bool

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        title: String,
        subtitle: String? = nil,
        artworkURL: URL? = nil,
        hasNewEpisodes: Bool = false
    ) {
        self.title = title
        self.subtitle = subtitle
        self.artworkURL = artworkURL
        self.hasNewEpisodes = hasNewEpisodes
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    ArtworkView(url: artworkURL, size: 56, accessibilityLabel: "Artwork for \(title)")
                    details
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    ArtworkView(url: artworkURL, size: 56, accessibilityLabel: "Artwork for \(title)")
                    details
                    Spacer(minLength: 0)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
        .listRowBackground(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .truncationMode(.tail)

            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.tail)
            }

            if hasNewEpisodes {
                Label("New episodes", systemImage: "circle.fill")
                    .font(.caption)
                    .foregroundStyle(.tint)
            }
        }
    }
}
