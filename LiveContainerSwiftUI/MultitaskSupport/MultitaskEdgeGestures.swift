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
//
//  The recognizer stays undecided until one of the actions is confirmed, so
//  taps and vertical scrolling (including dragging a scroll bar along the
//  right edge) are never interrupted. Once an action is confirmed the
//  recognizer becomes active with cancelsTouchesInView, which stops the guest
//  from scrolling while the window maximizes/restores or switches apps.
//

import UIKit

@available(iOS 16.0, *)
final class MultitaskEdgeGestureController: NSObject, UIGestureRecognizerDelegate {

    static let enabledDefaultsKey = "LCEnableMultitaskEdgeGestures"
    /// Height band (ratio of the window height) reserved for switching
    /// running apps. Also used by MultitaskDockManager so its own right-edge
    /// dock-reveal gesture stays out of this band.
    static let appSwitchBandMinHeightRatio: CGFloat = 0.83
    static let appSwitchBandMaxHeightRatio: CGFloat = 0.98

    private static let edgeBandWidth: CGFloat = 28
    private static let diagonalThreshold: CGFloat = 24
    private static let inwardThreshold: CGFloat = 24
    private static let outwardDistanceThreshold: CGFloat = 12
    private static let outwardDistanceFallbackThreshold: CGFloat = 20
    private static let outwardVelocityThreshold: CGFloat = 300

    static func isInAppSwitchBand(_ point: CGPoint, in bounds: CGRect) -> Bool {
        guard bounds.height > 0 else { return false }
        let ratio = point.y / bounds.height
        return ratio >= appSwitchBandMinHeightRatio && ratio <= appSwitchBandMaxHeightRatio
    }

    static func isDiagonalSwipe(dx: CGFloat, dy: CGFloat) -> Bool {
        let absDx = abs(dx), absDy = abs(dy)
        guard absDx > diagonalThreshold, absDy > diagonalThreshold else { return false }
        let ratio = absDy / absDx
        return ratio >= 0.5 && ratio <= 2.0
    }

    private weak var dockManager: MultitaskDockManager?
    private weak var attachedWindow: UIWindow?
    private var rightEdgePan: MultitaskEdgePanGestureRecognizer?

    init(dockManager: MultitaskDockManager) {
        self.dockManager = dockManager
        super.init()
    }

    // MARK: - Installation

    func install(on window: UIWindow) {
        if attachedWindow === window, rightEdgePan?.view === window {
            return
        }
        uninstall()
        let right = MultitaskEdgePanGestureRecognizer(target: nil, action: nil)
        right.cancelsTouchesInView = true
        right.delaysTouchesBegan = false
        right.delaysTouchesEnded = false
        right.delegate = self
        right.onSwipeRecognized = { [weak self] translation, velocity, startPoint in
            self?.handleRightEdgeSwipe(translation: translation,
                                       velocity: velocity,
                                       startPoint: startPoint) ?? false
        }
        window.addGestureRecognizer(right)
        rightEdgePan = right
        attachedWindow = window
    }

    func uninstall() {
        if let right = rightEdgePan { right.view?.removeGestureRecognizer(right) }
        rightEdgePan = nil
        attachedWindow = nil
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let window = attachedWindow, touch.type == .direct, !isTouchOnDock(touch) else { return false }
        if dockManager?.isTouchOnRestoreButton(touch) == true { return false }
        let location = touch.location(in: window)
        let bounds = window.bounds
        guard bounds.width > 0, bounds.height > 0 else { return false }
        if gestureRecognizer === rightEdgePan {
            // The swipe has to start at the right edge; diagonal swipes are
            // accepted at any height, horizontal ones only inside the bottom
            // band once the swipe is recognized.
            return location.x >= bounds.width - Self.edgeBandWidth
        }
        return false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // Do not block other host gestures; the guest's own scroll / back
        // gestures run in LiveProcess and stay untouched until this
        // recognizer actually triggers an action.
        return true
    }

    // MARK: - Right Edge

    @discardableResult
    private func handleRightEdgeSwipe(translation: CGPoint, velocity: CGPoint, startPoint: CGPoint) -> Bool {
        guard let window = attachedWindow else { return false }
        let dx = translation.x
        let dy = translation.y
        let absDx = abs(dx), absDy = abs(dy)

        // 1. Diagonal swipe anywhere on the right edge: toggle maximize.
        //    Checked first so an ambiguous swipe stays a single action.
        if Self.isDiagonalSwipe(dx: dx, dy: dy) {
            triggerFeedback()
            toggleFrontmostWindowMaximize()
            return true
        }

        // 2. Horizontal swipes: bottom band only, with 2+ running apps.
        guard let dockManager = dockManager, dockManager.apps.count >= 2 else { return false }
        guard Self.isInAppSwitchBand(startPoint, in: window.bounds) else { return false }

        if dx <= -Self.inwardThreshold, absDx > absDy * 1.5 {
            // Swipe left (inward) -> previous running app.
            triggerFeedback()
            switchRunningApp(step: -1)
            return true
        } else if dx > 0, absDx > absDy * 0.9,
                  dx > Self.outwardDistanceFallbackThreshold ||
                  (dx > Self.outwardDistanceThreshold && velocity.x >= Self.outwardVelocityThreshold) {
            // Swipe right (outward) -> next running app.
            triggerFeedback()
            switchRunningApp(step: 1)
            return true
        }
        return false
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

    private func triggerFeedback() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.prepare()
        generator.impactOccurred()
    }
}

// MARK: - Recognizer

/// Right-edge swipe recognizer that only becomes active once the swipe is
/// unambiguously one of our actions. Unlike UIPanGestureRecognizer it stays
/// in `.possible` while the finger moves vertically, so it never steals
/// touches from a guest scroll view / scroll bar; when it does recognize,
/// UIKit cancels the touches in the view so the guest stops scrolling.
final class MultitaskEdgePanGestureRecognizer: UIGestureRecognizer {

    /// `(translation, velocity, startPoint)` in the recognizer's view
    /// coordinates. Return true to activate the gesture for this swipe.
    var onSwipeRecognized: ((CGPoint, CGPoint, CGPoint) -> Bool)?

    private(set) var translation: CGPoint = .zero
    private(set) var velocity: CGPoint = .zero
    private(set) var startPoint: CGPoint = .zero

    private weak var trackedTouch: UITouch?
    private var lastLocation: CGPoint = .zero
    private var lastTimestamp: TimeInterval = 0

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard state == .possible, trackedTouch == nil,
              touches.count == 1, let touch = touches.first else { return }
        trackedTouch = touch
        startPoint = touch.location(in: view)
        lastLocation = startPoint
        lastTimestamp = touch.timestamp
        translation = .zero
        velocity = .zero
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        let location = touch.location(in: view)
        translation = CGPoint(x: location.x - startPoint.x, y: location.y - startPoint.y)
        let dt = touch.timestamp - lastTimestamp
        if dt > 0.001 {
            velocity = CGPoint(x: (location.x - lastLocation.x) / dt,
                               y: (location.y - lastLocation.y) / dt)
        }
        lastLocation = location
        lastTimestamp = touch.timestamp

        guard state == .possible else {
            if state == .began { state = .changed }
            return
        }
        if onSwipeRecognized?(translation, velocity, startPoint) == true {
            state = .began
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        if let touch = trackedTouch, !touches.contains(touch) { return }
        if state == .began || state == .changed {
            state = .ended
        } else if state == .possible {
            state = .failed
        }
        trackedTouch = nil
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        if let touch = trackedTouch, !touches.contains(touch) { return }
        if state == .began || state == .changed {
            state = .cancelled
        } else if state == .possible {
            state = .failed
        }
        trackedTouch = nil
    }

    override func reset() {
        super.reset()
        trackedTouch = nil
        translation = .zero
        velocity = .zero
        startPoint = .zero
        lastLocation = .zero
        lastTimestamp = 0
    }
}
