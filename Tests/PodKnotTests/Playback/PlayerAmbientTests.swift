import SwiftUI
import UIKit
import XCTest
@testable import PodKnot

final class PlayerAmbientTests: XCTestCase {
    func testAmbientColorsStayPastelAndUseAnAnalogousSecondHue() {
        let warm = ArtworkColor(red: 1, green: 0.45, blue: 0.15)
        let warmSecondary = warm.ambientSecondary
        XCTAssertGreaterThan(warmSecondary.blue, warmSecondary.green)

        let cool = ArtworkColor(red: 0.15, green: 0.75, blue: 0.65)
        let coolSecondary = cool.ambientSecondary
        XCTAssertGreaterThan(coolSecondary.blue, coolSecondary.red)

        let pastel = warm.mixed(withWhite: 0.8)
        XCTAssertGreaterThan(pastel.green, warm.green)
        XCTAssertGreaterThan(pastel.blue, warm.blue)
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
