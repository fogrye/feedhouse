import Foundation

/// Resolves an enclosure that Megaphone serves (often behind podtrac/pdst/pscrb/mgln redirects) to the
/// listener session whose ad layout the `x-megaphone-payload-2` header describes.
public struct MegaphoneResolver: Sendable {
    private static let payloadHeader = "x-megaphone-payload-2"
    private static let maximumHops = 12

    private let session: URLSession
    private let userAgent: String

    public init(session: URLSession = .shared, userAgent: String = "FeedHouse/1.0") {
        self.session = session
        self.userAgent = userAgent
    }

    /// Cheap pre-check so only likely-Megaphone enclosures pay for a HEAD chain.
    public static func mightBeMegaphone(_ url: URL) -> Bool {
        url.absoluteString.contains("megaphone.fm")
    }

    /// Follows the redirect chain with HEAD (max 12 hops, manual redirects), requires a *.megaphone.fm host
    /// somewhere in the chain, and reads the payload header and Content-Length from the final URL; falls back
    /// to `Range: bytes=0-0` when HEAD lacks either. nil on any failure.
    public func resolve(_ enclosure: URL) async -> MegaphoneSession? {
        var url = enclosure
        var sawMegaphone = false
        var final: HTTPURLResponse?
        for _ in 0..<Self.maximumHops {
            sawMegaphone = sawMegaphone || Self.isMegaphone(url)
            guard let response = await send(url, method: "HEAD") else { return nil }
            if [301, 302, 303, 307, 308].contains(response.statusCode),
               let location = response.value(forHTTPHeaderField: "Location"),
               let next = URL(string: location, relativeTo: url)?.absoluteURL {
                url = next
                continue
            }
            final = response
            break
        }
        guard sawMegaphone, let head = final, (200..<300).contains(head.statusCode) else { return nil }

        var payload = head.value(forHTTPHeaderField: Self.payloadHeader)
        var length = head.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init)
        if payload == nil || length == nil {
            guard let ranged = await send(url, method: "GET", headers: ["Range": "bytes=0-0", "Accept-Encoding": "identity"]),
                  ranged.statusCode == 206
            else { return nil }
            payload = ranged.value(forHTTPHeaderField: Self.payloadHeader)
            length = Self.contentRangeTotal(ranged.value(forHTTPHeaderField: "Content-Range"))
        }
        guard let payload, let length, let map = MegaphoneAdMap(payload: payload, contentLength: length) else {
            return nil
        }
        return MegaphoneSession(sessionURL: url, map: map)
    }

    /// Returns once the response headers arrive; the body is never read.
    private func send(_ url: URL, method: String, headers: [String: String] = [:]) async -> HTTPURLResponse? {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        guard let (_, response) = try? await session.bytes(for: request, delegate: RedirectBlocker()) else { return nil }
        return response as? HTTPURLResponse
    }

    private static func isMegaphone(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "megaphone.fm" || host.hasSuffix(".megaphone.fm")
    }

    private static func contentRangeTotal(_ value: String?) -> Int64? {
        guard let value, let slash = value.lastIndex(of: "/") else { return nil }
        return Int64(value[value.index(after: slash)...])
    }
}

/// Hands redirect responses back to the resolver instead of following them.
private final class RedirectBlocker: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
