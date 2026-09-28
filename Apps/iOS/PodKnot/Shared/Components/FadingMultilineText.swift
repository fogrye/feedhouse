import CoreText
import SwiftUI
import UIKit

struct FadingMultilineText: UIViewRepresentable {
    let title: String

    func makeUIView(context _: Context) -> FadingMultilineLabel {
        let label = FadingMultilineLabel()
        label.configure(title)
        return label
    }

    func updateUIView(_ label: FadingMultilineLabel, context _: Context) {
        label.configure(title)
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

    func configure(_ value: String) {
        guard value != title else { return }
        title = value
        setNeedsLayout()
    }

    private func firstLineLength(for width: CGFloat) -> Int {
        let string = NSAttributedString(string: title, attributes: [.font: first.font!])
        return CTTypesetterSuggestLineBreak(
            CTTypesetterCreateWithAttributedString(string),
            0,
            Double(width)
        )
    }

    func titleSize(for width: CGFloat) -> CGSize {
        guard width > 0 else { return .zero }
        let lines = firstLineLength(for: width) == (title as NSString).length ? 1 : 2
        return CGSize(width: width, height: first.font.lineHeight * CGFloat(lines))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }

        let font = first.font!
        let string = title as NSString
        let count = firstLineLength(for: bounds.width)
        first.text = string.substring(to: count)
        let remaining = string.substring(from: count)
        second.text = remaining

        let lineHeight = font.lineHeight
        first.frame = CGRect(x: 0, y: 0, width: bounds.width, height: lineHeight)
        second.frame = CGRect(x: 0, y: lineHeight, width: bounds.width, height: lineHeight)

        if (remaining as NSString).size(withAttributes: [.font: font]).width <= bounds.width {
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
