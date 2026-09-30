import CoreText
import SwiftUI
import UIKit

struct FadingMultilineText: UIViewRepresentable {
    let title: String
    var textStyle: UIFont.TextStyle = .body
    var weight: UIFont.Weight = .regular

    func makeUIView(context _: Context) -> FadingMultilineLabel {
        let label = FadingMultilineLabel()
        label.configure(title, font: font)
        return label
    }

    func updateUIView(_ label: FadingMultilineLabel, context _: Context) {
        label.configure(title, font: font)
    }

    private var font: UIFont {
        let size = UIFont.preferredFont(
            forTextStyle: textStyle,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)
        ).pointSize
        return UIFontMetrics(forTextStyle: textStyle).scaledFont(for: .systemFont(ofSize: size, weight: weight))
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: FadingMultilineLabel,
        context _: Context
    ) -> CGSize? {
        proposal.width.map { uiView.titleSize(for: $0) }
    }
}

final class FadingMultilineLabel: UIView {
    private let first = UILabel()
    private let second = UILabel()
    private let fade = CAGradientLayer()
    private var title = ""
    private var measuredTitle = ""
    private var measuredFont: UIFont?
    private var lineBreaks: [CGFloat: (length: Int, secondLineFits: Bool)] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)

        first.numberOfLines = 1
        first.lineBreakMode = .byWordWrapping
        second.numberOfLines = 1
        second.lineBreakMode = .byClipping

        for label in [first, second] {
            label.font = .preferredFont(forTextStyle: .body)
            label.adjustsFontForContentSizeCategory = true
            label.textColor = .label
            label.isAccessibilityElement = false
            addSubview(label)
        }

        fade.colors = [UIColor.white.cgColor, UIColor.white.cgColor, UIColor.clear.cgColor]
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
    }

    required init?(coder: NSCoder) {
        nil
    }

    func configure(_ value: String, font: UIFont) {
        guard value != title || font != first.font else { return }
        title = value
        for label in [first, second] { label.font = font }
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    /// Lazy stacks size every row several times per layout pass, at more than one width, so the
    /// typesetting is memoized per width until the title or font (Dynamic Type) changes.
    private func measuredLineBreak(for width: CGFloat) -> (length: Int, secondLineFits: Bool) {
        let font = first.font!
        if measuredTitle != title || measuredFont != font {
            measuredTitle = title
            measuredFont = font
            lineBreaks.removeAll(keepingCapacity: true)
        }
        if let lineBreak = lineBreaks[width] {
            return lineBreak
        }
        let string = NSAttributedString(string: title, attributes: [.font: font])
        let length = CTTypesetterSuggestLineBreak(
            CTTypesetterCreateWithAttributedString(string),
            0,
            Double(width)
        )
        let remaining = (title as NSString).substring(from: length) as NSString
        let secondLineFits = remaining.size(withAttributes: [.font: font]).width <= width
        lineBreaks[width] = (length, secondLineFits)
        return (length, secondLineFits)
    }

    func titleSize(for width: CGFloat) -> CGSize {
        guard width > 0 else { return .zero }
        let lines = measuredLineBreak(for: width).length == (title as NSString).length ? 1 : 2
        return CGSize(width: width, height: first.font.lineHeight * CGFloat(lines))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }

        let font = first.font!
        let string = title as NSString
        let lineBreak = measuredLineBreak(for: bounds.width)
        first.text = string.substring(to: lineBreak.length)
        second.text = string.substring(from: lineBreak.length)

        let lineHeight = font.lineHeight
        first.frame = CGRect(x: 0, y: 0, width: bounds.width, height: lineHeight)
        second.frame = CGRect(x: 0, y: lineHeight, width: bounds.width, height: lineHeight)

        if lineBreak.secondLineFits {
            second.layer.mask = nil
            return
        }

        fade.frame = second.bounds
        fade.locations = [0, NSNumber(value: max(0, 1 - 48 / bounds.width)), 1]
        second.layer.mask = fade
    }
}

#if DEBUG
#Preview("Fading title · short and long") {
    VStack(alignment: .leading, spacing: 24) {
        FadingMultilineText(title: "A short episode")
        FadingMultilineText(
            title: "The astonishingly long story of how one small community changed the way we think about our cities and everything that comes next"
        )
    }
    .frame(width: 270)
    .padding()
}
#endif
