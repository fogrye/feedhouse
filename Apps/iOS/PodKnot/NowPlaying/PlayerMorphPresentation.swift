import Observation
import SwiftUI
import UIKit

/// Immutable values used by UIKit's temporary transition views. It deliberately
/// contains no `PlayerProxy`, controller, task, or mutable playback state.
struct PlayerRenderSnapshot {
    let identity: PlaybackIdentity
    let title: String
    let podcastTitle: String
    let artwork: UIImage?
    let palette: ArtworkPalette
    let controlSymbol: String

    init(prepared: PreparedSnapshot, playback: PlaybackProjection) {
        identity = prepared.identity
        title = prepared.title
        podcastTitle = prepared.podcastTitle
        artwork = prepared.artwork?.copy() as? UIImage ?? prepared.artwork
        palette = prepared.palette
        switch playback.state {
        case .playing, .loading:
            controlSymbol = "pause.fill"
        case .buffering, .idle, .paused:
            controlSymbol = "play.fill"
        case .failed:
            controlSymbol = "arrow.clockwise"
        }
    }
}

@MainActor
@Observable
final class PlayerMorphPresentationState {
    private(set) var isPresented = false
    private(set) var renderSnapshot: PlayerRenderSnapshot?

    func present(_ snapshot: PlayerRenderSnapshot) {
        renderSnapshot = snapshot
        isPresented = true
    }

    func dismiss() {
        guard isPresented else { return }
        isPresented = false
    }

    func cancelPresentation() {
        isPresented = false
        renderSnapshot = nil
    }

    func finishDismissal() {
        isPresented = false
        renderSnapshot = nil
    }
}




