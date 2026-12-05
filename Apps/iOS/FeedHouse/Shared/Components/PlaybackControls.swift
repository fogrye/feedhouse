import SwiftUI

struct PlaybackControls: View {
    let player: PlayerProxy

    var body: some View {
        HStack(spacing: 17) {
            SkipButton(
                systemName: "gobackward.15", clockwise: false,
                identifier: "player.skipBackward", label: "Skip backward 15 seconds",
                action: player.skipBackward
            )
            .equatable()

            Button(action: primaryAction) {
                PlaybackControlSymbol(systemName: primaryIcon)
                    .font(.title2.weight(.semibold))
                    .frame(width: 64, height: 64)
                    .background(AppTheme.primary, in: Circle())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.playPause")
            .accessibilityLabel(primaryLabel)

            SkipButton(
                systemName: "goforward.30", clockwise: true,
                identifier: "player.skipForward", label: "Skip forward 30 seconds",
                action: player.skipForward
            )
            .equatable()
        }
        .foregroundStyle(.primary)
    }

    private var primaryIcon: String {
        switch player.playback.state {
        case .playing, .loading, .buffering:
            "pause.fill"
        case .idle, .paused:
            "play.fill"
        case .failed:
            "arrow.clockwise"
        }
    }

    private var primaryLabel: String {
        switch player.playback.state {
        case .playing, .loading, .buffering:
            "Pause"
        case .idle, .paused:
            "Play"
        case .failed:
            "Retry playback"
        }
    }

    private func primaryAction() {
        switch player.playback.state {
        case .failed:
            player.retryPlayback()
        default:
            player.togglePlayPause()
        }
    }
}

/// A skip glyph whose arrow turns once per tap, like Apple's players, while the number stays put.
/// A symbol effect restarts mid-turn when re-triggered and ignores a new speed, so the arrow is its own glyph on a
/// spring instead: each tap adds a turn to the target, and the spring keeps its velocity, so a burst speeds up to
/// catch up and the last turn settles like a single one.
private struct SkipButton: View, Equatable {
    /// The numbered glyph, e.g. "goforward.30"; its arrow-only base ("goforward") is the part that turns.
    let systemName: String
    let clockwise: Bool
    let identifier: String
    let label: String
    let action: () -> Void

    private var arrowName: String { String(systemName.prefix { $0 != "." }) }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turns = 0.0

    nonisolated static func == (lhs: SkipButton, rhs: SkipButton) -> Bool {
        lhs.systemName == rhs.systemName && lhs.clockwise == rhs.clockwise
            && lhs.identifier == rhs.identifier && lhs.label == rhs.label
    }

    var body: some View {
        Button {
            action()
            if !reduceMotion { turns += 1 }
        } label: {
            ZStack {
                Image(systemName: arrowName)
                    .rotationEffect(.degrees(turns * (clockwise ? 360 : -360)), anchor: Self.ringCentre)
                    // Set here, at the leaf: the player strips animations from its content's transactions.
                    .animation(.smooth(duration: 0.6), value: turns)
                // The numbered glyph's number only: a disc inside the ring (measured at 24 pt: digits reach 8 pt
                // from the ring's centre, 1.5 pt below the glyph's, and the ring starts at 9.7 pt), minus the arrow
                // (a heavier copy covers its antialiased edge).
                Image(systemName: systemName)
                    .mask {
                        Circle()
                            .frame(width: 18, height: 18)
                            .offset(y: 1.5)
                            .overlay {
                                Image(systemName: arrowName)
                                    .fontWeight(.black)
                                    .blendMode(.destinationOut)
                            }
                            .compositingGroup()
                    }
            }
            .font(.system(size: 24, weight: .light))
            .foregroundStyle(AppTheme.glyphAccent)
            .frame(width: 52, height: 52)
            .background(.primary.opacity(0.08), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(label)
    }

    /// The ring's centre in the arrow glyph's frame. The arrowhead sticks 2 pt out above the ring, so the frame's
    /// centre sits 1.1 pt above the ring's (24 pt light, measured on iOS 27); turning around it moved the ring up to
    /// 2.25 pt through a turn. Around this point it stays within a pixel.
    private static let ringCentre = UnitPoint(x: 0.5, y: 0.537)
}

/// The play/pause/retry glyph. The plain Replace transition draws a symbol that supports Draw (iOS 26) along its
/// path, and `arrow.clockwise` does: going to the failed state the retry arrow traced its circle as if spinning,
/// beside skip arrows that really spin, and leaving it the ring erased first and left the arrowhead floating. Down-up,
/// which play and pause got anyway, swaps them all the same way.
struct PlaybackControlSymbol: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .contentTransition(.symbolEffect(.replace.downUp, options: .speed(2)))
            .animation(.default, value: systemName)
    }
}

#if DEBUG
#Preview("Playback controls · paused") {
    PreviewHost(.paused) { context in
        PlaybackControls(player: context.player)
            .padding()
    }
}

#Preview("Playback controls · buffering") {
    PreviewHost(.buffering) { context in
        PlaybackControls(player: context.player)
            .padding()
    }
}

#Preview("Playback symbol · replace") {
    @Previewable @State var playing = false
    Button {
        playing.toggle()
    } label: {
        PlaybackControlSymbol(systemName: playing ? "pause.fill" : "play.fill")
            .font(.title2)
            .frame(width: 64, height: 64)
            .background(.tint, in: Circle())
            .foregroundStyle(.white)
    }
    .padding()
}
#endif
