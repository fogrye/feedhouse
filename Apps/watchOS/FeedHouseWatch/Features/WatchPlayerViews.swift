import SwiftUI
import WatchKit
import FeedHouseCore

struct WatchPlayerView: View {
    let runtime: WatchRuntime
    let companion: WatchCompanion
    @Environment(WatchNavigation.self) private var navigation
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    /// Room under the system bar (back, clock, ⋯) that content starts below.
    fileprivate static var barInset: CGFloat { WKInterfaceDevice.current().screenBounds.width < 180 ? 50 : 58 }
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
                    // Always On: dim large bright content (Apple, "Designing your app for the Always On state").
                    .opacity(isLuminanceReduced ? 0.75 : 1)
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
            // The Watch's own volume has no setter, so the native control takes the Crown while the Watch plays,
            // kept without its large circular visual; the bar shows the level.
            if !playback.isPhone {
                WatchCrownVolumeControl(origin: .local, isFocused: navigation.isPlayerFrontmost)
                    .frame(width: 1, height: 1)
                    .clipped()
                    .opacity(0.01)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .topTrailing) {
            // On the Crown edge, below ⋯, where the scroll indicator would be.
            WatchVolumeIndicator(playback: playback, height: compact ? 44 : 56,
                                 isActive: navigation.isPlayerFrontmost)
                .padding(.top, compact ? 56 : 64)
                .padding(.trailing, 4)
        }
        .ignoresSafeArea()
    }

    /// The player's own screen and the playback options that fade in over it. The container owns the one visible
    /// header: the player's back closes the cover, the options' back fades them out.
    struct Screen: View {
        let runtime: WatchRuntime
        let companion: WatchCompanion
        @Environment(WatchNavigation.self) private var navigation

        var body: some View {
            ZStack {
                WatchPlayerView(runtime: runtime, companion: companion)
                    // The options float over the player blurred and dimmed behind them, not over a black plate.
                    .blur(radius: navigation.showsOptions ? 10 : 0)
                    .opacity(navigation.showsOptions ? 0.3 : 1)
                    .allowsHitTesting(!navigation.showsOptions)
                    .accessibilityHidden(navigation.showsOptions)
                if navigation.showsOptions {
                    WatchPlaybackOptionsView(runtime: runtime, playback: companion.playback)
                        // The bar only insets a scroll view that is the root's first child, and the player is
                        // first here, so the options reserve the bar's height themselves, as the player does.
                        .safeAreaInset(edge: .top, spacing: 0) {
                            Color.clear.frame(height: WatchPlayerView.barInset)
                        }
                        .transition(.opacity)
                }
            }
            // The clock sits centred between back and ⋯ (Watch/Nav Bar/Player) because both bar items exist.
            .watchHeader(navigation.showsOptions ? "Playback" : nil) {
                if navigation.showsOptions {
                    withAnimation(.easeInOut(duration: 0.25)) { navigation.showsOptions = false }
                } else {
                    navigation.dismissPlayer()
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if !navigation.showsOptions {
                        // Speed, Up Next and the current output live behind one options button, wherever audio plays.
                        Button {
                            withAnimation(.easeInOut(duration: 0.25)) { navigation.showsOptions = true }
                        } label: {
                            WatchGlassIcon(symbol: "ellipsis", size: 20, weight: .bold)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Playback Options")
                        .accessibilityIdentifier("watch.player.options")
                    }
                }
            }
        }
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
                navigation.push(playback.isPhone ? .upNext : .episode(id))
            } label: {
                WatchMarqueeText(text: title, font: WatchFont.playerTitle(compact: compact))
                    .id(id)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityRepresentation {
                Button(title) {
                    navigation.push(playback.isPhone ? .upNext : .episode(id))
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
                // A plain button takes taps only where its label draws, so without the shape a finger beside the
                // glyph, still on the circle, does nothing.
                Image(systemName: "gobackward.15").font(.system(size: compact ? 24 : 28))
                    .frame(width: skipSize, height: skipSize)
                    .contentShape(Rectangle())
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
                        .contentShape(Rectangle())
                }
                // Always On: a dimmed fill with an outline instead of the solid accent disc.
                .background(WatchStyle.primary.opacity(isLuminanceReduced ? 0.6 : 1), in: Circle())
                .overlay(Circle().stroke(WatchStyle.primary, lineWidth: isLuminanceReduced ? 1.5 : 0))
                .accessibilityLabel(toggleLabel)
                .accessibilityIdentifier("watch.player.toggle")
                // Double Tap toggles playback, but only while the bare player is in front: not under the options,
                // over a pushed screen, or with the layer closed.
                .handGestureShortcut(.primaryAction, isEnabled: navigation.isPlayerFrontmost)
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
                    .contentShape(Rectangle())
            }
            .background(WatchStyle.platter, in: Circle())
            .accessibilityLabel("Skip forward 30 seconds")
            .accessibilityIdentifier("watch.player.forward")
        }
        .buttonStyle(.plain)
    }
}

/// When a readout redraws on its own: `first` seconds from now, then every `every` seconds, or once for a static
/// view. A paused player needs no schedule: observation redraws the readout when the state or position changes.
/// While always-on the system lowers the rate on its own (up to once a second with the Watch's audio session,
/// about once a minute otherwise); the schedule doesn't second-guess it.
struct WatchReadoutSchedule: TimelineSchedule {
    struct Cadence: Equatable {
        let first: TimeInterval
        let every: TimeInterval
    }

    let cadence: Cadence?

    static let once = WatchReadoutSchedule(cadence: nil)
    static let everyMinute = WatchReadoutSchedule(cadence: Cadence(first: 60, every: 60))

    func entries(from start: Date, mode: Mode) -> AnySequence<Date> {
        guard let cadence else { return AnySequence([start]) }
        return AnySequence(sequence(state: 0) { index -> Date? in
            defer { index += 1 }
            return index == 0 ? start : start.addingTimeInterval(cadence.first + Double(index - 1) * cadence.every)
        })
    }
}

/// The only views that read the clock: the ring and the time left, redrawn on a schedule that follows what the
/// eye can see so the rest of the player stays still. The proxy extrapolates the iPhone's position between its
/// reports; the Watch's is read from its player.
///
/// The ring has about 480 pixels of circumference, so it only moves when the position has advanced by
/// `duration / 480`; the time left changes once a minute of media. Nothing animates: a jump (seek, wake, a
/// correction from the iPhone) lands at once instead of sweeping backwards. Always On keeps this schedule and the
/// system decides how often it renders.
private struct WatchPlaybackReadout: View {
    enum Kind { case ring, remaining }
    let kind: Kind
    let playback: WatchPlaybackProxy

    var body: some View {
        TimelineView(schedule) { context in
            // A redraw from observation arrives between ticks, when the tick's own date is already stale.
            let now = max(context.date, Date())
            switch kind {
            case .ring: ring(now: now)
            case .remaining: remaining(now: now)
            }
        }
    }

    private var schedule: WatchReadoutSchedule {
        // Without a duration the ring and the time left have nothing to show moving.
        guard playback.state == .playing, playback.duration > 0 else { return .once }
        let rate = max(playback.rate, 0.1)
        switch kind {
        case .ring:
            let every = min(max(playback.duration / 480 / rate, 1), 15)
            return WatchReadoutSchedule(cadence: .init(first: every, every: every))
        case .remaining:
            let left = playback.duration - playback.position(at: Date())
            guard left.isFinite, left > 0 else { return .once }
            // The text shows ceil(left / 60), so it next changes when the media has advanced to the minute below.
            let untilChange = left - 60 * (ceil(left / 60) - 1)
            return WatchReadoutSchedule(cadence: .init(first: untilChange / rate + 0.1, every: 60 / rate))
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
        let fraction = min(max(current / max(playback.duration, 1), 0), 1)
        return ZStack {
            Circle().stroke(WatchStyle.platter, lineWidth: 4)
            Circle().trim(from: 0, to: fraction)
                .stroke(WatchStyle.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        // A sweep would render every frame for as long as the player is visible.
        .transaction { $0.animation = nil }
        .padding(2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback progress")
        .accessibilityValue(String(current.isFinite ? Int(current) : 0))
        .accessibilityIdentifier("watch.player.progress")
        .allowsHitTesting(false)
    }
}

/// The volume as a thin bar on the Crown edge, like the scroll indicator, shown while the level changes and
/// faded out after.
///
/// For the iPhone the bar owns the Crown: it starts at the iPhone's level, follows the Crown at once and sends
/// each step to the iPhone (`setPhoneVolume`), ignoring the iPhone's reports until the Crown rests, so the
/// round trip never pulls it back. For the Watch the hidden native control owns the Crown and the bar follows
/// the Watch's own volume, which it reads without delay.
private struct WatchVolumeIndicator: View {
    let playback: WatchPlaybackProxy
    let height: CGFloat
    /// The player is the top screen; screens pushed above it own the Crown.
    let isActive: Bool
    @State private var isVisible = false
    @State private var hide: Task<Void, Never>?
    /// The Crown's volume for the iPhone in percent. The Crown moves a binding by about the same amount per
    /// turn whatever its range, so a 0–100 range turns finer than 0–1 did.
    @State private var crownLevel = 0.0
    /// The percent last taken from the iPhone; a Crown change is any other value.
    @State private var syncedLevel = 0.0
    @FocusState private var crownFocused: Bool

    /// The Crown's travel over the full volume: about 1.7% per detent. Speed comes from the range and the
    /// sensitivity; `detent` only sets how often the system's light Crown tick plays.
    private static let range = 58.0
    private static let detent = 0.75
    /// Until then the iPhone's reports are ignored: they may predate the Crown's last step.
    @State private var crownQuietUntil = Date.distantPast

    private struct Reading: Equatable {
        var isPhone: Bool
        var level: Double?
    }

    private var ownsCrown: Bool { playback.isPhone && isActive }
    private var level: Double {
        min(max(playback.isPhone ? crownLevel / Self.range : playback.volume ?? 0, 0), 1)
    }

    var body: some View {
        Capsule()
            .fill(WatchStyle.track)
            .overlay(alignment: .bottom) {
                Capsule()
                    .fill(WatchStyle.accent)
                    .frame(height: max(4, height * level))
                    .animation(.snappy(duration: 0.15), value: level)
            }
            .frame(width: 4, height: height)
            .opacity(isVisible ? 1 : 0)
            .focusable(ownsCrown)
            .focused($crownFocused)
            .focusEffectDisabled()
            .digitalCrownRotation($crownLevel, from: 0, through: Self.range, by: Self.detent,
                                  sensitivity: .medium, isContinuous: false, isHapticFeedbackEnabled: true)
            .digitalCrownAccessory(.hidden)
            // The system's own Crown indicator would draw a second bar; this one is the only one.
            .scrollIndicators(.hidden)
            .onChange(of: crownLevel) { _, new in
                guard playback.isPhone, new != syncedLevel else { return }
                show()
                playback.setPhoneVolume(new / Self.range)
            }
            .onChange(of: Reading(isPhone: playback.isPhone, level: playback.volume)) { old, new in
                let switched = old.isPhone != new.isPhone
                if new.isPhone, !switched {
                    // While the Crown turns, and shortly after, the bar leads: reports from the iPhone may still
                    // carry levels from before the last step.
                    guard !isVisible, Date() >= crownQuietUntil, let level = new.level else { return }
                    let changed = (level * Self.range).rounded() != syncedLevel
                    sync()
                    guard changed else { return }
                } else if new.isPhone {
                    sync()
                }
                // A change on the device itself (the iPhone's side buttons, or the Watch's Crown) shows the bar;
                // switching device doesn't.
                guard !switched, old.level != nil, new.level != nil else { return }
                show()
            }
            .onChange(of: ownsCrown, initial: true) { _, owns in
                if owns { sync() }
                crownFocused = owns
            }
            .onDisappear { hide?.cancel() }
            .accessibilityHidden(true)
    }

    private func sync() {
        guard let volume = playback.volume else { return }
        syncedLevel = (volume * Self.range).rounded()
        crownLevel = syncedLevel
    }

    private func show() {
        withAnimation(.easeOut(duration: 0.15)) { isVisible = true }
        hide?.cancel()
        hide = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.3)) { isVisible = false }
            // The Crown has rested where the listener left it; the iPhone's next reports catch up to it.
            syncedLevel = crownLevel.rounded()
            crownQuietUntil = Date().addingTimeInterval(2)
        }
    }
}

private struct WatchCrownVolumeControl: WKInterfaceObjectRepresentable {
    let origin: WKInterfaceVolumeControl.Origin
    /// Screens pushed above the player (such as the speed picker) own the Crown instead.
    let isFocused: Bool
    @Environment(\.scenePhase) private var scenePhase

    /// Remembers what the control was last told. `focus()` and `resignFocus()` each take or release a Crown detent
    /// assertion, and SwiftUI updates this view far more often than the wanted focus changes.
    final class Coordinator {
        var isFocused = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeWKInterfaceObject(context: Context) -> WKInterfaceVolumeControl {
        WKInterfaceVolumeControl(origin: origin)
    }

    func updateWKInterfaceObject(_ control: WKInterfaceVolumeControl, context: Context) {
        let wanted = scenePhase == .active && isFocused
        guard wanted != context.coordinator.isFocused else { return }
        context.coordinator.isFocused = wanted
        if wanted { control.focus() } else { control.resignFocus() }
    }

    static func dismantleWKInterfaceObject(_ control: WKInterfaceVolumeControl, coordinator: Coordinator) {
        guard coordinator.isFocused else { return }
        coordinator.isFocused = false
        control.resignFocus()
    }
}
