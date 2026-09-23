import SwiftUI

struct PlaybackControls: View {
    let player: PlayerProxy

    var body: some View {
        HStack(spacing: 17) {
            Button {
                player.skipBackward()
            } label: {
                Image(systemName: "gobackward.15")
                    .font(.title3.weight(.light))
                    .foregroundStyle(.tint)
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
                    .background(.tint, in: Circle())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.playPause")
            .accessibilityLabel(primaryLabel)

            Button {
                player.skipForward()
            } label: {
                Image(systemName: "goforward.30")
                    .font(.title3.weight(.light))
                    .foregroundStyle(.tint)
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
        case .playing, .loading:
            "pause.fill"
        case .buffering, .idle, .paused:
            "play.fill"
        case .failed:
            "arrow.clockwise"
        }
    }

    private var primaryLabel: String {
        switch player.playback.state {
        case .playing, .loading:
            "Pause"
        case .buffering, .idle, .paused:
            "Play"
        case .failed:
            "Retry playback"
        }
    }

    private func primaryAction() {
        switch player.playback.state {
        case .failed:
            player.retryPlayback()
        case .buffering:
            player.resumePlayback()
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
