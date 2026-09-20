import Foundation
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

@MainActor @Observable final class ArtworkStore {
    private let session: URLSession
    private var cache: [URL: ArtworkSnapshot] = [:]
    private var requests: [URL: Task<ArtworkSnapshot, Never>] = [:]

    init(session: URLSession = .shared) {
        self.session = session
    }

    func artwork(for url: URL?) async -> ArtworkSnapshot {
        guard let key = Self.normalizedURL(for: url) else {
            return .fallback
        }

        if let snapshot = cache[key] {
            return snapshot
        }

        let request = requests[key] ?? Task { [session] in
            await Self.fetchArtwork(at: key, with: session)
        }
        requests[key] = request

        let snapshot = await request.value
        cache[key] = snapshot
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
                  let image = UIImage(data: data)?.preparingForDisplay(),
                  image.size.width > 0,
                  image.size.height > 0
            else {
                return .fallback
            }

            return ArtworkSnapshot(image: image, palette: palette(for: image), isFallback: false)
        } catch {
            return .fallback
        }
    }

    private nonisolated static func palette(for image: UIImage) -> ArtworkPalette {
        guard let image = image.cgImage else {
            return .fallback
        }

        var pixel = [UInt8](repeating: 0, count: 4)
        let rendered = pixel.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return false
            }

            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard rendered else {
            return .fallback
        }

        let alpha = Double(pixel[3]) / 255
        guard alpha > 0 else {
            return .fallback
        }

        let red = min(Double(pixel[0]) / 255 / alpha, 1)
        let green = min(Double(pixel[1]) / 255 / alpha, 1)
        let blue = min(Double(pixel[2]) / 255 / alpha, 1)
        let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        return ArtworkPalette(
            background: ArtworkColor(red: red, green: green, blue: blue),
            foreground: luminance > 0.5
                ? ArtworkColor(red: 0, green: 0, blue: 0)
                : ArtworkColor(red: 1, green: 1, blue: 1)
        )
    }
}
