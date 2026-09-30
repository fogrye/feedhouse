import SwiftUI

private struct ArtworkViewRequest: Hashable {
    let url: URL?
    let maxPixelSize: Int
}

struct ArtworkView: View {
    let url: URL?
    let size: CGFloat
    let accessibilityLabel: String

    @Environment(ArtworkStore.self) private var artworkStore
    @Environment(\.displayScale) private var displayScale
    @State private var snapshot = ArtworkSnapshot.fallback
    @State private var displayedURL: URL?

    private var request: ArtworkViewRequest {
        let pixels = max(1, Int(ceil(size * displayScale)))
        return ArtworkViewRequest(url: url, maxPixelSize: ArtworkStore.normalizedPixelSize(pixels))
    }

    /// Artwork corners scale with the artwork: size × 0.2, capped at 18 pt.
    static func cornerRadius(for size: CGFloat) -> CGFloat {
        min(size * 0.2, 18)
    }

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
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius(for: size), style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(snapshot.isFallback ? "Artwork unavailable" : accessibilityLabel)
        .accessibilityValue(snapshot.isFallback ? "Unavailable" : "Available")
        .accessibilityIdentifier(snapshot.isFallback ? "artwork.placeholder" : "artwork.cover")
        .task(id: request) {
            if displayedURL != url {
                snapshot = .fallback
                displayedURL = url
            }
            for await artwork in artworkStore.updates(for: url, maxPixelSize: request.maxPixelSize) {
                guard !Task.isCancelled else { return }
                if artwork.isFallback && !snapshot.isFallback { continue }
                snapshot = artwork
            }
        }
    }
}

#if DEBUG
#Preview("Artwork · fallback sizes") {
    PreviewHost { _ in
        HStack(spacing: 20) {
            ArtworkView(url: nil, size: 56)
            ArtworkView(url: nil, size: 120)
        }
        .padding()
    }
}
#endif
