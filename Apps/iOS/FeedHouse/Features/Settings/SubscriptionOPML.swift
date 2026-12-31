import CoreTransferable
import FeedHouseCore
import Foundation
import UniformTypeIdentifiers

/// Shares the library's subscriptions as an OPML file, written only when the share sheet asks for it.
struct SubscriptionExport: Transferable {
    let library: LibraryStore

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .xml) { export in
            SentTransferredFile(try SubscriptionOPML(podcasts: await export.library.podcasts).writeTemporaryFile())
        }
        .suggestedFileName("subscriptions.opml")
    }
}

struct SubscriptionOPML {
    let podcasts: [StoredPodcast]

    /// Podcasts the export leaves out, because no address other apps could read exists for them.
    var leftOutCount: Int { podcasts.count { Self.portableAddress(of: $0) == nil } }

    /// The publisher's feed address: a proxied one carries the account's token and never leaves the device. Nil for
    /// a show only the proxy makes a feed of.
    private static func portableAddress(of podcast: StoredPodcast) -> URL? {
        guard podcast.provider == nil else { return nil }
        return ProxiedFeedURL.portable(podcast.requestedURL) ?? ProxiedFeedURL.portable(podcast.effectiveURL)
    }

    func writeTemporaryFile() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString, isDirectory: true
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("subscriptions.opml")
        try data().write(to: file, options: .atomic)
        return file
    }

    func data() -> Data {
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        xml += "<opml version=\"2.0\">\n<head><title>FeedHouse Subscriptions</title></head>\n<body>\n"
        for podcast in podcasts {
            guard let address = Self.portableAddress(of: podcast) else { continue }
            xml += "<outline type=\"rss\" text=\"\(Self.escape(podcast.title))\" xmlUrl=\""
            xml += "\(Self.escape(address.absoluteString))\"/>\n"
        }
        xml += "</body>\n</opml>\n"
        return Data(xml.utf8)
    }

    private static func escape(_ value: String) -> String {
        var result = ""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x26: result += "&amp;"
            case 0x3C: result += "&lt;"
            case 0x3E: result += "&gt;"
            case 0x22: result += "&quot;"
            case 0x27: result += "&apos;"
            case 0x9, 0xA, 0xD, 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF:
                result.unicodeScalars.append(scalar)
            default: break // XML 1.0 cannot represent this scalar.
            }
        }
        return result
    }
}
