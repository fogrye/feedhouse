import PodKnotCore
import SwiftUI
import UIKit
struct NowPlayingView: View {
    let player: PlayerProxy
    let presentedIdentity: PlaybackIdentity
    let onMinimize: () -> Void
    let onOpenEpisode: (EpisodeID, Bool) -> Void
    let onOpenPodcast: (FeedID) -> Void
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var presentingQueue = false
    @State private var markingPlayedFailed = false
    @State private var pendingPlayedMutations: Set<EpisodeID> = []
    @AppStorage("playback.customRate") private var customRate = 0.0
    @State private var dialRate: Double?
    @State private var dialOrigin = 1.0
    @State private var dialOffset: CGFloat = 0
    @State private var spinStage = 0
    @State private var menuOpen = false
    @State private var speedControlHidden = false
    var body: some View {
        GeometryReader { viewport in
            Group {
                if let prepared = player.prepared, prepared.identity == presentedIdentity {
                    playerView(prepared, in: viewport.size)
                } else {
                    Color.clear
                }
            }
            .frame(width: viewport.size.width, height: viewport.size.height)
        }
        .ignoresSafeArea()
        .interactiveDismissDisabled()
        .alert("Couldn’t Update Episode Status", isPresented: $markingPlayedFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
    }
}
private extension NowPlayingView {
    private func playerView(_ prepared: PreparedSnapshot, in viewport: CGSize) -> some View {
        let safeArea = PlayerMorphCoordinator.shared.fullscreenSafeAreaInsets
        let contentWidth = max(0, viewport.width - safeArea.leading - safeArea.trailing)
        return ZStack {
            Color.clear
                .frame(width: viewport.width, height: viewport.height)
                .allowsHitTesting(false)
                .accessibilityIdentifier("player.nowPlaying")
            ambient(for: prepared)
            VStack(spacing: 0) {
                if presentingQueue {
                    PlayerQueueView(
                        player: player,
                        prepared: prepared,
                        onMinimize: onMinimize,
                        onCollapseQueue: { presentingQueue = false },
                        onOpenEpisode: onOpenEpisode,
                        onOpenPodcast: onOpenPodcast
                    )
                    .frame(width: contentWidth)
                    .frame(maxHeight: .infinity)
                    playerControls(prepared, width: contentWidth)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    minimizeControl
                        .frame(height: 26)
                    playbackMode(prepared)
                        .frame(width: contentWidth)
                        .frame(maxHeight: .infinity)
                        .clipped()
                    playbackFooter(prepared, width: contentWidth)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(safeArea)
            .frame(width: viewport.width, height: viewport.height)
            .opacity(PlayerMorphCoordinator.shared.chromeVisible ? 1 : 0)
            .transaction { $0.animation = nil }
        }
        .overlay(alignment: .bottomLeading) {
            PlaybackSpeedOverlay(
                rate: $dialRate,
                origin: dialOrigin,
                offset: dialOffset,
                spinStage: $spinStage, speedControlHidden: $speedControlHidden,
                onSelect: selectDialRate
            )
        }
        .frame(width: viewport.width, height: viewport.height)
    }
    private func playbackMode(_ prepared: PreparedSnapshot) -> some View {
        ViewThatFits(in: .vertical) {
            regularPlaybackMode(prepared)
            compactPlaybackMode(prepared)
        }
    }
    private func regularPlaybackMode(_ prepared: PreparedSnapshot) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            playerArtwork(prepared)
                .frame(width: 224, height: 224)
                .layoutPriority(-1)
            Spacer(minLength: 32)
            titleBlock(prepared)
                .padding(.horizontal, 20)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .padding(.bottom, 18)
    }
    private func compactPlaybackMode(_ prepared: PreparedSnapshot) -> some View {
        HStack(spacing: 16) {
            playerArtwork(prepared)
                .frame(width: 96, height: 96)
            titleBlock(prepared)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 18)
        .frame(minWidth: 0, maxWidth: .infinity)
    }
    private func playerArtwork(_ prepared: PreparedSnapshot) -> some View {
        PreparedArtworkView(prepared: prepared, cornerRadius: 24)
            .shadow(color: .black.opacity(0.18), radius: 18, y: 10)
            .opacity(PlayerMorphCoordinator.shared.realArtworkVisible ? 1 : 0)
            .background {
                PlayerMorphEndpointProbe(endpoint: .expandedArtwork)
            }
    }
    private func titleBlock(_ prepared: PreparedSnapshot) -> some View {
        PlayerTitleBlock(
            prepared: prepared,
            onOpenEpisode: onOpenEpisode,
            onOpenPodcast: onOpenPodcast
        )
    }
    private func playbackFooter(_ prepared: PreparedSnapshot, width: CGFloat) -> some View {
        let sectionWidth = max(0, width - 32)
        return VStack(spacing: 0) {
            PlaybackProgressView(player: player, chapters: prepared.chapters)
            .frame(width: sectionWidth, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 2)
            episodeContext(prepared)
                .frame(width: sectionWidth, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 8)
            playerControls(prepared, width: width)
        }
        .frame(width: width)
    }
    private func playerControls(_ prepared: PreparedSnapshot, width: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 26) {
                speedControl
                PlaybackControls(player: player)
                sleepMenu
            }
            .frame(width: width)
            .padding(.top, 20)
            bottomDock(prepared)
                .frame(width: width)
                .padding(.top, 16)
                .padding(.bottom, 16)
                .opacity(!speedControlHidden && !menuOpen ? 1 : 0)
                .allowsHitTesting(!speedControlHidden && !menuOpen)
                .accessibilityHidden(speedControlHidden || menuOpen)
                .overlay(alignment: .bottom) { if menuOpen { PlaybackSpeedMenuHint() } }
        }
    }
    private func ambient(for prepared: PreparedSnapshot) -> some View {
        PlayerAmbient(artworkColor: prepared.palette.background)
    }
    private var minimizeControl: some View {
        Button(action: onMinimize) {
            Capsule()
                .fill(.primary.opacity(0.55))
                .frame(width: 36, height: 5)
                .frame(width: 44, height: 26)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("player.grabber")
        .accessibilityLabel("Minimize player")
        .frame(maxWidth: .infinity, alignment: .center)
        .frame(height: 26, alignment: .bottom)
        .opacity(PlayerMorphCoordinator.shared.grabberOpacity)
        .transaction { $0.animation = nil }
    }
}
private extension NowPlayingView {
    @ViewBuilder
    private func episodeContext(_ prepared: PreparedSnapshot) -> some View {
        let metadata = episodeMetadata(for: prepared)
        VStack(alignment: .leading, spacing: 4) {
            Text("ABOUT THIS EPISODE")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
            if let description = prepared.description, !description.isEmpty {
                Button {
                    onOpenEpisode(prepared.identity.episodeID, true)
                } label: {
                    EpisodeNotesText(notes: description, accessibilityIdentifier: "player.description.label")
                        .font(.subheadline)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .accessibilityIdentifier("player.description")
                .accessibilityHint("Opens the episode information with its description expanded.")
            } else {
                Text(transportLabel)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if !metadata.isEmpty {
                Text(metadata.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func bottomDock(_ prepared: PreparedSnapshot) -> some View {
        HStack(spacing: 0) {
            airPlayDockControl
            queueDockControl
            moreDockControl(for: prepared.identity.episodeID)
        }
        .frame(maxWidth: .infinity, minHeight: 56)
    }
    private var airPlayDockControl: some View {
        VStack(spacing: 4) {
            AudioRoutePicker()
                .frame(width: 44, height: 28)
            Text("AirPlay")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 56)
    }
    private var queueDockControl: some View {
        Button {
            presentingQueue.toggle()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "list.bullet")
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(height: 28)
                Text("Up Next")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 56)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("player.queue")
        .accessibilityLabel("Up Next")
    }
    private func moreDockControl(for episodeID: EpisodeID) -> some View {
        Menu {
            moreMenuActions(for: episodeID)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "ellipsis")
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(height: 28)
                Text("More")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Color(uiColor: .secondaryLabel))
            }
            .frame(maxWidth: .infinity, minHeight: 56)
        }
        .accessibilityIdentifier("player.more")
        .accessibilityLabel("More")
    }
    @ViewBuilder
    private func moreMenuActions(for episodeID: EpisodeID) -> some View {
        let isPlayed = isPlayed(episodeID)
        Button(isPlayed ? "Mark as Unplayed" : "Mark as Played",
            systemImage: isPlayed ? "arrow.counterclockwise" : "checkmark.circle") {
            setPlayed(episodeID, isPlayed: !isPlayed)
        }
        .accessibilityIdentifier(isPlayed ? "player.markUnplayed" : "player.markPlayed")
        .disabled(pendingPlayedMutations.contains(episodeID))
        Button("Episode Info", systemImage: "info.circle") {
            onOpenEpisode(episodeID, false)
        }
        .accessibilityIdentifier("player.episodeInfo")
        Button("View Podcast", systemImage: "mic") {
            onOpenPodcast(episodeID.feedID)
        }
        .accessibilityIdentifier("player.viewPodcast")
    }
    private func isPlayed(_ episodeID: EpisodeID) -> Bool {
        guard let episode = libraryStore.episode(id: episodeID) else { return false }
        return ProgressRules.isComplete(position: episode.progress, duration: episode.duration)
    }
    private func setPlayed(_ episodeID: EpisodeID, isPlayed: Bool) {
        guard pendingPlayedMutations.insert(episodeID).inserted else { return }
        Task { @MainActor in
            defer { pendingPlayedMutations.remove(episodeID) }
            do {
                try await libraryStore.setPlayed(episodeID, isPlayed: isPlayed)
            } catch {
                markingPlayedFailed = true
            }
        }
    }
    private func episodeMetadata(for prepared: PreparedSnapshot) -> [String] {
        [
            prepared.author,
            prepared.publicationDate?.formatted(date: .abbreviated, time: .omitted),
            prepared.duration.map(PlaybackProgressFormat.time)
        ].compactMap { $0 }
    }
    private var transportLabel: String {
        switch player.playback.state {
        case .idle:
            "Idle"
        case .loading:
            "Loading"
        case .playing:
            "Playing"
        case .paused:
            "Paused"
        case .buffering:
            "Buffering"
        case .failed:
            "Unable to play this episode"
        }
    }
    private var speedControl: some View {
        PlaybackSpeedButton(
            player: player,
            dialRate: $dialRate,
            dialOrigin: $dialOrigin,
            dialOffset: $dialOffset,
            spinStage: $spinStage, speedControlHidden: $speedControlHidden,
            menuOpen: $menuOpen,
            onSelect: selectDialRate
        )
    }
    private func selectDialRate(_ rate: Double) {
        guard rate != dialRate else { return }
        dialRate = rate
        customRate = rate
        player.setRate(rate)
    }
    private var sleepMenu: some View {
        Menu {
            Button("15 minutes") {
                player.setSleepDuration(15 * 60)
            }
            Button("30 minutes") {
                player.setSleepDuration(30 * 60)
            }
            Button("45 minutes") {
                player.setSleepDuration(45 * 60)
            }
            Button("End of episode") {
                player.setSleepEndOfEpisode()
            }
            if sleepIsActive {
                Divider()
                Button("Cancel sleep timer", role: .destructive) {
                    player.cancelSleepTimer()
                }
            }
        } label: {
            Image(systemName: "moon.fill").foregroundStyle(Color.primary.opacity(0.72))
                .frame(width: 44, height: 44)
        }
        .tint(Color.primary.opacity(0.72))
        .accessibilityLabel(sleepLabel)
    }
    private var sleepIsActive: Bool {
        if case .inactive = player.sleepTimer {
            return false
        }
        return true
    }
    private var sleepLabel: String {
        switch player.sleepTimer {
        case .inactive:
            "Sleep timer"
        case .duration:
            "Sleep timer active"
        case .endOfEpisode:
            "Sleep at end of episode"
        }
    }
}
