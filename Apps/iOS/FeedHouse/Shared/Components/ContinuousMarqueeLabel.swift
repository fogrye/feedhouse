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
    /// Holds the title where it is, rather than at rest, while the player morphs.
    private(set) var isPaused = false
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
        isPaused: Bool,
        initialDelay: TimeInterval,
        progressKey: String,
        leadingInset: CGFloat
    ) {
        let typographyChanged = self.text != text || self.font != font
        let colorChanged = self.textColor != textColor
        let animationChanged = self.isScrollingEnabled != isScrollingEnabled
            || self.isPaused != isPaused
            || self.initialDelay != initialDelay
            || self.progressKey != progressKey
        let insetChanged = self.leadingInset != leadingInset
        guard typographyChanged || colorChanged || animationChanged || insetChanged else { return }

        self.text = text
        self.font = font
        self.textColor = textColor
        if self.progressKey != progressKey {
            ContinuousMarqueeProgressStore.pause(self.progressKey, owner: self, initialDelay: self.initialDelay)
        }
        self.isScrollingEnabled = isScrollingEnabled
        self.isPaused = isPaused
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
        // Not `frame`: a paused title keeps its scroll offset in the transform,
        // and setting `frame` would fold that offset into the content's origin.
        contentView.bounds = CGRect(origin: .zero, size: bounds.size)
        contentView.center = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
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

        let shouldScroll = shouldScroll && !progressKey.isEmpty
        duplicateLabel.isHidden = !shouldScroll
        guard shouldScroll else {
            ContinuousMarqueeProgressStore.pause(progressKey, owner: self, initialDelay: initialDelay)
            contentView.layer.setAffineTransform(.identity)
            cycleDistance = 0
            cycleDuration = 0
            return
        }

        cycleDistance = ContinuousMarqueeMetrics.cycleDistance(textWidth: textWidth)
        cycleDuration = ContinuousMarqueeMetrics.cycleDuration(textWidth: textWidth)
        let progress = isPaused
            ? ContinuousMarqueeProgressStore.pause(progressKey, owner: self, initialDelay: initialDelay)
            : ContinuousMarqueeProgressStore.run(
                progressKey,
                owner: self,
                cycleDuration: cycleDuration,
                initialDelay: initialDelay
            )
        contentView.layer.setAffineTransform(
            CGAffineTransform(translationX: -cycleDistance * progress.fraction, y: 0)
        )
        if !isPaused { installAnimation(from: progress) }
    }

    private func installAnimation(from progress: ContinuousMarqueeProgress) {
        guard cycleDistance > 0, cycleDuration > 0 else { return }
        let localNow = contentView.layer.convertTime(CACurrentMediaTime(), from: nil)
        let animation = CABasicAnimation(keyPath: "transform.translation.x")
        animation.fromValue = 0
        animation.toValue = -cycleDistance
        animation.duration = cycleDuration
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        // The app leaving the foreground removes animations that are removed on completion, and nothing
        // reinstalls this one on return: the title would stay frozen until the label was rebuilt.
        animation.isRemovedOnCompletion = false
        // Until the delay ends the model transform holds the shared position.
        animation.beginTime = localNow + progress.delay
        animation.timeOffset = progress.fraction * cycleDuration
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

    static func progressKey(itemIdentity: String, title: String, resetToken: Int) -> String {
        "\(itemIdentity)|\(title)|\(resetToken)"
    }
}

/// How far a title has scrolled, shared by every label with the same progress
/// key so the mini and expanded player titles hand one position back and forth.
struct ContinuousMarqueeProgress: Equatable {
    /// Seconds left before the first cycle starts.
    var delay: TimeInterval
    /// The part of a cycle already travelled, in 0..<1.
    var fraction: Double

    func advanced(by elapsed: TimeInterval, cycleDuration: TimeInterval) -> Self {
        guard elapsed > delay else { return Self(delay: delay - max(0, elapsed), fraction: fraction) }
        guard cycleDuration > 0 else { return Self(delay: 0, fraction: fraction) }
        let travelled = fraction + (elapsed - delay) / cycleDuration
        return Self(delay: 0, fraction: travelled - travelled.rounded(.down))
    }
}

/// One label at a time owns a key and advances it; the rest show it paused.
@MainActor
private enum ContinuousMarqueeProgressStore {
    private struct Entry {
        var progress: ContinuousMarqueeProgress
        var anchor: CFTimeInterval
        var owner: ObjectIdentifier?
        var cycleDuration: TimeInterval
        var access: UInt64
    }

    private static let capacity = 64
    private static var entries: [String: Entry] = [:]
    private static var nextAccess: UInt64 = 0

    static func run(
        _ key: String,
        owner: AnyObject,
        cycleDuration: TimeInterval,
        initialDelay: TimeInterval
    ) -> ContinuousMarqueeProgress {
        let now = CACurrentMediaTime()
        var entry = current(key, at: now, initialDelay: initialDelay)
        entry.anchor = now
        entry.owner = ObjectIdentifier(owner)
        entry.cycleDuration = cycleDuration
        entries[key] = entry
        return entry.progress
    }

    /// Stops `owner` advancing the key, and returns where it is now.
    @discardableResult
    static func pause(_ key: String, owner: AnyObject, initialDelay: TimeInterval) -> ContinuousMarqueeProgress {
        guard !key.isEmpty else { return ContinuousMarqueeProgress(delay: initialDelay, fraction: 0) }
        let now = CACurrentMediaTime()
        var entry = current(key, at: now, initialDelay: initialDelay)
        if entry.owner == ObjectIdentifier(owner) {
            entry.anchor = now
            entry.owner = nil
            entries[key] = entry
        }
        return entry.progress
    }

    private static func current(_ key: String, at now: CFTimeInterval, initialDelay: TimeInterval) -> Entry {
        nextAccess &+= 1
        guard var entry = entries[key] else {
            if entries.count >= capacity,
               let leastRecentKey = entries.min(by: { $0.value.access < $1.value.access })?.key {
                entries.removeValue(forKey: leastRecentKey)
            }
            let entry = Entry(
                progress: ContinuousMarqueeProgress(delay: initialDelay, fraction: 0),
                anchor: now,
                cycleDuration: 0,
                access: nextAccess
            )
            entries[key] = entry
            return entry
        }
        entry.access = nextAccess
        if entry.owner != nil {
            entry.progress = entry.progress.advanced(by: now - entry.anchor, cycleDuration: entry.cycleDuration)
            entry.anchor = now
        }
        entries[key] = entry
        return entry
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
            isScrollingEnabled: true,
            isPaused: !scrolling,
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
