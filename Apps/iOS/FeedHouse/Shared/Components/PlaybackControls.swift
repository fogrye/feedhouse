import SwiftUI

struct PlaybackControls: View {
    let player: PlayerProxy
    /// Bumped on each skip, so the symbol's arrow spins like Apple's players while the number stays put.
    @State private var backwardSkips = 0
    @State private var forwardSkips = 0

    var body: some View {
        HStack(spacing: 17) {
            Button {
                backwardSkips += 1
                player.skipBackward()
            } label: {
                Image(systemName: "gobackward.15")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(AppTheme.glyphAccent)
                    .symbolEffect(.rotate.counterClockwise.byLayer, options: .speed(3.5), value: backwardSkips)
                .frame(width: 52, height: 52)
                .background(.primary.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.skipBackward")
            .accessibilityLabel("Skip backward 15 seconds")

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

            Button {
                forwardSkips += 1
                player.skipForward()
            } label: {
                Image(systemName: "goforward.30")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(AppTheme.glyphAccent)
                    .symbolEffect(.rotate.clockwise.byLayer, options: .speed(3.5), value: forwardSkips)
                .frame(width: 52, height: 52)
                .background(.primary.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.skipForward")
            .accessibilityLabel("Skip forward 30 seconds")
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

struct PlaybackControlSymbol: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .contentTransition(.symbolEffect(.replace, options: .speed(2)))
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
