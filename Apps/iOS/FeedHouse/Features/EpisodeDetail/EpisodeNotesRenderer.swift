import Foundation
import FeedHouseCore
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

/// The player preview clips after three lines; its last line fades instead of
/// inserting an ellipsis. The full rendered description remains accessible.
struct FadingEpisodeDescription: View {
    let notes: String
    @State private var rendered = AttributedString()
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ClippedEpisodeDescriptionLabel(text: rendered)
            .accessibilityIdentifier("player.description.label")
            .accessibilityLabel(String(rendered.characters))
            .task(id: notes) {
                rendered = EpisodeNotesRenderer.render(notes)
            }
            .onChange(of: dynamicTypeSize) { _, _ in
                rendered = EpisodeNotesRenderer.render(notes)
            }
    }
}

private struct ClippedEpisodeDescriptionLabel: UIViewRepresentable {
    let text: AttributedString

    func makeUIView(context: Context) -> FadingEpisodeDescriptionLabel {
        let label = FadingEpisodeDescriptionLabel()
        configure(label)
        return label
    }

    func updateUIView(_ label: FadingEpisodeDescriptionLabel, context: Context) {
        configure(label)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: FadingEpisodeDescriptionLabel,
        context: Context
    ) -> CGSize? {
        guard let width = proposal.width else { return nil }
        return uiView.previewSize(for: width)
    }

    private func configure(_ label: FadingEpisodeDescriptionLabel) {
        label.configure(text)
    }
}

private final class FadingEpisodeDescriptionLabel: UILabel {
    private let fadeMask = CALayer()
    private let opaqueLines = CALayer()
    private let lastLineFade = CAGradientLayer()
    private let measurement = UILabel()
    private var displayed = AttributedString()

    override init(frame: CGRect) {
        super.init(frame: frame)
        numberOfLines = 3
        lineBreakMode = .byClipping
        adjustsFontForContentSizeCategory = true
        isAccessibilityElement = true
        lastLineFade.colors = [UIColor.white.cgColor, UIColor.white.cgColor, UIColor.clear.cgColor]
        lastLineFade.startPoint = CGPoint(x: 0, y: 0.5)
        lastLineFade.endPoint = CGPoint(x: 1, y: 0.5)
        measurement.numberOfLines = 0
        fadeMask.addSublayer(opaqueLines)
        fadeMask.addSublayer(lastLineFade)
    }

    required init?(coder: NSCoder) {
        nil
    }

    func configure(_ text: AttributedString) {
        let preferredFont = UIFont.preferredFont(forTextStyle: .subheadline)
        guard text != displayed || font != preferredFont else { return }
        displayed = text
        font = preferredFont
        measurement.font = preferredFont
        let attributed = NSAttributedString(text)
        attributedText = attributed
        measurement.attributedText = attributed
        accessibilityLabel = String(text.characters)
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    func previewSize(for width: CGFloat) -> CGSize {
        guard width > 0 else { return .zero }
        let size = sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(size.height))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }

        // Use a separate measuring label so the three-line layout never changes
        // while the layer is being laid out.
        let fullHeight = measurement.sizeThatFits(
            CGSize(width: bounds.width, height: .greatestFiniteMagnitude)
        ).height
        guard fullHeight > bounds.height + 1 else {
            layer.mask = nil
            return
        }

        let lastLineHeight = min(font.lineHeight, bounds.height)
        fadeMask.frame = bounds
        opaqueLines.backgroundColor = UIColor.white.cgColor
        opaqueLines.frame = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height - lastLineHeight)
        lastLineFade.frame = CGRect(
            x: 0, y: bounds.height - lastLineHeight,
            width: bounds.width, height: lastLineHeight
        )
        lastLineFade.locations = [0, NSNumber(value: max(0, 1 - 112 / bounds.width)), 1]
        layer.mask = fadeMask
    }
}

enum EpisodeNotesRenderer {
    private static let escapedEntities = try! NSRegularExpression(
        pattern: #"&(?:nbsp|amp|quot|apos|lt|gt|#39|#160|#x[Aa]0);"#
    )

    static func render(_ notes: String) -> AttributedString {
        guard notes.range(of: #"</?[A-Za-z][^>]*>"#, options: .regularExpression) != nil else {
            return AttributedString(RSSFeedText.decodeHTMLEntities(notes))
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
            decodeEscapedEntities(in: rendered)
            normalize(rendered)
            removeUnsafeLinks(from: rendered)
            trimWhitespace(from: rendered)

            guard rendered.length > 0 else {
                return AttributedString(RSSFeedText.decodeHTMLEntities(notes))
            }
            return try AttributedString(rendered, including: \.uiKit)
        } catch {
            return AttributedString(RSSFeedText.decodeHTMLEntities(notes))
        }
    }

    private static func decodeEscapedEntities(in notes: NSMutableAttributedString) {
        let text = notes.string
        guard text.contains("&") else { return }
        let original = text as NSString
        let matches = escapedEntities.matches(
            in: text, range: NSRange(location: 0, length: original.length)
        )
        for match in matches.reversed() {
            let entity = original.substring(with: match.range)
            let decoded = RSSFeedText.decodeHTMLEntities(entity)
            guard decoded != entity else { continue }
            let attributes = notes.attributes(at: match.range.location, effectiveRange: nil)
            notes.replaceCharacters(
                in: match.range,
                with: NSAttributedString(string: decoded, attributes: attributes)
            )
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

#if DEBUG
#Preview("Episode Notes") {
    ScrollView {
        VStack(alignment: .leading, spacing: 24) {
            EpisodeNotesText(
                notes: "<p>Welcome to <strong>this episode</strong>.</p><p>Follow along with the conversation.</p>",
                accessibilityIdentifier: "preview.episode.notes"
            )
            FadingEpisodeDescription(
                notes: "<p>A conversation about podcasting, discovery, and everything in between.</p>"
            )
            .frame(height: 64)
        }
        .padding()
    }
}
#endif
