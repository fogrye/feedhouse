import UIKit

@MainActor
final class PlayerInteractionController: NSObject, UIGestureRecognizerDelegate {
    private let morph: PlayerMorphCoordinator
    init(morph: PlayerMorphCoordinator) {
        self.morph = morph
    }
    private weak var presentedController: UIViewController?
    private weak var playerView: UIView?
    private weak var presentationController: PlayerPresentationController?
    private var panGesture: UIPanGestureRecognizer?
    private weak var touchedSeekBar: ChapterSeekBarView?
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
        touchedSeekBar = nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === panGesture else { return true }
        touchedSeekBar = nil
        var target = touch.view
        while let view = target, view !== playerView {
            if view.accessibilityIdentifier == "player.speed" { return false }
            if view is UIScrollView { return false }
            if let seekBar = view as? ChapterSeekBarView { touchedSeekBar = seekBar }
            target = view.superview
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = playerView else { return false }
        if touchedSeekBar?.isTracking == true { return false }
        let velocity = pan.velocity(in: view)
        return velocity.y > 0 && velocity.y > abs(velocity.x)
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        guard let view = playerView, let presentedController else { return }
        switch pan.state {
        case .began:
            morph.beginArtworkDrag()
        case .changed:
            let translation = min(max(0, pan.translation(in: view.window ?? view).y), maximumDragOffset())
            dragOffset = translation
            presentationController?.setDragOffset(translation)
        case .ended:
            morph.endArtworkDrag()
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
            morph.endArtworkDrag()
            dragOffset = 0
            presentationController?.resetDragOffset()
        default:
            break
        }
    }

    /// The dragged card stops with its top on the dock's top edge, so it never slides past the dock it collapses into.
    private func maximumDragOffset() -> CGFloat {
        guard let container = presentationController?.containerView,
              let dockTop = morph.activeMiniEndpoint(in: container)?.dockFrame.minY
                ?? morph.activeMiniEndpoint().map({ container.convert($0.dockFrame, from: nil).minY }),
              dockTop > 0
        else {
            return .greatestFiniteMagnitude
        }
        return dockTop - container.bounds.minY
    }

    static func shouldCollapse(cardTop: CGFloat, screenMidpoint: CGFloat, velocityY: CGFloat) -> Bool {
        cardTop >= screenMidpoint || velocityY >= 900
    }

    func gestureRecognizer(
        _: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer
    ) -> Bool { true }
}
