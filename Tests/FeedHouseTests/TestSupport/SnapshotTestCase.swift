import SnapshotTesting
import SwiftUI
import UIKit
import XCTest
@testable import FeedHouse

/// Renders SwiftUI views in-process and compares them with reference PNGs in `__Snapshots__` beside the test file.
///
/// References are recorded on the iPhone 17 Pro simulator (iOS 27). Recording is opt-in only:
/// pass `TEST_RUNNER_SNAPSHOT_TESTING_RECORD=all` (or `failed`/`missing`) to `xcodebuild`, which reaches the
/// test process as `SNAPSHOT_TESTING_RECORD`. Without it, a missing or different reference fails the test.
@MainActor
class SnapshotTestCase: XCTestCase {
    /// iPhone 17 Pro portrait, in points.
    static let screen = CGSize(width: 402, height: 874)

    private var savedTimeZone: TimeZone?
    private var savedAnimationsEnabled = true

    override func setUp() async throws {
        try await super.setUp()
        savedTimeZone = NSTimeZone.default
        NSTimeZone.default = Self.timeZone
        savedAnimationsEnabled = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
    }

    override func tearDown() async throws {
        if let savedTimeZone { NSTimeZone.default = savedTimeZone }
        UIView.setAnimationsEnabled(savedAnimationsEnabled)
        try await super.tearDown()
    }

    /// Hosts `view` in its own window at `size` with fixed traits, lets it settle, then compares the drawn hierarchy.
    /// The window ignores the device's safe areas so the image does not depend on the simulator model's notch.
    func assertViewSnapshot(
        _ view: some View,
        size: CGSize,
        style: UIUserInterfaceStyle = .light,
        named name: String? = nil,
        file: StaticString = #filePath,
        testName: String = #function,
        line: UInt = #line
    ) async throws {
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            file: file, line: line
        )
        let host = UIHostingController(rootView: AnyView(
            view
                .environment(\.locale, Self.locale)
                .environment(\.timeZone, Self.timeZone)
                .environment(\.calendar, Self.calendar)
                .environment(\.dynamicTypeSize, .large)
                .transaction { $0.disablesAnimations = true }
        ))
        host.safeAreaRegions = []
        host.traitOverrides.userInterfaceStyle = style
        host.traitOverrides.preferredContentSizeCategory = .large
        host.traitOverrides.displayScale = Self.scale
        host.view.backgroundColor = .systemBackground

        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = host
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        // Long enough for SwiftUI to lay out and resolve tasks, well short of the 2 s marquee start delay.
        for _ in 0 ..< 3 {
            try await Task.sleep(for: .milliseconds(100))
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = Self.scale
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            host.view.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
        }

        // The library only falls back to its perceptual comparison after a byte-exact check of 8-bit sRGB copies fails
        // (a one-level rounding difference is enough, as on the CI runner's GPU-less simulators). That comparison
        // measures the in-memory image against the PNG-decoded reference, and the two are not interpreted alike, so
        // identical-looking images fail. Comparing the decoded PNG of the new image keeps both sides on the same path.
        let encoded = try XCTUnwrap(image.pngData(), file: file, line: line)
        let decoded = try XCTUnwrap(UIImage(data: encoded, scale: Self.scale), file: file, line: line)

        withSnapshotTesting(record: Self.recordMode) {
            assertSnapshot(
                of: decoded,
                as: .image(precision: 0.99, perceptualPrecision: 0.98, scale: Self.scale),
                named: name ?? (style == .dark ? "dark" : "light"),
                file: file, testName: testName, line: line
            )
        }
    }

    private static let scale: CGFloat = 3
    private static let locale = Locale(identifier: "en_US")
    private static let timeZone = TimeZone(identifier: "UTC")!
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = timeZone
        return calendar
    }()

    /// Never records unless the run explicitly asks for it.
    private static var recordMode: SnapshotTestingConfiguration.Record {
        ProcessInfo.processInfo.environment["SNAPSHOT_TESTING_RECORD"]
            .flatMap(SnapshotTestingConfiguration.Record.init(rawValue:)) ?? .never
    }
}
