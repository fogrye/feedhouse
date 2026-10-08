import CoreGraphics
import Foundation

/// The Now Playing background from the design system (Foundations → Player background): one gradient from the
/// artwork's dominant color at the top, through a base band of pure white or black at 0.40–0.55, to its second
/// color at the bottom. Each end is mixed toward the base as strongly as the secondary label allows.
enum PlayerBackgroundRecipe {
    /// Where the base band starts and ends, as fractions of the screen height.
    static let baseBand: ClosedRange<Double> = 0.40...0.55

    /// The top and bottom stops for the given artwork colors.
    static func stops(dominant: ArtworkColor, secondary: ArtworkColor, dark: Bool) -> (top: ArtworkColor, bottom: ArtworkColor) {
        let guardrail = dark ? Guardrail.dark : Guardrail.light
        return (
            guardrail.strongestStop(for: dominant, capPercent: dark ? 40 : 28),
            guardrail.strongestStop(for: secondary, capPercent: dark ? 32 : 22)
        )
    }

    /// Secondary label contrast that every stop must keep: 3.0:1 in light (the design's deliberate floor, since
    /// the label is only 3.44:1 on white), 4.5:1 in dark. Contrast is compared at two decimals, as the design's
    /// checker reports it.
    private struct Guardrail {
        let base: ArtworkColor
        let label: ArtworkColor
        let labelOpacity: Double
        let minimumContrast: Double

        static let light = Guardrail(
            base: ArtworkColor(red: 1, green: 1, blue: 1),
            label: ArtworkColor(red: 60.0 / 255, green: 60.0 / 255, blue: 67.0 / 255),
            labelOpacity: 0.6,
            minimumContrast: 3.0
        )
        static let dark = Guardrail(
            base: ArtworkColor(red: 0, green: 0, blue: 0),
            label: ArtworkColor(red: 235.0 / 255, green: 235.0 / 255, blue: 245.0 / 255),
            labelOpacity: 0.6,
            minimumContrast: 4.5
        )

        /// Steps the share of `color` down 1% at a time from the cap until the label passes.
        func strongestStop(for color: ArtworkColor, capPercent: Int) -> ArtworkColor {
            for percent in stride(from: capPercent, through: 1, by: -1) {
                let stop = color.mixed(toward: base, share: Double(percent) / 100)
                let text = label.mixed(toward: stop, share: labelOpacity)
                if (text.contrast(with: stop) * 100).rounded() / 100 >= minimumContrast {
                    return stop
                }
            }
            return base
        }
    }
}

/// Picks the artwork's dominant and second colors for the player background.
enum ArtworkAmbientColors {
    static let sampleSide = 24
    private static let minimumChroma = 0.04
    private static let binCount = 12
    private static let minimumHueSeparation = 30.0
    private static let minimumSecondaryShare = 0.10

    /// Buckets the 24×24 sample's chromatic pixels (Oklch chroma ≥ 0.04) into twelve 30° hue bins weighted by
    /// chroma. Dominant is the heaviest bin; second is the heaviest other bin whose mean hue is at least 30° away
    /// and that holds at least 10% of the chromatic pixels. A bin's color is its chroma-weighted Oklab mean.
    /// Without a second color, `companion(of:)` stands in. Without any chromatic pixel, the average color is
    /// the dominant.
    static func extract(from image: CGImage) -> (dominant: ArtworkColor, secondary: ArtworkColor)? {
        guard let pixels = sample(image) else { return nil }

        var bins = [Bin](repeating: Bin(), count: binCount)
        var average = Bin()
        var chromaticCount = 0
        for pixel in pixels {
            let lab = Oklab(pixel)
            average.add(lab, weight: 1)
            guard lab.chroma >= minimumChroma else { continue }
            let index = Int(lab.hueDegrees / (360 / Double(binCount))) % binCount
            bins[index].add(lab, weight: lab.chroma)
            chromaticCount += 1
        }
        guard average.count > 0 else { return nil }

        guard let dominantIndex = bins.indices.filter({ bins[$0].count > 0 }).max(by: { bins[$0].weight < bins[$1].weight }) else {
            let dominant = average.mean.rgb
            return (dominant, companion(of: dominant))
        }
        let dominant = bins[dominantIndex].mean
        let secondary = bins.indices
            .filter { index in
                index != dominantIndex
                    && Double(bins[index].count) >= minimumSecondaryShare * Double(chromaticCount)
                    && hueDistance(bins[index].mean.hueDegrees, dominant.hueDegrees) >= minimumHueSeparation
            }
            .max { bins[$0].weight < bins[$1].weight }
            .map { bins[$0].mean.rgb }
        return (dominant.rgb, secondary ?? companion(of: dominant.rgb))
    }

    /// A quiet analogous companion: the Oklab midpoint of the color and the color rotated +60° in Oklch hue.
    static func companion(of color: ArtworkColor) -> ArtworkColor {
        let lab = Oklab(color)
        let angle = 60.0 * .pi / 180
        let rotated = Oklab(
            lightness: lab.lightness,
            a: lab.a * cos(angle) - lab.b * sin(angle),
            b: lab.a * sin(angle) + lab.b * cos(angle)
        )
        return Oklab(
            lightness: (lab.lightness + rotated.lightness) / 2,
            a: (lab.a + rotated.a) / 2,
            b: (lab.b + rotated.b) / 2
        ).rgb
    }

    private static func hueDistance(_ first: Double, _ second: Double) -> Double {
        let difference = abs(first - second).truncatingRemainder(dividingBy: 360)
        return min(difference, 360 - difference)
    }

    /// Un-premultiplied colours of the image drawn at `side`×`side`; fully transparent pixels are skipped.
    static func sample(_ image: CGImage, side: Int = sampleSide) -> [ArtworkColor]? {
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let rendered = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return false
            }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard rendered else { return nil }
        return stride(from: 0, to: bytes.count, by: 4).compactMap { index in
            let alpha = Double(bytes[index + 3]) / 255
            guard alpha > 0 else { return nil }
            return ArtworkColor(
                red: min(Double(bytes[index]) / 255 / alpha, 1),
                green: min(Double(bytes[index + 1]) / 255 / alpha, 1),
                blue: min(Double(bytes[index + 2]) / 255 / alpha, 1)
            )
        }
    }

    private struct Bin {
        var weight = 0.0
        var count = 0
        var lightness = 0.0
        var a = 0.0
        var b = 0.0

        mutating func add(_ lab: Oklab, weight: Double) {
            self.weight += weight
            count += 1
            lightness += lab.lightness * weight
            a += lab.a * weight
            b += lab.b * weight
        }

        var mean: Oklab {
            Oklab(lightness: lightness / weight, a: a / weight, b: b / weight)
        }
    }
}

/// A color in Oklab, converted from and to gamma-encoded sRGB.
struct Oklab {
    let lightness: Double
    let a: Double
    let b: Double

    init(lightness: Double, a: Double, b: Double) {
        self.lightness = lightness
        self.a = a
        self.b = b
    }

    init(_ color: ArtworkColor) {
        let red = Self.linear(color.red)
        let green = Self.linear(color.green)
        let blue = Self.linear(color.blue)
        let long = cbrt(0.4122214708 * red + 0.5363325363 * green + 0.0514459929 * blue)
        let medium = cbrt(0.2119034982 * red + 0.6806995451 * green + 0.1073969566 * blue)
        let short = cbrt(0.0883024619 * red + 0.2817188376 * green + 0.6299787005 * blue)
        lightness = 0.2104542553 * long + 0.7936177850 * medium - 0.0040720468 * short
        a = 1.9779984951 * long - 2.4285922050 * medium + 0.4505937099 * short
        b = 0.0259040371 * long + 0.7827717662 * medium - 0.8086757660 * short
    }

    var chroma: Double { (a * a + b * b).squareRoot() }

    var hueDegrees: Double {
        let degrees = atan2(b, a) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }

    /// The nearest sRGB color, clamped to the gamut.
    var rgb: ArtworkColor {
        let long = pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3)
        let medium = pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3)
        let short = pow(lightness - 0.0894841775 * a - 1.2914855480 * b, 3)
        return ArtworkColor(
            red: Self.gamma(4.0767416621 * long - 3.3077115913 * medium + 0.2309699292 * short),
            green: Self.gamma(-1.2684380046 * long + 2.6097574011 * medium - 0.3413193965 * short),
            blue: Self.gamma(-0.0041960863 * long - 0.7034186147 * medium + 1.7076147010 * short)
        )
    }

    private static func linear(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    private static func gamma(_ value: Double) -> Double {
        let clamped = min(max(value, 0), 1)
        return clamped <= 0.0031308 ? 12.92 * clamped : 1.055 * pow(clamped, 1 / 2.4) - 0.055
    }
}

extension ArtworkColor {
    /// Mixes in gamma-encoded sRGB: `share` of this color, the rest `base`.
    func mixed(toward base: ArtworkColor, share: Double) -> ArtworkColor {
        ArtworkColor(
            red: red * share + base.red * (1 - share),
            green: green * share + base.green * (1 - share),
            blue: blue * share + base.blue * (1 - share),
            opacity: opacity
        )
    }

    /// WCAG relative luminance.
    var luminance: Double {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG contrast ratio.
    func contrast(with other: ArtworkColor) -> Double {
        let lighter = max(luminance, other.luminance)
        let darker = min(luminance, other.luminance)
        return (lighter + 0.05) / (darker + 0.05)
    }
}
