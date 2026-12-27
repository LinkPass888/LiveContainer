//
//  MultitaskRestoreButton.swift
//  LiveContainer
//
//  Host-side restore button for a maximized multitask window whose top bar
//  is hidden (collapsed dock). It reuses the user's floating return button
//  style (LCFloatingReturnButtonView + LCFloatingReturnPrefs) and lives in
//  the host window above the virtual windows, so guest scroll views and
//  remote scenes can never intercept it.
//

import SwiftUI
import UIKit

@available(iOS 16.0, *)
struct MultitaskRestoreButtonView: View {
    @AppStorage(LCFloatingReturnPrefs.styleKey, store: LCUtils.appGroupUserDefault)
    private var styleRaw = 0
    @AppStorage(LCFloatingReturnPrefs.appearanceKey, store: LCUtils.appGroupUserDefault)
    private var appearanceRaw = 0
    @AppStorage(LCFloatingReturnPrefs.scaleKey, store: LCUtils.appGroupUserDefault)
    private var scale = 1.0
    @AppStorage(LCFloatingReturnPrefs.rightSideKey, store: LCUtils.appGroupUserDefault)
    private var rightSide = true
    @AppStorage(LCFloatingReturnPrefs.capsuleWidthKey, store: LCUtils.appGroupUserDefault)
    private var capsuleWidth = 22.0
    @AppStorage(LCFloatingReturnPrefs.capsuleHeightKey, store: LCUtils.appGroupUserDefault)
    private var capsuleHeight = 66.0

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let style = LCFloatingReturnStyle.fromStoredRawValue(styleRaw)
        let appearance = LCFloatingReturnAppearance(rawValue: appearanceRaw) ?? .system
        LCFloatingReturnButtonView(
            style: style,
            scale: scale,
            rightSide: rightSide,
            capsuleWidth: capsuleWidth,
            capsuleHeight: capsuleHeight,
            iconSystemName: style == .circle ? "arrow.down.right.and.arrow.up.left" : nil
        )
        .environment(\.colorScheme, appearance.colorScheme ?? colorScheme)
    }
}

/// Owns the small hosting view that renders the restore button on the host
/// window. The view is exactly the button's frame, so every touch outside it
/// falls straight through to the multitask windows below.
@available(iOS 16.0, *)
final class MultitaskRestoreButtonController: NSObject, UIGestureRecognizerDelegate {

    static let enabledDefaultsKey = "LCShowMultitaskRestoreButton"

    private weak var dockManager: MultitaskDockManager?
    private weak var window: UIWindow?
    private let hostingController = UIHostingController(rootView: MultitaskRestoreButtonView())
    private lazy var panGesture = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
    private lazy var tapGesture = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))

    private var isButtonVisible = false
    private var isIdle = false
    private var isInteracting = false
    private var idleWorkItem: DispatchWorkItem?

    private struct Layout {
        let style: LCFloatingReturnStyle
        let size: CGSize
        let edgeMargin: CGFloat
        let rightSide: Bool
        let yRatio: Double
        let opacity: Double
        let idleOpacity: Double
    }

    init(dockManager: MultitaskDockManager, window: UIWindow) {
        self.dockManager = dockManager
        self.window = window
        super.init()

        let buttonView = hostingController.view!
        buttonView.backgroundColor = .clear
        buttonView.isOpaque = false
        buttonView.isHidden = true
        buttonView.isUserInteractionEnabled = true
        buttonView.autoresizingMask = []

        panGesture.delegate = self
        panGesture.maximumNumberOfTouches = 1
        panGesture.cancelsTouchesInView = true
        buttonView.addGestureRecognizer(panGesture)

        tapGesture.delegate = self
        tapGesture.cancelsTouchesInView = true
        buttonView.addGestureRecognizer(tapGesture)

        window.addSubview(buttonView)
    }

    func uninstall() {
        idleWorkItem?.cancel()
        idleWorkItem = nil
        isButtonVisible = false
        hostingController.view.removeFromSuperview()
    }

    /// Whether a touch belongs to the restore button. Used by the edge
    /// gesture layers so dragging the button never also switches running apps
    /// or wakes the hidden dock.
    func contains(touch: UITouch) -> Bool {
        let buttonView = hostingController.view!
        guard isButtonVisible, !buttonView.isHidden, buttonView.window != nil else { return false }
        let point = touch.location(in: buttonView)
        return buttonView.bounds.contains(point)
    }

    // MARK: - Visibility

    private var isEnabled: Bool {
        let defaults = LCUtils.appGroupUserDefault
        return defaults.object(forKey: Self.enabledDefaultsKey) == nil
            ? true
            : defaults.bool(forKey: Self.enabledDefaultsKey)
    }

    func refreshVisibility() {
        guard isEnabled else {
            hide()
            return
        }
        let shouldShow: Bool
        if let dockManager = dockManager,
           dockManager.isCollapsed,
           let frontmost = frontmostWindowView(),
           let decoratedVC = frontmost._viewDelegate() as? DecoratedAppSceneViewController,
           decoratedVC.isMaximized {
            shouldShow = true
        } else {
            shouldShow = false
        }

        if shouldShow {
            showIfNeeded()
        } else {
            hide()
        }
    }

    func hideTemporarily() {
        hide()
    }

    private func showIfNeeded() {
        guard let window = window else { return }
        let buttonView = hostingController.view!
        if buttonView.window !== window {
            window.addSubview(buttonView)
        }
        let wasVisible = isButtonVisible && !buttonView.isHidden
        if !wasVisible {
            isIdle = false
            isButtonVisible = true
            updateFrame(animated: false)
            applyAlpha(animated: false)
            buttonView.isHidden = false
            scheduleIdle()
        } else {
            updateFrame(animated: false)
        }
        window.bringSubviewToFront(buttonView)
    }

    private func hide() {
        idleWorkItem?.cancel()
        idleWorkItem = nil
        isIdle = false
        isButtonVisible = false
        hostingController.view.isHidden = true
    }

    // MARK: - Preferences / layout

    func preferencesDidChange() {
        if !isEnabled {
            hide()
            return
        }
        guard !isInteracting else { return }
        if isButtonVisible {
            updateFrame(animated: false)
            applyAlpha(animated: false)
        } else {
            refreshVisibility()
        }
    }

    func windowGeometryDidChange() {
        guard isButtonVisible else { return }
        updateFrame(animated: false)
        refreshVisibility()
    }

    private func doublePref(_ key: String, fallback: Double) -> Double {
        let defaults = LCUtils.appGroupUserDefault
        return defaults.object(forKey: key) == nil ? fallback : defaults.double(forKey: key)
    }

    private func boolPref(_ key: String, fallback: Bool) -> Bool {
        let defaults = LCUtils.appGroupUserDefault
        return defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
    }

    private func intPref(_ key: String, fallback: Int) -> Int {
        let defaults = LCUtils.appGroupUserDefault
        return defaults.object(forKey: key) == nil ? fallback : defaults.integer(forKey: key)
    }

    private func currentLayout() -> Layout {
        let style = LCFloatingReturnStyle.fromStoredRawValue(
            intPref(LCFloatingReturnPrefs.styleKey, fallback: 0))
        let scale = doublePref(LCFloatingReturnPrefs.scaleKey, fallback: 1.0)
        let capsuleWidth = doublePref(LCFloatingReturnPrefs.capsuleWidthKey, fallback: 22.0)
        let capsuleHeight = doublePref(LCFloatingReturnPrefs.capsuleHeightKey, fallback: 66.0)
        let storedMargin = doublePref(LCFloatingReturnPrefs.edgeMarginKey, fallback: -1.0)
        return Layout(
            style: style,
            size: style.size(scale: scale,
                             capsuleWidth: capsuleWidth,
                             capsuleHeight: capsuleHeight),
            edgeMargin: style.effectiveEdgeMargin(stored: storedMargin),
            rightSide: boolPref(LCFloatingReturnPrefs.rightSideKey, fallback: true),
            yRatio: doublePref(LCFloatingReturnPrefs.yRatioKey, fallback: 0.48),
            opacity: doublePref(LCFloatingReturnPrefs.opacityKey, fallback: 0.78),
            idleOpacity: doublePref(LCFloatingReturnPrefs.idleOpacityKey, fallback: 0.35)
        )
    }

    private func frame(for layout: Layout, in bounds: CGRect) -> CGRect {
        guard bounds.width > 0, bounds.height > 0 else { return .zero }
        let safe = window?.safeAreaInsets ?? .zero
        let x = layout.rightSide
            ? bounds.width - layout.size.width / 2 - layout.edgeMargin
            : layout.size.width / 2 + layout.edgeMargin
        let minY = bounds.minY + safe.top + layout.size.height / 2 + 12
        let maxY = max(minY, bounds.maxY - safe.bottom - layout.size.height / 2 - 12)
        let y = min(max(bounds.minY + bounds.height * CGFloat(layout.yRatio), minY), maxY)
        let centerX = bounds.minX + x
        return CGRect(x: centerX - layout.size.width / 2,
                      y: y - layout.size.height / 2,
                      width: layout.size.width,
                      height: layout.size.height)
    }

    private func updateFrame(animated: Bool) {
        guard let window = window else { return }
        let target = frame(for: currentLayout(), in: window.bounds)
        let buttonView = hostingController.view!
        if animated {
            UIView.animate(withDuration: 0.3, delay: 0,
                           usingSpringWithDamping: 0.82, initialSpringVelocity: 0,
                           options: [.curveEaseOut, .beginFromCurrentState]) {
                buttonView.frame = target
            }
        } else {
            buttonView.frame = target
        }
    }

    private func applyAlpha(animated: Bool) {
        let layout = currentLayout()
        let target = CGFloat(isIdle ? min(layout.opacity, layout.idleOpacity) : layout.opacity)
        let buttonView = hostingController.view!
        if animated {
            UIView.animate(withDuration: 0.25, delay: 0,
                           options: [.curveEaseInOut, .beginFromCurrentState]) {
                buttonView.alpha = target
            }
        } else {
            buttonView.alpha = target
        }
    }

    // MARK: - Idle fade

    private func scheduleIdle() {
        idleWorkItem?.cancel()
        guard isButtonVisible else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self = self, self.isButtonVisible, !self.isInteracting else { return }
            self.isIdle = true
            self.applyAlpha(animated: true)
        }
        idleWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: item)
    }

    private func wakeFromIdle() {
        idleWorkItem?.cancel()
        idleWorkItem = nil
        if isIdle {
            isIdle = false
            applyAlpha(animated: true)
        }
    }

    // MARK: - Gestures

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldReceive touch: UITouch) -> Bool {
        if isButtonVisible { wakeFromIdle() }
        return true
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let window = window else { return }
        let buttonView = hostingController.view!
        switch gesture.state {
        case .began:
            isInteracting = true
            idleWorkItem?.cancel()
            idleWorkItem = nil
            if isIdle {
                isIdle = false
                applyAlpha(animated: true)
            }
        case .changed:
            let translation = gesture.translation(in: window)
            gesture.setTranslation(.zero, in: window)
            let layout = currentLayout()
            let bounds = window.bounds
            let safe = window.safeAreaInsets
            let halfWidth = layout.size.width / 2
            let halfHeight = layout.size.height / 2
            var center = CGPoint(x: buttonView.center.x + translation.x,
                                 y: buttonView.center.y + translation.y)
            center.x = min(max(center.x, bounds.minX + halfWidth), bounds.maxX - halfWidth)
            let minY = bounds.minY + safe.top + halfHeight + 12
            let maxY = max(minY, bounds.maxY - safe.bottom - halfHeight - 12)
            center.y = min(max(center.y, minY), maxY)
            buttonView.center = center
        case .ended, .cancelled:
            snapToEdge(animated: true)
        case .failed:
            isInteracting = false
            scheduleIdle()
        default:
            break
        }
    }

    private func snapToEdge(animated: Bool) {
        guard let window = window else {
            isInteracting = false
            return
        }
        let buttonView = hostingController.view!
        let bounds = window.bounds
        guard bounds.width > 0, bounds.height > 0 else {
            isInteracting = false
            return
        }
        let layout = currentLayout()
        let safe = window.safeAreaInsets
        let minY = bounds.minY + safe.top + layout.size.height / 2 + 12
        let maxY = max(minY, bounds.maxY - safe.bottom - layout.size.height / 2 - 12)
        let centerY = min(max(buttonView.center.y, minY), maxY)
        let rightSide = buttonView.center.x >= bounds.midX
        let yRatio = min(0.92, max(0.08, Double((centerY - bounds.minY) / bounds.height)))

        let defaults = LCUtils.appGroupUserDefault
        defaults.set(rightSide, forKey: LCFloatingReturnPrefs.rightSideKey)
        defaults.set(yRatio, forKey: LCFloatingReturnPrefs.yRatioKey)

        // Keep the released vertical position as the animation start.
        buttonView.center = CGPoint(x: buttonView.center.x, y: centerY)
        let target = frame(for: currentLayout(), in: bounds)
        let finish = { [weak self] in
            self?.isInteracting = false
            self?.scheduleIdle()
        }
        if animated {
            UIView.animate(withDuration: 0.3, delay: 0,
                           usingSpringWithDamping: 0.82, initialSpringVelocity: 0,
                           options: [.curveEaseOut, .beginFromCurrentState],
                           animations: {
                buttonView.frame = target
            }, completion: { _ in
                finish()
            })
        } else {
            buttonView.frame = target
            finish()
        }
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        wakeFromIdle()
        guard let frontmost = frontmostWindowView(),
              let decoratedVC = frontmost._viewDelegate() as? DecoratedAppSceneViewController else {
            return
        }
        let feedback = UIImpactFeedbackGenerator(style: .light)
        feedback.prepare()
        feedback.impactOccurred()
        decoratedVC.maximizeWindow()
        refreshVisibility()
        scheduleIdle()
    }

    // MARK: - Helpers

    private func frontmostWindowView() -> UIView? {
        guard let dockManager = dockManager else { return nil }
        return dockManager.windowHostingView.subviews.last { !$0.isHidden && $0.alpha > 0.1 }
    }
}
