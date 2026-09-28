import SwiftUI
import UIKit

struct PlayerAmbient: View {
    let artworkColor: ArtworkColor

    var body: some View {
        let primary = artworkColor.mixed(withWhite: 0.78)
        let secondary = artworkColor.ambientSecondary.mixed(withWhite: 0.82)

        ZStack {
            LinearGradient(
                stops: [
                    .init(color: primary.color, location: 0),
                    .init(color: artworkColor.mixed(withWhite: 0.985).color, location: 0.46),
                    .init(color: secondary.color, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            LinearGradient(
                stops: [
                    .init(color: primary.color.opacity(0.45), location: 0),
                    .init(color: primary.color.opacity(0.13), location: 0.34),
                    .init(color: .clear, location: 0.62)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.48),
                    .init(color: secondary.color.opacity(0.15), location: 0.76),
                    .init(color: secondary.color.opacity(0.32), location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

extension ArtworkColor {
    func mixed(withWhite amount: Double) -> ArtworkColor {
        ArtworkColor(
            red: red * (1 - amount) + amount,
            green: green * (1 - amount) + amount,
            blue: blue * (1 - amount) + amount,
            opacity: opacity
        )
    }

    var ambientSecondary: ArtworkColor {
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        let source = UIColor(red: red, green: green, blue: blue, alpha: opacity)
        guard source.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else {
            return self
        }
        let offset: CGFloat = hue < 0.15 ? -0.12 : 0.10
        let shiftedHue = (hue + offset + 1).truncatingRemainder(dividingBy: 1)
        let shifted = UIColor(hue: shiftedHue, saturation: saturation, brightness: brightness, alpha: alpha)
        var shiftedRed: CGFloat = 0
        var shiftedGreen: CGFloat = 0
        var shiftedBlue: CGFloat = 0
        shifted.getRed(&shiftedRed, green: &shiftedGreen, blue: &shiftedBlue, alpha: &alpha)
        return ArtworkColor(
            red: shiftedRed,
            green: shiftedGreen,
            blue: shiftedBlue,
            opacity: alpha
        )
    }
}

#if DEBUG
#Preview("Player Ambient") {
    PlayerAmbient(artworkColor: ArtworkColor(red: 0.14, green: 0.45, blue: 0.58, opacity: 1))
}
#endif
