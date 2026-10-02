import SwiftUI

/// The Now Playing background: the artwork's colors at the top and bottom over a white or black base band
/// (see `PlayerBackgroundRecipe`).
struct PlayerAmbient: View {
    let palette: ArtworkPalette
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        let ends = PlayerBackgroundRecipe.stops(dominant: palette.dominant, secondary: palette.secondary, dark: dark)
        let base: Color = dark ? .black : .white
        let band = PlayerBackgroundRecipe.baseBand
        // The design interpolates in Oklab; SwiftUI's perceptual space is the closest built-in match.
        let gradient = Gradient(stops: [
            .init(color: ends.top.color, location: 0),
            .init(color: base, location: band.lowerBound),
            .init(color: base, location: band.upperBound),
            .init(color: ends.bottom.color, location: 1)
        ]).colorSpace(.perceptual)

        Rectangle()
            .fill(.linearGradient(gradient, startPoint: .top, endPoint: .bottom))
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}

#if DEBUG
#Preview("Player Ambient · fallback") {
    PlayerAmbient(palette: .fallback)
}

#Preview("Player Ambient · fallback, dark") {
    PlayerAmbient(palette: .fallback)
        .preferredColorScheme(.dark)
}
#endif
