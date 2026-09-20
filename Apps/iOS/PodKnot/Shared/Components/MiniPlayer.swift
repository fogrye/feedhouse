import PodKnotCore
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
    let placement: MiniPlayerChromePlacement
    let primary: Color
}

struct MiniPlayer: View {
    let player: PlayerProxy
    let primary: Color
    let placement: MiniPlayerChromePlacement
    let showsBackground: Bool
    let onOpen: (PlayerRenderSnapshot) -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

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
                marqueeActive: !PlayerMorphCoordinator.shared.miniRenderEndpointHidden,
                marqueeProgressIdentity: "\(prepared.identity.episodeID.feedID.rawValue)|"
                    + "\(prepared.identity.episodeID.guid)|"
                    + "\(prepared.identity.itemGeneration)",
                marqueeResetToken: Int(truncatingIfNeeded: prepared.revision),
                artwork: AnyView(
                    PreparedArtworkView(prepared: prepared, cornerRadius: 8)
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
                if let duration = player.playback.duration,
                   ProgressRules.canSeek(duration: duration) {
                    ProgressView(value: min(player.clock.position, duration), total: duration)
                        .scaleEffect(y: 0.5)
                        .padding(.top, placement == .inline ? 34 : 0)
                        .padding(.leading, placement == .inline ? 44 : 50)
                        .padding(.trailing, placement == .inline ? 68 : 54)
                }
            }
            // Keep the native accessory in layout while UIKit owns its frozen
            // proxy; this prevents the tab bar from relaying out mid-morph.
            .opacity(PlayerMorphCoordinator.shared.miniRenderEndpointHidden ? 0 : 1)
            .animation(nil, value: PlayerMorphCoordinator.shared.miniRenderEndpointHidden)
            .allowsHitTesting(!PlayerMorphCoordinator.shared.miniRenderEndpointHidden)
        }
    }

    private func miniChromeModel(for prepared: PreparedSnapshot) -> MiniPlayerChromeModel {
        MiniPlayerChromeModel(
            title: prepared.title,
            subtitle: prepared.podcastTitle,
            controlSymbol: miniControlIcon,
            controlLabel: miniControlLabel,
            artworkKey: prepared.artworkURL?.absoluteString
                ?? "\(prepared.identity.itemGeneration)-\(prepared.revision)",
            placement: placement,
            primary: primary
        )
    }

    private var miniControlIcon: String {
        switch player.playback.state {
        case .playing, .loading:
            "pause.fill"
        case .buffering, .idle, .paused:
            "play.fill"
        case .failed:
            "arrow.clockwise"
        }
    }

    private var miniControlLabel: String {
        switch player.playback.state {
        case .playing, .loading:
            "Pause"
        case .buffering, .idle, .paused:
            "Play"
        case .failed:
            "Retry playback"
        }
    }

    private func open(_ prepared: PreparedSnapshot, model: MiniPlayerChromeModel) {
        let snapshot = PlayerRenderSnapshot(prepared: prepared, playback: player.playback)
        PlayerMorphCoordinator.shared.activateMiniPlacement(placement)
        PlayerMorphCoordinator.shared.cacheMiniChrome(model)
        if let artwork = snapshot.artwork {
            PlayerMorphCoordinator.shared.cacheArtwork(artwork, key: model.artworkKey)
        }
        onOpen(snapshot)
    }

    private func miniControlAction() {
        switch player.playback.state {
        case .failed:
            player.retryPlayback()
        case .buffering:
            player.resumePlayback()
        default:
            player.togglePlayPause()
        }
    }
}

struct MiniPlayerChrome: View {
    let model: MiniPlayerChromeModel
    let showsArtwork: Bool
    let marqueeActive: Bool
    let marqueeProgressIdentity: String
    let marqueeResetToken: Int
    let artwork: AnyView
    let reportsMorphEndpoint: Bool
    let onOpen: () -> Void
    let onPlayPause: () -> Void

    var body: some View {
        Group {
        if model.placement == .inline {
            HStack(alignment: .top, spacing: 22) {
                Button(action: onOpen) {
                    HStack(alignment: .top, spacing: 8) {
                        artwork
                            .frame(
                                width: MiniPlayerChromeMetrics.artworkSize(for: model.placement),
                                height: MiniPlayerChromeMetrics.artworkSize(for: model.placement)
                            )
                            .opacity(showsArtwork ? 1 : 0)
                            .padding(.top, 10)

                        MarqueeText(
                            model.title,
                            uiFont: .systemFont(
                                ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize,
                                weight: .regular
                            ),
                            isActive: marqueeActive,
                            viewportStyle: .miniPlayer,
                            progressIdentity: "mini-player:\(marqueeProgressIdentity)",
                            resetToken: marqueeResetToken
                        )
                        .accessibilityHidden(true)
                        .frame(width: 182, alignment: .leading)
                        .padding(.top, 9)
                    }
                    .frame(width: 226, height: 56, alignment: .topLeading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(width: 226, height: 56, alignment: .leading)
                .accessibilityIdentifier("player.mini")
                .accessibilityLabel("\(model.title), \(model.subtitle)")
                .accessibilityHint("Opens Now Playing")

                Button(action: onPlayPause) {
                    Image(systemName: model.controlSymbol)
                        .font(.system(size: 14, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace, options: .speed(2)))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(model.primary))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.controlLabel)
                .accessibilityIdentifier("player.mini.playPause")
                .padding(.top, 10)
            }
            .frame(maxWidth: .infinity, minHeight: 56, maxHeight: 56, alignment: .topLeading)
            .padding(.trailing, 10)
        } else {
            HStack(spacing: 8) {
                Button(action: onOpen) {
                    HStack(spacing: 10) {
                        artwork
                            .frame(
                                width: MiniPlayerChromeMetrics.artworkSize,
                                height: MiniPlayerChromeMetrics.artworkSize
                            )
                            .opacity(showsArtwork ? 1 : 0)

                        VStack(alignment: .leading, spacing: 0) {
                            MarqueeText(
                                model.title,
                                uiFont: .systemFont(
                                    ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize,
                                    weight: .regular
                                ),
                                isActive: marqueeActive,
                                viewportStyle: .miniPlayer,
                                progressIdentity: "mini-player:\(marqueeProgressIdentity)",
                                resetToken: marqueeResetToken
                            )
                            .accessibilityHidden(true)
                            Text(model.subtitle)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        // The accessory owns this finite viewport. Long episode
                        // metadata must truncate here rather than resizing native
                        // tab-bar chrome.
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .layoutPriority(0)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("player.mini")
                .accessibilityLabel("\(model.title), \(model.subtitle)")
                .accessibilityHint("Opens Now Playing")

                Button(action: onPlayPause) {
                    Image(systemName: model.controlSymbol)
                        .contentTransition(.symbolEffect(.replace, options: .speed(2)))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(model.primary))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.controlLabel)
                .accessibilityIdentifier("player.mini.playPause")
            }
        }
        }
        .background {
            if reportsMorphEndpoint {
                PlayerMorphEndpointProbe(
                    endpoint: .miniChromeRow,
                    placement: model.placement
                )
            }
        }
        .frame(height: MiniPlayerChromeMetrics.height(for: model.placement))
        .padding(.horizontal, model.placement == .inline ? 0 : 2)
    }
}

struct PreparedArtworkView: View {
    let prepared: PreparedSnapshot
    let cornerRadius: CGFloat

    var body: some View {
        ZStack {
            Rectangle()
                .fill(prepared.palette.background.color)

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
