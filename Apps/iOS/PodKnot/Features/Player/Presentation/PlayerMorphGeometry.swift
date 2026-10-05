import Observation
import SwiftUI
import UIKit

/// Coordinates the two real player endpoints, which are rendered by separate
/// SwiftUI hosting trees: the native tab accessory and the presented player.
/// The transition controller owns temporary UIKit proxies between these frames.
struct MiniEndpointGeometry: Equatable {
    var surfaceFrame: CGRect = .zero
    var artworkFrame: CGRect = .zero
    /// The live layout frame for the complete mini chrome row. This captures
    /// native accessory padding/height rather than deriving it from artwork.
    var chromeRowFrame: CGRect = .zero
    /// The whole playback dock around the mini row. The morph card starts and
    /// ends on this rect so its first and last frames match the dock exactly.
    var dockFrame: CGRect = .zero

    var isComplete: Bool {
        !surfaceFrame.isEmpty && !artworkFrame.isEmpty && !chromeRowFrame.isEmpty
    }
}

private final class MiniEndpointViews {
    weak var surfaceProbe: UIView?
    weak var artworkProbe: UIView?
    weak var chromeRowProbe: UIView?
    weak var surfaceRenderView: UIView?
}

@MainActor
@Observable
final class PlayerMorphCoordinator {
    var miniSurfaceFrame: CGRect = .zero
    var miniArtworkFrame: CGRect = .zero
    @ObservationIgnored private var miniEndpoints: [MiniPlayerChromePlacement: MiniEndpointGeometry] = [:]
    @ObservationIgnored private var miniEndpointViews: [MiniPlayerChromePlacement: MiniEndpointViews] = [:]
    @ObservationIgnored private(set) var activeMiniPlacement: MiniPlayerChromePlacement = .expanded
    @ObservationIgnored private var dockFrame: CGRect = .zero
    @ObservationIgnored private weak var dockProbe: UIView?
    var expandedArtworkFrame: CGRect = .zero
    var expandedArtworkRestingFrame: CGRect = .zero
    /// The expanded artwork's corner radius, smaller while a list panel shows it in the header.
    @ObservationIgnored var expandedArtworkCornerRadius: CGFloat = NowPlayingView.artworkCornerRadius(expanded: false)
    var isArtworkDragActive = false
    var isMorphing = false
    var miniRenderEndpointHidden = false
    var fullscreenSafeAreaInsets: EdgeInsets = .init()
    var chromeVisible = true
    var grabberOpacity: CGFloat = 1
    var realArtworkVisible = true
    private var miniChromeModel: MiniPlayerChromeModel?
    private var dockSelection: PlaybackDockTab?
    private var artworkKey: String?
    private var artworkImage: UIImage?

    private weak var miniRenderView: UIView?
    private weak var expandedArtworkRenderView: UIView?
    private weak var expandedArtworkProbe: UIView?

    init() {}

    func beginArtworkDrag() {
        isArtworkDragActive = true
    }

    func endArtworkDrag() {
        isArtworkDragActive = false
    }

    func prepareForPresentation() {
        isMorphing = true
        chromeVisible = false
        grabberOpacity = 0
        realArtworkVisible = false
    }

    func prepareForDismissal() {
        isMorphing = true
        chromeVisible = false
        realArtworkVisible = false
    }

    func freezeFullscreenSafeAreaInsets(from view: UIView) {
        let insets = view.window?.safeAreaInsets ?? view.safeAreaInsets
        fullscreenSafeAreaInsets = EdgeInsets(
            top: insets.top,
            leading: insets.left,
            bottom: insets.bottom,
            trailing: insets.right
        )
    }

    func activateMiniPlacement(_ placement: MiniPlayerChromePlacement) {
        activeMiniPlacement = placement
        guard let endpoint = miniEndpoints[placement] else { return }
        miniSurfaceFrame = endpoint.surfaceFrame
        miniArtworkFrame = endpoint.artworkFrame
    }

    func activateVisibleMiniPlacement(_ placement: MiniPlayerChromePlacement) {
        guard !isMorphing else { return }
        activateMiniPlacement(placement)
    }

    func activeMiniEndpoint() -> MiniEndpointGeometry? {
        guard var endpoint = miniEndpoints[activeMiniPlacement], endpoint.isComplete else { return nil }
        endpoint.dockFrame = dockFrame
        return endpoint
    }

    func activeMiniEndpoint(in container: UIView) -> MiniEndpointGeometry? {
        guard let views = miniEndpointViews[activeMiniPlacement],
              let surfaceProbe = views.surfaceProbe,
              let artworkProbe = views.artworkProbe,
              let surfaceFrame = frame(of: surfaceProbe, in: container),
              let artworkFrame = frame(of: artworkProbe, in: container)
        else {
            return nil
        }
        // The full native row is separately measured so the transition proxy
        // follows future padding, height, and text-layout changes exactly.
        guard let chromeRowFrame = views.chromeRowProbe.flatMap({ frame(of: $0, in: container) })
            ?? miniEndpoints[activeMiniPlacement]?.chromeRowFrame,
              !chromeRowFrame.isEmpty
        else {
            return nil
        }
        // The dock is one view whose placement flips in place, so its live
        // frame always belongs to the active placement.
        let dockFrame = dockProbe.flatMap { frame(of: $0, in: container) }
            ?? container.convert(self.dockFrame, from: nil)
        return MiniEndpointGeometry(
            surfaceFrame: surfaceFrame,
            artworkFrame: artworkFrame,
            chromeRowFrame: chromeRowFrame,
            dockFrame: dockFrame
        )
    }

    func register(
        _ endpoint: PlayerMorphEndpoint,
        frame: CGRect,
        renderView: UIView?,
        placement: MiniPlayerChromePlacement? = nil,
        probe: UIView? = nil
    ) {
        guard !frame.isEmpty else { return }
        switch endpoint {
        case .dockSurface:
            dockFrame = frame
            dockProbe = probe
        case .miniSurface, .miniArtwork, .miniChromeRow:
            guard let placement else { return }
            var geometry = miniEndpoints[placement] ?? MiniEndpointGeometry()
            switch endpoint {
            case .miniSurface:
                geometry.surfaceFrame = frame
            case .miniArtwork:
                geometry.artworkFrame = frame
            case .miniChromeRow:
                geometry.chromeRowFrame = frame
            case .dockSurface, .expandedArtwork:
                break
            }
            miniEndpoints[placement] = geometry
            let views = miniEndpointViews[placement] ?? MiniEndpointViews()
            switch endpoint {
            case .miniSurface:
                views.surfaceProbe = probe
                views.surfaceRenderView = renderView
            case .miniArtwork, .miniChromeRow, .dockSurface, .expandedArtwork:
                break
            }
            if endpoint == .miniArtwork {
                views.artworkProbe = probe
            } else if endpoint == .miniChromeRow {
                views.chromeRowProbe = probe
            }
            miniEndpointViews[placement] = views
            guard placement == activeMiniPlacement else { return }
            miniSurfaceFrame = geometry.surfaceFrame
            miniArtworkFrame = geometry.artworkFrame
            if endpoint == .miniSurface, let renderView {
                miniRenderView = renderView
            }
        case .expandedArtwork:
            expandedArtworkFrame = frame
            if !isArtworkDragActive && !isMorphing {
                expandedArtworkRestingFrame = frame
            }
            if let renderView { expandedArtworkRenderView = renderView }
            if let probe { expandedArtworkProbe = probe }
        }
    }

    private func frame(of probe: UIView, in container: UIView) -> CGRect? {
        guard let superview = probe.superview else { return nil }
        let frame = probe.layer.presentation()?.frame ?? probe.frame
        let converted = container.convert(frame, from: superview)
        return converted.isEmpty ? nil : converted
    }

    @discardableResult
    func refreshExpandedArtworkRestingFrame() -> CGRect? {
        guard let expandedArtworkRenderView, expandedArtworkRenderView.window != nil else { return nil }
        let frame = expandedArtworkRenderView.convert(expandedArtworkRenderView.bounds, to: nil)
        guard !frame.isEmpty else { return nil }
        expandedArtworkFrame = frame
        expandedArtworkRestingFrame = frame
        return frame
    }

    /// The expanded artwork slot in `view`'s coordinates, from model-layer
    /// frames, so it reads the settled layout even while a morph moves `view`.
    func expandedArtworkFrame(in view: UIView) -> CGRect? {
        guard let expandedArtworkProbe, expandedArtworkProbe.window != nil else { return nil }
        let frame = expandedArtworkProbe.convert(expandedArtworkProbe.bounds, to: view)
        return frame.isEmpty ? nil : frame
    }

    static func grabberOpacity(for fraction: CGFloat) -> CGFloat {
        min(max((fraction - 0.60) / 0.20, 0), 1)
    }

    static func miniChromeOpacity(for collapseProgress: CGFloat) -> CGFloat {
        let linearProgress = min(max((collapseProgress - 0.60) / 0.30, 0), 1)
        return linearProgress * linearProgress
    }

    func cacheMiniChrome(_ model: MiniPlayerChromeModel) {
        miniChromeModel = model
    }

    func cachedMiniChrome() -> MiniPlayerChromeModel? { miniChromeModel }

    func cacheDockSelection(_ tab: PlaybackDockTab) {
        dockSelection = tab
    }

    func cachedDockSelection() -> PlaybackDockTab? { dockSelection }

    func cacheArtwork(_ image: UIImage, key: String) {
        artworkKey = key
        artworkImage = image
    }

    func artwork(for key: String) -> UIImage? {
        key == artworkKey ? artworkImage : nil
    }

    /// Keeps the native accessory in the layout tree while suppressing only its
    /// rendered content, avoiding a tab-bar/glass relayout during the morph.
    func hideMiniRenderEndpoint() {
        miniRenderEndpointHidden = true
        guard let miniRenderView else { return }
        miniRenderView.isUserInteractionEnabled = false
        let pin = CABasicAnimation(keyPath: "opacity")
        pin.fromValue = 0
        pin.toValue = 0
        pin.duration = 3_600
        pin.fillMode = .forwards
        pin.isRemovedOnCompletion = false
        miniRenderView.layer.add(pin, forKey: "player-morph-hide")
    }

    func revealMiniRenderEndpoint() {
        miniRenderEndpointHidden = false
        miniRenderView?.layer.removeAnimation(forKey: "player-morph-hide")
        miniRenderView?.isUserInteractionEnabled = true
    }
}

enum PlayerMorphEndpoint: Equatable {
    case dockSurface
    case miniSurface
    case miniArtwork
    case miniChromeRow
    case expandedArtwork
}

/// A layout-only probe. It reports in the window's global coordinate system and
/// captures the smallest UIKit ancestor representing the compact endpoint.
struct PlayerMorphEndpointProbe: UIViewRepresentable {
    @Environment(PlayerMorphCoordinator.self) private var morph
    let endpoint: PlayerMorphEndpoint
    let placement: MiniPlayerChromePlacement?

    init(endpoint: PlayerMorphEndpoint, placement: MiniPlayerChromePlacement? = nil) {
        self.endpoint = endpoint
        self.placement = placement
    }

    func makeUIView(context _: Context) -> PlayerMorphProbeView {
        PlayerMorphProbeView(endpoint: endpoint, placement: placement, morph: morph)
    }

    func updateUIView(_ uiView: PlayerMorphProbeView, context _: Context) {
        uiView.endpoint = endpoint
        uiView.placement = placement
        uiView.morph = morph
        uiView.report()
    }
}

final class PlayerMorphProbeView: UIView {
    var endpoint: PlayerMorphEndpoint
    var placement: MiniPlayerChromePlacement?
    var morph: PlayerMorphCoordinator

    init(endpoint: PlayerMorphEndpoint, placement: MiniPlayerChromePlacement?, morph: PlayerMorphCoordinator) {
        self.endpoint = endpoint
        self.placement = placement
        self.morph = morph
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        report()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        report()
    }

    func report() {
        guard let window else { return }
        let frame = convert(bounds, to: nil)
        let renderView = renderView(in: window, matching: frame)
        morph.register(
            endpoint,
            frame: frame,
            renderView: renderView,
            placement: placement,
            probe: self
        )
        guard endpoint == .miniSurface,
              let placement,
              !isHidden,
              alpha > 0
        else {
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.window != nil,
                  self.endpoint == .miniSurface,
                  self.placement == placement,
                  !self.isHidden,
                  self.alpha > 0
            else {
                return
            }
            self.morph.activateVisibleMiniPlacement(placement)
        }
    }

    private func renderView(in window: UIWindow, matching frame: CGRect) -> UIView? {
        var candidate = superview
        var bestMatch: UIView?
        while let view = candidate, view !== window {
            let candidateFrame = view.convert(view.bounds, to: nil)
            let sizeMatches = abs(candidateFrame.width - frame.width) < 2
                && abs(candidateFrame.height - frame.height) < 2
            if sizeMatches {
                // The upper matching view suppresses the full native endpoint.
                bestMatch = view
            } else if candidateFrame.height > frame.height + 24 {
                break
            }
            candidate = view.superview
        }
        return bestMatch
    }
}
