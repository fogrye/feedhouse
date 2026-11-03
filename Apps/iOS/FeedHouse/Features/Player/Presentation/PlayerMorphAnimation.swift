import SwiftUI
import UIKit

@MainActor
final class PlayerMorphAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    enum Direction { case present, dismiss }

    private let direction: Direction
    private let morph: PlayerMorphCoordinator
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
    private weak var artworkProxy: UIView?
    private weak var expandingPlayer: UIView?
    private var artworkTarget: CGRect = .zero
    private var chromeProxyHosts: [UIViewController] = []

    init(direction: Direction, morph: PlayerMorphCoordinator) {
        self.direction = direction
        self.morph = morph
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

        let coordinator = morph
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
                dockSelection: coordinator.cachedDockSelection(),
                frames: frames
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
                artworkProxy?.layer.cornerRadius = self.morph.expandedArtworkCornerRadius
            } else {
                wrapper.frame = frames.dock
                player.frame = self.fullscreenPlayerFrame(for: frames)
                backdropOverlay.alpha = 1
                artworkProxy?.frame = frames.miniArtwork
                artworkProxy?.layer.cornerRadius = ArtworkView.cornerRadius(for: frames.miniArtwork.width)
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
            startHeight: frames.dock.height,
            endHeight: frames.full.height,
            collapseStartTop: frames.full.minY + dragOffset,
            collapseEndTop: frames.dock.minY,
            cornerStartRadius: isPresenting ? dockCornerRadius : wrapper.layer.cornerRadius,
            cornerEndRadius: isPresenting ? expandedCornerRadius(in: container) : dockCornerRadius,
            collapseChromeProxy: isPresenting ? nil : compactContentProxy
        )
        if isPresenting {
            self.artworkProxy = artworkProxy
            expandingPlayer = player
            artworkTarget = frames.expandedArtwork
        }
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
        // While a list behind the player is still scrolling, this link can tick before the morph's first
        // commit. The wrapper then has no presentation layer yet, and its model frame is already the dock,
        // which would read as a finished collapse and end it instantly. Wait for the rendered frame.
        guard let visibleFrame = wrapper.layer.presentation()?.frame else { return }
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
            retargetExpandingArtwork()
            morph.grabberOpacity = PlayerMorphCoordinator.grabberOpacity(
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

    /// The player keeps laying out while it expands (show notes and the chapter
    /// heading arrive late and move the artwork slot), so the proxy follows the
    /// slot rather than the frame measured when the morph began.
    private func retargetExpandingArtwork() {
        guard let propertyAnimator,
              propertyAnimator.state == .active,
              !propertyAnimator.isReversed,
              let artworkProxy,
              let expandingPlayer,
              // The player sits at the container origin once presented.
              let target = morph.expandedArtworkFrame(in: expandingPlayer),
              max(
                  abs(target.minX - artworkTarget.minX),
                  abs(target.minY - artworkTarget.minY),
                  abs(target.width - artworkTarget.width),
                  abs(target.height - artworkTarget.height)
              ) > 0.5
        else {
            return
        }
        artworkTarget = target
        propertyAnimator.addAnimations { artworkProxy.frame = target }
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
            wrapper.frame = frames.dock
            player.frame = fullscreenPlayerFrame(for: frames)
            // The full player canvas stays attached to the card's top-left;
            // the growing card reveals it without triggering SwiftUI reflow.
            proxies.artwork?.frame = frames.miniArtwork
            proxies.artwork?.layer.cornerRadius = ArtworkView.cornerRadius(for: frames.miniArtwork.width)
        } else {
            wrapper.frame = frames.full.offsetBy(dx: 0, dy: dragOffset)
            player.frame = fullscreenPlayerFrame(for: frames)
            proxies.surface?.frame = frames.miniSurface
            proxies.surface?.alpha = 0
            proxies.artwork?.frame = proxies.artwork?.frame ?? frames.expandedArtwork
            proxies.artwork?.layer.cornerRadius = morph.expandedArtworkCornerRadius
        }
        if !isPresenting, let surface = proxies.surface {
            // The proxy spans the collapsing card; its parts are pinned to the
            // card edges they land on, and the wrapper alone controls its
            // clipping, shape, and backdrop.
            surface.frame = wrapper.bounds
            surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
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
        chromeProxyHosts = []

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

    private var dockCornerRadius: CGFloat { PlaybackDock.cornerRadius }

    private func makeWrapper(
        player: UIView,
        isPresenting: Bool,
        frames: MorphFrames,
        container: UIView
    ) -> UIView {
        let wrapper = UIView(frame: isPresenting ? frames.dock : frames.full)
        wrapper.clipsToBounds = true
        let currentRadius = player.layer.presentation()?.cornerRadius ?? player.layer.cornerRadius
        wrapper.layer.cornerRadius = isPresenting
            ? dockCornerRadius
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
        let dock = miniEndpoint.map(\.dockFrame).flatMap { $0.isEmpty ? nil : $0 } ?? miniSurface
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
            dock: dock,
            expandedArtwork: expandedArtwork
        )
    }

    private struct MorphFrames {
        let full: CGRect
        let miniSurface: CGRect
        let miniArtwork: CGRect
        let miniChromeRow: CGRect
        let dock: CGRect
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
        view.layer.cornerCurve = .continuous
        return view
    }

    static func chromeRootOriginY(surfaceFrame: CGRect, measuredRowFrame: CGRect) -> CGFloat {
        measuredRowFrame.midY
            - surfaceFrame.minY
            - MiniPlayerChromeMetrics.height / 2
    }

    private func liveMiniChromeView(
        model: MiniPlayerChromeModel?,
        dockSelection: PlaybackDockTab?,
        frames: MorphFrames
    ) -> UIView? {
        guard let model else { return nil }
        let chrome = MiniPlayerChrome(
            model: model,
            showsArtwork: false,
            // Frozen where the expanded title stopped; the mini resumes from there.
            marqueePaused: true,
            artwork: AnyView(Color.clear),
            reportsMorphEndpoint: false,
            onOpen: {},
            onPlayPause: {}
        )
        let surfaceFrame = frames.miniSurface
        let rowOriginY = Self.chromeRootOriginY(
            surfaceFrame: surfaceFrame,
            measuredRowFrame: frames.miniChromeRow
        )
        let dockSelection = frames.dock != surfaceFrame ? dockSelection : nil
        // The compact dock keeps its selected tab beside the row.
        let compactSelection = model.placement == .inline ? dockSelection : nil
        chromeProxyHosts = []
        // Sized to the card at the start of the collapse; the wrapper's
        // autoresizing keeps each part pinned to its edge as the card shrinks.
        let container = UIView(frame: CGRect(origin: .zero, size: frames.full.size))
        container.backgroundColor = .clear
        container.isUserInteractionEnabled = false

        // The row stays attached to the collapsing card's top edge.
        let row = hostedProxyView(
            ZStack(alignment: .topLeading) {
                if let compactSelection {
                    PlaybackDockCompactSelection(tab: compactSelection)
                }
                ZStack(alignment: .topLeading) {
                    chrome
                        .frame(width: surfaceFrame.width, height: MiniPlayerChromeMetrics.height)
                        .offset(y: rowOriginY)
                }
                .frame(width: surfaceFrame.width, height: surfaceFrame.height, alignment: .topLeading)
                .clipped()
                .offset(
                    x: surfaceFrame.minX - frames.dock.minX,
                    y: surfaceFrame.minY - frames.dock.minY
                )
            }
            .frame(width: frames.dock.width, height: frames.dock.height, alignment: .topLeading)
            .environment(morph)
        )
        row.frame = CGRect(origin: .zero, size: frames.dock.size)
        container.addSubview(row)

        // The expanded dock's tabs rise with the card's bottom edge into place.
        if model.placement == .expanded, let dockSelection {
            let tabsTop = PlaybackDock.expandedTabsCenterY - PlaybackDock.tabsHeight / 2
            let tabs = hostedProxyView(
                PlaybackDockExpandedTabs(selection: dockSelection)
                    .frame(width: frames.dock.width, height: PlaybackDock.tabsHeight)
            )
            tabs.frame = CGRect(
                x: 0,
                y: container.bounds.height - (frames.dock.height - tabsTop),
                width: frames.dock.width,
                height: PlaybackDock.tabsHeight
            )
            tabs.autoresizingMask = [.flexibleTopMargin]
            container.addSubview(tabs)
        }
        return container
    }

    private func hostedProxyView(_ content: some View) -> UIView {
        let host = UIHostingController(rootView: content)
        // The proxy travels through the status-bar and home-indicator insets
        // (the compact dock row overlaps the latter); safe areas would shift
        // it away from the real dock it lands on.
        host.safeAreaRegions = []
        chromeProxyHosts.append(host)
        let view: UIView = host.view
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }
}
