import Foundation

/// The addresses a FeedHouse sync proxy hands out: `{server}/u/{token}/feed/{base64url(original)}.xml`, the
/// original feed URL encoded as unpadded base64url.
public enum ProxiedFeedURL {
    /// The original feed URL a proxied address stands for; nil when `url` isn't a proxied address, or the
    /// encoded part isn't valid base64url of an http(s) URL.
    public static func original(of url: URL) -> URL? {
        let text = url.absoluteString
        guard text.hasSuffix(".xml") else { return nil }
        return decoded(text.dropLast(4), after: "/feed/")
    }

    /// The address behind the audio of an episode only the proxy serves (`{server}/u/{token}/audio/{base64url}.{ext}`);
    /// a web page, not something to play.
    public static func originalAudio(of url: URL) -> URL? {
        let text = url.absoluteString
        guard let dot = text.lastIndex(of: "."), text[dot...].dropFirst().allSatisfy({ $0.isLetter || $0.isNumber })
        else { return nil }
        return decoded(text[..<dot], after: "/audio/")
    }

    /// The publisher's feed address, for other apps, servers and devices; nil for a show only the proxy makes a feed
    /// of, whose original is a web page, and for a proxied address that can't be read.
    public static func portable(_ url: URL) -> URL? {
        let original = original(of: url) ?? url
        return carriesToken(original) || isWebPage(original) ? nil : original
    }

    /// `url` as the proxy account behind `feed` serves it. A tokenless address stays as it is; one of another account,
    /// or of this one before its token changed, takes the feed's server and token. Nil when `feed` isn't proxied:
    /// the address belongs to an account that isn't connected any more.
    public static func rebased(_ url: URL, onto feed: URL) -> URL? {
        let text = url.absoluteString
        guard let match = tokenRange(in: text) else { return url }
        let base = feed.absoluteString
        guard let account = tokenRange(in: base) else { return nil }
        return URL(string: String(base[..<tokenEnd(in: base, account)]) + String(text[tokenEnd(in: text, match)...]))
    }

    /// Where the token of the proxy address at `range` ends: the slash after `/u/{token}`.
    private static func tokenEnd(in text: String, _ range: Range<String.Index>) -> String.Index {
        let token = text.index(range.lowerBound, offsetBy: 3)
        return text[token...].firstIndex(of: "/") ?? range.upperBound
    }

    /// The proxy's YouTube shows stand for a channel or playlist page. YouTube's own feeds are under `/feeds/`.
    private static func isWebPage(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return (host == "youtube.com" || host.hasSuffix(".youtube.com")) && !url.path.hasPrefix("/feeds/")
    }

    private static func tokenRange(in text: String) -> Range<String.Index>? {
        text.contains("/u/") ? text.firstRange(of: tokenPath) : nil
    }

    private static func decoded(_ body: Substring, after marker: String) -> URL? {
        guard let feed = body.range(of: marker, options: .backwards) else { return nil }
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

    /// Whether `url` is any of the proxy's own addresses (feed, audio, transcript), which carry the account's token.
    public static func carriesToken(_ url: URL) -> Bool {
        tokenRange(in: url.absoluteString) != nil
    }

    /// `text` with every proxy address cut at its token, for anything that leaves the device. What follows goes as
    /// well: it encodes the original address, which can be a private feed's.
    public static func redacted(_ text: String) -> String {
        guard text.contains("/u/") else { return text }
        return text.replacing(tokenPath, with: "/u/…")
    }

    private static var tokenPath: Regex<Substring> { /\/u\/[A-Za-z0-9_\-]+\/(?:feed|audio|r)\/[^\s"'<>,;)}\]]*/ }

    private static func isURLSafe(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || character == "-" || character == "_")
    }
}
