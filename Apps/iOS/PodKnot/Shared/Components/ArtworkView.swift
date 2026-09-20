import SwiftUI

struct ArtworkView: View {
    let url: URL?
    let size: CGFloat
    let accessibilityLabel: String

    @Environment(ArtworkStore.self) private var artworkStore
    @State private var snapshot = ArtworkSnapshot.fallback

    init(url: URL?, size: CGFloat, accessibilityLabel: String = "Artwork") {
        self.url = url
        self.size = size
        self.accessibilityLabel = accessibilityLabel
    }

    var body: some View {
        ZStack {
            if let image = snapshot.image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle()
                    .fill(snapshot.palette.background.color)
                Image(systemName: "photo")
                    .font(.system(size: size * 0.32, weight: .medium))
                    .foregroundStyle(snapshot.palette.foreground.color)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: min(size * 0.2, 18), style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(snapshot.isFallback ? "Artwork unavailable" : accessibilityLabel)
        .accessibilityValue(snapshot.isFallback ? "Unavailable" : "Available")
        .accessibilityIdentifier(snapshot.isFallback ? "artwork.placeholder" : "artwork.cover")
        .task(id: url) {
            snapshot = .fallback
            let artwork = await artworkStore.artwork(for: url)
            guard !Task.isCancelled else {
                return
            }
            snapshot = artwork
        }
    }
}
