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

    /// Hosts `view` in its own window at `size` with fixed traits, waits until the screen has settled, then compares
    /// the drawn hierarchy. The window ignores the device's safe areas so the image does not depend on the simulator
    /// model's notch.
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

        let strategy = Snapshotting<UIImage, UIImage>.image(
            precision: 0.99, perceptualPrecision: 0.98, scale: Self.scale
        )
        let name = name ?? (style == .dark ? "dark" : "light")
        let reference = Self.reference(for: strategy, named: name, file: file, testName: testName)
        let decoded = try await settledImage(
            of: host,
            size: size,
            reaching: reference.map { reference in { strategy.diffing.diffV2(reference, $0) == nil } },
            file: file, line: line
        )

        withSnapshotTesting(record: Self.recordMode) {
            assertSnapshot(of: decoded, as: strategy, named: name, file: file, testName: testName, line: line)
        }
    }

    /// Content that arrives asynchronously lands after a delay no fixed wait can bound: the show notes on an episode
    /// page are read from the database and then rendered from HTML, which takes a few milliseconds on a laptop and
    /// seconds on a loaded CI runner. So this renders the screen until it has stopped changing and, when there is a
    /// reference to compare with, has reached it. A screen that never does is returned as it stands at the deadline
    /// and fails the assertion with that image. While recording there is no reference, so a stable screen is enough;
    /// look at what was recorded.
    private func settledImage(
        of host: UIViewController,
        size: CGSize,
        reaching matches: ((UIImage) -> Bool)?,
        file: StaticString,
        line: UInt
    ) async throws -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = Self.scale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let deadline = ContinuousClock.now + Self.settleTimeout
        var previous: Data?
        var rejected: Data?
        while true {
            try await Task.sleep(for: Self.settleInterval)
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            let image = renderer.image { _ in
                host.view.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
            }

            // The library only falls back to its perceptual comparison after a byte-exact check of 8-bit sRGB copies
            // fails (a one-level rounding difference is enough, as on the CI runner's GPU-less simulators). That
            // comparison measures the in-memory image against the PNG-decoded reference, and the two are not
            // interpreted alike, so identical-looking images fail. Comparing the decoded PNG of the new image keeps
            // both sides on the same path.
            let encoded = try XCTUnwrap(image.pngData(), file: file, line: line)
            let decoded = try XCTUnwrap(UIImage(data: encoded, scale: Self.scale), file: file, line: line)

            // Compare a screen with the reference only once it has held still for a frame, and only once per image.
            if encoded == previous, encoded != rejected {
                guard let matches else { return decoded }
                if matches(decoded) { return decoded }
                rejected = encoded
            }
            previous = encoded
            if ContinuousClock.now >= deadline { return decoded }
        }
    }

    /// The recorded image for this assertion, found where the library keeps it: `__Snapshots__/<test file>/` beside
    /// the test file, named `<test>.<name>.png`. Nil while recording over it, or when there is none yet.
    private static func reference(
        for strategy: Snapshotting<UIImage, UIImage>,
        named name: String,
        file: StaticString,
        testName: String
    ) -> UIImage? {
        guard recordMode != .all else { return nil }
        let source = URL(fileURLWithPath: "\(file)")
        let url = source.deletingLastPathComponent()
            .appendingPathComponent("__Snapshots__")
            .appendingPathComponent(source.deletingPathExtension().lastPathComponent)
            .appendingPathComponent("\(sanitized(testName)).\(sanitized(name)).png")
        return FileManager.default.contents(atPath: url.path).map(strategy.diffing.fromData)
    }

    private static func sanitized(_ component: String) -> String {
        component
            .replacingOccurrences(of: "\\W+", with: "-", options: .regularExpression)
            .replacingOccurrences(of: "^-|-$", with: "", options: .regularExpression)
    }

    /// Longest a screen may take to settle, generous because a loaded CI runner needed 10 s for this page's two
    /// renders. A screen that will never match its reference costs this much before it fails.
    private static let settleTimeout: Duration = .seconds(15)
    private static let settleInterval: Duration = .milliseconds(100)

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
