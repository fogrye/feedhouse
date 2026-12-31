import FeedHouseCore
import SwiftUI
import UIKit
import XCTest
@testable import FeedHouse

final class PlayerAmbientTests: XCTestCase {
    /// The four samples in the design's Foundations → Player background, top and bottom, light and dark.
    func testBackgroundStopsMatchTheDesignSamples() {
        let samples: [(dominant: String, secondary: String, light: (String, String), dark: (String, String))] = [
            ("#006F68", "#236A7B", ("#C7DFDE", "#CFDEE2"), ("#002C2A", "#0B2227")),
            ("#C8323C", "#1E9C96", ("#F3D2D4", "#CEE9E8"), ("#501418", "#0A3230")),
            ("#1F5FBF", "#F2C230", ("#CEDCF1", "#FCF2D1"), ("#0C264C", "#46380E")),
            ("#F28C28", "#6B3FA0", ("#FBDFC3", "#E0D7EB"), ("#55310E", "#221433")),
        ]
        for sample in samples {
            let dominant = color(sample.dominant)
            let secondary = color(sample.secondary)
            let light = PlayerBackgroundRecipe.stops(dominant: dominant, secondary: secondary, dark: false)
            let dark = PlayerBackgroundRecipe.stops(dominant: dominant, secondary: secondary, dark: true)
            XCTAssertEqual(hex(light.top), sample.light.0, sample.dominant)
            XCTAssertEqual(hex(light.bottom), sample.light.1, sample.dominant)
            XCTAssertEqual(hex(dark.top), sample.dark.0, sample.dominant)
            XCTAssertEqual(hex(dark.bottom), sample.dark.1, sample.dominant)
        }
    }

    /// The rendered fallback background matches the design's Petrol stops at the top, base band and bottom.
    @MainActor
    func testRenderedFallbackBackgroundMatchesTheDesign() throws {
        for (scheme, expected) in [
            (ColorScheme.light, ["#C7DFDE", "#FFFFFF", "#CFDEE2"]),
            (ColorScheme.dark, ["#002C2A", "#000000", "#0B2227"]),
        ] {
            let renderer = ImageRenderer(
                content: PlayerAmbient(palette: .fallback)
                    .environment(\.colorScheme, scheme)
                    .frame(width: 40, height: 400)
            )
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.cgImage)
            let rows = [0, Int(Double(image.height) * 0.475), image.height - 1]
            for (row, hex) in zip(rows, expected) {
                let rendered = pixel(in: image, x: 20, y: row)
                // Rendering rounds to 8 bits per channel, so allow one step.
                XCTAssertTrue(zip(rendered, channels(hex)).allSatisfy { abs($0 - $1) <= 1 }, "\(scheme) \(row): \(rendered) vs \(hex)")
            }
        }
    }

    /// A wide or tall cover fills the square and stays inside it, so it matches the square the player morph flies.
    @MainActor
    func testNonSquareArtworkStaysInsideItsFrame() throws {
        for size in [CGSize(width: 160, height: 90), CGSize(width: 90, height: 160)] {
            let cover = UIGraphicsImageRenderer(size: size).image { context in
                UIColor.red.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
            let prepared = PreparedSnapshot(
                input: PlayerPreparedInput(
                    identity: PlaybackIdentity(
                        episodeID: EpisodeID(feedID: FeedID(rawValue: "feed"), guid: "episode"), itemGeneration: 1
                    ),
                    title: "Episode", podcastTitle: "Show", author: nil, publicationDate: nil, duration: nil,
                    artworkURL: nil, chapters: []
                ),
                artwork: cover, palette: .fallback, revision: 1
            )
            let renderer = ImageRenderer(
                content: PreparedArtworkView(prepared: prepared, cornerRadius: 8)
                    .frame(width: 40, height: 40)
                    .frame(width: 120, height: 120)
            )
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.cgImage)
            XCTAssertGreaterThan(pixel(in: image, x: 60, y: 60)[0], 200, "\(size) fills the center")
            XCTAssertGreaterThan(pixel(in: image, x: 60, y: 42)[0], 200, "\(size) reaches the top edge")
            XCTAssertGreaterThan(pixel(in: image, x: 42, y: 60)[0], 200, "\(size) reaches the leading edge")
            for (x, y) in [(36, 60), (84, 60), (60, 36), (60, 84), (40, 40)] {
                XCTAssertEqual(pixel(in: image, x: x, y: y), [0, 0, 0], "\(size) spills to \(x), \(y)")
            }
        }
    }

    func testCompanionOfPetrolIsTheDesignFallbackSecondColor() {
        XCTAssertEqual(hex(ArtworkAmbientColors.companion(of: color("#006F68"))), "#236A7B")
        XCTAssertEqual(hex(ArtworkPalette.fallback.dominant), "#006F68")
        XCTAssertEqual(hex(ArtworkPalette.fallback.secondary), "#236A7B")
    }

    func testExtractionPicksTheHeaviestHueAndADistinctSecondHue() throws {
        let image = try XCTUnwrap(drawn([
            (UIColor(red: 0.78, green: 0.2, blue: 0.24, alpha: 1), CGRect(x: 0, y: 0, width: 24, height: 16)),
            (UIColor(red: 0.12, green: 0.61, blue: 0.59, alpha: 1), CGRect(x: 0, y: 16, width: 24, height: 8)),
        ]))
        let colors = try XCTUnwrap(ArtworkAmbientColors.extract(from: image))
        XCTAssertGreaterThan(colors.dominant.red, colors.dominant.green)
        XCTAssertGreaterThan(colors.secondary.green, colors.secondary.red)
    }

    func testExtractionFallsBackToACompanionForMonochromeArtwork() throws {
        let image = try XCTUnwrap(drawn([
            (UIColor(white: 0.4, alpha: 1), CGRect(x: 0, y: 0, width: 24, height: 24)),
        ]))
        let colors = try XCTUnwrap(ArtworkAmbientColors.extract(from: image))
        XCTAssertEqual(hex(colors.secondary), hex(ArtworkAmbientColors.companion(of: colors.dominant)))
    }

    private func color(_ hex: String) -> ArtworkColor {
        let value = Int(hex.dropFirst(), radix: 16) ?? 0
        return ArtworkColor(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    private func hex(_ color: ArtworkColor) -> String {
        String(
            format: "#%02X%02X%02X",
            Int((color.red * 255).rounded()),
            Int((color.green * 255).rounded()),
            Int((color.blue * 255).rounded())
        )
    }

    private func channels(_ hex: String) -> [Int] {
        let value = Int(hex.dropFirst(), radix: 16) ?? 0
        return [(value >> 16) & 0xFF, (value >> 8) & 0xFF, value & 0xFF]
    }

    private func pixel(in image: CGImage, x: Int, y: Int) -> [Int] {
        var bytes = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            context?.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        }
        return [Int(bytes[0]), Int(bytes[1]), Int(bytes[2])]
    }

    private func drawn(_ fills: [(UIColor, CGRect)]) -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24), format: format).image { context in
            for (color, rect) in fills {
                color.setFill()
                context.fill(rect)
            }
        }.cgImage
    }

    func testPalettePrefersAColorfulArtworkAccentOverDarkBackground() {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            UIColor(red: 0.02, green: 0.12, blue: 0.25, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            UIColor(red: 1, green: 0.45, blue: 0.2, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }

        let accent = ArtworkStore.palette(for: image).background
        XCTAssertGreaterThan(accent.red, accent.blue)
        XCTAssertGreaterThan(accent.green, accent.blue)
    }

    @MainActor
    func testSeparatePlayerPresentationsDoNotHideEachOthersMiniEndpoint() {
        let first = PlayerMorphCoordinator()
        let second = PlayerMorphCoordinator()
        let miniFrame = CGRect(x: 0, y: 700, width: 320, height: 58)
        let artworkFrame = CGRect(x: 12, y: 710, width: 38, height: 38)
        for morph in [first, second] {
            morph.register(.miniSurface, frame: miniFrame, renderView: nil, placement: .expanded)
            morph.register(.miniArtwork, frame: artworkFrame, renderView: nil, placement: .expanded)
            morph.register(.miniChromeRow, frame: miniFrame, renderView: nil, placement: .expanded)
        }

        first.prepareForPresentation()
        first.hideMiniRenderEndpoint()
        XCTAssertTrue(first.miniRenderEndpointHidden)
        XCTAssertFalse(first.chromeVisible)
        XCTAssertFalse(second.miniRenderEndpointHidden)
        XCTAssertTrue(second.chromeVisible)
        XCTAssertEqual(second.activeMiniEndpoint()?.artworkFrame, artworkFrame)
    }

    @MainActor
    func testMoonPhaseKeepsDiskFixedWhileLeftIlluminationWanes() {
        let bounds = CGRect(x: 0, y: 0, width: 20, height: 20)
        let full = MoonPhase(fullness: 1).path(in: bounds).cgPath
        let gibbous = MoonPhase(fullness: 0.75).path(in: bounds).cgPath
        let quarter = MoonPhase(fullness: 0.5).path(in: bounds).cgPath
        let crescent = MoonPhase(fullness: 0.1).path(in: bounds).cgPath
        let new = MoonPhase(fullness: 0).path(in: bounds).cgPath
        XCTAssertTrue(full.contains(CGPoint(x: 18, y: 10)))
        XCTAssertTrue(gibbous.contains(CGPoint(x: 14, y: 10)))
        XCTAssertFalse(gibbous.contains(CGPoint(x: 16, y: 10)))
        XCTAssertTrue(quarter.contains(CGPoint(x: 9, y: 10)))
        XCTAssertFalse(quarter.contains(CGPoint(x: 11, y: 10)))
        XCTAssertTrue(crescent.contains(CGPoint(x: 1, y: 10)))
        XCTAssertFalse(crescent.contains(CGPoint(x: 3, y: 10)))
        XCTAssertFalse(new.contains(CGPoint(x: 0.1, y: 10)))
    }
}
