import SwiftUI
import UIKit

enum PlaybackSpeedRates {
    static let presets: [Double] = [0.5, 1, 1.25, 1.5, 2]
    static let range = 0.5 ... 3.0
    static let stepHeight: CGFloat = 44
    private static let fractionalFormat = FloatingPointFormatStyle<Double>.number
        .precision(.fractionLength(0 ... 2))
        .locale(Locale(identifier: "en_US_POSIX"))

    static func options(custom: Double) -> [Double] {
        guard range.contains(custom) else { return presets }
        var result = presets
        let closest = result.indices.min { left, right in
            abs(result[left] - custom) < abs(result[right] - custom)
        }!
        result[closest] = custom
        return result.sorted()
    }

    static func adjusted(from start: Double, translation: CGFloat) -> Double {
        let steps = (translation / stepHeight).rounded()
        let rate = (start * 100 + Double(steps) * 10).rounded() / 100
        return min(range.upperBound, max(range.lowerBound, rate))
    }
    static func steps(from origin: Double) -> ClosedRange<Int> {
        Int(floor((range.lowerBound - origin) * 10)) ... Int(ceil((range.upperBound - origin) * 10))
    }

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
}

struct PlaybackSpeedDial: View {
    let rate: Double
    let origin: Double
    let offset: CGFloat
    let onSelect: (Double) -> Void

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 26)
                .fill(.ultraThinMaterial)
                .overlay {
                    RoundedRectangle(cornerRadius: 26)
                        .fill(Color(red: 0.92, green: 0.96, blue: 1).opacity(0.75))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 26)
                        .strokeBorder(.white.opacity(0.9), lineWidth: 2)
                }

            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(.white, lineWidth: 2)
                .background {
                    RoundedRectangle(cornerRadius: 18)
                        .fill(Color(red: 0.89, green: 0.98, blue: 0.99).opacity(0.82))
                }
                .frame(width: 76, height: 50)
                .offset(y: 77)
                .allowsHitTesting(false)
            ZStack {
                let selectedStep = Int((offset / PlaybackSpeedRates.stepHeight).rounded())
                let allowed = PlaybackSpeedRates.steps(from: origin)
                ForEach(
                    max(allowed.lowerBound, selectedStep - 2) ... min(allowed.upperBound, selectedStep + 5),
                    id: \.self
                ) { step in
                    let value = min(PlaybackSpeedRates.range.upperBound, max(
                        PlaybackSpeedRates.range.lowerBound,
                        (origin * 100 + Double(step) * 10).rounded() / 100
                    ))
                    let position = offset - CGFloat(step) * PlaybackSpeedRates.stepHeight
                    let distance = abs(position) / PlaybackSpeedRates.stepHeight
                    Text(PlaybackSpeedRates.text(value))
                        .font(.system(size: 20, weight: .regular, design: .rounded))
                        .foregroundStyle(
                            Color(red: 0.18, green: 0.42, blue: 0.44)
                                .opacity(max(0.2, 1 - distance * 0.18))
                        )
                        .blur(radius: max(0, distance - 2) * 1.5)
                        .offset(x: min(distance * distance * 1.3, 24), y: 77 + position)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 104, height: 245)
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
                .frame(width: 104, height: 245)
            }
        }
        .frame(width: 104, height: 245)
        .clipShape(RoundedRectangle(cornerRadius: 26))
        .contentShape(RoundedRectangle(cornerRadius: 26))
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

struct PlaybackSpeedButton: UIViewRepresentable {
    let player: PlayerProxy
    @Binding var dialRate: Double?
    @Binding var dialOrigin: Double
    @Binding var dialOffset: CGFloat
    let onSelect: (Double) -> Void

    @AppStorage("playback.customRate") private var customRate = 0.0

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.accessibilityIdentifier = "player.speed"
        button.accessibilityLabel = "Playback speed"
        button.accessibilityHint = "Tap for speeds, or hold and drag vertically for precise control."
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
        button.setTitle(dialRate == nil ? PlaybackSpeedRates.text(rate) : "", for: .normal)
        button.setTitleColor(UIColor.label.withAlphaComponent(0.72), for: .normal)
        button.accessibilityValue = PlaybackSpeedRates.text(rate)
        button.accessibilityElementsHidden = dialRate != nil
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        CGSize(width: 44, height: 44)
    }

    @MainActor
    final class Coordinator: NSObject, @preconcurrency UIEditMenuInteractionDelegate {
        var parent: PlaybackSpeedButton
        private var startRate = 1.0
        private var startY: CGFloat = 0

        init(_ parent: PlaybackSpeedButton) { self.parent = parent }

        @objc func showMenu(_ button: UIButton) {
            guard parent.dialRate == nil else { return }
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
                    title: PlaybackSpeedRates.text(option),
                    state: option == rate ? .on : .off
                ) { [weak self, player = parent.player, isCustom = option == parent.customRate] _ in
                    if !isCustom { self?.parent.customRate = 0 }
                    player.setRate(option)
                }
            })
        }

        @objc func handleHold(_ recognizer: UILongPressGestureRecognizer) {
            guard let button = recognizer.view else { return }
            switch recognizer.state {
            case .began:
                button.interactions.compactMap { $0 as? UIEditMenuInteraction }.first?.dismissMenu()
                startRate = parent.player.playback.rate
                parent.dialOrigin = startRate
                startY = recognizer.location(in: button).y
                parent.dialRate = startRate
                parent.dialOffset = 0
            case .changed:
                let translation = PlaybackSpeedRates.boundedTranslation(
                    recognizer.location(in: button).y - startY,
                    from: startRate
                )
                parent.dialOffset = translation
                parent.onSelect(PlaybackSpeedRates.adjusted(
                    from: startRate,
                    translation: translation
                ))
            case .ended, .cancelled, .failed:
                parent.dialOffset = 0
                parent.dialRate = nil
            default:
                break
            }
        }
    }
}
