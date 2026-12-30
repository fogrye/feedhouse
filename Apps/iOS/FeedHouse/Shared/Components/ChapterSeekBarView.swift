import Foundation
import FeedHouseCore
import UIKit

enum SeekScrubStage: Equatable {
    case full
    case half
    case quarter
    case fine

    /// Horizontal finger movement is scaled by this before it moves the thumb.
    var multiplier: CGFloat {
        switch self {
        case .full: 1
        case .half: 0.5
        case .quarter: 0.25
        case .fine: 0.1
        }
    }

    var label: String? {
        switch self {
        case .full: nil
        case .half: "Half-Speed Scrubbing"
        case .quarter: "Quarter-Speed Scrubbing"
        case .fine: "Fine Scrubbing"
        }
    }
}

final class ChapterSeekBarView: UISlider {
    private struct Segment {
        let start: TimeInterval
        let end: TimeInterval
        let frame: CGRect
    }

    private var accent = UIColor.clear
    private static let remaining = UIColor.systemGray4
    private static let trackHeight: CGFloat = 6
    private static let segmentGap: CGFloat = 2
    private static let chapterSnapDistance: CGFloat = 4
    private static let thumbDiameter: CGFloat = 22
    /// Finger reach above and below the track's centre line that still counts as a tap on the bar.
    private static let barTapReach: CGFloat = 22
    private static let accessibilityStep: TimeInterval = 15
    private static let minimumAdBandWidth: CGFloat = 2
    nonisolated static let minimumChapterSegmentFraction: TimeInterval = 1 / 30
    /// Custom events from the application-reserved range; UISlider already uses `.primaryActionTriggered` for every value change.
    static let scrubStageChanged = UIControl.Event(rawValue: 0x0100_0000)
    /// A tap on the bar away from the thumb asks for the chapter panel; it never seeks.
    static let chaptersRequested = UIControl.Event(rawValue: 0x0200_0000)

    private var duration: TimeInterval?
    private var chapters: [Chapter] = []
    private var adMarks: [AdMark] = []
    private var showsChapterHeading = false
    private var opensChaptersOnTap = false
    private var lastTouchX: CGFloat = 0
    private var scrubTrackX: CGFloat = 0
    private lazy var barTap = UITapGestureRecognizer(target: self, action: #selector(barTapped))
    private var dragChapterStarts: [TimeInterval] = []
    private var dragChapterIndex = 0
    private var chapterFeedback: UISelectionFeedbackGenerator?
    private var stageFeedback: UISelectionFeedbackGenerator?

    private(set) var position: TimeInterval = 0
    /// Reported to observers with `scrubStageChanged`.
    private(set) var scrubStage = SeekScrubStage.full

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 44)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityIdentifier = "player.progress"
        accessibilityLabel = "Playback progress"
        let transparent = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
        for state in [UIControl.State.normal, .highlighted, .disabled] {
            setMinimumTrackImage(transparent, for: state)
            setMaximumTrackImage(transparent, for: state)
            setThumbImage(transparent, for: state)
        }
        clipsToBounds = false
        addGestureRecognizer(barTap)
        updateAccessibility()
    }

    required init?(coder: NSCoder) {
        nil
    }

    func configure(
        duration: TimeInterval?,
        position: TimeInterval,
        chapters: [Chapter],
        showsChapterHeading: Bool,
        isEnabled: Bool,
        accent: UIColor,
        opensChaptersOnTap: Bool = false,
        adMarks: [AdMark] = []
    ) {
        self.opensChaptersOnTap = opensChaptersOnTap
        self.duration = duration
        self.chapters = chapters
        self.adMarks = adMarks
        self.showsChapterHeading = showsChapterHeading
        self.position = clamped(position)
        self.isEnabled = isEnabled
        self.accent = accent
        minimumValue = 0
        maximumValue = duration.map(Float.init) ?? 1
        value = Float(self.position)
        updateAccessibility()
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }

        let track = trackFrame
        if usesChapters {
            drawChapterTrack(track)
        } else {
            drawPlainTrack(track)
        }
        drawAdMarks(track)
        drawThumb(in: context, center: CGPoint(x: trackX(for: position), y: track.midY))
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard canSeek else { return false }
        let location = touch.location(in: self)
        let thumbCenter = CGPoint(x: trackX(for: position), y: trackFrame.midY)
        guard abs(location.x - thumbCenter.x) <= Self.thumbDiameter,
              abs(location.y - thumbCenter.y) <= Self.thumbDiameter
        else {
            return false
        }

        lastTouchX = location.x
        scrubTrackX = thumbCenter.x
        dragChapterStarts = Self.visualChapterStarts(chapters: chapters, duration: duration ?? 0)
        if dragChapterStarts.count > 1 {
            dragChapterIndex = dragChapterStarts.lastIndex(where: { $0 <= position }) ?? 0
            chapterFeedback = UISelectionFeedbackGenerator()
            chapterFeedback?.prepare()
        }
        stageFeedback = UISelectionFeedbackGenerator()
        stageFeedback?.prepare()
        sendActions(for: .editingDidBegin)
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        updatePosition(for: touch)
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        if let touch {
            updatePosition(for: touch)
        }
        finishDrag()
        sendActions(for: .editingDidEnd)
    }

    /// Only the thumb drags; the rest of the bar opens the chapter panel when the episode has chapters.
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === barTap else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        guard opensChaptersOnTap, canSeek, usesChapters, !isTracking else { return false }
        let location = gestureRecognizer.location(in: self)
        let track = trackFrame
        return abs(location.y - track.midY) <= Self.barTapReach
            && abs(location.x - trackX(for: position)) > Self.thumbDiameter
    }

    @objc private func barTapped() {
        sendActions(for: Self.chaptersRequested)
    }

    override func cancelTracking(with event: UIEvent?) {
        finishDrag()
        sendActions(for: .editingDidEnd)
    }

    override func accessibilityIncrement() {
        adjustAccessibility(by: Self.accessibilityStep)
    }

    override func accessibilityDecrement() {
        adjustAccessibility(by: -Self.accessibilityStep)
    }

    private var canSeek: Bool {
        guard let duration else { return false }
        return duration.isFinite && duration > 0 && isEnabled
    }

    private var usesChapters: Bool {
        guard let duration else { return false }
        return Self.visualChapterStarts(chapters: chapters, duration: duration).count > 1
    }

    private var trackFrame: CGRect {
        CGRect(
            x: Self.thumbDiameter / 2,
            y: usesChapters && showsChapterHeading ? 30 : 10,
            width: max(0, bounds.width - Self.thumbDiameter),
            height: Self.trackHeight
        )
    }

    /// The scrub stage for a finger this far below the track; upward or level stays at full speed.
    nonisolated static func scrubStage(forDistanceBelowTrack distance: CGFloat) -> SeekScrubStage {
        switch distance {
        case ..<50: .full
        case 50 ..< 100: .half
        case 100 ..< 150: .quarter
        default: .fine
        }
    }

    nonisolated static func visualChapterStarts(
        chapters: [Chapter],
        duration: TimeInterval,
        minimumFraction: TimeInterval = minimumChapterSegmentFraction
    ) -> [TimeInterval] {
        guard duration.isFinite, duration > 0 else { return [] }
        let minimumDuration = duration * max(0, minimumFraction)
        let candidates = chapters.map(\.startTime)
            .filter { $0.isFinite && $0 > 0 && $0 < duration }
            .sorted()
        return candidates.reduce(into: [0]) { starts, candidate in
            let previous = starts.last ?? 0
            guard candidate > previous,
                  candidate - previous >= minimumDuration,
                  duration - candidate >= minimumDuration
            else {
                return
            }
            starts.append(candidate)
        }
    }

    private func chapterSegments(in track: CGRect) -> [Segment] {
        guard let duration else { return [] }
        let starts = Self.visualChapterStarts(chapters: chapters, duration: duration)
        guard starts.count > 1 else { return [] }

        let gapWidth = Self.segmentGap * CGFloat(starts.count - 1)
        let availableWidth = max(0, track.width - gapWidth)
        var x = track.minX

        return starts.indices.map { index in
            let start = starts[index]
            let end = index + 1 < starts.count ? starts[index + 1] : duration
            let width = availableWidth * CGFloat((end - start) / duration)
            defer { x += width + Self.segmentGap }
            return Segment(start: start, end: end, frame: CGRect(x: x, y: track.minY, width: width, height: track.height))
        }
    }

    private func drawPlainTrack(_ track: CGRect) {
        fill(track, color: Self.remaining, corners: .allCorners)

        guard let duration, duration > 0 else { return }
        let completedWidth = track.width * CGFloat(position / duration)
        guard completedWidth > 0 else { return }

        var corners: UIRectCorner = [.topLeft, .bottomLeft]
        if completedWidth >= track.width {
            corners.formUnion([.topRight, .bottomRight])
        }
        fill(
            CGRect(x: track.minX, y: track.minY, width: completedWidth, height: track.height),
            color: accent,
            corners: corners
        )
    }

    private func drawChapterTrack(_ track: CGRect) {
        let segments = chapterSegments(in: track)
        guard !segments.isEmpty else {
            drawPlainTrack(track)
            return
        }

        for (index, segment) in segments.enumerated() {
            fill(
                segment.frame,
                color: Self.remaining,
                corners: corners(for: index, count: segments.count, completesSegment: true)
            )
        }

        let activeIndex = segments.lastIndex(where: { $0.start <= position }) ?? 0
        for index in 0 ..< activeIndex {
            fill(
                segments[index].frame,
                color: accent,
                corners: corners(for: index, count: segments.count, completesSegment: true)
            )
        }

        let active = segments[activeIndex]
        let interval = active.end - active.start
        guard interval > 0 else { return }
        let completedWidth = active.frame.width * CGFloat((position - active.start) / interval)
        guard completedWidth > 0 else { return }

        fill(
            CGRect(
                x: active.frame.minX,
                y: active.frame.minY,
                width: completedWidth,
                height: active.frame.height
            ),
            color: accent,
            corners: corners(for: activeIndex, count: segments.count, completesSegment: completedWidth >= active.frame.width)
        )
    }

    /// Promotion bands over the track: a pure function of duration, marks and chapters, plus the thumb position
    /// only to pick the played tint.
    private func drawAdMarks(_ track: CGRect) {
        guard let duration, duration > 0, !adMarks.isEmpty else { return }
        let segments = chapterSegments(in: track)
        let spans = segments.isEmpty
            ? [Segment(start: 0, end: duration, frame: track)]
            : segments
        let thumbX = trackX(for: position)
        for mark in adMarks {
            let skipped = mark.action == .skip
            let unplayed = UIColor.systemOrange.withAlphaComponent(skipped ? 0.3 : 0.55)
            let played = UIColor.systemOrange.withAlphaComponent(skipped ? 0.6 : 1)
            for span in spans {
                let lower = max(mark.range.lowerBound, span.start)
                let upper = min(mark.range.upperBound, span.end)
                guard upper > lower, span.end > span.start else { continue }
                let scale = span.frame.width / CGFloat(span.end - span.start)
                var minX = span.frame.minX + CGFloat(lower - span.start) * scale
                var maxX = span.frame.minX + CGFloat(upper - span.start) * scale
                if maxX - minX < Self.minimumAdBandWidth {
                    let mid = (minX + maxX) / 2
                    minX = max(span.frame.minX, mid - Self.minimumAdBandWidth / 2)
                    maxX = min(span.frame.maxX, minX + Self.minimumAdBandWidth)
                    minX = max(span.frame.minX, maxX - Self.minimumAdBandWidth)
                }
                let playedMax = min(maxX, max(minX, thumbX))
                if playedMax > minX {
                    played.setFill()
                    UIRectFill(CGRect(x: minX, y: track.minY, width: playedMax - minX, height: track.height))
                }
                if maxX > playedMax {
                    unplayed.setFill()
                    UIRectFill(CGRect(x: playedMax, y: track.minY, width: maxX - playedMax, height: track.height))
                }
            }
        }
    }

    private func drawThumb(in context: CGContext, center: CGPoint) {
        let diameter = Self.thumbDiameter
        let thumb = CGRect(
            x: center.x - diameter / 2,
            y: center.y - diameter / 2,
            width: diameter,
            height: diameter
        )
        let shadowOpacity: CGFloat = usesChapters ? 0.2 : 0.15

        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: 2), blur: 5, color: UIColor.black.withAlphaComponent(shadowOpacity).cgColor)
        UIColor.white.setFill()
        UIBezierPath(ovalIn: thumb).fill()
        context.restoreGState()
    }

    private func fill(_ rect: CGRect, color: UIColor, corners: UIRectCorner) {
        guard rect.width > 0, rect.height > 0 else { return }
        let radius = min(3, rect.width / 2, rect.height / 2)
        color.setFill()
        UIBezierPath(
            roundedRect: rect,
            byRoundingCorners: corners,
            cornerRadii: CGSize(width: radius, height: radius)
        ).fill()
    }

    private func corners(for index: Int, count: Int, completesSegment: Bool) -> UIRectCorner {
        var corners: UIRectCorner = []
        if index == 0 {
            corners.formUnion([.topLeft, .bottomLeft])
        }
        if index == count - 1, completesSegment {
            corners.formUnion([.topRight, .bottomRight])
        }
        return corners
    }

    private func trackX(for position: TimeInterval) -> CGFloat {
        let track = trackFrame
        guard let duration, duration > 0 else { return track.minX }

        guard usesChapters else {
            return track.minX + track.width * CGFloat(position / duration)
        }

        let segments = chapterSegments(in: track)
        guard let segment = segments.last(where: { $0.start <= position }) else {
            return track.minX
        }
        let interval = segment.end - segment.start
        guard interval > 0 else { return segment.frame.minX }
        let fraction = CGFloat((position - segment.start) / interval)
        return segment.frame.minX + segment.frame.width * fraction
    }

    func position(forTrackX x: CGFloat, snapsToChapters: Bool = true) -> TimeInterval {
        guard let duration, duration > 0 else { return 0 }
        let track = trackFrame
        let x = min(max(x, track.minX), track.maxX)

        guard usesChapters else {
            return duration * TimeInterval((x - track.minX) / track.width)
        }

        let segments = chapterSegments(in: track)
        guard let first = segments.first, let last = segments.last else { return 0 }
        if snapsToChapters, let snappedStart = nearestChapterStart(to: x, in: segments) {
            return snappedStart
        }
        if x <= first.frame.minX { return first.start }
        if x >= last.frame.maxX { return last.end }

        for (index, segment) in segments.enumerated() {
            if x <= segment.frame.maxX {
                let interval = segment.end - segment.start
                guard interval > 0 else { return segment.start }
                return segment.start + interval * TimeInterval((x - segment.frame.minX) / segment.frame.width)
            }

            let next = segments[index + 1]
            if x < next.frame.minX {
                return x - segment.frame.maxX < next.frame.minX - x ? segment.end : next.start
            }
        }

        return duration
    }

    private func nearestChapterStart(to x: CGFloat, in segments: [Segment]) -> TimeInterval? {
        var nearestDistance = Self.chapterSnapDistance
        var snappedStart: TimeInterval?
        for segment in segments.dropFirst() {
            let distance = abs(x - segment.frame.minX)
            if distance <= nearestDistance {
                nearestDistance = distance
                snappedStart = segment.start
            }
        }
        return snappedStart
    }

    private func updatePosition(for touch: UITouch) {
        let location = touch.location(in: self)

        let stage = Self.scrubStage(forDistanceBelowTrack: location.y - trackFrame.midY)
        if stage != scrubStage {
            scrubTrackX = trackX(for: position)
            stageFeedback?.selectionChanged()
            stageFeedback?.prepare()
            setScrubStage(stage)
        }

        let track = trackFrame
        scrubTrackX = min(max(scrubTrackX + (location.x - lastTouchX) * scrubStage.multiplier, track.minX), track.maxX)
        lastTouchX = location.x

        let nextPosition = clamped(position(forTrackX: scrubTrackX, snapsToChapters: scrubStage == .full))
        guard nextPosition != position else { return }

        position = nextPosition
        if let chapterFeedback {
            let chapterIndex = dragChapterStarts.lastIndex(where: { $0 <= nextPosition }) ?? 0
            if chapterIndex != dragChapterIndex {
                dragChapterIndex = chapterIndex
                chapterFeedback.selectionChanged()
                chapterFeedback.prepare()
            }
        }
        value = Float(position)
        updateAccessibility()
        setNeedsDisplay()
        sendActions(for: .valueChanged)
    }

    private func setScrubStage(_ stage: SeekScrubStage) {
        guard stage != scrubStage else { return }
        scrubStage = stage
        sendActions(for: Self.scrubStageChanged)
    }

    private func finishDrag() {
        chapterFeedback = nil
        stageFeedback = nil
        dragChapterStarts = []
        setScrubStage(.full)
    }

    private func adjustAccessibility(by offset: TimeInterval) {
        guard canSeek else { return }

        sendActions(for: .editingDidBegin)
        position = clamped(position + offset)
        value = Float(position)
        updateAccessibility()
        setNeedsDisplay()
        sendActions(for: .valueChanged)
        sendActions(for: .editingDidEnd)
    }

    private func clamped(_ position: TimeInterval) -> TimeInterval {
        guard let duration, duration.isFinite, duration > 0 else { return max(0, position) }
        return min(max(0, position), duration)
    }

    /// " 2 ad breaks." for the accessibility hint; empty without any.
    nonisolated static func adBreaksPhrase(_ count: Int) -> String {
        count == 0 ? "" : " \(count) ad \(count == 1 ? "break" : "breaks")."
    }

    private func updateAccessibility() {
        let canSeek = canSeek
        accessibilityTraits = canSeek ? [.adjustable] : [.adjustable, .notEnabled]
        accessibilityValue = canSeek && duration != nil
            ? "\(PlaybackProgressFormat.time(position)) of \(PlaybackProgressFormat.time(duration ?? 0))"
            : "Duration unavailable"
        accessibilityHint = canSeek
            ? "Adjusts in 15-second steps." + Self.adBreaksPhrase(adMarks.count)
            : "Seeking is unavailable."
    }
}

enum DurationDisplayStyle: String, CaseIterable, Identifiable {
    static let storageKey = "feedhouse.durationDisplayStyle"

    case minutes
    case hoursMinutesSeconds

    var id: String { rawValue }

    var label: String {
        switch self {
        case .minutes:
            "Minutes (100:00)"
        case .hoursMinutesSeconds:
            "Hours (1:40:00)"
        }
    }

    static var current: DurationDisplayStyle { stored(in: .standard) }

    static func stored(in defaults: UserDefaults) -> DurationDisplayStyle {
        defaults.string(forKey: storageKey)
            .flatMap(DurationDisplayStyle.init(rawValue:)) ?? .hoursMinutesSeconds
    }
}

enum PlaybackProgressFormat {
    static func time(_ interval: TimeInterval) -> String {
        time(interval, style: .current)
    }

    static func time(_ interval: TimeInterval, style: DurationDisplayStyle) -> String {
        // Chapters and transcripts come from feeds and servers: a time no integer holds would crash.
        guard interval.isFinite, interval <= ProgressRules.longestDuration else { return "—" }
        let seconds = Int(max(0, interval).rounded(.down))
        if style == .hoursMinutesSeconds, seconds >= 3_600 {
            return String(
                format: "%d:%02d:%02d",
                seconds / 3_600,
                (seconds % 3_600) / 60,
                seconds % 60
            )
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

#if DEBUG
import SwiftUI

private struct ChapterSeekBarPreview: UIViewRepresentable {
    @Binding var position: Double
    let chapters: [Chapter]

    func makeCoordinator() -> Coordinator {
        Coordinator(position: $position)
    }

    func makeUIView(context: Context) -> ChapterSeekBarView {
        let slider = ChapterSeekBarView(frame: .zero)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.positionChanged(_:)), for: .valueChanged)
        return slider
    }

    func updateUIView(_ slider: ChapterSeekBarView, context: Context) {
        slider.configure(
            duration: 1_800,
            position: position,
            chapters: chapters,
            showsChapterHeading: !chapters.isEmpty,
            isEnabled: true,
            accent: .systemTeal
        )
    }

    @MainActor
    final class Coordinator: NSObject {
        @Binding var position: Double

        init(position: Binding<Double>) {
            _position = position
        }

        @objc func positionChanged(_ slider: ChapterSeekBarView) {
            position = slider.position
        }
    }
}

#Preview("Chapter seek bar · segmented and plain") {
    @Previewable @State var position = 540.0
    VStack(alignment: .leading, spacing: 20) {
        Text("Drag the thumb · \(PlaybackProgressFormat.time(position))")
        ChapterSeekBarPreview(
            position: $position,
            chapters: [
                Chapter(title: "Introduction", startTime: 0),
                Chapter(title: "A new direction", startTime: 330),
                Chapter(title: "Looking ahead", startTime: 980)
            ]
        )
        .frame(height: 44)
        ChapterSeekBarPreview(position: $position, chapters: [])
            .frame(height: 44)
    }
    .padding()
}
#endif
