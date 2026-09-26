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

    static let fallback = ArtworkPalette(
        background: ArtworkColor(red: 0.22, green: 0.24, blue: 0.28),
        foreground: ArtworkColor(red: 1, green: 1, blue: 1)
    )
}

struct ArtworkSnapshot: @unchecked Sendable {
    let image: UIImage?
    let palette: ArtworkPalette
    let isFallback: Bool

    static let fallback = ArtworkSnapshot(image: nil, palette: .fallback, isFallback: true)
}

private final class CachedArtwork {
    let snapshot: ArtworkSnapshot

    init(_ snapshot: ArtworkSnapshot) {
        self.snapshot = snapshot
    }
}

@MainActor @Observable final class ArtworkStore {
    private let session: URLSession
    @ObservationIgnored private let cache = NSCache<NSURL, CachedArtwork>()
    private var requests: [URL: Task<ArtworkSnapshot, Never>] = [:]

    init(session: URLSession = .shared) {
        self.session = session
        cache.totalCostLimit = 48 * 1_024 * 1_024
        cache.countLimit = 80
    }

    func artwork(for url: URL?) async -> ArtworkSnapshot {
        guard let key = Self.normalizedURL(for: url) else {
            return .fallback
        }

        if let snapshot = cache.object(forKey: key as NSURL)?.snapshot {
            return snapshot
        }

        let request = requests[key] ?? Task { [session] in
            await Self.fetchArtwork(at: key, with: session)
        }
        requests[key] = request

        let snapshot = await request.value
        let image = snapshot.image?.cgImage
        let cost = image.map { $0.bytesPerRow * $0.height } ?? 1
        cache.setObject(CachedArtwork(snapshot), forKey: key as NSURL, cost: cost)
        requests[key] = nil
        return snapshot
    }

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

    private nonisolated static func fetchArtwork(at url: URL, with session: URLSession) async -> ArtworkSnapshot {
        do {
            let (data, response) = try await session.data(from: url)
            guard let response = response as? HTTPURLResponse,
                  (200 ..< 300).contains(response.statusCode),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: 512,
                      kCGImageSourceShouldCacheImmediately: true
                  ] as CFDictionary)
            else {
                return .fallback
            }
            let image = UIImage(cgImage: thumbnail)
            return ArtworkSnapshot(image: image, palette: palette(for: image), isFallback: false)
        } catch {
            return .fallback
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
        return ArtworkPalette(
            background: ArtworkColor(red: color.0, green: color.1, blue: color.2),
            foreground: luminance > 0.5
                ? ArtworkColor(red: 0, green: 0, blue: 0)
                : ArtworkColor(red: 1, green: 1, blue: 1)
        )
    }
}
