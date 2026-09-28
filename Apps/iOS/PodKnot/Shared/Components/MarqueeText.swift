import SwiftUI
import UIKit

/// Shared UIKit-backed continuous title marquee. Callers retain their original
/// SwiftUI layout while this view owns the visual fade viewport and stable
/// continuous animation identity.
struct MarqueeText: View {
    let text: String
    let uiFont: UIFont
    let textColor: UIColor
    let isActive: Bool
    let initialDelay: TimeInterval
    let viewportStyle: MarqueeViewportStyle
    let progressIdentity: String
    let resetToken: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        _ text: String,
        uiFont: UIFont,
        textColor: UIColor = .label,
        isActive: Bool = true,
        initialDelay: TimeInterval = ContinuousMarqueeMetrics.initialDelay,
        viewportStyle: MarqueeViewportStyle = .standard,
        progressIdentity: String = "default",
        resetToken: Int = 0
    ) {
        self.text = text
        self.uiFont = uiFont
        self.textColor = textColor
        self.isActive = isActive
        self.initialDelay = initialDelay
        self.viewportStyle = viewportStyle
        self.progressIdentity = progressIdentity
        self.resetToken = resetToken
    }

    var body: some View {
        GeometryReader { proxy in
            let metrics = MarqueeMetrics.layout(
                availableWidth: proxy.size.width,
                style: viewportStyle
            )
            ContinuousMarqueeText(
                text: text,
                uiFont: uiFont,
                textColor: textColor,
                isScrollingEnabled: isActive && !reduceMotion,
                initialDelay: initialDelay,
                progressKey: ContinuousMarqueeMetrics.progressKey(
                    itemIdentity: progressIdentity,
                    title: text,
                    resetToken: resetToken
                ),
                leadingInset: metrics.restingTextInset
            )
            .frame(width: metrics.renderWidth, height: proxy.size.height, alignment: .leading)
            .compositingGroup()
            .mask {
                LinearGradient(
                    stops: MarqueeMetrics.maskStops(layout: metrics),
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
            .clipped()
            .offset(x: -metrics.leadingOverflow)
            .allowsHitTesting(false)
        }
        .frame(
            maxWidth: .infinity,
            minHeight: ceil(uiFont.lineHeight),
            maxHeight: ceil(uiFont.lineHeight),
            alignment: .leading
        )
    }
}

private struct ContinuousMarqueeText: UIViewRepresentable {
    let text: String
    let uiFont: UIFont
    let textColor: UIColor
    let isScrollingEnabled: Bool
    let initialDelay: TimeInterval
    let progressKey: String
    let leadingInset: CGFloat

    func makeUIView(context: Context) -> ContinuousMarqueeLabel {
        let label = ContinuousMarqueeLabel()
        configure(label)
        return label
    }

    func updateUIView(_ label: ContinuousMarqueeLabel, context: Context) {
        configure(label)
    }

    private func configure(_ label: ContinuousMarqueeLabel) {
        label.configure(
            text: text,
            font: uiFont,
            textColor: textColor,
            isScrollingEnabled: isScrollingEnabled,
            initialDelay: initialDelay,
            progressKey: progressKey,
            leadingInset: leadingInset
        )
    }
}

enum MarqueeViewportStyle {
    case miniPlayer
    case standard
    case expandedPlayer
}

enum MarqueeMetrics {
    static let artworkTitleGap: CGFloat = 10

    static func maximumFadeWidth(for style: MarqueeViewportStyle) -> CGFloat {
        switch style {
        case .miniPlayer: 6
        case .standard: 7
        case .expandedPlayer: 25
        }
    }
    /// The expanded title alone reaches toward the screen edge while keeping
    /// its right boundary ahead of the trailing action menu.
    static let expandedLeadingPull: CGFloat = 18

    struct Layout: Equatable {
        let availableWidth: CGFloat
        let fadeWidth: CGFloat
        /// Positions the clear edge independently from the visual fade span.
        let anchorWidth: CGFloat
        let runwayWidth: CGFloat
        let leadingPull: CGFloat

        var leadingOverflow: CGFloat { leadingPull + anchorWidth + runwayWidth }
        var renderWidth: CGFloat { availableWidth + leadingOverflow }
        /// Preserve the caller's resting title origin even when this style's
        /// fade viewport reaches farther left for a later disappearance edge.
        var restingTextInset: CGFloat { leadingOverflow }
        var restingTextOrigin: CGFloat { restingTextInset - leadingOverflow }
        var globalRenderRightEdge: CGFloat { renderWidth - leadingOverflow }
    }

    static func shouldScroll(textWidth: CGFloat, availableWidth: CGFloat) -> Bool {
        textWidth > availableWidth + 1
    }

    static func layout(
        availableWidth: CGFloat,
        style: MarqueeViewportStyle = .miniPlayer
    ) -> Layout {
        let fade = min(maximumFadeWidth(for: style), max(0, availableWidth) * 0.08)
        let anchor = min(fade, 8)
        let runway = min(2, max(0, artworkTitleGap - 1 - anchor))
        let leadingPull = style == .expandedPlayer ? expandedLeadingPull : 0
        return Layout(
            availableWidth: max(0, availableWidth),
            fadeWidth: fade,
            anchorWidth: anchor,
            runwayWidth: runway,
            leadingPull: leadingPull
        )
    }

    static func travelDistance(textWidth: CGFloat, availableWidth: CGFloat) -> CGFloat {
        let fade = layout(availableWidth: availableWidth, style: .miniPlayer).fadeWidth
        return max(0, textWidth - availableWidth + fade)
    }

    static func maskStops(layout: Layout) -> [Gradient.Stop] {
        let width = max(layout.renderWidth, 1)
        return [
            .init(color: .clear, location: 0),
            .init(color: .black, location: layout.fadeWidth / width),
            .init(color: .black, location: (layout.leadingOverflow + layout.availableWidth - layout.fadeWidth) / width),
            .init(color: .clear, location: 1)
        ]
    }
}

struct StaticTrailingFade: ViewModifier {
    let width: CGFloat

    func body(content: Content) -> some View {
        GeometryReader { geometry in
            content
                .frame(width: geometry.size.width, alignment: .leading)
                .mask {
                    HStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: min(width, geometry.size.width))
                    }
                }
                .clipped()
        }
    }
}

extension View {
    func staticTrailingFade(width: CGFloat = 16) -> some View {
        modifier(StaticTrailingFade(width: width))
    }
}

#if DEBUG
#Preview("Marquee · scrolling and static fade") {
    @Previewable @State var scrolling = true
    VStack(alignment: .leading, spacing: 22) {
        Toggle("Scroll title", isOn: $scrolling)
        MarqueeText(
            "A very long episode title about adventures in unexpected places and the people we meet along the way",
            uiFont: .preferredFont(forTextStyle: .headline),
            isActive: scrolling,
            initialDelay: 0.2
        )
        .frame(width: 230)
        Text("A long podcast name that fades at the trailing edge")
            .font(.headline)
            .fixedSize(horizontal: true, vertical: false)
            .staticTrailingFade()
            .frame(width: 230, height: 28)
    }
    .padding()
}
#endif
