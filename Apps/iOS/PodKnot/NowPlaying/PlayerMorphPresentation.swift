import Observation
import SwiftUI
import UIKit

/// Immutable values used by UIKit's temporary transition views. It deliberately
/// contains no `PlayerProxy`, controller, task, or mutable playback state.
struct PlayerRenderSnapshot {
    let identity: PlaybackIdentity
    let title: String
    let podcastTitle: String
    let artwork: UIImage?
    let palette: ArtworkPalette
    let controlSymbol: String

    init(prepared: PreparedSnapshot, playback: PlaybackProjection) {
        identity = prepared.identity
        title = prepared.title
        podcastTitle = prepared.podcastTitle
        artwork = prepared.artwork?.copy() as? UIImage ?? prepared.artwork
        palette = prepared.palette
        switch playback.state {
        case .playing, .loading:
            controlSymbol = "pause.fill"
        case .buffering, .idle, .paused:
            controlSymbol = "play.fill"
        case .failed:
            controlSymbol = "arrow.clockwise"
        }
    }
}

@MainActor
@Observable
final class PlayerMorphPresentationState {
    private(set) var isPresented = false
    private(set) var renderSnapshot: PlayerRenderSnapshot?

    func present(_ snapshot: PlayerRenderSnapshot) {
        renderSnapshot = snapshot
        isPresented = true
    }

    func dismiss() {
        guard isPresented else { return }
        isPresented = false
    }

    func invalidate(for identity: PlaybackIdentity?) {
        guard let snapshot = renderSnapshot, snapshot.identity != identity else { return }
        dismiss()
    }

    func cancelPresentation() {
        isPresented = false
        renderSnapshot = nil
    }

    func finishDismissal() {
        isPresented = false
        renderSnapshot = nil
    }
}

/// Coordinates the two real player endpoints, which are rendered by separate
/// SwiftUI hosting trees: the native tab accessory and the presented player.
/// The transition controller owns temporary UIKit proxies between these frames.
struct MiniEndpointGeometry: Equatable {
    var surfaceFrame: CGRect = .zero
    var artworkFrame: CGRect = .zero
    /// The live layout frame for the complete mini chrome row. This captures
    /// native accessory padding/height rather than deriving it from artwork.
    var chromeRowFrame: CGRect = .zero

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
    static let shared = PlayerMorphCoordinator()

    var miniSurfaceFrame: CGRect = .zero
    var miniArtworkFrame: CGRect = .zero
    @ObservationIgnored private var miniEndpoints: [MiniPlayerChromePlacement: MiniEndpointGeometry] = [:]
    @ObservationIgnored private var miniEndpointViews: [MiniPlayerChromePlacement: MiniEndpointViews] = [:]
    @ObservationIgnored private(set) var activeMiniPlacement: MiniPlayerChromePlacement = .expanded
    var expandedArtworkFrame: CGRect = .zero
    var expandedArtworkRestingFrame: CGRect = .zero
    var isArtworkDragActive = false
    var isMorphing = false
    var miniRenderEndpointHidden = false
    var fullscreenSafeAreaInsets: EdgeInsets = .init()
    var chromeVisible = true
    var grabberOpacity: CGFloat = 1
    var realArtworkVisible = true
    private var miniChromeModel: MiniPlayerChromeModel?
    private var artworkKey: String?
    private var artworkImage: UIImage?

    private weak var miniRenderView: UIView?
    private weak var expandedArtworkRenderView: UIView?

    private init() {}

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
        guard let endpoint = miniEndpoints[activeMiniPlacement], endpoint.isComplete else { return nil }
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
        return MiniEndpointGeometry(
            surfaceFrame: surfaceFrame,
            artworkFrame: artworkFrame,
            chromeRowFrame: chromeRowFrame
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
            case .expandedArtwork:
                break
            }
            miniEndpoints[placement] = geometry
            let views = miniEndpointViews[placement] ?? MiniEndpointViews()
            switch endpoint {
            case .miniSurface:
                views.surfaceProbe = probe
                views.surfaceRenderView = renderView
            case .miniArtwork, .miniChromeRow:
                break
            case .expandedArtwork:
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
    case miniSurface
    case miniArtwork
    case miniChromeRow
    case expandedArtwork
}

/// A layout-only probe. It reports in the window's global coordinate system and
/// captures the smallest UIKit ancestor representing the compact endpoint.
struct PlayerMorphEndpointProbe: UIViewRepresentable {
    let endpoint: PlayerMorphEndpoint
    let placement: MiniPlayerChromePlacement?

    init(endpoint: PlayerMorphEndpoint, placement: MiniPlayerChromePlacement? = nil) {
        self.endpoint = endpoint
        self.placement = placement
    }

    func makeUIView(context _: Context) -> PlayerMorphProbeView {
        PlayerMorphProbeView(endpoint: endpoint, placement: placement)
    }

    func updateUIView(_ uiView: PlayerMorphProbeView, context _: Context) {
        uiView.endpoint = endpoint
        uiView.placement = placement
        uiView.report()
    }
}

final class PlayerMorphProbeView: UIView {
    var endpoint: PlayerMorphEndpoint
    var placement: MiniPlayerChromePlacement?

    init(endpoint: PlayerMorphEndpoint, placement: MiniPlayerChromePlacement?) {
        self.endpoint = endpoint
        self.placement = placement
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
        PlayerMorphCoordinator.shared.register(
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
            PlayerMorphCoordinator.shared.activateVisibleMiniPlacement(placement)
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

/// Mounts the player in UIKit so its interactive presentation can be driven by
/// a public `UIPercentDrivenInteractiveTransition`, rather than competing with
/// SwiftUI gestures inside the player content.
struct UIKitPlayerPresenter<Content: View>: UIViewControllerRepresentable {
    let isPresented: Bool
    let presentation: PlayerMorphPresentationState
    let content: () -> Content

    init(
        isPresented: Bool,
        presentation: PlayerMorphPresentationState,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.isPresented = isPresented
        self.presentation = presentation
        self.content = content
    }

    func makeUIViewController(context _: Context) -> PlayerPresentationHostController {
        PlayerPresentationHostController()
    }

    func updateUIViewController(_ host: PlayerPresentationHostController, context: Context) {
        host.update(
            isPresented: isPresented,
            presentation: presentation,
            content: content,
            coordinator: context.coordinator
        )
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    @MainActor
    final class Coordinator: NSObject {
        let transitioningDelegate = PlayerTransitioningDelegate()
        var presentedController: UIViewController?
        var isSynchronizingDismissal = false
    }
}

@MainActor
final class PlayerPresentationHostController: UIViewController {
    func update<Content: View>(
        isPresented: Bool,
        presentation: PlayerMorphPresentationState,
        content: @escaping () -> Content,
        coordinator: UIKitPlayerPresenter<Content>.Coordinator
    ) {
        if isPresented, viewIfLoaded?.window == nil {
            DispatchQueue.main.async { [weak self] in
                self?.update(
                    isPresented: isPresented,
                    presentation: presentation,
                    content: content,
                    coordinator: coordinator
                )
            }
            return
        }
        if isPresented, coordinator.presentedController == nil {
            PlayerMorphCoordinator.shared.freezeFullscreenSafeAreaInsets(from: view)
            PlayerMorphCoordinator.shared.prepareForPresentation()
            let hostingController = UIHostingController(rootView: content())
            hostingController.view.backgroundColor = .clear
            hostingController.modalPresentationStyle = .custom
            hostingController.isModalInPresentation = true
            hostingController.transitioningDelegate = coordinator.transitioningDelegate
            coordinator.transitioningDelegate.onDismissed = { [weak coordinator, weak presentation] in
                guard let coordinator else { return }
                coordinator.presentedController = nil
                coordinator.isSynchronizingDismissal = false
                presentation?.finishDismissal()
            }
            coordinator.presentedController = hostingController
            present(hostingController, animated: true)
        } else if !isPresented,
                  let presented = coordinator.presentedController,
                  !coordinator.isSynchronizingDismissal
        {
            coordinator.isSynchronizingDismissal = true
            PlayerMorphCoordinator.shared.prepareForDismissal()
            DispatchQueue.main.async { [weak coordinator] in
                presented.dismiss(animated: true) { [weak coordinator] in
                    coordinator?.presentedController = nil
                    coordinator?.isSynchronizingDismissal = false
                }
            }
        }
    }
}

enum PlayerCornerGeometry {
    static func displayRadius(bounds: CGRect, safeAreaInsets: UIEdgeInsets) -> CGFloat {
        let hasRoundedDisplay = safeAreaInsets.bottom > 0
            || safeAreaInsets.left > 0
            || safeAreaInsets.right > 0
        guard hasRoundedDisplay else { return 0 }
        let inferredRadius = max(
            safeAreaInsets.top,
            safeAreaInsets.bottom,
            safeAreaInsets.left,
            safeAreaInsets.right
        )
        return min(inferredRadius, min(bounds.width, bounds.height) / 2)
    }
}

@MainActor
private func displayMatchedCornerRadius(for view: UIView) -> CGFloat {
    PlayerCornerGeometry.displayRadius(
        bounds: view.bounds,
        safeAreaInsets: view.window?.safeAreaInsets ?? view.safeAreaInsets
    )
}

/// Transitions between the native tab accessory and the presented player using
/// temporary UIKit snapshots. The endpoints are separate SwiftUI view trees,
/// so the artwork proxy—not matched geometry—is the one object that moves.
@MainActor
final class PlayerTransitioningDelegate: NSObject, UIViewControllerTransitioningDelegate {
    let interactionController = PlayerInteractionController()
    var onDismissed: (() -> Void)?

    func animationController(
        forPresented _: UIViewController,
        presenting _: UIViewController,
        source _: UIViewController
    ) -> (any UIViewControllerAnimatedTransitioning)? {
        PlayerMorphAnimator(direction: .present)
    }

    func animationController(forDismissed _: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
        PlayerMorphAnimator(direction: .dismiss)
    }

    func presentationController(
        forPresented presented: UIViewController,
        presenting: UIViewController?,
        source _: UIViewController
    ) -> UIPresentationController? {
        PlayerPresentationController(
            presentedViewController: presented,
            presenting: presenting,
            interactionController: interactionController,
            onDismissed: onDismissed
        )
    }
}

@MainActor
final class PlayerPresentationController: UIPresentationController {
    private let interactionController: PlayerInteractionController
    private let onDismissed: (() -> Void)?
    private var dragOffset: CGFloat = 0
    private var snapBackAnimator: UIViewPropertyAnimator?
    private var snapBackDisplayLink: CADisplayLink?
    private var snapBackAnimationCompleted = false

    init(
        presentedViewController: UIViewController,
        presenting presentingViewController: UIViewController?,
        interactionController: PlayerInteractionController,
        onDismissed: (() -> Void)?
    ) {
        self.interactionController = interactionController
        self.onDismissed = onDismissed
        super.init(presentedViewController: presentedViewController, presenting: presentingViewController)
    }

    override var frameOfPresentedViewInContainerView: CGRect {
        (containerView?.bounds ?? .zero).offsetBy(dx: 0, dy: dragOffset)
    }

    override var shouldRemovePresentersView: Bool { false }
    override var shouldPresentInFullscreen: Bool { true }

    override func containerViewWillLayoutSubviews() {
        super.containerViewWillLayoutSubviews()
        presentedView?.frame = frameOfPresentedViewInContainerView
    }

    override func presentationTransitionDidEnd(_ completed: Bool) {
        super.presentationTransitionDidEnd(completed)
        guard completed, let presentedView else {
            interactionController.detach()
            return
        }
        presentedView.layer.cornerRadius = 0
        presentedView.layer.masksToBounds = false
        interactionController.attach(
            to: presentedView,
            presentedController: presentedViewController,
            presentationController: self
        )
    }

    func setDragOffset(_ offset: CGFloat) {
        invalidateSnapBackTracking()
        dragOffset = max(0, offset)
        let radius = presentedView.map(displayMatchedCornerRadius(for:)) ?? 0
        UIView.performWithoutAnimation {
            presentedView?.frame = frameOfPresentedViewInContainerView
            presentedView?.layer.cornerRadius = dragOffset > 0 ? radius : 0
            presentedView?.layer.cornerCurve = .continuous
            presentedView?.layer.masksToBounds = dragOffset > 0
        }
    }

    func resetDragOffset() {
        invalidateSnapBackTracking()
        guard let presentedView else { return }
        let radius = displayMatchedCornerRadius(for: presentedView)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        presentedView.layer.cornerRadius = radius
        presentedView.layer.cornerCurve = .continuous
        presentedView.layer.masksToBounds = true
        CATransaction.commit()
        dragOffset = 0
        snapBackAnimationCompleted = false
        let animator = UIViewPropertyAnimator(duration: 0.3, dampingRatio: 0.9) { [weak self] in
            guard let self else { return }
            self.presentedView?.frame = self.frameOfPresentedViewInContainerView
        }
        animator.addCompletion { [weak self] _ in
            self?.snapBackAnimationCompleted = true
        }
        snapBackAnimator = animator
        snapBackDisplayLink = CADisplayLink(target: self, selector: #selector(updateSnapBack))
        snapBackDisplayLink?.add(to: .main, forMode: .common)
        animator.startAnimation()
    }

    @objc private func updateSnapBack() {
        guard snapBackAnimationCompleted, let presentedView else { return }
        let visibleFrame = presentedView.layer.presentation()?.frame ?? presentedView.frame
        let targetFrame = frameOfPresentedViewInContainerView
        let isSettled = abs(visibleFrame.minY - targetFrame.minY) <= 0.5
            && abs(visibleFrame.minX - targetFrame.minX) <= 0.5
        guard isSettled else { return }
        invalidateSnapBackTracking()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        presentedView.layer.cornerRadius = 0
        presentedView.layer.masksToBounds = false
        CATransaction.commit()
    }

    private func invalidateSnapBackTracking() {
        snapBackDisplayLink?.invalidate()
        snapBackDisplayLink = nil
        snapBackAnimator?.stopAnimation(true)
        snapBackAnimator = nil
        snapBackAnimationCompleted = false
    }

    override func dismissalTransitionDidEnd(_ completed: Bool) {
        super.dismissalTransitionDidEnd(completed)
        guard completed else {
            resetDragOffset()
            return
        }
        invalidateSnapBackTracking()
        interactionController.detach()
        onDismissed?()
    }
}

@MainActor
final class PlayerMorphAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    enum Direction { case present, dismiss }

    private let direction: Direction
    private var propertyAnimator: UIViewPropertyAnimator?
    private var grabberProgressLink: CADisplayLink?
    private weak var grabberProgressWrapper: UIView?
    private var grabberProgressStartHeight: CGFloat = 0
    private var grabberProgressEndHeight: CGFloat = 0
    private var collapseStartTop: CGFloat = 0
    private var collapseEndTop: CGFloat = 0
    private var lastCornerProgress: CGFloat = 0
    private var cornerStartRadius: CGFloat = 0
    private var cornerEndRadius: CGFloat = 0
    private weak var collapseChromeProxy: UIView?

    init(direction: Direction) {
        self.direction = direction
    }

    func transitionDuration(using _: (any UIViewControllerContextTransitioning)?) -> TimeInterval { 0.38 }

    func interruptibleAnimator(
        using transitionContext: any UIViewControllerContextTransitioning
    ) -> UIViewImplicitlyAnimating {
        if let propertyAnimator { return propertyAnimator }

        let container = transitionContext.containerView
        let isPresenting = direction == .present
        guard let player = transitionContext.view(forKey: isPresenting ? .to : .from) else {
            return UIViewPropertyAnimator(duration: 0, curve: .linear)
        }

        let coordinator = PlayerMorphCoordinator.shared
        if isPresenting {
            container.addSubview(player)
            player.frame = container.bounds
            player.setNeedsLayout()
            player.layoutIfNeeded()
            container.layoutIfNeeded()
            coordinator.refreshExpandedArtworkRestingFrame()
            player.removeFromSuperview()
        }
        let miniEndpoint = coordinator.activeMiniEndpoint(in: container) ?? coordinator.activeMiniEndpoint()
        let frames = resolvedFrames(
            in: container,
            coordinator: coordinator,
            miniEndpoint: miniEndpoint
        )
        let draggedFrame = player.superview.map { container.convert(player.frame, from: $0) } ?? player.frame
        let dragOffset = isPresenting ? 0 : max(0, draggedFrame.minY - frames.full.minY)
        let compactContentProxy = isPresenting
            ? nil
            : liveMiniChromeView(
                model: coordinator.cachedMiniChrome(),
                surfaceFrame: frames.miniSurface,
                chromeRowFrame: frames.miniChromeRow
            )
        let artworkFrame = isPresenting
            ? (miniEndpoint?.artworkFrame ?? frames.miniArtwork)
            : frames.expandedArtwork.offsetBy(dx: 0, dy: dragOffset)
        let artworkKey = coordinator.cachedMiniChrome()?.artworkKey ?? ""
        let artworkProxy = makeArtworkProxy(
            image: coordinator.artwork(for: artworkKey),
            frame: artworkFrame
        )
        let miniBackdropColor = UIColor.systemBackground.resolvedColor(with: container.traitCollection)
        let wrapper = makeWrapper(
            player: player,
            isPresenting: isPresenting,
            frames: frames,
            container: container
        )
        let backdropOverlay = UIView(frame: wrapper.bounds)
        backdropOverlay.backgroundColor = miniBackdropColor
        backdropOverlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        wrapper.addSubview(backdropOverlay)

        // Add the image proxy before hiding the real SwiftUI artwork so every
        // handoff frame remains covered by one loaded image source.
        configure(
            player: player,
            wrapper: wrapper,
            dragOffset: dragOffset,
            proxies: MorphProxies(surface: compactContentProxy, artwork: artworkProxy),
            isPresenting: isPresenting,
            frames: frames,
            container: container
        )

        if isPresenting {
            coordinator.prepareForPresentation()
        } else {
            coordinator.prepareForDismissal()
        }
        coordinator.hideMiniRenderEndpoint()
        // The expanding/collapsing card is always opaque: its backdrop colour
        // physically grows from the mini endpoint rather than fading to white.
        wrapper.alpha = 1
        backdropOverlay.alpha = isPresenting ? 1 : 0

        let animator = UIViewPropertyAnimator(
            duration: transitionDuration(using: transitionContext),
            timingParameters: UISpringTimingParameters(dampingRatio: 0.94)
        )
        animator.addAnimations {
            if isPresenting {
                wrapper.frame = frames.full
                player.frame = self.fullscreenPlayerFrame(for: frames)
                backdropOverlay.alpha = 0
                artworkProxy?.frame = frames.expandedArtwork
                artworkProxy?.layer.cornerRadius = 24
            } else {
                wrapper.frame = frames.miniSurface
                player.frame = self.fullscreenPlayerFrame(for: frames)
                backdropOverlay.alpha = 1
                artworkProxy?.frame = frames.miniArtwork
                artworkProxy?.layer.cornerRadius = 10
            }
        }
        if isPresenting {
            animator.addAnimations({
                withAnimation(.easeOut(duration: 0.16)) {
                    coordinator.chromeVisible = true
                }
            }, delayFactor: 0.30)
            player.setNeedsLayout()
            player.layoutIfNeeded()
        }
        animator.addCompletion { [weak self] position in
            guard let self else { return }
            let completed = position == .end && !transitionContext.transitionWasCancelled
            self.finish(
                completed: completed,
                isPresenting: isPresenting,
                coordinator: coordinator,
                state: MorphTransitionState(
                    player: player,
                    wrapper: wrapper,
                    overlay: backdropOverlay,
                    proxies: MorphProxies(surface: compactContentProxy, artwork: artworkProxy),
                    context: transitionContext
                )
            )
        }
        propertyAnimator = animator
        startTrackingMorphProgress(
            wrapper: wrapper,
            startHeight: frames.miniSurface.height,
            endHeight: frames.full.height,
            collapseStartTop: frames.full.minY + dragOffset,
            collapseEndTop: frames.miniSurface.minY,
            cornerStartRadius: isPresenting ? miniCornerRadius : wrapper.layer.cornerRadius,
            cornerEndRadius: isPresenting ? expandedCornerRadius(in: container) : miniCornerRadius,
            collapseChromeProxy: isPresenting ? nil : compactContentProxy
        )
        return animator
    }

    func animateTransition(using transitionContext: any UIViewControllerContextTransitioning) {
        interruptibleAnimator(using: transitionContext).startAnimation()
    }

    private func startTrackingMorphProgress(
        wrapper: UIView,
        startHeight: CGFloat,
        endHeight: CGFloat,
        collapseStartTop: CGFloat,
        collapseEndTop: CGFloat,
        cornerStartRadius: CGFloat,
        cornerEndRadius: CGFloat,
        collapseChromeProxy: UIView?
    ) {
        invalidateGrabberProgressTracking()
        self.collapseChromeProxy = collapseChromeProxy
        grabberProgressWrapper = wrapper
        grabberProgressStartHeight = startHeight
        grabberProgressEndHeight = endHeight
        self.collapseStartTop = collapseStartTop
        self.collapseEndTop = collapseEndTop
        lastCornerProgress = 0
        self.cornerStartRadius = cornerStartRadius
        self.cornerEndRadius = cornerEndRadius
        grabberProgressLink = CADisplayLink(target: self, selector: #selector(updateGrabberOpacity))
        grabberProgressLink?.add(to: .main, forMode: .common)
    }

    @objc private func updateGrabberOpacity() {
        guard let wrapper = grabberProgressWrapper else {
            invalidateGrabberProgressTracking()
            return
        }
        let visibleFrame = wrapper.layer.presentation()?.frame ?? wrapper.frame
        let distance = grabberProgressEndHeight - grabberProgressStartHeight
        let expansionProgress = distance > 0
            ? (visibleFrame.height - grabberProgressStartHeight) / distance
            : 1
        let clampedProgress = min(max(expansionProgress, 0), 1)

        let travel = collapseEndTop - collapseStartTop
        let collapseProgress = travel > 0
            ? min(max((visibleFrame.minY - collapseStartTop) / travel, 0), 1)
            : 1
        let rawCornerProgress = direction == .present ? clampedProgress : collapseProgress
        lastCornerProgress = max(lastCornerProgress, rawCornerProgress)
        let cornerRadius = cornerStartRadius
            + (cornerEndRadius - cornerStartRadius) * lastCornerProgress
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wrapper.layer.cornerRadius = cornerRadius
        CATransaction.commit()

        if direction == .present {
            PlayerMorphCoordinator.shared.grabberOpacity = PlayerMorphCoordinator.grabberOpacity(
                for: clampedProgress
            )
            return
        }

        collapseChromeProxy?.alpha = PlayerMorphCoordinator.miniChromeOpacity(
            for: collapseProgress
        )
        guard visibleFrame.height <= grabberProgressStartHeight + 1,
              let propertyAnimator,
              !propertyAnimator.isReversed
        else {
            return
        }
        invalidateGrabberProgressTracking()
        propertyAnimator.stopAnimation(false)
        propertyAnimator.finishAnimation(at: .end)
    }

    private func invalidateGrabberProgressTracking() {
        grabberProgressLink?.invalidate()
        grabberProgressLink = nil
        grabberProgressWrapper = nil
        grabberProgressStartHeight = 0
        grabberProgressEndHeight = 0
        collapseStartTop = 0
        collapseEndTop = 0
        lastCornerProgress = 0
        cornerStartRadius = 0
        cornerEndRadius = 0
        collapseChromeProxy = nil
    }

    private func configure(
        player: UIView,
        wrapper: UIView,
        dragOffset: CGFloat,
        proxies: MorphProxies,
        isPresenting: Bool,
        frames: MorphFrames,
        container: UIView
    ) {
        if isPresenting {
            wrapper.frame = frames.miniSurface
            player.frame = fullscreenPlayerFrame(for: frames)
            // The full player canvas stays attached to the card's top-left;
            // the growing card reveals it without triggering SwiftUI reflow.
            proxies.artwork?.frame = frames.miniArtwork
            proxies.artwork?.layer.cornerRadius = 10
        } else {
            wrapper.frame = frames.full.offsetBy(dx: 0, dy: dragOffset)
            player.frame = fullscreenPlayerFrame(for: frames)
            proxies.surface?.frame = frames.miniSurface
            proxies.surface?.alpha = 0
            proxies.artwork?.frame = proxies.artwork?.frame ?? frames.expandedArtwork
            proxies.artwork?.layer.cornerRadius = 24
        }
        if !isPresenting, let surface = proxies.surface {
            // The chrome stays attached to the collapsing card's top edge;
            // the wrapper alone controls its clipping, shape, and backdrop.
            surface.frame = CGRect(origin: .zero, size: frames.miniSurface.size)
            surface.alpha = 0
            surface.backgroundColor = .clear
            surface.isUserInteractionEnabled = false
            wrapper.addSubview(surface)
            wrapper.bringSubviewToFront(surface)
        }
        if let artwork = proxies.artwork { container.addSubview(artwork) }
    }

    private func finish(
        completed: Bool,
        isPresenting: Bool,
        coordinator: PlayerMorphCoordinator,
        state: MorphTransitionState
    ) {
        let container = state.wrapper.superview
        let deferArtworkRemoval = completed
        state.proxies.surface?.removeFromSuperview()
        if !deferArtworkRemoval {
            state.proxies.artwork?.removeFromSuperview()
        }
        state.overlay.removeFromSuperview()
        // A cancelled dismissal must restore the real full-screen player before
        // removing its wrapper; otherwise the next accessory tap has no view.
        if (isPresenting && completed) || !completed, let container {
            state.player.removeFromSuperview()
            container.addSubview(state.player)
            state.player.frame = container.bounds
            state.player.alpha = 1
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            state.player.layer.cornerRadius = 0
            state.player.layer.cornerCurve = .continuous
            state.player.layer.masksToBounds = false
            CATransaction.commit()
        }
        if deferArtworkRemoval, !isPresenting {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            coordinator.revealMiniRenderEndpoint()
            container?.layoutIfNeeded()
            CATransaction.commit()
        }
        state.wrapper.removeFromSuperview()
        if deferArtworkRemoval {
            let artworkProxy = state.proxies.artwork
            DispatchQueue.main.async {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                artworkProxy?.removeFromSuperview()
                CATransaction.commit()
            }
        }
        invalidateGrabberProgressTracking()
        propertyAnimator = nil

        if isPresenting, completed {
            coordinator.chromeVisible = true
            coordinator.grabberOpacity = 1
            coordinator.realArtworkVisible = true
            coordinator.isMorphing = false
            state.player.setNeedsLayout()
            state.player.layoutIfNeeded()
            container?.layoutIfNeeded()
        } else if !isPresenting, completed {
            coordinator.chromeVisible = false
            coordinator.grabberOpacity = 1
            coordinator.realArtworkVisible = false
            coordinator.isMorphing = false
            if !deferArtworkRemoval {
                coordinator.revealMiniRenderEndpoint()
            }
        } else if isPresenting {
            coordinator.chromeVisible = false
            coordinator.grabberOpacity = 1
            coordinator.realArtworkVisible = false
            coordinator.isMorphing = false
            coordinator.revealMiniRenderEndpoint()
        } else {
            state.player.alpha = 1
            coordinator.chromeVisible = true
            coordinator.grabberOpacity = 1
            coordinator.realArtworkVisible = true
            coordinator.isMorphing = false
            coordinator.hideMiniRenderEndpoint()
        }
        state.context.completeTransition(completed)
    }

    private var miniCornerRadius: CGFloat { 18 }

    private func makeWrapper(
        player: UIView,
        isPresenting: Bool,
        frames: MorphFrames,
        container: UIView
    ) -> UIView {
        let wrapper = UIView(frame: isPresenting ? frames.miniSurface : frames.full)
        wrapper.clipsToBounds = true
        let currentRadius = player.layer.presentation()?.cornerRadius ?? player.layer.cornerRadius
        wrapper.layer.cornerRadius = isPresenting
            ? miniCornerRadius
            : max(currentRadius, displayMatchedCornerRadius(for: container))
        wrapper.layer.cornerCurve = .continuous
        container.addSubview(wrapper)
        player.transform = .identity
        player.removeFromSuperview()
        wrapper.addSubview(player)
        player.frame = fullscreenPlayerFrame(for: frames)
        player.layoutIfNeeded()
        return wrapper
    }

    private func fullscreenPlayerFrame(for frames: MorphFrames) -> CGRect {
        CGRect(origin: .zero, size: frames.full.size)
    }

    private func resolvedFrames(
        in container: UIView,
        coordinator: PlayerMorphCoordinator,
        miniEndpoint: MiniEndpointGeometry?
    ) -> MorphFrames {
        let full = container.bounds
        let miniSurface = miniEndpoint?.surfaceFrame ?? compactFrame(in: container, coordinator: coordinator)
        let miniArtwork = miniEndpoint?.artworkFrame ?? artworkFrame(
            coordinator.miniArtworkFrame,
            fallback: insetArtworkFrame(in: miniSurface),
            container: container
        )
        let miniChromeRow = miniEndpoint?.chromeRowFrame ?? miniSurface
        let expandedArtwork = artworkFrame(
            coordinator.expandedArtworkFrame,
            fallback: defaultExpandedArtworkFrame(in: full),
            container: container
        )
        return MorphFrames(
            full: full,
            miniSurface: miniSurface,
            miniArtwork: miniArtwork,
            miniChromeRow: miniChromeRow,
            expandedArtwork: expandedArtwork
        )
    }

    private struct MorphFrames {
        let full: CGRect
        let miniSurface: CGRect
        let miniArtwork: CGRect
        let miniChromeRow: CGRect
        let expandedArtwork: CGRect
    }

    private struct MorphProxies {
        let surface: UIView?
        let artwork: UIView?
    }

    private struct MorphTransitionState {
        let player: UIView
        let wrapper: UIView
        let overlay: UIView
        let proxies: MorphProxies
        let context: any UIViewControllerContextTransitioning
    }

    private func compactFrame(in container: UIView, coordinator: PlayerMorphCoordinator) -> CGRect {
        let frame = container.convert(coordinator.miniSurfaceFrame, from: nil)
        guard !frame.isEmpty else {
            return CGRect(x: 0, y: container.bounds.maxY - MiniPlayerChromeMetrics.height, width: container.bounds.width, height: MiniPlayerChromeMetrics.height)
        }
        return frame
    }

    private func artworkFrame(_ global: CGRect, fallback: CGRect, container: UIView) -> CGRect {
        let frame = container.convert(global, from: nil)
        return frame.isEmpty ? fallback : frame
    }

    private func insetArtworkFrame(in miniFrame: CGRect) -> CGRect {
        let side = max(1, min(miniFrame.height - 16, MiniPlayerChromeMetrics.artworkSize))
        return CGRect(x: miniFrame.minX + 12, y: miniFrame.midY - side / 2, width: side, height: side)
    }

    private func expandedCornerRadius(in container: UIView) -> CGFloat {
        displayMatchedCornerRadius(for: container)
    }

    private func defaultExpandedArtworkFrame(in frame: CGRect) -> CGRect {
        let side = min(frame.width - 64, 256)
        return CGRect(x: (frame.width - side) / 2, y: frame.height * 0.17, width: side, height: side)
    }

    private func makeArtworkProxy(image: UIImage?, frame: CGRect) -> UIImageView? {
        guard let image else { return nil }
        let view = UIImageView(image: image)
        view.frame = frame
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        return view
    }

    static func chromeRootOriginY(surfaceFrame: CGRect, measuredRowFrame: CGRect) -> CGFloat {
        measuredRowFrame.midY
            - surfaceFrame.minY
            - MiniPlayerChromeMetrics.height / 2
    }

    private func liveMiniChromeView(
        model: MiniPlayerChromeModel?,
        surfaceFrame: CGRect,
        chromeRowFrame: CGRect
    ) -> UIView? {
        guard let model else { return nil }
        let chrome = MiniPlayerChrome(
            model: model,
            showsArtwork: false,
            marqueeActive: false,
            marqueeProgressIdentity: model.artworkKey,
            marqueeResetToken: 0,
            artwork: AnyView(Color.clear),
            reportsMorphEndpoint: false,
            onOpen: {},
            onPlayPause: {}
        )
        let rowOriginY = Self.chromeRootOriginY(
            surfaceFrame: surfaceFrame,
            measuredRowFrame: chromeRowFrame
        )
        let view = UIHostingConfiguration {
            ZStack(alignment: .topLeading) {
                chrome
                    .frame(width: surfaceFrame.width, height: MiniPlayerChromeMetrics.height)
                    .offset(y: rowOriginY)
            }
            .frame(width: surfaceFrame.width, height: surfaceFrame.height, alignment: .topLeading)
            .clipped()
        }
        .margins(.all, 0)
        .makeContentView()
        view.frame = surfaceFrame
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }
}

@MainActor
final class PlayerInteractionController: NSObject, UIGestureRecognizerDelegate {
    private weak var presentedController: UIViewController?
    private weak var playerView: UIView?
    private weak var presentationController: PlayerPresentationController?
    private var panGesture: UIPanGestureRecognizer?
    private var dragOffset: CGFloat = 0

    func attach(
        to view: UIView,
        presentedController: UIViewController,
        presentationController: PlayerPresentationController
    ) {
        detach()
        playerView = view
        self.presentedController = presentedController
        self.presentationController = presentationController
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        pan.cancelsTouchesInView = true
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)
        panGesture = pan
    }

    func detach() {
        if let panGesture { playerView?.removeGestureRecognizer(panGesture) }
        panGesture = nil
        playerView = nil
        presentedController = nil
        presentationController = nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === panGesture else { return true }
        var target = touch.view
        while let view = target, view !== playerView {
            if view.accessibilityIdentifier == "player.speed" { return false }
            if view is UIScrollView { return false }
            target = view.superview
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = playerView else { return false }
        let velocity = pan.velocity(in: view)
        return velocity.y > 0 && velocity.y > abs(velocity.x)
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        guard let view = playerView, let presentedController else { return }
        switch pan.state {
        case .began:
            PlayerMorphCoordinator.shared.beginArtworkDrag()
        case .changed:
            let translation = max(0, pan.translation(in: view.window ?? view).y)
            dragOffset = translation
            presentationController?.setDragOffset(translation)
        case .ended:
            PlayerMorphCoordinator.shared.endArtworkDrag()
            let cardTop = presentationController?.frameOfPresentedViewInContainerView.minY ?? 0
            let screenMidpoint = presentationController?.containerView?.bounds.midY ?? .greatestFiniteMagnitude
            let velocityY = pan.velocity(in: presentationController?.containerView).y
            if Self.shouldCollapse(
                cardTop: cardTop,
                screenMidpoint: screenMidpoint,
                velocityY: velocityY
            ) {
                DispatchQueue.main.async {
                    presentedController.dismiss(animated: true)
                }
            } else {
                dragOffset = 0
                presentationController?.resetDragOffset()
            }
        case .cancelled, .failed:
            PlayerMorphCoordinator.shared.endArtworkDrag()
            dragOffset = 0
            presentationController?.resetDragOffset()
        default:
            break
        }
    }

    static func shouldCollapse(cardTop: CGFloat, screenMidpoint: CGFloat, velocityY: CGFloat) -> Bool {
        cardTop >= screenMidpoint || velocityY >= 900
    }

    func gestureRecognizer(
        _: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer
    ) -> Bool { true }
}
