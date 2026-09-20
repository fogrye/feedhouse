import AVKit
import PodKnotCore
import SwiftUI
import UIKit

// swiftlint:disable:next type_body_length
struct NowPlayingView: View {
    let player: PlayerProxy
    let presentedIdentity: PlaybackIdentity
    let onMinimize: () -> Void
    let onOpenEpisode: (EpisodeID, Bool) -> Void
    let onOpenPodcast: (FeedID) -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var presentingQueue = false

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
        .sheet(isPresented: $presentingQueue) {
            NavigationStack {
                QueueView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") {
                                presentingQueue = false
                            }
                            .accessibilityIdentifier("queue.close")
                        }
                    }
            }
        }
    }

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
                minimizeControl
                    .frame(height: 26)

                playbackMode(prepared)
                    .frame(width: contentWidth)
                    .frame(maxHeight: .infinity)
                    .clipped()

                playbackFooter(prepared, width: contentWidth)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(safeArea)
            .frame(width: viewport.width, height: viewport.height)
            .opacity(PlayerMorphCoordinator.shared.chromeVisible ? 1 : 0)
            .transaction { $0.animation = nil }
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

            HStack(spacing: 26) {
                speedMenu
                PlaybackControls(player: player)
                sleepMenu
            }
            .frame(width: width)
            .padding(.top, 20)

            bottomDock
                .frame(width: width)
                .padding(.top, 16)
                .padding(.bottom, 16)
        }
        .frame(width: width)
    }

    private func ambient(for prepared: PreparedSnapshot) -> some View {
        let main = prepared.palette.background

        return LinearGradient(
            stops: [
                .init(color: tint(main, withWhite: 0.74), location: 0),
                .init(color: tint(main, withWhite: 0.97), location: 0.46),
                .init(color: tint(main, withWhite: 0.84), location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private func tint(_ color: ArtworkColor, withWhite white: Double) -> Color {
        Color(
            red: color.red * (1 - white) + white,
            green: color.green * (1 - white) + white,
            blue: color.blue * (1 - white) + white
        )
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
    private var bottomDock: some View {
        HStack(spacing: 0) {
            VStack(spacing: 4) {
                AudioRoutePicker()
                    .frame(width: 44, height: 28)
                Text("AirPlay")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 56)
            Button {
                presentingQueue = true
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "list.bullet")
                        .font(.title3)
                        .foregroundStyle(.tint)
                        .frame(height: 28)
                    Text("Queue")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 56)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.queue")
            .accessibilityLabel("Queue")
            Menu {
                Button("Clear queue", role: .destructive) {
                    player.clearQueue()
                }
                .disabled(player.queue.isEmpty)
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
        .frame(maxWidth: .infinity, minHeight: 56)
    }
    private func episodeMetadata(for prepared: PreparedSnapshot) -> [String] {
        [
            prepared.author,
            prepared.publicationDate?.formatted(date: .abbreviated, time: .omitted),
            prepared.duration.map { Duration.seconds($0).formatted(.time(pattern: .minuteSecond)) }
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

    private var speedMenu: some View {
        Menu {
            ForEach(Self.rates, id: \.self) { rate in
                Button {
                    player.setRate(rate)
                } label: {
                    if player.playback.rate == rate {
                        Label(Self.rateText(rate), systemImage: "checkmark")
                    } else {
                        Text(Self.rateText(rate))
                    }
                }
            }
        } label: {
            Text(Self.rateText(player.playback.rate)).foregroundStyle(Color.primary.opacity(0.72))
                .frame(width: 44, height: 44)
        }
        .tint(Color.primary.opacity(0.72))
        .accessibilityLabel("Playback speed").accessibilityValue(Self.rateText(player.playback.rate))
        .accessibilityHint("Choose a playback speed.")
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

    private static let rates = [0.5, 1, 1.25, 1.5, 2]

    private static func rateText(_ rate: Double) -> String {
        rate == rate.rounded() ? "\(Int(rate))×" : "\(rate)×"
    }
}
private struct AudioRoutePicker: UIViewRepresentable {
    @AppStorage(AppTheme.storageKey) private var themeRawValue = AppTheme.petrol.rawValue
    func makeUIView(context _: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.accessibilityIdentifier = "player.airplay"
        picker.accessibilityLabel = "AirPlay"
        return picker
    }
    func updateUIView(_ picker: AVRoutePickerView, context _: Context) {
        let tint = UIColor((AppTheme(rawValue: themeRawValue) ?? .petrol).primary)
        picker.tintColor = tint
        picker.activeTintColor = tint
    }
}
