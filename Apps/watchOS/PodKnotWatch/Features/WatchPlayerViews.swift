import SwiftUI
import WatchKit
import PodKnotCore

struct WatchPlayerView: View {
    let runtime: WatchRuntime
    let companion: WatchCompanion
    @Environment(WatchNavigation.self) private var navigation
    @Environment(\.dismiss) private var dismiss

    private var compact: Bool { WKInterfaceDevice.current().screenBounds.width < 180 }
    private var primarySize: CGFloat { compact ? 52 : 64 }
    private var skipSize: CGFloat { compact ? 44 : 52 }
    private var artworkURL: URL? {
        if isPhone { return companion.session.remote?.artworkURL }
        guard let id = episodeID else { return nil }
        return runtime.library.episode(id: id)?.artworkURL
            ?? runtime.library.podcast(feedID: id.feedID)?.artworkURL
    }
    private var progress: Double { min(max(position / max(duration, 1), 0), 1) }

    private var isPhone: Bool { companion.session.isReachable }
    private var episodeID: EpisodeID? { isPhone ? companion.session.remote?.episodeID : runtime.player.episodeID }
    private var isPlaying: Bool { isPhone ? companion.session.remote?.isPlaying == true : runtime.player.isPlaying }
    private var position: TimeInterval { isPhone ? companion.session.remote?.position ?? 0 : runtime.player.position }
    private var duration: TimeInterval { isPhone ? companion.session.remote?.duration ?? 0 : runtime.player.duration }
    private var title: String {
        isPhone ? companion.session.remote?.title ?? "Nothing playing" :
            runtime.player.episodeID.flatMap { runtime.library.episode(id: $0)?.title } ?? "Nothing playing"
    }
    private var disabled: Bool {
        isPhone ? companion.session.isCommandPending : runtime.player.isLoading
    }
    private var showsEpisode: Bool { episodeID != nil && (!isPhone || companion.session.commandError == nil) }

    var body: some View {
        VStack(spacing: 0) {
            compactHeader
                .frame(height: compact ? 50 : 58)
            if showsEpisode {
                artwork
                    .frame(width: compact ? 50 : 70, height: compact ? 50 : 70)
                    .clipShape(RoundedRectangle(cornerRadius: compact ? 10 : 12))
                    .allowsHitTesting(false)
                    .accessibilityLabel("Podcast artwork")
                    .accessibilityIdentifier("watch.player.artwork")
            } else {
                Spacer(minLength: 0)
            }
            titleArea
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: showsEpisode ? (compact ? 20 : 24) : 80)
                .padding(.horizontal, 15)
                .padding(.top, compact ? 6 : 8)
            Spacer(minLength: 0)
            if episodeID != nil {
                playbackControls
                    .padding(.horizontal, compact ? 3 : 10)
                    .padding(.bottom, compact ? 7 : 8)
            }
        }
        .frame(width: WKInterfaceDevice.current().screenBounds.width,
               height: WKInterfaceDevice.current().screenBounds.height)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            // Keep the native Crown volume responder without its large circular visual.
            WatchCrownVolumeControl(origin: isPhone ? .companion : .local)
                .id(isPhone)
                .frame(width: 1, height: 1)
                .clipped()
                .opacity(0.01)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .ignoresSafeArea()
        .toolbar(.hidden, for: .navigationBar)
        .task { companion.activate() }
    }

    private var compactHeader: some View {
        HStack(spacing: 0) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 35, height: 35)
                    .background(WatchStyle.card, in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .offset(y: compact ? 10 : 6)
            }
            .accessibilityLabel("Back")
            Spacer(minLength: 0)
            if isPhone {
                NavigationLink(value: WatchRoute.phoneQueue) {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 22))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .offset(y: compact ? 10 : 6)
                }
                .accessibilityLabel("iPhone Up Next")
                .accessibilityIdentifier("watch.phone.queue")
            } else {
                Button {
                    Task { await runtime.player.chooseAudioOutput() }
                } label: {
                    Image(systemName: "airplay.audio")
                        .font(.system(size: 22))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .offset(y: compact ? 10 : 6)
                }
                .accessibilityLabel("Audio Output")
                .accessibilityIdentifier("watch.player.output")
            }
            Color.clear.frame(width: compact ? 55 : 44)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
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
        AsyncImage(url: artworkURL) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            ZStack {
                WatchStyle.card
                Image(systemName: "waveform")
                    .font(.title2).foregroundStyle(.secondary)
            }
        }
    }

    private var progressRing: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.22), lineWidth: 4)
            Circle().trim(from: 0, to: progress)
                .stroke(Color(red: 0.44, green: 0.83, blue: 0.78),
                        style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback progress")
        .accessibilityValue(String(Int(position)))
        .accessibilityIdentifier("watch.player.progress")
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var titleArea: some View {
        if isPhone, let error = companion.session.commandError {
            Text(error).font(.caption2).foregroundStyle(.orange)
                .accessibilityIdentifier("watch.phone.error")
        } else if let id = episodeID {
            Button {
                navigation.path.append(isPhone ? .phoneQueue : .episode(id))
            } label: {
                WatchMarqueeText(text: title, font: .system(size: compact ? 15 : 17))
                    .id(id)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityRepresentation {
                Button(title) {
                    navigation.path.append(isPhone ? .phoneQueue : .episode(id))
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
            .background(WatchStyle.card, in: Circle())
            .accessibilityLabel("Skip back 15 seconds")
            .accessibilityIdentifier("watch.player.backward")
            Spacer(minLength: 4)
            ZStack {
                progressRing
                Button {
                    Task {
                        if isPhone {
                            if isPlaying { await companion.session.pause() }
                            else { await companion.session.play() }
                        } else {
                            await runtime.player.toggle()
                        }
                    }
                } label: {
                    Group {
                        if runtime.player.isLoading && !isPhone {
                            ProgressView()
                        } else {
                            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: compact ? 24 : 28))
                        }
                    }
                    .frame(width: primarySize, height: primarySize)
                }
                .background(Color(red: 0.18, green: 0.46, blue: 0.45), in: Circle())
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
            .background(WatchStyle.card, in: Circle())
            .accessibilityLabel("Skip forward 30 seconds")
            .accessibilityIdentifier("watch.player.forward")
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func skip(_ seconds: TimeInterval) async {
        if isPhone { await companion.session.skip(seconds) }
        else { await runtime.player.skip(seconds) }
    }
}

private struct WatchCrownVolumeControl: WKInterfaceObjectRepresentable {
    let origin: WKInterfaceVolumeControl.Origin
    @Environment(\.scenePhase) private var scenePhase

    func makeWKInterfaceObject(context: Context) -> WKInterfaceVolumeControl {
        WKInterfaceVolumeControl(origin: origin)
    }

    func updateWKInterfaceObject(_ control: WKInterfaceVolumeControl, context: Context) {
        if scenePhase == .active { control.focus() }
        else { control.resignFocus() }
    }

    static func dismantleWKInterfaceObject(_ control: WKInterfaceVolumeControl, coordinator: ()) {
        control.resignFocus()
    }
}


struct WatchPhoneQueueView: View {
    let runtime: WatchRuntime
    let companion: WatchCompanion
    @Environment(WatchNavigation.self) private var navigation

    var body: some View {
        List {
            if !companion.session.isReachable {
                Text("iPhone unavailable. Play a downloaded episode on your Watch.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(companion.session.isReachable ? companion.session.remote?.queue ?? [] : [], id: \.episodeID) { item in
                Button {
                    Task {
                        await runtime.player.pause()
                        await companion.session.select(item.episodeID)
                        guard companion.session.commandError == nil, navigation.path.last == .phoneQueue else { return }
                        navigation.path.removeLast()
                        if navigation.path.last != .player { navigation.path.append(.player) }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).lineLimit(3)
                        Text(item.podcastTitle).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .disabled(!companion.session.isReachable || companion.session.isCommandPending)
                .accessibilityIdentifier("watch.phone.episode.\(item.episodeID.guid)")
            }
            if companion.session.isReachable && companion.session.remote?.queue.isEmpty != false {
                Text("Up Next is empty on iPhone.").foregroundStyle(.secondary)
            }
            if let error = companion.session.commandError {
                Text(error).font(.footnote).foregroundStyle(.orange)
            }
        }
        .navigationTitle("iPhone Up Next")
        .navigationBarTitleDisplayMode(.inline)
    }
}
