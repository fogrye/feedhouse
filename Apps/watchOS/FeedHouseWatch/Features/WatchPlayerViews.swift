import SwiftUI
import WatchKit
import FeedHouseCore

struct WatchPlayerView: View {
    let runtime: WatchRuntime
    let companion: WatchCompanion
    @Environment(WatchNavigation.self) private var navigation
    /// Intended play state while a Play/Pause command is on its way to the iPhone; cleared when it is answered.
    @State private var optimisticPlaying: Bool?
    /// Position pinned by a tap so the display moves from where the listener saw it until the reply.
    @State private var anchor: PhoneAnchor?

    private var compact: Bool { WKInterfaceDevice.current().screenBounds.width < 180 }
    private var primarySize: CGFloat { compact ? 52 : 64 }
    private var skipSize: CGFloat { compact ? 44 : 52 }
    // Time left needs ~17pt that only 46mm and larger screens have spare.
    private var showsRemaining: Bool {
        showsEpisode && duration > 0 && WKInterfaceDevice.current().screenBounds.height >= 248
    }
    private var artworkURL: URL? {
        if isPhone {
            if let episode = selectedEpisode {
                return episode.artworkURL ?? runtime.library.podcast(feedID: episode.id.feedID)?.artworkURL
            }
            return companion.session.remote?.artworkURL
        }
        guard let id = episodeID else { return nil }
        return runtime.library.episode(id: id)?.artworkURL
            ?? runtime.library.podcast(feedID: id.feedID)?.artworkURL
    }

    private var isPhone: Bool { companion.showsPhone }
    private var selectedEpisode: StoredEpisode? {
        isPhone ? companion.selecting.flatMap { runtime.library.episode(id: $0) } : nil
    }
    private var episodeID: EpisodeID? {
        isPhone ? companion.selecting ?? companion.session.remote?.episodeID : runtime.player.episodeID
    }
    private var isPlaying: Bool { isPhone ? phoneTiming.isPlaying : runtime.player.isPlaying }
    private var duration: TimeInterval { isPhone ? phoneTiming.duration : runtime.player.duration }
    /// What the iPhone's clock shows, extrapolated from its last snapshot unless a tap pinned it.
    private var phoneTiming: WatchPhoneTiming {
        if let episode = selectedEpisode {
            return WatchPhoneTiming(position: 0, at: .now, rate: companion.session.remote?.rate ?? 1,
                                    isPlaying: true, duration: episode.duration ?? 0)
        }
        let remote = companion.session.remote
        return WatchPhoneTiming(
            position: anchor?.position ?? remote?.position ?? 0,
            at: anchor?.at ?? remote?.capturedAt,
            rate: remote?.rate ?? 1,
            isPlaying: optimisticPlaying ?? remote?.isPlaying ?? false,
            duration: remote?.duration ?? 0
        )
    }
    private var title: String {
        if isPhone {
            return selectedEpisode?.title ?? companion.session.remote?.title ?? "Nothing playing"
        }
        return runtime.player.episodeID.flatMap { runtime.library.episode(id: $0)?.title } ?? "Nothing playing"
    }
    private var showsEpisode: Bool { episodeID != nil && (!isPhone || companion.session.commandError == nil) }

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
                WatchPlaybackReadout(kind: .remaining, player: runtime.player,
                                     phone: isPhone ? phoneTiming : nil, duration: duration)
            }
            Spacer(minLength: 0)
            if episodeID != nil {
                playbackControls
                    .padding(.horizontal, compact ? 3 : 10)
                    .padding(.bottom, compact ? 7 : showsRemaining ? 6 : 8)
            }
        }
        .frame(width: WKInterfaceDevice.current().screenBounds.width,
               height: WKInterfaceDevice.current().screenBounds.height)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            // Keep the native Crown volume responder without its large circular visual.
            WatchCrownVolumeControl(origin: isPhone ? .companion : .local,
                                    isFocused: navigation.path.last == .player)
                .id(isPhone)
                .frame(width: 1, height: 1)
                .clipped()
                .opacity(0.01)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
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
        WatchArtwork(url: artworkURL, store: runtime.artwork)
    }

    @ViewBuilder
    private var titleArea: some View {
        if isPhone, let error = companion.session.commandError {
            Text(error).font(.caption2).foregroundStyle(WatchStyle.attention)
                .accessibilityIdentifier("watch.phone.error")
        } else if let id = episodeID {
            Button {
                navigation.path.append(isPhone ? .upNext : .episode(id))
            } label: {
                WatchMarqueeText(text: title, font: .system(size: compact ? 15 : 17, weight: .semibold))
                    .id(id)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityRepresentation {
                Button(title) {
                    navigation.path.append(isPhone ? .upNext : .episode(id))
                }
                .accessibilityIdentifier("watch.player.title")
            }
        } else {
            Text(isPhone ? "Choose an episode from iPhone Up Next." : "Choose a downloaded episode from your library.")
                .font(.caption2).multilineTextAlignment(.center)
        }
    }

    private var playbackControls: some View {
        HStack(spacing: 0) {
            Button {
                Task { await skip(-15) }
            } label: {
                Image(systemName: "gobackward.15").font(.system(size: compact ? 24 : 28))
                    .frame(width: skipSize, height: skipSize)
            }
            .background(WatchStyle.platter, in: Circle())
            .accessibilityLabel("Skip back 15 seconds")
            .accessibilityIdentifier("watch.player.backward")
            Spacer(minLength: 4)
            ZStack {
                WatchPlaybackReadout(kind: .ring, player: runtime.player, phone: isPhone ? phoneTiming : nil,
                                     duration: duration)
                    .id(episodeID)
                Button {
                    Task {
                        if isPhone { await togglePhone() } else { await runtime.player.toggle() }
                    }
                } label: {
                    Group {
                        if runtime.player.isLoading && !isPhone {
                            ProgressView()
                        } else {
                            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: compact ? 24 : 28))
                                .contentTransition(.symbolEffect(.replace))
                        }
                    }
                    .frame(width: primarySize, height: primarySize)
                }
                .background(WatchStyle.primary, in: Circle())
                .accessibilityLabel(isPlaying ? "Pause" : "Play")
                .accessibilityIdentifier("watch.player.toggle")
                .accessibilityValue(isPlaying ? "Playing" : "Paused")
            }
            .frame(width: primarySize + 12, height: primarySize + 12)
            .accessibilityElement(children: .contain)
            Spacer(minLength: 4)
            Button {
                Task { await skip(30) }
            } label: {
                Image(systemName: "goforward.30").font(.system(size: compact ? 24 : 28))
                    .frame(width: skipSize, height: skipSize)
            }
            .background(WatchStyle.platter, in: Circle())
            .accessibilityLabel("Skip forward 30 seconds")
            .accessibilityIdentifier("watch.player.forward")
        }
        .buttonStyle(.plain)
        // Only the Watch's own loading blocks the controls; a command to the iPhone is dropped by the session.
        .disabled(!isPhone && runtime.player.isLoading)
    }

    /// The skip shows at once from the position on screen; the iPhone's reply replaces it.
    private func skip(_ seconds: TimeInterval) async {
        guard isPhone else { await runtime.player.skip(seconds); return }
        guard !companion.session.isCommandPending else { return }
        let now = Date()
        let timing = phoneTiming
        anchor = PhoneAnchor(position: min(max(timing.position(at: now) + seconds, 0),
                                           timing.duration > 0 ? timing.duration : .infinity), at: now)
        defer { anchor = nil }
        await companion.session.skip(seconds)
    }

    private func togglePhone() async {
        guard !companion.session.isCommandPending else { return }
        let now = Date()
        let wasPlaying = isPlaying
        // Pin the position so the ring stops or resumes from where it is, not from the stale snapshot.
        anchor = PhoneAnchor(position: phoneTiming.position(at: now), at: now)
        optimisticPlaying = !wasPlaying
        defer { optimisticPlaying = nil; anchor = nil }
        if wasPlaying { await companion.session.pause(); return }
        // The phone can't resume; play on the Watch instead. A busy phone does nothing.
        if !(await companion.session.play()),
           companion.session.commandError != nil, let id = episodeID {
            companion.session.clearCommandError()
            await runtime.player.play(id)
        }
    }
}

/// A position pinned by a tap; extrapolated forward from `at` like a snapshot.
private struct PhoneAnchor {
    var position: TimeInterval
    var at: Date
}

/// The iPhone's playback clock: the position it reported at `at`, advanced by wall-clock time while playing.
/// Without `at` (a snapshot from a build that didn't stamp one) the position stays as reported.
struct WatchPhoneTiming {
    var position: TimeInterval
    var at: Date?
    var rate: Double
    var isPlaying: Bool
    var duration: TimeInterval

    func position(at now: Date) -> TimeInterval {
        let advanced = isPlaying ? position + max(0, now.timeIntervalSince(at ?? now)) * rate : position
        return min(max(advanced, 0), duration > 0 ? duration : .infinity)
    }
}

/// The only views that read the clock: the ring and the time left, redrawn once a second so the rest of the
/// player stays still. The iPhone's position is extrapolated; the Watch's is published each second by its player.
private struct WatchPlaybackReadout: View {
    enum Kind { case ring, remaining }
    let kind: Kind
    let player: WatchPlayer
    /// Nil when the Watch plays.
    let phone: WatchPhoneTiming?
    let duration: TimeInterval

    private var isPlaying: Bool { phone?.isPlaying ?? player.isPlaying }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date
            switch kind {
            case .ring: ring(now: now)
            case .remaining: remaining(now: now)
            }
        }
    }

    private func position(at now: Date) -> TimeInterval {
        phone?.position(at: now) ?? player.position
    }

    private func remaining(now: Date) -> some View {
        Text(WatchStyle.remaining(duration - position(at: now)))
            .font(.caption2)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .accessibilityIdentifier("watch.player.remaining")
    }

    private func ring(now: Date) -> some View {
        let current = position(at: now)
        // Aim one tick ahead so the one-second linear animation lands as the next tick starts.
        let target = isPlaying && phone != nil ? position(at: now.addingTimeInterval(1)) : current
        let fraction = min(max(target / max(duration, 1), 0), 1)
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
