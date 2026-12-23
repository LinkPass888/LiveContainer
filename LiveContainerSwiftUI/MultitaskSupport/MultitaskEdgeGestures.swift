//
//  MultitaskEdgeGestures.swift
//  LiveContainer
//
//  Standalone edge-gesture layer for multitask virtual windows, attached to
//  the key window (outside the dock's own view). No tweak or sendEvent hook.
//
//  - Right edge, bottom 83–98% height band, 2+ running apps:
//      swipe left (inward)  -> previous running app
//      swipe right (outward) -> next running app
//  - Right edge, any height, diagonal (|dy/dx| in 0.5...2):
//      toggle maximize/restore of the frontmost window
//  - Left edge, bottom 83–98% height band:
//      swipe right (inward) -> reveal the multitask dock
//
//  Each action fires at most once per swipe (latch reset on
//  .ended/.cancelled/.failed); touches are never cancelled, so guest
//  scrolling and back-swipes keep working alongside.
//

import UIKit

@available(iOS 16.0, *)
final class MultitaskEdgeGestureController: NSObject, UIGestureRecognizerDelegate {

    static let enabledDefaultsKey = "LCEnableMultitaskEdgeGestures"

    private static let edgeBandWidth: CGFloat = 28
    private static let bandMinHeightRatio: CGFloat = 0.83
    private static let bandMaxHeightRatio: CGFloat = 0.98
    private static let inwardThreshold: CGFloat = 24
    private static let outwardDistanceThreshold: CGFloat = 12
    private static let outwardDistanceFallbackThreshold: CGFloat = 20
    private static let outwardVelocityThreshold: CGFloat = 300
    private static let diagonalThreshold: CGFloat = 24

    private weak var dockManager: MultitaskDockManager?
    private weak var attachedWindow: UIWindow?
    private var rightEdgePan: UIPanGestureRecognizer?
    private var leftEdgePan: UIPanGestureRecognizer?
    /// One-shot latch: a single swipe triggers at most one action.
    private var didTriggerAction = false

    init(dockManager: MultitaskDockManager) {
        self.dockManager = dockManager
        super.init()
    }

    // MARK: - Installation

    func install(on window: UIWindow) {
        if attachedWindow === window, rightEdgePan?.view === window, leftEdgePan?.view === window {
            return
        }
        uninstall()
        let right = makePanRecognizer(action: #selector(handleRightEdgePan(_:)))
        window.addGestureRecognizer(right)
        rightEdgePan = right
        let left = makePanRecognizer(action: #selector(handleLeftEdgePan(_:)))
        window.addGestureRecognizer(left)
        leftEdgePan = left
        attachedWindow = window
    }

    func uninstall() {
        if let right = rightEdgePan { right.view?.removeGestureRecognizer(right) }
        if let left = leftEdgePan { left.view?.removeGestureRecognizer(left) }
        rightEdgePan = nil
        leftEdgePan = nil
        attachedWindow = nil
        didTriggerAction = false
    }

    private func makePanRecognizer(action: Selector) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer(target: self, action: action)
        recognizer.minimumNumberOfTouches = 1
        recognizer.maximumNumberOfTouches = 1
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.delegate = self
        return recognizer
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let window = attachedWindow, touch.type == .direct, !isTouchOnDock(touch) else { return false }
        let location = touch.location(in: window)
        let bounds = window.bounds
        guard bounds.width > 0, bounds.height > 0 else { return false }
        if gestureRecognizer === rightEdgePan {
            // Diagonal swipes are allowed at any height; horizontal swipes
            // are checked against the bottom band once recognized.
            return location.x >= bounds.width - Self.edgeBandWidth
        }
        if gestureRecognizer === leftEdgePan {
            return location.x <= Self.edgeBandWidth && isInBottomBand(location, in: window)
        }
        return false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // Let the guest's own scroll / back-swipe recognizers run alongside.
        return true
    }

    // MARK: - Right Edge

    @objc private func handleRightEdgePan(_ gesture: UIPanGestureRecognizer) {
        guard let window = attachedWindow ?? (gesture.view as? UIWindow) else { return }
        switch gesture.state {
        case .began:
            didTriggerAction = false
        case .changed:
            guard !didTriggerAction else { return }
            let translation = gesture.translation(in: window)
            let dx = translation.x
            let dy = translation.y
            let absDx = abs(dx), absDy = abs(dy)

            // 1. Diagonal swipe anywhere on the right edge: toggle maximize.
            //    Checked first so an ambiguous swipe stays a single action.
            if absDx > Self.diagonalThreshold, absDy > Self.diagonalThreshold {
                let ratio = absDy / absDx
                if ratio >= 0.5, ratio <= 2.0 {
                    didTriggerAction = true
                    triggerFeedback()
                    toggleFrontmostWindowMaximize()
                    return
                }
            }

            // 2. Horizontal swipes: bottom band only, with 2+ running apps.
            guard let dockManager = dockManager, dockManager.apps.count >= 2 else { return }
            let location = gesture.location(in: window)
            let startPoint = CGPoint(x: location.x - dx, y: location.y - dy)
            guard isInBottomBand(startPoint, in: window) else { return }

            if dx <= -Self.inwardThreshold, absDx > absDy * 1.5 {
                // Swipe left (inward) -> previous running app.
                didTriggerAction = true
                triggerFeedback()
                switchRunningApp(step: -1)
            } else if dx > 0, absDx > absDy * 0.9,
                      dx > Self.outwardDistanceFallbackThreshold ||
                      (dx > Self.outwardDistanceThreshold && gesture.velocity(in: window).x >= Self.outwardVelocityThreshold) {
                // Swipe right (outward) -> next running app.
                didTriggerAction = true
                triggerFeedback()
                switchRunningApp(step: 1)
            }
        case .ended, .cancelled, .failed:
            didTriggerAction = false
        default:
            break
        }
    }

    // MARK: - Left Edge

    @objc private func handleLeftEdgePan(_ gesture: UIPanGestureRecognizer) {
        guard let window = attachedWindow ?? (gesture.view as? UIWindow) else { return }
        switch gesture.state {
        case .began:
            didTriggerAction = false
        case .changed:
            guard !didTriggerAction else { return }
            let translation = gesture.translation(in: window)
            if translation.x >= Self.inwardThreshold, translation.x > abs(translation.y) * 1.5 {
                // Swipe right (inward) -> reveal the dock.
                didTriggerAction = true
                triggerFeedback()
                revealDock()
            }
        case .ended, .cancelled, .failed:
            didTriggerAction = false
        default:
            break
        }
    }

    // MARK: - Actions

    private func switchRunningApp(step: Int) {
        guard let dockManager = dockManager else { return }
        let apps = dockManager.apps
        guard apps.count >= 2 else { return }
        var currentIndex = apps.count - 1
        if let frontmost = frontmostWindowView(),
           let index = apps.firstIndex(where: { $0.view === frontmost }) {
            currentIndex = index
        }
        let nextIndex = (currentIndex + step + apps.count) % apps.count
        _ = dockManager.bringMultitaskViewToFront(uuid: apps[nextIndex].appUUID)
    }

    private func toggleFrontmostWindowMaximize() {
        guard let frontmost = frontmostWindowView(),
              let decoratedVC = frontmost._viewDelegate() as? DecoratedAppSceneViewController else { return }
        decoratedVC.maximizeWindow()
    }

    private func revealDock() {
        guard let dockManager = dockManager, !dockManager.apps.isEmpty else { return }
        if dockManager.isDockHidden {
            dockManager.showDockFromHidden()
        } else if !dockManager.isVisible {
            dockManager.showDock()
        }
    }

    // MARK: - Helpers

    private func frontmostWindowView() -> UIView? {
        guard let dockManager = dockManager else { return nil }
        // Virtual windows are subviews of the hosting view in z-order, so
        // the last visible one is the frontmost window.
        return dockManager.windowHostingView.subviews.last { !$0.isHidden && $0.alpha > 0.1 }
    }

    private func isTouchOnDock(_ touch: UITouch) -> Bool {
        guard let dockView = dockManager?.hostingController?.view,
              !dockView.isHidden, dockView.window != nil,
              let touchedView = touch.view else { return false }
        return touchedView === dockView || touchedView.isDescendant(of: dockView)
    }

    private func isInBottomBand(_ point: CGPoint, in window: UIWindow) -> Bool {
        let height = window.bounds.height
        guard height > 0 else { return false }
        let ratio = point.y / height
        return ratio >= Self.bandMinHeightRatio && ratio <= Self.bandMaxHeightRatio
    }

    private func triggerFeedback() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.prepare()
        generator.impactOccurred()
    }
}
