import SwiftUI
import UIKit

/// Episode artwork from the shared `ArtworkStore`. Fills its frame (`scaledToFill`); the caller sets the frame and
/// clip shape. An image the store already delivered draws on the first frame; otherwise the placeholder shows
/// until the load finishes.
struct WatchArtwork: View {
    private static let pixelSize = 256

    let url: URL?
    let store: ArtworkStore
    @State private var loaded: (url: URL, image: UIImage)?

    var body: some View {
        Group {
            if let image = displayedImage {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    WatchStyle.accentSoft
                    Image(systemName: "waveform")
                        .font(.title2).foregroundStyle(WatchStyle.accent)
                }
            }
        }
        .task(id: url) {
            guard let url else { return }
            for await snapshot in store.updates(for: url, maxPixelSize: Self.pixelSize) {
                guard let image = snapshot.image else { continue }
                loaded = (url, image)
            }
        }
    }

    private var displayedImage: UIImage? {
        if let loaded, loaded.url == url { return loaded.image }
        return store.cachedSnapshot(for: url, maxPixelSize: Self.pixelSize)?.image
    }
}
