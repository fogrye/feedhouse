import SwiftUI
import WatchKit
import FeedHouseCore

/// Speed, Up Next and the current output for whichever device is playing (design 08).
struct WatchPlaybackOptionsView: View {
    let runtime: WatchRuntime
    let playback: WatchPlaybackProxy
    @Environment(WatchNavigation.self) private var navigation
    @State private var outputName: String?
    @State private var isMoving = false

    private var isPhone: Bool { playback.isPhone }
    private var rate: Double { playback.rate }
    private var upNextCount: Int { playback.upNextCount }

    var body: some View {
        WatchPage {
            NavigationLink(value: WatchRoute.speed) {
                WatchTitleRow(title: "Playback Speed", subtitle: WatchStyle.rateDescription(rate))
                    .watchPlatter()
            }
            .buttonStyle(.watchRow)
            .accessibilityIdentifier("watch.options.speed")
            NavigationLink(value: WatchRoute.upNext) {
                WatchTitleRow(title: "Up Next",
                              subtitle: upNextCount == 0 ? "Empty" : WatchStyle.count(upNextCount, "episode"))
                    .watchPlatter()
            }
            .buttonStyle(.watchRow)
            .accessibilityIdentifier("watch.options.upNext")
            WatchSectionHeader("Play On")
            // One row per device; the Watch row names its audio output and, once chosen, opens the device picker.
            if playback.showsPhoneRoute {
                Button { move(toWatch: false) } label: {
                    WatchSelectableRow(title: "iPhone", isSelected: isPhone)
                        .watchPlatter(singleLine: true)
                }
                .buttonStyle(.watchRow)
                .disabled(isMoving)
                .accessibilityIdentifier("watch.options.route.phone")
            }
            Button {
                if isPhone { move(toWatch: true) } else { chooseOutput() }
            } label: {
                WatchSelectableRow(title: "Apple Watch",
                                   subtitle: isPhone ? nil : outputName ?? "Choose Device",
                                   isSelected: !isPhone)
                    .watchPlatter(singleLine: isPhone)
            }
            .buttonStyle(.watchRow)
            .disabled(isMoving)
            .accessibilityIdentifier("watch.options.route.watch")
            if isPhone {
                Text("Plays on iPhone while it's in reach, to save Watch battery.")
                    .font(WatchFont.meta).foregroundStyle(.secondary)
                    .watchTextInset()
                    .padding(.top, 2)
            }
        }
        // The header comes from the player screen that hosts these options.
        .onAppear { outputName = runtime.player.outputName }
    }

    private func chooseOutput() {
        Task {
            await runtime.player.chooseAudioOutput()
            outputName = runtime.player.outputName
        }
    }

    /// Moves playback between the iPhone and the Watch; the selected row follows `playback.isPhone`.
    private func move(toWatch: Bool) {
        guard toWatch == isPhone, !isMoving else { return }
        isMoving = true
        Task {
            defer { isMoving = false }
            let error = if toWatch { await playback.moveToWatch() } else { await playback.moveToPhone() }
            if let error { navigation.error = error }
            outputName = runtime.player.outputName
        }
    }
}

/// Crown speed picker (design 08b, 08e): 0.1 steps from 0.5× to 3×, applied as it turns so the listener hears it,
/// with the time left at that speed under the number. A fast spin skips to the next preset (the long ticks).
/// Back closes; there is no Done.
struct WatchSpeedPickerView: View {
    let playback: WatchPlaybackProxy
    @State private var crown: Double = 5
    @State private var lastStep = Date.distantPast
    @State private var apply: Task<Void, Never>?
    @FocusState private var focused: Bool

    private let options = CompanionPlaybackRate.options
    private var index: Int { min(max(Int(crown.rounded()), 0), options.count - 1) }
    private var rate: Double { options[index] }

    var body: some View {
        ZStack(alignment: .trailing) {
            VStack(spacing: 2) {
                Text(WatchStyle.rate(rate))
                    .font(.system(size: 56, weight: .semibold, design: .default).monospacedDigit())
                    .contentTransition(.numericText())
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                WatchSpeedTimeLeft(playback: playback, rate: rate)
            }
            .frame(maxWidth: .infinity)
            WatchSpeedRuler(value: crown, count: options.count,
                            presets: Set(CompanionPlaybackRate.presets.map(CompanionPlaybackRate.nearestIndex(to:))))
                .frame(width: 26)
        }
        .padding(.horizontal, 15)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusable()
        .focused($focused)
        .digitalCrownRotation($crown, from: 0, through: Double(options.count - 1), by: 1,
                              sensitivity: .medium, isContinuous: false, isHapticFeedbackEnabled: true)
        // The system Crown indicator would sit beside the ruler; the ruler is the only position cue.
        .digitalCrownAccessory(.hidden)
        .scrollIndicators(.hidden)
        .onChange(of: index) { old, new in step(from: old, to: new) }
        .animation(.snappy, value: index)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback Speed")
        .accessibilityValue(WatchStyle.rate(rate))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: crown = Double(min(index + 1, options.count - 1))
            case .decrement: crown = Double(max(index - 1, 0))
            @unknown default: break
            }
        }
        .accessibilityIdentifier("watch.speed.picker")
        .watchHeader("Speed")
        .onAppear {
            crown = Double(CompanionPlaybackRate.nearestIndex(to: playback.rate))
            focused = true
        }
    }

    /// Steps closer than 60 ms apart are a fast spin: it lands on the next preset, with a stronger tap.
    private func step(from old: Int, to new: Int) {
        let now = Date()
        defer { lastStep = now }
        if abs(new - old) == 1, now.timeIntervalSince(lastStep) < 0.06 {
            let presets = CompanionPlaybackRate.presets.map(CompanionPlaybackRate.nearestIndex(to:))
            let target = new > old ? presets.first { $0 >= new } : presets.last { $0 <= new }
            if let target, target != new {
                crown = Double(target)
                WKInterfaceDevice.current().play(.directionUp)
                return
            }
        }
        // Applied a moment after the Crown settles, so a spin sends one speed, not every step.
        let chosen = options[new]
        apply?.cancel()
        guard abs(chosen - playback.rate) > 0.001 else { return }
        apply = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await playback.setRate(chosen)
        }
    }
}

/// The minutes left at the picked speed. A leaf, so the picker doesn't redraw with the playing position: it only
/// wakes about once a minute while audio plays.
private struct WatchSpeedTimeLeft: View {
    let playback: WatchPlaybackProxy
    let rate: Double

    var body: some View {
        TimelineView(playback.state == .playing ? WatchReadoutSchedule.everyMinute : .once) { context in
            let remaining = max(0, playback.duration - playback.position(at: max(context.date, Date()))) / rate
            Text("\(max(1, Int((remaining / 60).rounded()))) min left")
                .font(WatchFont.body)
                .foregroundStyle(.secondary)
        }
    }
}

/// The tick ruler on the speed picker's trailing edge: one tick per step, long ones at presets, the current step
/// a Petrol bar at the centre, scrolling with the Crown.
private struct WatchSpeedRuler: View {
    let value: Double
    let count: Int
    let presets: Set<Int>
    private let spacing: CGFloat = 9

    var body: some View {
        Canvas { context, size in
            let centre = size.height / 2
            for index in 0..<count {
                let y = centre + (CGFloat(index) - value) * spacing
                guard y > 2, y < size.height - 2 else { continue }
                let long = presets.contains(index)
                let width: CGFloat = long ? 22 : 10
                let rect = CGRect(x: size.width - width, y: y - 1, width: width, height: 2)
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(.white.opacity(long ? 0.55 : 0.35)))
            }
            let mark = CGRect(x: size.width - 30, y: centre - 2.5, width: 30, height: 5)
            context.fill(Path(roundedRect: mark, cornerRadius: 2.5), with: .color(WatchStyle.accent))
        }
        .accessibilityHidden(true)
    }
}

/// Up Next of the shared session, as the device that plays holds it. Tapping plays on the current route (design 08d).
struct WatchUpNextView: View {
    let playback: WatchPlaybackProxy
    @Environment(WatchNavigation.self) private var navigation

    private var isPhone: Bool { playback.isPhone }

    var body: some View {
        let queue = playback.upNext
        WatchPage {
            ForEach(queue, id: \.episodeID) { item in
                Button {
                    // A tap while a command is in flight is ignored; otherwise the player opens at once toward
                    // the iPhone and after the Watch starts the episode.
                    Task { await playback.play(item.episodeID) { returnToPlayer() } }
                } label: {
                    WatchTitleRow(title: item.title, subtitle: item.podcastTitle)
                        .watchPlatter()
                }
                .buttonStyle(.watchRow)
                .accessibilityIdentifier(isPhone ? "watch.phone.episode.\(item.episodeID.guid)"
                                                 : "watch.upNext.episode.\(item.episodeID.guid)")
            }
            if queue.isEmpty {
                WatchStateMessage(title: "Up Next is empty", message: "Add episodes to Up Next on iPhone.",
                                  symbol: "list.bullet")
            }
            if let error = playback.phoneError {
                Text(error).font(WatchFont.meta).foregroundStyle(WatchStyle.attention)
                    .watchTextInset()
            }
        }
        .watchHeader("Up Next")
    }

    private func returnToPlayer() {
        guard navigation.topRoute == .upNext else { return }
        navigation.showPlayer()
    }
}

/// Headphones required (09) and Not on this Watch (10): one explanation and one recovery action.
struct WatchPlaybackIssueView: View {
    let runtime: WatchRuntime
    @Environment(WatchNavigation.self) private var navigation
    @State private var issue: WatchPlayer.Issue?

    var body: some View {
        // State message 4pt below the bar, its action 16pt below the message (design 09 and 10).
        WatchPage(spacing: 16) {
                switch issue {
                case .needsOutput:
                    WatchStateMessage(title: "Connect headphones",
                                      message: "Pair Bluetooth headphones to play audio.", symbol: "headphones")
                    Button("Choose Device", systemImage: "airplay.audio") {
                        Task {
                            guard await runtime.player.chooseOutputAndPlay() else { return }
                            showPlayer()
                        }
                    }
                    .buttonStyle(.watchPrimary)
                    .handGestureShortcut(.primaryAction, isEnabled: navigation.topRoute == .playbackIssue)
                    .accessibilityIdentifier("watch.issue.chooseDevice")
                case .notOnWatch:
                    WatchStateMessage(title: "Not on this Watch",
                                      message: "Join Wi-Fi to stream, or play a download.",
                                      symbol: "arrow.down.circle.fill")
                    Button("Show Downloads", systemImage: "arrow.down.circle.fill") {
                        runtime.player.clearIssue()
                        showDownloads()
                    }
                    .buttonStyle(.watchPrimary)
                    .handGestureShortcut(.primaryAction, isEnabled: navigation.topRoute == .playbackIssue)
                    .accessibilityIdentifier("watch.issue.showDownloads")
                case nil:
                    EmptyView()
                }
        }
        .watchHeader()
        .accessibilityIdentifier("watch.issue")
        .onAppear { issue = runtime.player.issue }
        .onDisappear { runtime.player.clearIssue() }
    }

    /// Closes the issue, wherever it was shown, and brings back the bare player.
    private func showPlayer() {
        guard navigation.topRoute == .playbackIssue else { return }
        if navigation.isPlayerPresented {
            navigation.showPlayer()
        } else {
            navigation.path.removeLast()
            navigation.showPlayer()
        }
    }

    /// Swaps the issue for Downloads; from over the player, the player goes away so Downloads shows on Home's stack.
    private func showDownloads() {
        guard navigation.topRoute == .playbackIssue else { return }
        if navigation.isPlayerPresented {
            navigation.dismissPlayer()
        } else {
            navigation.path.removeLast()
        }
        if navigation.path.last != .downloads { navigation.path.append(.downloads) }
    }
}
