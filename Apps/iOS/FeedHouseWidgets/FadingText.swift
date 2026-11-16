import CoreText
import SwiftUI
import UIKit

/// Text that fades out where it runs out of room instead of ending in "…": the widget twin of the app's
/// `FadingMultilineText`, which is a UIKit view and so can't be hosted by a widget. Same rule: earlier lines wrap at a
/// word, the last line runs on as one line and, when it doesn't fit, fades over its trailing edge. Text that fits on
/// one line is plain text.
struct FadingText: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let text: String
    private let style: UIFont.TextStyle
    private let weight: UIFont.Weight?
    private let lines: Int

    init(_ text: String, style: UIFont.TextStyle, weight: UIFont.Weight? = nil, lines: Int = 1) {
        self.text = text
        self.style = style
        self.weight = weight
        self.lines = max(1, lines)
    }

    var body: some View {
        let font = uiFont
        ViewThatFits(in: .horizontal) {
            Text(text)
                .lineLimit(1)
                .fixedSize()
            GeometryReader { proxy in
                Self.fadingLines(text, font: font, width: proxy.size.width, count: lines)
            }
            .frame(height: font.lineHeight * CGFloat(lines))
        }
        .font(Font(font as CTFont))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }

    /// The text style at the widget's Dynamic Type size; typeset with UIKit so the line breaks match what renders.
    private var uiFont: UIFont {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        let base = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
        guard let weight else { return base }
        return .systemFont(ofSize: base.pointSize, weight: weight)
    }

    @ViewBuilder
    private static func fadingLines(_ text: String, font: UIFont, width: CGFloat, count: Int) -> some View {
        let string = text as NSString
        let typesetter = CTTypesetterCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let heads = wrappedLines(string, typesetter: typesetter, width: width, count: count - 1)
        let tail = string.substring(from: heads.reduce(0) { $0 + ($1 as NSString).length })
        let tailFits = (tail as NSString).size(withAttributes: [.font: font]).width <= width
        let fadeStart = tailFits ? 1 : max(0, 1 - min(48, width / 4) / max(width, 1))
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(heads.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(width: width, height: font.lineHeight, alignment: .leading)
            }
            Text(tail)
                .lineLimit(1)
                .fixedSize()
                .frame(width: width, height: font.lineHeight, alignment: .leading)
                .clipped()
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: fadeStart),
                            .init(color: tailFits ? .black : .clear, location: 1)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                }
        }
    }

    /// Up to `count` word-wrapped lines from the start, stopping early when the text runs out.
    private static func wrappedLines(_ string: NSString, typesetter: CTTypesetter, width: CGFloat, count: Int) -> [String] {
        var lines: [String] = []
        var start = 0
        while lines.count < count, start < string.length {
            let length = CTTypesetterSuggestLineBreak(typesetter, start, Double(width))
            guard length > 0, start + length < string.length else { break }
            lines.append(string.substring(with: NSRange(location: start, length: length)))
            start += length
        }
        return lines
    }
}

#Preview("Fading text") {
    VStack(alignment: .leading, spacing: 16) {
        FadingText("A short episode", style: .footnote, weight: .semibold, lines: 2)
        FadingText("The astonishingly long story of how one small community changed the way we think about cities",
                   style: .footnote, weight: .semibold, lines: 2)
        FadingText("A podcast with a rather long name indeed", style: .caption2)
            .foregroundStyle(.secondary)
    }
    .frame(width: 140)
    .padding()
}
