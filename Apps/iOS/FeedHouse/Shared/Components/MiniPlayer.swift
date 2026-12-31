import FeedHouseCore
import SwiftUI
import UIKit
enum MiniPlayerChromeMetrics {
    static let height: CGFloat = 58
    static let artworkSize: CGFloat = 38

    static func height(for placement: MiniPlayerChromePlacement) -> CGFloat {
        placement == .inline ? 56 : height
    }

    static func artworkSize(for placement: MiniPlayerChromePlacement) -> CGFloat {
        placement == .inline ? 36 : artworkSize
    }
}

enum MiniPlayerChromePlacement: Hashable {
    case inline
    case expanded
}

struct MiniPlayerChromeModel: Equatable {
    let title: String
    let subtitle: String
    let controlSymbol: String
    let controlLabel: String
    let artworkKey: String
    /// The title's marquee key, shared with the expanded player's title.
    let titleProgressIdentity: String
    let titleResetToken: Int
    let placement: MiniPlayerChromePlacement
    let primary: Color
}

extension PreparedSnapshot {
    /// Identifies the prepared item for marquee progress shared across views.
    var marqueeIdentity: String {
        let identity = self.identity
        return "\(identity.episodeID.feedID.rawValue)|\(identity.episodeID.guid)|\(identity.itemGeneration)"
    }
}

struct MiniPlayer: View {
    let player: PlayerProxy
    let primary: Color
    let placement: MiniPlayerChromePlacement
    let showsBackground: Bool
    let onOpen: (PlayerRenderSnapshot) -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(PlayerMorphCoordinator.self) private var morph
    /// Read in `body`: the planner caches the name, so this invalidates only when the name itself changes.
    @Environment(UpNextPlanner.self) private var planner

    init(
        player: PlayerProxy,
        primary: Color,
        placement: MiniPlayerChromePlacement = .expanded,
        showsBackground: Bool = true,
        onOpen: @escaping (PlayerRenderSnapshot) -> Void
    ) {
        self.player = player
        self.primary = primary
        self.placement = placement
        self.showsBackground = showsBackground
        self.onOpen = onOpen
    }

    var body: some View {
        if let prepared = player.prepared {
            let model = miniChromeModel(for: prepared)
            MiniPlayerChrome(
                model: model,
                showsArtwork: true,
                marqueePaused: morph.miniRenderEndpointHidden,
                artwork: AnyView(
                    PreparedArtworkView(
                        prepared: prepared,
                        cornerRadius: ArtworkView.cornerRadius(
                            for: MiniPlayerChromeMetrics.artworkSize(for: placement)
                        )
                    )
                        .frame(
                            width: MiniPlayerChromeMetrics.artworkSize(for: placement),
                            height: MiniPlayerChromeMetrics.artworkSize(for: placement)
                        )
                        .background {
                            PlayerMorphEndpointProbe(
                                endpoint: .miniArtwork,
                                placement: placement
                            )
                        }
                ),
                reportsMorphEndpoint: true,
                onOpen: { open(prepared, model: model) },
                onPlayPause: miniControlAction
            )
            .background {
                if showsBackground {
                    if reduceTransparency {
                        colorScheme == .dark ? Color.black : Color.white
                    } else {
                        Rectangle().fill(.bar)
                    }
                }
            }
            .background {
                PlayerMorphEndpointProbe(endpoint: .miniSurface, placement: placement)
            }
            .overlay(alignment: placement == .inline ? .top : .bottom) {
                MiniPlayerProgressBar(player: player, primary: primary, placement: placement)
            }
            // Keep the native accessory in layout while UIKit owns its frozen
            // proxy; this prevents the tab bar from relaying out mid-morph.
            .opacity(morph.miniRenderEndpointHidden ? 0 : 1)
            .animation(nil, value: morph.miniRenderEndpointHidden)
            .allowsHitTesting(!morph.miniRenderEndpointHidden)
        }
    }

    private func miniChromeModel(for prepared: PreparedSnapshot) -> MiniPlayerChromeModel {
        MiniPlayerChromeModel(
            title: prepared.title,
            subtitle: planner.playingFromGroupName.map { "\(prepared.podcastTitle) · from \($0)" }
                ?? prepared.podcastTitle,
            controlSymbol: miniControlIcon,
            controlLabel: miniControlLabel,
            artworkKey: prepared.artworkURL?.absoluteString
                ?? "\(prepared.identity.itemGeneration)-\(prepared.revision)",
            titleProgressIdentity: "player-title:\(prepared.marqueeIdentity)",
            titleResetToken: Int(truncatingIfNeeded: prepared.revision),
            placement: placement,
            primary: primary
        )
    }

    private var miniControlIcon: String {
        switch player.playback.state {
        case .playing, .loading, .buffering:
            "pause.fill"
        case .idle, .paused:
            "play.fill"
        case .failed:
            "arrow.clockwise"
        }
    }

    private var miniControlLabel: String {
        switch player.playback.state {
        case .playing, .loading, .buffering:
            "Pause"
        case .idle, .paused:
            "Play"
        case .failed:
            "Retry playback"
        }
    }

    private func open(_ prepared: PreparedSnapshot, model: MiniPlayerChromeModel) {
        let snapshot = PlayerRenderSnapshot(prepared: prepared, playback: player.playback)
        morph.activateMiniPlacement(placement)
        // The model's subtitle already carries "from <Group>", so the morph freezes it as the listener sees it.
        morph.cacheMiniChrome(model)
        if let artwork = snapshot.artwork {
            morph.cacheArtwork(artwork, key: model.artworkKey)
        }
        onOpen(snapshot)
    }

    private func miniControlAction() {
        switch player.playback.state {
        case .failed:
            player.retryPlayback()
        default:
            player.togglePlayPause()
        }
    }
}


/// Reads the playback clock on its own so each tick redraws only the bar, not the mini player chrome.
private struct MiniPlayerProgressBar: View {
    let player: PlayerProxy
    let primary: Color
    let placement: MiniPlayerChromePlacement

    var body: some View {
        if let duration = player.playback.duration,
           ProgressRules.canSeek(duration: duration) {
            let fraction = CGFloat(min(1, max(0, player.clock.position / duration)))
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(uiColor: .systemGray4))
                    Capsule().fill(primary)
                        .frame(width: geometry.size.width * fraction)
                    if player.playback.isWaiting {
                        WaitingProgressShimmer(fraction: fraction, color: primary)
                    }
                }
            }
            .frame(height: 3)
            .padding(.top, placement == .inline ? 34 : 0)
            .padding(.leading, placement == .inline ? 44 : 50)
            .padding(.trailing, placement == .inline ? 68 : 54)
        }
    }
}

struct MiniPlayerChrome: View {
    let model: MiniPlayerChromeModel
    let showsArtwork: Bool
    /// Holds the title's scroll position while the player morphs.
    let marqueePaused: Bool
    let artwork: AnyView
    let reportsMorphEndpoint: Bool
    let onOpen: () -> Void
    let onPlayPause: () -> Void

    var body: some View {
        let inline = model.placement == .inline
        HStack(alignment: .center, spacing: inline ? 22 : 8) {
            Button(action: onOpen) {
                HStack(alignment: .center, spacing: inline ? 8 : 10) {
                    artwork
                        .accessibilityHidden(true)
                        .frame(
                            width: MiniPlayerChromeMetrics.artworkSize(for: model.placement),
                            height: MiniPlayerChromeMetrics.artworkSize(for: model.placement)
                        )
                        .opacity(showsArtwork ? 1 : 0)

                    VStack(alignment: .leading, spacing: 0) {
                        MarqueeText(
                            model.title,
                            uiFont: .systemFont(
                                ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize,
                                weight: .regular
                            ),
                            isPaused: marqueePaused,
                            viewportStyle: .miniPlayer,
                            progressIdentity: model.titleProgressIdentity,
                            resetToken: model.titleResetToken
                        )
                        .accessibilityHidden(true)
                        .frame(width: inline ? 182 : nil, alignment: .leading)

                        Text(model.subtitle)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .opacity(inline ? 0 : 1)
                            .frame(height: inline ? 0 : nil)
                            .clipped()
                    }
                    // The accessory owns this finite viewport. Long episode
                    // metadata must truncate here rather than resizing native
                    // tab-bar chrome.
                    .frame(minWidth: 0, maxWidth: inline ? 182 : .infinity, alignment: .leading)
                    .layoutPriority(0)
                    .offset(y: inline ? -9 : 0)
                }
                .frame(minWidth: 0, maxWidth: inline ? nil : .infinity, alignment: .leading)
                .frame(width: inline ? 226 : nil, height: inline ? 56 : nil, alignment: .center)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(minWidth: 0, maxWidth: inline ? nil : .infinity, alignment: .leading)
            .frame(width: inline ? 226 : nil, height: inline ? 56 : nil, alignment: .leading)
            .accessibilityLabel("\(model.title), \(model.subtitle)")
            .accessibilityIdentifier("player.mini")
            .accessibilityHint("Opens Now Playing")

            Button(action: onPlayPause) {
                PlaybackControlSymbol(systemName: model.controlSymbol)
                    .font(.system(size: 14, weight: .semibold))
                    .scaleEffect(inline ? 1 : 1.15)
                    .foregroundStyle(.white)
                    .frame(width: inline ? 36 : 44, height: inline ? 36 : 44)
                    .background(Circle().fill(model.primary))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.controlLabel)
            .accessibilityIdentifier("player.mini.playPause")
        }
        .frame(
            maxWidth: .infinity,
            minHeight: MiniPlayerChromeMetrics.height(for: model.placement),
            maxHeight: MiniPlayerChromeMetrics.height(for: model.placement),
            alignment: .center
        )
        .padding(.trailing, inline ? 10 : 0)
        .background {
            if reportsMorphEndpoint {
                PlayerMorphEndpointProbe(
                    endpoint: .miniChromeRow,
                    placement: model.placement
                )
            }
        }
        .frame(height: MiniPlayerChromeMetrics.height(for: model.placement))
        .padding(.horizontal, inline ? 0 : 2)
    }
}

struct PreparedArtworkView: View {
    let prepared: PreparedSnapshot
    let cornerRadius: CGFloat

    var body: some View {
        // The image is an overlay so it can't size the view: a filled wide cover would otherwise
        // spill out of its frame and jump to the morph's square proxy.
        Rectangle()
            .fill(prepared.palette.background.color)
            .overlay {
                if let artwork = prepared.artwork {
                    Image(uiImage: artwork)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "photo")
                        .font(.title2)
                        .foregroundStyle(prepared.palette.foreground.color)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(prepared.artwork == nil ? "Artwork unavailable" : "\(prepared.title) artwork")
            .accessibilityValue(prepared.artwork == nil ? "Unavailable" : "Available")
            .accessibilityIdentifier(prepared.artwork == nil ? "artwork.placeholder" : "artwork.cover")
    }
}

#if DEBUG
#Preview("Mini player · paused") {
    @Previewable @State var opened = false
    PreviewHost(.paused) { context in
        MiniPlayer(player: context.player, primary: AppTheme.primary) { _ in
            opened = true
        }
        .padding()
        .alert("Now Playing", isPresented: $opened) {
            Button("Close", role: .cancel) {}
        }
    }
}

#Preview("Mini chrome · inline and expanded") {
    @Previewable @State var playing = false
    @Previewable @State var opened = false
    PreviewHost { context in
        VStack(spacing: 28) {
            ForEach([MiniPlayerChromePlacement.inline, .expanded], id: \.self) { placement in
                MiniPlayerChrome(
                    model: MiniPlayerChromeModel(
                        title: "A long episode title that scrolls across the player",
                        subtitle: context.podcast.title,
                        controlSymbol: playing ? "pause.fill" : "play.fill",
                        controlLabel: playing ? "Pause" : "Play",
                        artworkKey: "preview-artwork",
                        titleProgressIdentity: "mini-chrome-preview",
                        titleResetToken: 0,
                        placement: placement,
                        primary: AppTheme.primary
                    ),
                    showsArtwork: true,
                    marqueePaused: false,
                    artwork: AnyView(
                        PreparedArtworkView(prepared: context.prepared, cornerRadius: ArtworkView.cornerRadius(for: 38))
                    ),
                    reportsMorphEndpoint: false,
                    onOpen: { opened = true },
                    onPlayPause: { playing.toggle() }
                )
            }
        }
        .padding()
        .alert("Now Playing", isPresented: $opened) {
            Button("Close", role: .cancel) {}
        }
    }
}

#Preview("Prepared artwork") {
    PreviewHost { context in
        PreparedArtworkView(prepared: context.prepared, cornerRadius: 18)
            .frame(width: 180, height: 180)
            .padding()
    }
}
#endif
