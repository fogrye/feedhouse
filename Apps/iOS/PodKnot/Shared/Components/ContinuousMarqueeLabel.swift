import QuartzCore
import UIKit

/// A compact, project-owned UIKit continuous marquee. It uses two identical
/// labels and a repeating Core Animation translation, following the general
/// approach of MarqueeLabel by Charles Powell (MIT); no third-party source is
/// included or linked. The enclosing SwiftUI view owns clipping and edge fades.
@MainActor
final class ContinuousMarqueeLabel: UIView {
    private let contentView = UIView()
    private let primaryLabel = UILabel()
    private let duplicateLabel = UILabel()
    private var textWidth: CGFloat = 0
    private var lastLayoutSize: CGSize = .zero
    private var lastLaidOutInset: CGFloat = .nan
    private var cycleDistance: CGFloat = 0
    private var cycleDuration: CFTimeInterval = 0

    private(set) var text = ""
    private(set) var font = UIFont.preferredFont(forTextStyle: .subheadline)
    private(set) var textColor = UIColor.label
    private(set) var isScrollingEnabled = true
    private(set) var initialDelay: TimeInterval = ContinuousMarqueeMetrics.initialDelay
    private(set) var progressKey = ""
    /// Matches the SwiftUI render-only leading overflow. Keeping the labels
    /// inset by this amount makes their resting global origin exactly match
    /// the caller's logical title origin.
    private(set) var leadingInset: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        clipsToBounds = false
        contentView.isUserInteractionEnabled = false
        contentView.clipsToBounds = false
        addSubview(contentView)
        contentView.addSubview(primaryLabel)
        contentView.addSubview(duplicateLabel)
        configureLabels()
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let newTextWidth = measuredTextWidth
        let geometryChanged = newTextWidth != textWidth
            || bounds.size != lastLayoutSize
            || leadingInset != lastLaidOutInset
        guard geometryChanged else { return }
        textWidth = newTextWidth
        lastLayoutSize = bounds.size
        lastLaidOutInset = leadingInset
        layoutLabels()
        updateAnimation()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateAnimation()
    }

    func configure(
        text: String,
        font: UIFont,
        textColor: UIColor,
        isScrollingEnabled: Bool,
        initialDelay: TimeInterval,
        progressKey: String,
        leadingInset: CGFloat
    ) {
        let typographyChanged = self.text != text || self.font != font
        let colorChanged = self.textColor != textColor
        let animationChanged = self.isScrollingEnabled != isScrollingEnabled
            || self.initialDelay != initialDelay
            || self.progressKey != progressKey
        let insetChanged = self.leadingInset != leadingInset
        guard typographyChanged || colorChanged || animationChanged || insetChanged else { return }

        self.text = text
        self.font = font
        self.textColor = textColor
        self.isScrollingEnabled = isScrollingEnabled
        self.initialDelay = initialDelay
        self.progressKey = progressKey
        self.leadingInset = leadingInset
        if typographyChanged || insetChanged { setNeedsLayout() }
        if typographyChanged { configureLabels() }
        if colorChanged { updateLabelColors() }
        if animationChanged && !typographyChanged && !insetChanged { updateAnimation() }
    }

    private var measuredTextWidth: CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    private var shouldScroll: Bool {
        ContinuousMarqueeMetrics.shouldAnimate(
            textWidth: textWidth,
            boundsWidth: bounds.width,
            leadingInset: leadingInset,
            isScrollingEnabled: isScrollingEnabled,
            isAttachedToWindow: window != nil
        )
    }

    private func configureLabels() {
        for label in [primaryLabel, duplicateLabel] {
            label.text = text
            label.font = font
            label.textColor = textColor
            label.lineBreakMode = .byClipping
            label.textAlignment = .left
            label.numberOfLines = 1
            label.isAccessibilityElement = false
        }
        setNeedsLayout()
    }

    private func updateLabelColors() {
        primaryLabel.textColor = textColor
        duplicateLabel.textColor = textColor
    }

    private func layoutLabels() {
        contentView.frame = CGRect(origin: .zero, size: bounds.size)
        primaryLabel.frame = CGRect(
            x: leadingInset,
            y: 0,
            width: textWidth,
            height: bounds.height
        )
        duplicateLabel.frame = CGRect(
            x: leadingInset + textWidth + ContinuousMarqueeMetrics.repeatedTextGap,
            y: 0,
            width: textWidth,
            height: bounds.height
        )
    }

    private func updateAnimation() {
        contentView.layer.removeAnimation(forKey: "continuousMarquee")
        contentView.layer.setAffineTransform(.identity)

        let shouldScroll = shouldScroll && !progressKey.isEmpty
        duplicateLabel.isHidden = !shouldScroll
        guard shouldScroll else {
            cycleDistance = 0
            cycleDuration = 0
            return
        }

        cycleDistance = ContinuousMarqueeMetrics.cycleDistance(textWidth: textWidth)
        cycleDuration = ContinuousMarqueeMetrics.cycleDuration(textWidth: textWidth)
        let start = ContinuousMarqueeProgressStore.startTime(for: progressKey)
        installAnimation(startTime: start)
    }

    private func installAnimation(startTime: CFTimeInterval) {
        guard cycleDistance > 0, cycleDuration > 0 else { return }
        let mediaNow = CACurrentMediaTime()
        let localNow = contentView.layer.convertTime(mediaNow, from: nil)
        let elapsed = max(0, mediaNow - startTime)
        let animation = CABasicAnimation(keyPath: "transform.translation.x")
        animation.fromValue = 0
        animation.toValue = -cycleDistance
        animation.duration = cycleDuration
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: .linear)

        if let phase = ContinuousMarqueeMetrics.cyclePhase(
            elapsed: elapsed,
            duration: cycleDuration,
            initialDelay: initialDelay
        ) {
            animation.beginTime = localNow - phase
        } else {
            animation.beginTime = localNow + initialDelay - elapsed
        }
        contentView.layer.add(animation, forKey: "continuousMarquee")
    }
}

enum ContinuousMarqueeMetrics {
    static let repeatedTextGap: CGFloat = 24
    static let pointsPerSecond: CGFloat = 28
    /// Keep the label at its exact resting origin long enough to read before
    /// the continuous cycle begins.
    static let initialDelay: TimeInterval = 2

    static func shouldAnimate(
        textWidth: CGFloat,
        boundsWidth: CGFloat,
        leadingInset: CGFloat,
        isScrollingEnabled: Bool,
        isAttachedToWindow: Bool
    ) -> Bool {
        let availableWidth = max(0, boundsWidth - leadingInset)
        return isScrollingEnabled
            && isAttachedToWindow
            && availableWidth > 0
            && MarqueeMetrics.shouldScroll(textWidth: textWidth, availableWidth: availableWidth)
    }

    static func cycleDistance(textWidth: CGFloat) -> CGFloat {
        max(0, textWidth + repeatedTextGap)
    }

    static func cycleDuration(textWidth: CGFloat) -> TimeInterval {
        TimeInterval(cycleDistance(textWidth: textWidth) / pointsPerSecond)
    }

    static func cyclePhase(
        elapsed: TimeInterval,
        duration: TimeInterval,
        initialDelay: TimeInterval
    ) -> TimeInterval? {
        guard elapsed >= initialDelay, duration > 0 else { return nil }
        let phase = (elapsed - initialDelay).truncatingRemainder(dividingBy: duration)
        // Floating-point remainder can be infinitesimally below a full cycle.
        return phase >= duration - 0.000_001 ? 0 : phase
    }

    static func phaseOffset(
        elapsed: TimeInterval,
        textWidth: CGFloat,
        initialDelay: TimeInterval = ContinuousMarqueeMetrics.initialDelay
    ) -> CGFloat {
        let distance = cycleDistance(textWidth: textWidth)
        let duration = cycleDuration(textWidth: textWidth)
        guard distance > 0,
              let phase = cyclePhase(elapsed: elapsed, duration: duration, initialDelay: initialDelay) else {
            return 0
        }
        return -CGFloat(phase) * pointsPerSecond
    }

    static func progressKey(itemIdentity: String, title: String, resetToken: Int) -> String {
        "\(itemIdentity)|\(title)|\(resetToken)"
    }
}

@MainActor
private enum ContinuousMarqueeProgressStore {
    private static let capacity = 64
    private static var entries: [String: (startTime: CFTimeInterval, access: UInt64)] = [:]
    private static var nextAccess: UInt64 = 0

    static func startTime(for key: String) -> CFTimeInterval {
        nextAccess &+= 1
        if var entry = entries[key] {
            entry.access = nextAccess
            entries[key] = entry
            return entry.startTime
        }

        if entries.count >= capacity,
           let leastRecentKey = entries.min(by: { $0.value.access < $1.value.access })?.key {
            entries.removeValue(forKey: leastRecentKey)
        }
        let start = CACurrentMediaTime()
        entries[key] = (start, nextAccess)
        return start
    }
}

#if DEBUG
import SwiftUI

private struct ContinuousMarqueeLabelPreview: UIViewRepresentable {
    let scrolling: Bool

    func makeUIView(context: Context) -> ContinuousMarqueeLabel {
        ContinuousMarqueeLabel()
    }

    func updateUIView(_ label: ContinuousMarqueeLabel, context: Context) {
        label.configure(
            text: "A long episode title traveling continuously across this narrow player",
            font: .preferredFont(forTextStyle: .headline),
            textColor: .label,
            isScrollingEnabled: scrolling,
            initialDelay: 0.2,
            progressKey: "continuous-label-preview",
            leadingInset: 0
        )
    }
}

#Preview("Continuous marquee label") {
    @Previewable @State var scrolling = true
    VStack(alignment: .leading, spacing: 16) {
        Toggle("Scroll", isOn: $scrolling)
        ContinuousMarqueeLabelPreview(scrolling: scrolling)
            .frame(width: 220, height: 26)
            .clipped()
    }
    .padding()
}
#endif
