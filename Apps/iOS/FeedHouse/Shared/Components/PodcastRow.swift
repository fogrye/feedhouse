import SwiftUI
import UIKit

struct PodcastRow: View {
    let title: String
    let subtitle: String?
    let artworkURL: URL?
    let newEpisodeCount: Int

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    ArtworkView(url: artworkURL, size: 56, accessibilityLabel: "Artwork for \(title)")
                    details
                    if newEpisodeCount > 0 {
                        newBadge
                    }
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    ArtworkView(url: artworkURL, size: 56, accessibilityLabel: "Artwork for \(title)")
                    details
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if newEpisodeCount > 0 {
                        newBadge
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
        .listRowBackground(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            if dynamicTypeSize.isAccessibilitySize {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
            } else {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: true, vertical: false)
                    .staticTrailingFade()
                    .frame(height: UIFont.preferredFont(forTextStyle: .headline).lineHeight)
            }

            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.tail)
            }
        }
    }

    private var newBadge: some View {
        HStack(spacing: 6) {
            Circle()
                .frame(width: 6, height: 6)
            Text(Self.badgeLabel(for: newEpisodeCount))
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.12), in: Capsule())
    }

    static func cappedCount(_ count: Int) -> String {
        count > 99 ? "99+" : "\(count)"
    }

    static func badgeLabel(for count: Int) -> String {
        "\(cappedCount(count)) new"
    }
}

#if DEBUG
#Preview("Podcast rows · badges and long titles") {
    PreviewHost { context in
        VStack(spacing: 12) {
            PodcastRow(
                title: context.podcast.title,
                subtitle: "A thoughtful show about life and discovery",
                artworkURL: context.podcast.artworkURL,
                newEpisodeCount: 4
            )
            PodcastRow(
                title: "An extraordinarily long name for a podcast about everything under the sun",
                subtitle: "Updated yesterday",
                artworkURL: nil,
                newEpisodeCount: 0
            )
        }
        .padding()
    }
}

#Preview("Podcast row · accessibility size") {
    PreviewHost { context in
        PodcastRow(
            title: context.podcast.title,
            subtitle: "Stories and conversations",
            artworkURL: context.podcast.artworkURL,
            newEpisodeCount: 102
        )
        .padding()
        .environment(\.dynamicTypeSize, .accessibility1)
    }
}
#endif
