import SwiftUI
import UIKit

struct PlaybackSpeedOption: Hashable {
    let preset: Double
    let displayed: Double
}

enum PlaybackSpeedRates {
    static let presets = CompanionPlaybackRate.presets
    static let range = 0.5 ... 3.0
    static let stepHeight: CGFloat = 44
    static let spinMultipliers: [CGFloat] = [1, 2.5, 4]
    static let downwardMultiplier: CGFloat = 1.3
    static let spinLabels = ["Slow", "Medium", "Fast"]

    static func spinStage(for displacement: CGFloat) -> Int {
        if displacement >= 245 { return 3 }
        if displacement >= 145 { return 2 }
        return 1
    }
    private static let fractionalFormat = FloatingPointFormatStyle<Double>.number
        .precision(.fractionLength(0 ... 2))
        .locale(Locale(identifier: "en_US_POSIX"))

    static func options(custom: Double) -> [PlaybackSpeedOption] {
        let replacedIndex = range.contains(custom)
            ? presets.indices.min { left, right in
                abs(presets[left] - custom) < abs(presets[right] - custom)
            }
            : nil
        return presets.enumerated().map { index, preset in
            PlaybackSpeedOption(preset: preset, displayed: index == replacedIndex ? custom : preset)
        }
    }

    static func adjusted(from start: Double, translation: CGFloat) -> Double {
        rate(from: start, step: Int((translation / stepHeight).rounded()))
    }

    /// The first step off an off-grid origin (1.25×) lands on the 0.1 grid (1.3× / 1.2×), not 1.35× / 1.15×.
    static func rate(from origin: Double, step: Int) -> Double {
        guard step != 0 else { return origin }
        let base = step > 0 ? gridBelow(origin) : gridAbove(origin)
        return min(range.upperBound, max(range.lowerBound, (base + Double(step)) / 10))
    }

    static func steps(from origin: Double) -> ClosedRange<Int> {
        let lower = Int((range.lowerBound * 10 - gridAbove(origin)).rounded())
        let upper = Int((range.upperBound * 10 - gridBelow(origin)).rounded())
        return min(0, lower) ... max(0, upper)
    }

    /// Tenths at or below / above `rate`, tolerant of binary noise (1.0 stays 10).
    private static func gridBelow(_ rate: Double) -> Double { (rate * 10 + 1e-6).rounded(.down) }
    private static func gridAbove(_ rate: Double) -> Double { (rate * 10 - 1e-6).rounded(.up) }

    static func boundedTranslation(_ translation: CGFloat, from origin: Double) -> CGFloat {
        let allowed = steps(from: origin)
        return min(
            CGFloat(allowed.upperBound) * stepHeight,
            max(CGFloat(allowed.lowerBound) * stepHeight, translation)
        )
    }

    static func text(_ rate: Double) -> String {
        if rate == rate.rounded() { return "\(Int(rate))×" }
        return "\(rate.formatted(fractionalFormat))×"
    }

    /// The speeds a podcast's picker offers: the presets plus the default speed and the podcast's own.
    static func podcastOptions(podcastRate: Double?, defaultRate: Double) -> [Double] {
        var options = presets
        for extra in [defaultRate, podcastRate].compactMap({ $0 }) where !options.contains(extra) {
            options.append(extra)
        }
        return options.sorted()
    }
}

/// Grows from the left-middle: right, up, and down share one spring progress.
struct LiquidSpeedDialShape: Shape {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let fraction = min(1, max(0, progress))
        let width = 44 + (rect.width - 44) * fraction
        let height = 44 + (rect.height - 44) * fraction
        let bounds = CGRect(x: 0, y: rect.midY - height / 2, width: width, height: height)
        return Path(roundedRect: bounds, cornerRadius: 22 + 4 * fraction)
    }
}

@MainActor
private enum PlaybackSpeedMotion {
    static func dismiss(rate: Binding<Double?>, hidden: Binding<Bool>, stage: Binding<Int>) {
        withAnimation(.easeOut(duration: 0.16), completionCriteria: .logicallyComplete) {
            rate.wrappedValue = nil
        } completion: {
            guard rate.wrappedValue == nil else { return }
            hidden.wrappedValue = false
            stage.wrappedValue = 0
        }
    }
}

struct PlaybackSpeedDial: View {
    let rate: Double
    let origin: Double
    let offset: CGFloat
    let onSelect: (Double) -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var formed = false
    private let dialHeight: CGFloat = 201
    private let selectedY: CGFloat = 55

    var body: some View {
        let shell = LiquidSpeedDialShape(progress: formed ? 1 : 0)
        ZStack {
            Group {
                if reduceTransparency {
                    shell.fill(Color(uiColor: .systemBackground))
                } else {
                    Color.clear.glassEffect(.regular, in: shell)
                }
            }
            .frame(width: 104, height: dialHeight)

            Group {
                if reduceTransparency {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(AppTheme.softFill)
                } else {
                    Color.clear
                        .frame(width: 68, height: 44)
                        .glassEffect(
                            .regular.tint(AppTheme.highlight.opacity(0.55)),
                            in: .rect(cornerRadius: 18, style: .continuous)
                        )
                }
            }
            .frame(width: 68, height: 44)
            .offset(y: selectedY)
            .allowsHitTesting(false)
            .opacity(formed ? 1 : 0)
            .animation(.easeOut(duration: 0.14).delay(0.16), value: formed)
            ZStack {
                let selectedStep = Int((offset / PlaybackSpeedRates.stepHeight).rounded())
                let allowed = PlaybackSpeedRates.steps(from: origin)
                ForEach(
                    max(allowed.lowerBound, selectedStep - 2) ... min(allowed.upperBound, selectedStep + 5),
                    id: \.self
                ) { step in
                    let value = PlaybackSpeedRates.rate(from: origin, step: step)
                    let position = offset - CGFloat(step) * PlaybackSpeedRates.stepHeight
                    let distance = abs(position) / PlaybackSpeedRates.stepHeight
                    Text(PlaybackSpeedRates.text(value))
                        .font(.system(size: 20, weight: .regular, design: .rounded))
                        .foregroundStyle(Color.primary.opacity(max(0.35, 1 - distance * 0.18)))
                        .blur(radius: max(0, distance - 2) * 1.5)
                        .offset(x: min(distance * distance * 1.3, 24), y: selectedY + position)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 104, height: dialHeight)
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .white, location: 0.25),
                        .init(color: .white, location: 0.8),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(width: 104, height: dialHeight)
            }
            .opacity(formed ? 1 : 0)
            .animation(.easeOut(duration: 0.14).delay(0.16), value: formed)
        }
        .frame(width: 104, height: dialHeight)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .onAppear {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) {
                formed = true
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Precise playback speed")
        .accessibilityValue(PlaybackSpeedRates.text(rate))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onSelect(min(3, (rate * 10 + 1).rounded() / 10))
            case .decrement: onSelect(max(0.5, (rate * 10 - 1).rounded() / 10))
            @unknown default: break
            }
        }
    }
}

struct PlaybackSpeedOverlay: View {
    @Binding var rate: Double?
    let origin: Double
    let offset: CGFloat
    @Binding var spinStage: Int
    @Binding var speedControlHidden: Bool
    let onSelect: (Double) -> Void

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture {
                PlaybackSpeedMotion.dismiss(rate: $rate, hidden: $speedControlHidden, stage: $spinStage)
            }
            .allowsHitTesting(rate != nil)
            .overlay(alignment: .bottomLeading) {
                if let rate {
                    PlaybackSpeedDial(rate: rate, origin: origin, offset: offset, onSelect: onSelect)
                        .accessibilityIdentifier("player.speedDial")
                        .shadow(color: .black.opacity(0.14), radius: 18, y: 10)
                        .padding(.leading, 10)
                        .padding(.bottom, 108)
                        .transition(.asymmetric(
                            insertion: .scale(scale: 0.94, anchor: .bottom)
                                .combined(with: .offset(y: 8)),
                            removal: .opacity
                                .combined(with: .scale(scale: 0.96, anchor: .bottom))
                                .combined(with: .offset(y: 8))
                        ))
                }
            }
            .overlay(alignment: .bottom) {
                if rate != nil {
                    HStack(spacing: 0) {
                        ForEach(1 ... 3, id: \.self) { stage in
                            Text(PlaybackSpeedRates.spinLabels[stage - 1])
                                .font(.system(size: 12, weight: .medium, design: .rounded))
                                .foregroundStyle(Color.primary.opacity(spinStage == stage ? 0.75 : 0.3))
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 35)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Spin speed")
                    .accessibilityValue(spinStage == 0 ? "Off" : PlaybackSpeedRates.spinLabels[spinStage - 1])
                    .accessibilityIdentifier("player.spinSpeed")
                    .transition(.opacity.combined(with: .offset(y: 8)))
                }
            }
    }
}

struct PlaybackSpeedMenuHint: View {
    var body: some View {
        Text("Hold the speed number on the player for precise control")
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .foregroundStyle(Color.primary.opacity(0.45))
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .frame(width: 230, height: 44)
            .offset(y: -6)
            .allowsHitTesting(false)
            .accessibilityIdentifier("player.speedHint")
    }
}

struct PlaybackSpeedButton: UIViewRepresentable {
    let player: PlayerProxy
    @Binding var dialRate: Double?
    @Binding var dialOrigin: Double
    @Binding var dialOffset: CGFloat
    @Binding var spinStage: Int
    @Binding var speedControlHidden: Bool
    @Binding var menuOpen: Bool
    let onSelect: (Double) -> Void

    @AppStorage(PlaybackPreferences.customRateKey) private var customRate = 0.0

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.accessibilityIdentifier = "player.speed"
        button.accessibilityLabel = "Playback speed"
        button.accessibilityHint = "Tap for speeds, or hold and drag for precise control."
        let hold = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleHold(_:))
        )
        hold.minimumPressDuration = 0.4
        hold.cancelsTouchesInView = true
        button.addGestureRecognizer(hold)
        button.addTarget(context.coordinator, action: #selector(Coordinator.showMenu(_:)), for: .touchUpInside)
        button.addInteraction(UIEditMenuInteraction(delegate: context.coordinator))
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.parent = self
        let rate = player.playback.rate
        button.setTitle(speedControlHidden ? "" : PlaybackSpeedRates.text(rate), for: .normal)
        button.setTitleColor(.label, for: .normal)
        button.accessibilityValue = PlaybackSpeedRates.text(rate)
        button.accessibilityElementsHidden = speedControlHidden
        if !menuOpen, context.coordinator.menuPresented {
            button.interactions.compactMap { $0 as? UIEditMenuInteraction }.first?.dismissMenu()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        CGSize(width: 44, height: 44)
    }

    @MainActor
    final class Coordinator: NSObject, @preconcurrency UIEditMenuInteractionDelegate {
        var parent: PlaybackSpeedButton
        var menuPresented = false
        private var startRate = 1.0
        private var startX: CGFloat = 0
        private var lastY: CGFloat = 0
        private var travel: CGFloat = 0
        private var stageFeedback: UISelectionFeedbackGenerator?

        init(_ parent: PlaybackSpeedButton) { self.parent = parent }

        @objc func showMenu(_ button: UIButton) {
            guard !parent.speedControlHidden else { return }
            guard let interaction = button.interactions.compactMap({ $0 as? UIEditMenuInteraction }).first else {
                return
            }
            interaction.presentEditMenu(with: UIEditMenuConfiguration(
                identifier: nil,
                sourcePoint: CGPoint(x: button.bounds.midX, y: button.bounds.midY)
            ))
        }

        func editMenuInteraction(
            _ interaction: UIEditMenuInteraction,
            menuFor configuration: UIEditMenuConfiguration,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            let rate = parent.player.playback.rate
            return UIMenu(children: PlaybackSpeedRates.options(custom: parent.customRate).map { option in
                UIAction(
                    title: PlaybackSpeedRates.text(option.displayed),
                    state: option.displayed == rate ? .on : .off
                ) { [weak self, player = parent.player] _ in
                    self?.parent.customRate = 0
                    player.setRate(option.preset)
                }
            })
        }

        func editMenuInteraction(
            _ interaction: UIEditMenuInteraction,
            willPresentMenuFor configuration: UIEditMenuConfiguration,
            animator: any UIEditMenuInteractionAnimating
        ) {
            menuPresented = true
            parent.menuOpen = true
        }

        func editMenuInteraction(
            _ interaction: UIEditMenuInteraction,
            willDismissMenuFor configuration: UIEditMenuConfiguration,
            animator: any UIEditMenuInteractionAnimating
        ) {
            menuPresented = false
            parent.menuOpen = false
        }

        @objc func handleHold(_ recognizer: UILongPressGestureRecognizer) {
            guard let button = recognizer.view else { return }
            switch recognizer.state {
            case .began:
                button.interactions.compactMap { $0 as? UIEditMenuInteraction }.first?.dismissMenu()
                parent.menuOpen = false
                startRate = parent.player.playback.rate
                parent.dialOrigin = startRate
                let location = recognizer.location(in: button)
                startX = location.x
                lastY = location.y
                travel = 0
                parent.spinStage = 1
                stageFeedback = UISelectionFeedbackGenerator()
                stageFeedback?.prepare()
                parent.dialOffset = 0
                parent.speedControlHidden = true
                withAnimation(.spring(response: 0.25, dampingFraction: 0.72)) {
                    parent.dialRate = startRate
                }
            case .changed:
                let location = recognizer.location(in: button)
                let stage = PlaybackSpeedRates.spinStage(for: location.x - startX)
                if stage != parent.spinStage {
                    parent.spinStage = stage
                    stageFeedback?.selectionChanged()
                    stageFeedback?.prepare()
                }
                let delta = location.y - lastY
                lastY = location.y
                guard delta != 0 else { break }
                let directionalMultiplier = delta > 0 ? PlaybackSpeedRates.downwardMultiplier : 1
                travel = PlaybackSpeedRates.boundedTranslation(
                    travel + delta * directionalMultiplier * PlaybackSpeedRates.spinMultipliers[stage - 1],
                    from: startRate
                )
                parent.dialOffset = travel
                parent.onSelect(PlaybackSpeedRates.adjusted(from: startRate, translation: travel))
            case .ended, .cancelled, .failed:
                stageFeedback = nil
                PlaybackSpeedMotion.dismiss(
                    rate: parent.$dialRate,
                    hidden: parent.$speedControlHidden,
                    stage: parent.$spinStage
                )
            default:
                break
            }
        }
    }
}

#if DEBUG
#Preview("Playback Speed Dial") {
    @Previewable @State var rate = 1.25
    PlaybackSpeedDial(rate: rate, origin: 1, offset: 0) { rate = $0 }
        .padding(40)
}

#Preview("Playback Speed Overlay") {
    @Previewable @State var rate: Double? = 1.25
    @Previewable @State var spinStage = 0
    @Previewable @State var hidden = false
    PlaybackSpeedOverlay(
        rate: $rate,
        origin: 1,
        offset: 0,
        spinStage: $spinStage,
        speedControlHidden: $hidden,
        onSelect: { rate = $0 }
    )
}

#Preview("Playback Speed Button") {
    @Previewable @State var rate: Double?
    @Previewable @State var origin = 1.0
    @Previewable @State var offset: CGFloat = 0
    @Previewable @State var spinStage = 0
    @Previewable @State var hidden = false
    @Previewable @State var menuOpen = false
    PreviewHost { context in
        PlaybackSpeedButton(
            player: context.player,
            dialRate: $rate,
            dialOrigin: $origin,
            dialOffset: $offset,
            spinStage: $spinStage,
            speedControlHidden: $hidden,
            menuOpen: $menuOpen,
            onSelect: { _ in }
        )
        .frame(width: 44, height: 44)
    }
}
#endif
