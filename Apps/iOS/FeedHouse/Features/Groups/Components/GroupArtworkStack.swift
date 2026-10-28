import SwiftUI

/// Up to three podcast covers fanned out, first cover in front (Sketch "Artwork Stack": 72 × 44 pt).
/// The ring around each cover cuts it out of the one behind, so it must match the surface the stack sits on.
struct GroupArtworkStack: View, Equatable {
    static let size = CGSize(width: 72, height: 44)

    private static let coverSize: CGFloat = 40
    private static let ringSize: CGFloat = 44
    private static let ringRadius: CGFloat = 10
    private static let step: CGFloat = 14

    let artworkURLs: [URL?]
    var ringColor = Color(uiColor: .secondarySystemGroupedBackground)

    var body: some View {
        let covers = artworkURLs.isEmpty ? [nil] : Array(artworkURLs.prefix(3))
        ZStack(alignment: .topLeading) {
            // Back to front, so the first cover ends up on top.
            ForEach(Array(covers.enumerated()).reversed(), id: \.offset) { index, url in
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: Self.ringRadius, style: .continuous)
                        .fill(ringColor)
                        .frame(width: Self.ringSize, height: Self.ringSize)
                    ArtworkView(url: url, size: Self.coverSize, accessibilityLabel: "Podcast artwork")
                        .offset(x: 2, y: 2)
                }
                .offset(x: CGFloat(index) * Self.step)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        // The row or card that holds the stack already speaks the group's name and contents.
        .accessibilityHidden(true)
    }
}

#if DEBUG
#Preview("Group artwork stack · light") {
    PreviewHost { context in
        VStack(alignment: .leading, spacing: 16) {
            GroupArtworkStack(artworkURLs: [context.podcast.artworkURL, nil, context.podcast.artworkURL])
            GroupArtworkStack(artworkURLs: [context.podcast.artworkURL])
            GroupArtworkStack(artworkURLs: [])
        }
        .padding()
    }
}

#Preview("Group artwork stack · dark") {
    PreviewHost { context in
        VStack(alignment: .leading, spacing: 16) {
            GroupArtworkStack(artworkURLs: [context.podcast.artworkURL, nil, context.podcast.artworkURL])
            GroupArtworkStack(artworkURLs: [])
        }
        .padding()
        .background(Color(uiColor: .systemGroupedBackground))
    }
    .preferredColorScheme(.dark)
}
#endif
