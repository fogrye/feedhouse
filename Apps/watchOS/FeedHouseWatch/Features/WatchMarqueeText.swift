import SwiftUI

struct WatchMarqueeText: View {
    let text: String
    let font: Font
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @State private var textWidth: CGFloat = 0
    /// When the current scroll began; nil while the title rests at its start.
    @State private var scrollStart: Date?

    private struct Motion: Equatable {
        let text: String
        let textWidth: CGFloat
        let viewportWidth: CGFloat
        let isActive: Bool

        var overflows: Bool { viewportWidth > 0 && textWidth > viewportWidth + 1 }
        /// Match the iPhone marquee's speed and gap.
        var distance: CGFloat { textWidth + 24 }
        var duration: TimeInterval { Double(distance / 28) }
    }

    var body: some View {
        GeometryReader { viewport in
            let motion = Motion(text: text, textWidth: textWidth, viewportWidth: viewport.size.width,
                                isActive: scenePhase == .active && !reduceMotion && !isLuminanceReduced)
            // The offset is computed from the clock, not animated: a SwiftUI animation that is interrupted (the
            // screen dims mid-scroll) keeps running back to its new value over its remaining duration, so the
            // title stayed off to the side for seconds after a wake. Off the clock, a reset lands at once.
            TimelineView(.animation(paused: scrollStart == nil)) { context in
                HStack(spacing: 24) {
                    label
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
                    if motion.overflows { label }
                }
                .fixedSize(horizontal: true, vertical: false)
                .offset(x: offset(at: context.date, motion: motion))
                .frame(width: viewport.size.width, height: viewport.size.height,
                       alignment: motion.overflows ? .leading : .center)
                .clipped()
                .mask {
                    LinearGradient(stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.85),
                        .init(color: motion.overflows ? .clear : .black, location: 1)
                    ], startPoint: .leading, endPoint: .trailing)
                }
            }
            // One pass, then rest at the start: a loop that never ends keeps the screen rendering every frame.
            // It scrolls again when the title changes, the scene turns active again, or always-on ends, because
            // those change `motion` and restart this task.
            .task(id: motion) {
                scrollStart = nil
                guard motion.overflows, motion.isActive else { return }
                // The iPhone marquee's initial reading delay.
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                scrollStart = Date()
                // The second copy of the title then sits where the first began, so the jump back is invisible.
                do { try await Task.sleep(for: .seconds(motion.duration)) } catch { return }
                scrollStart = nil
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }

    private func offset(at date: Date, motion: Motion) -> CGFloat {
        guard let scrollStart, motion.overflows, motion.isActive else { return 0 }
        let travelled = CGFloat(max(0, date.timeIntervalSince(scrollStart))) * 28
        return travelled >= motion.distance ? 0 : -travelled
    }

    private var label: some View {
        Text(text).font(font).lineLimit(1).fixedSize(horizontal: true, vertical: false)
    }
}
