import SwiftUI

/// A traveling highlight clipped to the unplayed part of a progress track.
struct WaitingProgressShimmer: View {
    let fraction: CGFloat
    let color: Color
    var chapterFractions: [CGFloat] = []
    var leadingClearance: CGFloat = 0
    var holdsAtEnd = false
    var thumbFraction: CGFloat?
    var onPassCompleted: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cycleOrigin = Date()
    @State private var isFinishingPass = false
    @State private var finishTask: Task<Void, Never>?

    var body: some View {
        if reduceMotion {
            Color.clear
        } else {
            let beamGradient = Gradient(colors: [.clear, color, .clear])
            TimelineView(.animation) { timeline in
                Canvas { context, size in
                    guard size.width > 0, size.height > 0 else { return }
                    let played = min(1, max(0, fraction))
                    guard played < 1 else { return }

                    let count = chapterFractions.count + 1
                    let gap: CGFloat = count > 1 ? 2 : 0
                    let available = max(0, size.width - gap * CGFloat(count - 1))
                    var remaining = Path()
                    var x: CGFloat = 0
                    var beamStart: CGFloat = 0
                    var thumbX: CGFloat?
                    for index in 0 ..< count {
                        let start = index == 0 ? 0 : chapterFractions[index - 1]
                        let end = index < chapterFractions.count ? chapterFractions[index] : 1
                        let width = available * (end - start)
                        if let thumbFraction, thumbFraction >= start, thumbFraction <= end {
                            thumbX = x + width * (thumbFraction - start) / (end - start)
                        }
                        if played < end {
                            let unplayedX = x + width * max(0, (played - start) / (end - start))
                            if played >= start {
                                beamStart = unplayedX + leadingClearance
                            }
                            let visibleX = max(unplayedX, beamStart)
                            let rect = CGRect(x: visibleX, y: 0, width: max(0, x + width - visibleX), height: size.height)
                            remaining.addRoundedRect(in: rect, cornerSize: CGSize(width: size.height / 2, height: size.height / 2))
                        }
                        x += width + gap
                    }
                    context.clip(to: remaining)
                    if let thumbX, leadingClearance > 0 {
                        var thumbMask = Path(CGRect(origin: .zero, size: size))
                        thumbMask.addRect(CGRect(
                            x: thumbX - leadingClearance, y: 0,
                            width: leadingClearance * 2, height: size.height
                        ))
                        context.clip(to: thumbMask, style: FillStyle(eoFill: true))
                    }

                    let beamWidth = min(100, max(28, size.width * 0.3))
                    let travel = max(0, size.width - beamStart) + beamWidth
                    let elapsed = max(0, timeline.date.timeIntervalSince(cycleOrigin))
                    let phase = holdsAtEnd || isFinishingPass
                        ? min(1, elapsed / 1.8)
                        : elapsed.truncatingRemainder(dividingBy: 1.8) / 1.8
                    let beamX = beamStart - beamWidth + travel * phase
                    context.fill(
                        Path(CGRect(x: beamX, y: 0, width: beamWidth, height: size.height)),
                        with: .linearGradient(
                            beamGradient,
                            startPoint: CGPoint(x: beamX, y: 0),
                            endPoint: CGPoint(x: beamX + beamWidth, y: 0)
                        )
                    )
                }
            }
            .onAppear { cycleOrigin = .now }
            .onChange(of: holdsAtEnd) { _, holding in
                finishTask?.cancel()
                finishTask = nil
                let now = Date()
                let elapsed = max(0, now.timeIntervalSince(cycleOrigin))
                if holding {
                    let phaseElapsed = isFinishingPass
                        ? min(1.8, elapsed)
                        : elapsed.truncatingRemainder(dividingBy: 1.8)
                    isFinishingPass = false
                    cycleOrigin = now.addingTimeInterval(-phaseElapsed)
                } else {
                    isFinishingPass = true
                    let remaining = max(0, 1.8 - elapsed)
                    finishTask = Task { @MainActor in
                        if remaining > 0 {
                            try? await Task.sleep(for: .seconds(remaining))
                        }
                        guard !Task.isCancelled else { return }
                        cycleOrigin = .now
                        isFinishingPass = false
                        finishTask = nil
                        onPassCompleted?()
                    }
                }
            }
            .onDisappear { finishTask?.cancel() }
        }
    }
}

#if DEBUG
#Preview("Waiting shimmer · segmented and plain") {
    @Previewable @State var progress = 0.38
    VStack(spacing: 24) {
        Slider(value: $progress, in: 0 ... 1)
        Capsule()
            .fill(Color.gray.opacity(0.25))
            .overlay {
                WaitingProgressShimmer(
                    fraction: progress,
                    color: .teal,
                    chapterFractions: [0.2, 0.55, 0.8],
                    leadingClearance: 11
                )
            }
            .frame(height: 6)
        Capsule()
            .fill(Color.gray.opacity(0.25))
            .overlay {
                WaitingProgressShimmer(fraction: progress, color: .teal)
            }
            .frame(height: 3)
    }
    .padding()
}
#endif
