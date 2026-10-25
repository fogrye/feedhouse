import SwiftUI
import WatchKit
import FeedHouseCore

struct WatchPlayerView: View {
    let runtime: WatchRuntime
    let companion: WatchCompanion
    @Environment(WatchNavigation.self) private var navigation

    private var playback: WatchPlaybackProxy { companion.playback }
    private var compact: Bool { WKInterfaceDevice.current().screenBounds.width < 180 }
    private var primarySize: CGFloat { compact ? 52 : 64 }
    private var skipSize: CGFloat { compact ? 44 : 52 }
    // Time left needs ~17pt that only 46mm and larger screens have spare.
    private var showsRemaining: Bool {
        showsEpisode && playback.duration > 0 && WKInterfaceDevice.current().screenBounds.height >= 248
    }
    private var showsEpisode: Bool { playback.episodeID != nil && playback.phoneError == nil }
    private var title: String { playback.title ?? "Nothing playing" }
    private var state: CompanionPlaybackState { playback.state }

    var body: some View {
        VStack(spacing: 0) {
            // Room for the system bar: back, the centred clock, then ⋯ (design Watch/Nav Bar/Player).
            Color.clear
                .frame(height: compact || showsRemaining ? 50 : 58)
            if showsEpisode {
                artwork
                    .frame(width: compact ? 50 : 68, height: compact ? 50 : 68)
                    .clipShape(RoundedRectangle(cornerRadius: compact ? 10 : 12))
                    .allowsHitTesting(false)
                    .accessibilityLabel("Podcast artwork")
                    .accessibilityIdentifier("watch.player.artwork")
            } else {
                Spacer(minLength: 0)
            }
            titleArea
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: showsEpisode ? (compact ? 20 : showsRemaining ? 22 : 24) : 80)
                .padding(.horizontal, 15)
                .padding(.top, compact ? 6 : 7)
            if showsRemaining {
                WatchPlaybackReadout(kind: .remaining, playback: playback)
            }
            Spacer(minLength: 0)
            if playback.episodeID != nil {
                playbackControls
                    .padding(.horizontal, compact ? 3 : 10)
                    .padding(.bottom, compact ? 7 : showsRemaining ? 6 : 8)
            }
        }
        .frame(width: WKInterfaceDevice.current().screenBounds.width,
               height: WKInterfaceDevice.current().screenBounds.height)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            // Keep the native Crown volume responder without its large circular visual; the bar shows the level.
            WatchCrownVolumeControl(origin: playback.isPhone ? .companion : .local,
                                    isFocused: navigation.path.last == .player)
                .id(playback.isPhone)
                .frame(width: 1, height: 1)
                .clipped()
                .opacity(0.01)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .overlay(alignment: .topTrailing) {
            // On the Crown edge, below ⋯, where the scroll indicator would be.
            WatchVolumeIndicator(playback: playback, height: compact ? 44 : 56)
                .padding(.top, compact ? 56 : 64)
                .padding(.trailing, 4)
        }
        .ignoresSafeArea()
        // The clock sits centred between back and ⋯ (Watch/Nav Bar/Player) because both bar items exist.
        .watchHeader()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                // Speed, Up Next and the current output live behind one options button, wherever audio plays.
                NavigationLink(value: WatchRoute.options) {
                    WatchGlassIcon(symbol: "ellipsis", size: 20, weight: .bold)
                }
                .buttonStyle(.plain)
                .watchTrailingBarItem()
                .accessibilityLabel("Playback Options")
                .accessibilityIdentifier("watch.player.options")
            }
        }
        .task { companion.activate() }
    }

    @ViewBuilder
    private var artwork: some View {
        #if DEBUG
        if WatchFixtures.scenario != nil {
            Image("WatchFixtureArtwork").resizable().scaledToFill()
        } else {
            remoteArtwork
        }
        #else
        remoteArtwork
        #endif
    }

    private var remoteArtwork: some View {
        WatchArtwork(url: playback.artworkURL, store: runtime.artwork)
    }

    @ViewBuilder
    private var titleArea: some View {
        if let error = playback.phoneError {
            Text(error).font(.caption2).foregroundStyle(WatchStyle.attention)
                .accessibilityIdentifier("watch.phone.error")
        } else if let id = playback.episodeID {
            Button {
                navigation.path.append(playback.isPhone ? .upNext : .episode(id))
            } label: {
                WatchMarqueeText(text: title, font: .system(size: compact ? 15 : 17, weight: .semibold))
                    .id(id)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityRepresentation {
                Button(title) {
                    navigation.path.append(playback.isPhone ? .upNext : .episode(id))
                }
                .accessibilityIdentifier("watch.player.title")
            }
        } else {
            Text(playback.isPhone ? "Choose an episode from iPhone Up Next."
                                  : "Choose a downloaded episode from your library.")
                .font(.caption2).multilineTextAlignment(.center)
        }
    }

    /// The icon follows the iPhone's rules: pause while playing or starting, retry after a failure, else play.
    private var toggleSymbol: String {
        switch state {
        case .playing, .loading, .buffering: "pause.fill"
        case .idle, .paused: "play.fill"
        case .failed: "arrow.clockwise"
        }
    }

    private var toggleLabel: String {
        switch state {
        case .playing, .loading, .buffering: "Pause"
        case .idle, .paused: "Play"
        case .failed: "Retry"
        }
    }

    private var playbackControls: some View {
        HStack(spacing: 0) {
            Button {
                Task { await playback.skip(-15) }
            } label: {
                Image(systemName: "gobackward.15").font(.system(size: compact ? 24 : 28))
                    .frame(width: skipSize, height: skipSize)
            }
            .background(WatchStyle.platter, in: Circle())
            .accessibilityLabel("Skip back 15 seconds")
            .accessibilityIdentifier("watch.player.backward")
            Spacer(minLength: 4)
            ZStack {
                WatchPlaybackReadout(kind: .ring, playback: playback)
                    .id(playback.episodeID)
                Button {
                    Task { await playback.togglePlayPause() }
                } label: {
                    Image(systemName: toggleSymbol)
                        .font(.system(size: compact ? 24 : 28))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: primarySize, height: primarySize)
                }
                .background(WatchStyle.primary, in: Circle())
                .accessibilityLabel(toggleLabel)
                .accessibilityIdentifier("watch.player.toggle")
                .accessibilityValue(state.isPlayingOrStarting ? "Playing" : "Paused")
            }
            .frame(width: primarySize + 12, height: primarySize + 12)
            .accessibilityElement(children: .contain)
            Spacer(minLength: 4)
            Button {
                Task { await playback.skip(30) }
            } label: {
                Image(systemName: "goforward.30").font(.system(size: compact ? 24 : 28))
                    .frame(width: skipSize, height: skipSize)
            }
            .background(WatchStyle.platter, in: Circle())
            .accessibilityLabel("Skip forward 30 seconds")
            .accessibilityIdentifier("watch.player.forward")
        }
        .buttonStyle(.plain)
    }
}

/// The only views that read the clock: the ring and the time left, redrawn once a second so the rest of the
/// player stays still. The proxy extrapolates the iPhone's position; the Watch's is published each second by its
/// player.
private struct WatchPlaybackReadout: View {
    enum Kind { case ring, remaining }
    let kind: Kind
    let playback: WatchPlaybackProxy

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date
            switch kind {
            case .ring: ring(now: now)
            case .remaining: remaining(now: now)
            }
        }
    }

    private func remaining(now: Date) -> some View {
        Text(WatchStyle.remaining(playback.duration - playback.position(at: now)))
            .font(.caption2)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .accessibilityIdentifier("watch.player.remaining")
    }

    private func ring(now: Date) -> some View {
        let current = playback.position(at: now)
        let isPlaying = playback.state == .playing
        // Aim one tick ahead so the one-second linear animation lands as the next tick starts.
        let target = isPlaying ? playback.position(at: now.addingTimeInterval(1)) : current
        let fraction = min(max(target / max(playback.duration, 1), 0), 1)
        return ZStack {
            Circle().stroke(WatchStyle.platter, lineWidth: 4)
            Circle().trim(from: 0, to: fraction)
                .stroke(WatchStyle.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(isPlaying ? .linear(duration: 1) : nil, value: fraction)
        }
        .padding(2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback progress")
        .accessibilityValue(String(current.isFinite ? Int(current) : 0))
        .accessibilityIdentifier("watch.player.progress")
        .allowsHitTesting(false)
    }
}

/// The Crown's volume as a thin bar on the Crown edge, like the scroll indicator: it appears while the level
/// of the playing device changes and fades out after. Switching device changes the level without the Crown, so
/// that doesn't show it.
private struct WatchVolumeIndicator: View {
    let playback: WatchPlaybackProxy
    let height: CGFloat
    @State private var isVisible = false
    @State private var hide: Task<Void, Never>?

    private struct Reading: Equatable {
        var isPhone: Bool
        var level: Double?
    }

    var body: some View {
        let level = min(max(playback.volume ?? 0, 0), 1)
        Capsule()
            .fill(WatchStyle.track)
            .overlay(alignment: .bottom) {
                Capsule()
                    .fill(WatchStyle.accent)
                    .frame(height: max(4, height * level))
                    .animation(.snappy(duration: 0.2), value: level)
            }
            .frame(width: 4, height: height)
            .opacity(isVisible ? 1 : 0)
            .onChange(of: Reading(isPhone: playback.isPhone, level: playback.volume)) { old, new in
                guard old.isPhone == new.isPhone, old.level != nil, new.level != nil else { return }
                show()
            }
            .onDisappear { hide?.cancel() }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func show() {
        withAnimation(.easeOut(duration: 0.15)) { isVisible = true }
        hide?.cancel()
        hide = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.3)) { isVisible = false }
        }
    }
}

private struct WatchCrownVolumeControl: WKInterfaceObjectRepresentable {
    let origin: WKInterfaceVolumeControl.Origin
    /// Screens pushed above the player (such as the speed picker) own the Crown instead.
    let isFocused: Bool
    @Environment(\.scenePhase) private var scenePhase

    func makeWKInterfaceObject(context: Context) -> WKInterfaceVolumeControl {
        WKInterfaceVolumeControl(origin: origin)
    }

    func updateWKInterfaceObject(_ control: WKInterfaceVolumeControl, context: Context) {
        if scenePhase == .active && isFocused { control.focus() }
        else { control.resignFocus() }
    }

    static func dismantleWKInterfaceObject(_ control: WKInterfaceVolumeControl, coordinator: ()) {
        control.resignFocus()
    }
}
