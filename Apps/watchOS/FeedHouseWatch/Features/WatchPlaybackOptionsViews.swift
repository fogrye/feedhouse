import SwiftUI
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
            if playback.isReachable {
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
        .watchHeader("Playback")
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
            if toWatch {
                guard await playback.moveToWatch() else {
                    navigation.error = playback.phoneError ?? "Couldn't move playback to the Watch."
                    return
                }
                outputName = runtime.player.outputName
            } else {
                await playback.moveToPhone()
            }
        }
    }
}

/// Digital Crown speed picker, 0.5–2× in 0.25 steps. Done applies; Back cancels (design 08b).
struct WatchSpeedPickerView: View {
    let playback: WatchPlaybackProxy
    @Environment(WatchNavigation.self) private var navigation
    @State private var crown: Double = 2
    @FocusState private var focused: Bool

    private let options = CompanionPlaybackRate.options
    private var index: Int { min(max(Int(crown.rounded()), 0), options.count - 1) }

    var body: some View {
        // Watch/Picker/Speed: 176 × 96 at 16pt margins; values on a 22/23/22pt rhythm.
        WatchPage(spacing: 0) {
            WatchSectionHeader("Playback Speed", isFirst: true)
                .padding(.bottom, 8)
            VStack(spacing: 8) {
                neighbour(index - 1)
                Text(WatchStyle.rate(options[index]))
                    .font(WatchFont.contentTitle)
                    .frame(height: 23)
                    .contentTransition(.numericText())
                neighbour(index + 1)
            }
            .frame(maxWidth: .infinity, minHeight: 96)
            .background(WatchStyle.platter, in: RoundedRectangle(cornerRadius: WatchStyle.rowRadius))
            .overlay(RoundedRectangle(cornerRadius: WatchStyle.rowRadius)
                .strokeBorder(focused ? WatchStyle.accent : WatchStyle.hairline, lineWidth: focused ? 2 : 0.5))
            .focusable()
            .focused($focused)
            .digitalCrownRotation($crown, from: 0, through: Double(options.count - 1), by: 1,
                                  sensitivity: .low, isContinuous: false, isHapticFeedbackEnabled: true)
            .animation(.snappy, value: index)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Playback Speed")
            .accessibilityValue(WatchStyle.rate(options[index]))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: crown = Double(min(index + 1, options.count - 1))
                case .decrement: crown = Double(max(index - 1, 0))
                @unknown default: break
                }
            }
            .accessibilityIdentifier("watch.speed.picker")
            .padding(.horizontal, 8)
            .padding(.bottom, 12)
            Button("Done") {
                Task {
                    await playback.setRate(options[index])
                    if navigation.path.last == .speed { navigation.path.removeLast() }
                }
            }
            .buttonStyle(.watchPrimary)
            .disabled(playback.isBusy)
            .accessibilityIdentifier("watch.speed.done")
        }
        .watchHeader()
        .onAppear {
            let current = playback.rate
            crown = Double(options.firstIndex(of: current) ?? options.firstIndex(of: 1) ?? 0)
            focused = true
        }
    }

    @ViewBuilder
    private func neighbour(_ offset: Int) -> some View {
        Text(options.indices.contains(offset) ? WatchStyle.rate(options[offset]) : " ")
            .font(WatchFont.body)
            .frame(height: 22)
            .foregroundStyle(.secondary)
            .onTapGesture { if options.indices.contains(offset) { crown = Double(offset) } }
    }
}

/// The queue of the current session on either device. Tapping plays on the current route (design 08d).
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
                WatchStateMessage(title: "Up Next is empty",
                                  message: isPhone ? "Add episodes to Up Next on iPhone." : "Nothing is queued on this Watch.",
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
        guard navigation.path.last == .upNext else { return }
        if let index = navigation.path.lastIndex(of: .player) {
            navigation.path.removeSubrange((index + 1)...)
        } else {
            navigation.path.removeLast()
            navigation.path.append(.player)
        }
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
                            replaceTop(with: .player)
                        }
                    }
                    .buttonStyle(.watchPrimary)
                    .accessibilityIdentifier("watch.issue.chooseDevice")
                case .notOnWatch:
                    WatchStateMessage(title: "Not on this Watch",
                                      message: "Join Wi-Fi to stream, or play a download.",
                                      symbol: "arrow.down.circle.fill")
                    Button("Show Downloads", systemImage: "arrow.down.circle.fill") {
                        runtime.player.clearIssue()
                        replaceTop(with: .downloads)
                    }
                    .buttonStyle(.watchPrimary)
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

    private func replaceTop(with route: WatchRoute) {
        guard navigation.path.last == .playbackIssue else { return }
        navigation.path.removeLast()
        if navigation.path.last != route { navigation.path.append(route) }
    }
}
