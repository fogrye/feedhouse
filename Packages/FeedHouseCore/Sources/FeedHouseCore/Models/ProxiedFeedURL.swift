import Foundation

/// The addresses a FeedHouse sync proxy hands out: `{server}/u/{token}/feed/{base64url(original)}.xml`, the
/// original feed URL encoded as unpadded base64url.
public enum ProxiedFeedURL {
    /// The original feed URL a proxied address stands for; nil when `url` isn't a proxied address, or the
    /// encoded part isn't valid base64url of an http(s) URL.
    public static func original(of url: URL) -> URL? {
        let text = url.absoluteString
        guard text.hasSuffix(".xml") else { return nil }
        let body = text.dropLast(4)
        guard let feed = body.range(of: "/feed/", options: .backwards) else { return nil }
        let encoded = body[feed.upperBound...]
        let head = body[..<feed.lowerBound]
        guard !encoded.isEmpty, encoded.allSatisfy(isURLSafe),
              let user = head.range(of: "/u/", options: .backwards) else { return nil }
        let token = head[user.upperBound...]
        guard !token.isEmpty, token.allSatisfy(isURLSafe) else { return nil }

        var base64 = String(encoded).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64),
              let decoded = String(data: data, encoding: .utf8),
              let original = URL(string: decoded),
              let scheme = original.scheme?.lowercased(), scheme == "http" || scheme == "https",
              original.host?.isEmpty == false
        else { return nil }
        return original
    }

    private static func isURLSafe(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || character == "-" || character == "_")
    }
}
