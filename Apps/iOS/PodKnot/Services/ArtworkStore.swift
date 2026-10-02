import Foundation
import ImageIO
import Observation
import SwiftUI
import UIKit

struct ArtworkColor: Hashable, Sendable {
    let red: Double
    let green: Double
    let blue: Double
    let opacity: Double

    init(red: Double, green: Double, blue: Double, opacity: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.opacity = opacity
    }

    var color: Color {
        Color(red: red, green: green, blue: blue, opacity: opacity)
    }
}

struct ArtworkPalette: Hashable, Sendable {
    let background: ArtworkColor
    let foreground: ArtworkColor
    /// The player background's top and bottom colors (see `PlayerBackgroundRecipe`).
    let dominant: ArtworkColor
    let secondary: ArtworkColor

    /// Without artwork the player background uses the Petrol accent and its companion.
    static let fallback = ArtworkPalette(
        background: ArtworkColor(red: 0.22, green: 0.24, blue: 0.28),
        foreground: ArtworkColor(red: 1, green: 1, blue: 1),
        dominant: ArtworkColor(red: 0, green: 111.0 / 255, blue: 104.0 / 255),
        secondary: ArtworkColor(red: 35.0 / 255, green: 106.0 / 255, blue: 123.0 / 255)
    )
}

struct ArtworkSnapshot: @unchecked Sendable {
    let image: UIImage?
    let palette: ArtworkPalette
    let isFallback: Bool

    static let fallback = ArtworkSnapshot(image: nil, palette: .fallback, isFallback: true)
}

/// UI facade. Networking, decoding, memory-cache bookkeeping and disk I/O are
/// isolated from the main actor by ArtworkPipeline and ArtworkDiskCache.
@MainActor @Observable final class ArtworkStore {
    private let pipeline: ArtworkPipeline
    @ObservationIgnored private var memoryWarningObserver: NSObjectProtocol?

    init(session: URLSession? = nil, diskCache: ArtworkDiskCache = ArtworkDiskCache()) {
        pipeline = ArtworkPipeline(session: session, disk: diskCache)
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.removeAllCachedArtwork()
            }
        }
    }

    isolated deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
    }

    func artwork(for url: URL?, maxPixelSize: Int = 512) async -> ArtworkSnapshot {
        guard let url = Self.normalizedURL(for: url) else { return .fallback }
        let size = Self.normalizedPixelSize(maxPixelSize)
        if let cached = await pipeline.cached(for: url, size: size) {
            if cached.expiresAt <= Date() {
                Task { [pipeline] in _ = await pipeline.refresh(url, size: size) }
            }
            return cached.snapshot ?? .fallback
        }
        return await pipeline.refresh(url, size: size).snapshot ?? .fallback
    }

    /// Delivers stale artwork immediately, then its revalidated replacement.
    /// Cancelling a subscriber never cancels a download shared with other views.
    func updates(for url: URL?, maxPixelSize: Int = 512) -> AsyncStream<ArtworkSnapshot> {
        let url = Self.normalizedURL(for: url)
        let size = Self.normalizedPixelSize(maxPixelSize)
        return AsyncStream { continuation in
            let task = Task { [pipeline] in
                defer { continuation.finish() }
                guard let url else {
                    continuation.yield(.fallback)
                    return
                }
                if let cached = await pipeline.cached(for: url, size: size) {
                    guard !Task.isCancelled else { return }
                    continuation.yield(cached.snapshot ?? .fallback)
                    if cached.expiresAt > Date() { return }
                }
                let refreshed = await pipeline.refresh(url, size: size)
                guard !Task.isCancelled else { return }
                continuation.yield(refreshed.snapshot ?? .fallback)
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Memory pressure must not discard the persistent cache.
    func removeAllCachedArtwork() {
        Task { [pipeline] in await pipeline.removeMemory() }
    }

    func clearCache() async throws { try await pipeline.clear() }
    func diskUsage() async throws -> Int { try await pipeline.diskUsage() }
    func maintain() async { await pipeline.maintain() }

    nonisolated static func normalizedURL(for url: URL?) -> URL? {
        guard let url,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              scheme == "http" || scheme == "https"
        else {
            return nil
        }

        components.scheme = scheme
        components.host = host
        components.fragment = nil
        if (scheme == "http" && components.port == 80) || (scheme == "https" && components.port == 443) {
            components.port = nil
        }
        return components.url
    }

    nonisolated static func normalizedPixelSize(_ value: Int) -> Int {
        switch max(1, value) {
        case ...128: 128
        case ...256: 256
        default: 512
        }
    }


    nonisolated static func palette(for image: UIImage) -> ArtworkPalette {
        guard let image = image.cgImage else { return .fallback }

        let side = 8
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let rendered = pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress,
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
        guard rendered else { return .fallback }

        var selected = (red: 0.0, green: 0.0, blue: 0.0, score: -1.0)
        var totals = (red: 0.0, green: 0.0, blue: 0.0)
        var count = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[index + 3]) / 255
            guard alpha > 0 else { continue }
            let red = min(Double(pixels[index]) / 255 / alpha, 1)
            let green = min(Double(pixels[index + 1]) / 255 / alpha, 1)
            let blue = min(Double(pixels[index + 2]) / 255 / alpha, 1)
            totals = (totals.red + red, totals.green + green, totals.blue + blue)
            count += 1

            let brightest = max(red, green, blue)
            let chroma = brightest - min(red, green, blue)
            let score = chroma * (0.5 + brightest * 0.5)
            if score > selected.score {
                selected = (red, green, blue, score)
            }
        }
        guard count > 0 else { return .fallback }

        let color = selected.score >= 0.08
            ? (selected.red, selected.green, selected.blue)
            : (totals.red / count, totals.green / count, totals.blue / count)
        let luminance = 0.2126 * color.0 + 0.7152 * color.1 + 0.0722 * color.2
        let ambient = ArtworkAmbientColors.extract(from: image)
        return ArtworkPalette(
            background: ArtworkColor(red: color.0, green: color.1, blue: color.2),
            foreground: luminance > 0.5
                ? ArtworkColor(red: 0, green: 0, blue: 0)
                : ArtworkColor(red: 1, green: 1, blue: 1),
            dominant: ambient?.dominant ?? ArtworkPalette.fallback.dominant,
            secondary: ambient?.secondary ?? ArtworkPalette.fallback.secondary
        )
    }
}
