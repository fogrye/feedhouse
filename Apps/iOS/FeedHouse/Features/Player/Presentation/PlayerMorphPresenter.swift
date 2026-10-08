import SwiftUI
import UIKit

/// Mounts the player in UIKit so its interactive presentation can be driven by
/// a public `UIPercentDrivenInteractiveTransition`, rather than competing with
/// SwiftUI gestures inside the player content.
struct UIKitPlayerPresenter<Content: View>: UIViewControllerRepresentable {
    let isPresented: Bool
    let presentation: PlayerMorphPresentationState
    let morph: PlayerMorphCoordinator
    let content: () -> Content

    init(
        isPresented: Bool,
        presentation: PlayerMorphPresentationState,
        morph: PlayerMorphCoordinator,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.isPresented = isPresented
        self.presentation = presentation
        self.morph = morph
        self.content = content
    }

    func makeUIViewController(context _: Context) -> PlayerPresentationHostController {
        PlayerPresentationHostController()
    }

    func updateUIViewController(_ host: PlayerPresentationHostController, context: Context) {
        host.update(
            isPresented: isPresented,
            presentation: presentation,
            morph: morph,
            content: content,
            coordinator: context.coordinator
        )
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(morph: morph)
    }

    @MainActor
    final class Coordinator: NSObject {
        let morph: PlayerMorphCoordinator
        init(morph: PlayerMorphCoordinator) {
            self.morph = morph
        }
        lazy var transitioningDelegate = PlayerTransitioningDelegate(morph: morph)
        var presentedController: UIViewController?
        var isSynchronizingDismissal = false
    }
}

@MainActor
final class PlayerPresentationHostController: UIViewController {
    func update<Content: View>(
        isPresented: Bool,
        presentation: PlayerMorphPresentationState,
        morph: PlayerMorphCoordinator,
        content: @escaping () -> Content,
        coordinator: UIKitPlayerPresenter<Content>.Coordinator
    ) {
        if isPresented, viewIfLoaded?.window == nil {
            DispatchQueue.main.async { [weak self] in
                self?.update(
                    isPresented: isPresented,
                    presentation: presentation,
                    morph: morph,
                    content: content,
                    coordinator: coordinator
                )
            }
            return
        }
        if isPresented, coordinator.presentedController == nil {
            morph.freezeFullscreenSafeAreaInsets(from: view)
            morph.prepareForPresentation()
            let hostingController = UIHostingController(rootView: content().environment(morph))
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
            morph.prepareForDismissal()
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
func displayMatchedCornerRadius(for view: UIView) -> CGFloat {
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
    let interactionController: PlayerInteractionController
    private let morph: PlayerMorphCoordinator
    init(morph: PlayerMorphCoordinator) {
        self.morph = morph
        interactionController = PlayerInteractionController(morph: morph)
    }
    var onDismissed: (() -> Void)?

    func animationController(
        forPresented _: UIViewController,
        presenting _: UIViewController,
        source _: UIViewController
    ) -> (any UIViewControllerAnimatedTransitioning)? {
        PlayerMorphAnimator(direction: .present, morph: morph)
    }

    func animationController(forDismissed _: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
        PlayerMorphAnimator(direction: .dismiss, morph: morph)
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
