import Foundation
import SwiftUI
import UIKit

struct EpisodeNotesText: View {
    let notes: String
    let accessibilityIdentifier: String

    @State private var rendered = AttributedString()

    var body: some View {
        Text(rendered)
            .accessibilityIdentifier(accessibilityIdentifier)
            .task(id: notes) {
                rendered = EpisodeNotesRenderer.render(notes)
            }
    }
}

enum EpisodeNotesRenderer {
    static func render(_ notes: String) -> AttributedString {
        guard notes.range(of: #"</?[A-Za-z][^>]*>"#, options: .regularExpression) != nil else {
            return AttributedString(notes)
        }

        do {
            let imported = try NSAttributedString(
                data: Data(notes.utf8),
                options: [
                    .documentType: NSAttributedString.DocumentType.html,
                    .characterEncoding: String.Encoding.utf8.rawValue
                ],
                documentAttributes: nil
            )
            let rendered = NSMutableAttributedString(attributedString: imported)
            removeAttachments(from: rendered)
            normalize(rendered)
            removeUnsafeLinks(from: rendered)
            trimWhitespace(from: rendered)

            guard rendered.length > 0 else { return AttributedString(notes) }
            return try AttributedString(rendered, including: \.uiKit)
        } catch {
            return AttributedString(notes)
        }
    }

    private static func removeAttachments(from attributedString: NSMutableAttributedString) {
        let range = NSRange(location: 0, length: attributedString.length)
        var attachments: [NSRange] = []
        attributedString.enumerateAttribute(.attachment, in: range) { value, range, _ in
            if value != nil {
                attachments.append(range)
            }
        }
        for range in attachments.reversed() {
            attributedString.deleteCharacters(in: range)
        }
    }

    private static func normalize(_ attributedString: NSMutableAttributedString) {
        let range = NSRange(location: 0, length: attributedString.length)
        let bodySize = UIFont.preferredFont(forTextStyle: .body).pointSize
        attributedString.enumerateAttribute(.font, in: range) { value, range, _ in
            let importedFont = value as? UIFont
            let ratio = min(max((importedFont?.pointSize ?? 12) / 12, 0.8), 1.8)
            let baseFont = UIFont.systemFont(ofSize: bodySize * ratio)
            var traits = UIFontDescriptor.SymbolicTraits()
            if importedFont?.fontDescriptor.symbolicTraits.contains(.traitBold) == true {
                traits.insert(.traitBold)
            }
            if importedFont?.fontDescriptor.symbolicTraits.contains(.traitItalic) == true {
                traits.insert(.traitItalic)
            }
            let font = baseFont.fontDescriptor.withSymbolicTraits(traits)
                .map { UIFont(descriptor: $0, size: baseFont.pointSize) } ?? baseFont
            attributedString.addAttributes(
                [.font: font, .foregroundColor: UIColor.label],
                range: range
            )
        }
    }

    private static func removeUnsafeLinks(from attributedString: NSMutableAttributedString) {
        let range = NSRange(location: 0, length: attributedString.length)
        var links: [(NSRange, URL?)] = []
        attributedString.enumerateAttribute(.link, in: range) { value, range, _ in
            links.append((range, (value as? URL) ?? (value as? String).flatMap(URL.init(string:))))
        }
        for (range, url) in links {
            guard let url, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else {
                attributedString.removeAttribute(.link, range: range)
                continue
            }
            attributedString.addAttributes(
                [.link: url, .foregroundColor: UIColor.link],
                range: range
            )
        }
    }

    private static func trimWhitespace(from attributedString: NSMutableAttributedString) {
        let whitespace = CharacterSet.whitespacesAndNewlines
        let string = attributedString.string as NSString
        var start = 0
        var end = string.length
        while start < end, string.substring(with: NSRange(location: start, length: 1))
            .rangeOfCharacter(from: whitespace) != nil {
            start += 1
        }
        while end > start, string.substring(with: NSRange(location: end - 1, length: 1))
            .rangeOfCharacter(from: whitespace) != nil {
            end -= 1
        }
        if end < string.length {
            attributedString.deleteCharacters(in: NSRange(location: end, length: string.length - end))
        }
        if start > 0 {
            attributedString.deleteCharacters(in: NSRange(location: 0, length: start))
        }
    }
}
