import SwiftUI

struct WatchMarqueeText: View {
    let text: String
    let font: Font
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @State private var textWidth: CGFloat = 0
    @State private var offset: CGFloat = 0

    private struct Motion: Equatable {
        let text: String
        let textWidth: CGFloat
        let viewportWidth: CGFloat
        let isActive: Bool

        var overflows: Bool { viewportWidth > 0 && textWidth > viewportWidth + 1 }
    }

    var body: some View {
        GeometryReader { viewport in
            let motion = Motion(text: text, textWidth: textWidth, viewportWidth: viewport.size.width,
                                isActive: scenePhase == .active && !reduceMotion && !isLuminanceReduced)
            HStack(spacing: 24) {
                label
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
                if motion.overflows { label }
            }
            .fixedSize(horizontal: true, vertical: false)
            .offset(x: offset)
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
            .task(id: motion) {
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { offset = 0 }
                guard motion.overflows, motion.isActive else { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard !Task.isCancelled else { return }
                // Match the iPhone marquee's speed, gap, and initial reading delay.
                let distance = motion.textWidth + 24
                withAnimation(.linear(duration: Double(distance / 28)).repeatForever(autoreverses: false)) {
                    offset = -distance
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }

    private var label: some View {
        Text(text).font(font).lineLimit(1).fixedSize(horizontal: true, vertical: false)
    }
}
