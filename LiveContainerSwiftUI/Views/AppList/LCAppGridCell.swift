//
//  LCAppGridCell.swift
//  LiveContainerSwiftUI
//
//  Home-screen style app icon cell: tap to launch, long press for the
//  full action menu that used to live on the app banner.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

private struct LCIconExportDocument: FileDocument {
    var data: Data

    static var readableContentTypes: [UTType] { [.png] }

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

enum LCAppGridCoordinateSpace {
    static let name = "lcAppGrid"
}

struct LCAppGridCell: View {
    @ObservedObject var model: LCAppModel
    let delegate: LCAppBannerDelegate
    let darkModeIcon: Bool
    let onCustomBackground: Bool
    let iconSize: CGFloat
    let onError: (String) -> Void
    let onUninstallRequest: (LCAppModel) -> Void
    // Watches for a drag continuing out of the context menu; nil when
    // this cell must not start that gesture (hidden apps, edit mode).
    var menuDragTracker: LCAppMenuDragTracker? = nil
    // Edit (rearrange) mode state, driven by the app list. Edit mode is
    // entered by long-pressing blank space on the home screen, not from
    // this menu.
    var isEditing: Bool = false
    var isDragging: Bool = false
    var dragOffset: CGSize = .zero
    var wigglePhase: Bool = false
    var onDragChanged: ((CGPoint) -> Void)? = nil
    var onDragEnded: (() -> Void)? = nil

    @State private var exportDocument = LCIconExportDocument(data: Data())
    @State private var exportFileName = "Icon"
    @State private var exportPresented = false

    private var icon: UIImage {
        model.appInfo.iconIsDarkIcon(darkModeIcon) ?? UIImage()
    }

    var body: some View {
        cellContent
            .offset(isDragging ? dragOffset : .zero)
            .scaleEffect(isDragging ? 1.12 : 1.0)
            .shadow(
                color: .black.opacity(isDragging ? 0.35 : 0),
                radius: isDragging ? 10 : 0,
                x: 0,
                y: isDragging ? 6 : 0
            )
            .zIndex(isDragging ? 1 : 0)
            .fileExporter(
                isPresented: $exportPresented,
                document: exportDocument,
                contentType: .png,
                defaultFilename: exportFileName
            ) { result in
                if case .failure(let error) = result {
                    onError(error.localizedDescription)
                }
            }
    }

    // Wiggle is derived from wall-clock time via TimelineView instead
    // of a repeatForever animation on a Bool: assigning an equal value
    // (even slots, whose phase matched the initial state) never
    // attached an animation, so half the icons sat still. 0.52s is
    // the full back-and-forth period (the old 0.13s autoreversing
    // ease covered a quarter of it); adjacent slots run half a cycle
    // apart. Paused outside edit mode / while dragging, where the
    // angle is pinned to 0.
    private var cellContent: some View {
        TimelineView(
            .animation(minimumInterval: 1.0 / 30.0, paused: !(isEditing && !isDragging))
        ) { context in
            cellBody(angle: wiggleAngle(at: context.date))
        }
    }

    private func wiggleAngle(at date: Date) -> Double {
        guard isEditing, !isDragging else {
            return 0
        }
        let phase = wigglePhase ? 0.0 : Double.pi
        let t = date.timeIntervalSinceReferenceDate
        return sin(t * 2 * Double.pi / 0.52 + phase) * 1.3
    }

    @ViewBuilder
    private func cellBody(angle: Double) -> some View {
        let content = VStack(spacing: 6) {
            iconView
            Text(model.displayName)
                .font(.system(size: 12))
                .foregroundColor(onCustomBackground ? .white : .primary)
                .shadow(color: .black.opacity(onCustomBackground ? 0.45 : 0), radius: 2, x: 0, y: 1)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .truncationMode(.tail)
                .frame(height: 30, alignment: .top)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        // No dynamic-color tile on the home screen: dynamic colors
        // only tint the source app cards. The grid stays plain
        // icon + name like the system home screen.
        // Rotate around the icon's center, not the cell's (the name
        // below would otherwise swing the icon off its slot).
        .rotationEffect(
            .degrees(angle),
            anchor: UnitPoint(x: 0.5, y: (iconSize / 2) / (iconSize + 36))
        )

        if isEditing {
            content.highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(LCAppGridCoordinateSpace.name))
                    .onChanged { value in
                        onDragChanged?(value.location)
                    }
                    .onEnded { _ in
                        onDragEnded?()
                    }
            )
        } else {
            // Tap stays on the whole cell (icon + name); the context
            // menu lives on the icon itself (see iconView), so its
            // preview lifts just the icon. Long-pressing the name no
            // longer opens the menu.
            content.onTapGesture {
                launch()
            }
        }
    }

    @ViewBuilder
    private var iconView: some View {
        if isEditing {
            IconImageView(icon: icon)
                .frame(width: iconSize, height: iconSize)
                .shadow(color: .black.opacity(onCustomBackground ? 0.25 : 0.12), radius: 3, x: 0, y: 2)
        } else {
            // UIKit context menu, not SwiftUI's: SwiftUI wraps
            // the preview in its own platter mask and offers no
            // way to shape it, so the lifted icon kept coming
            // up rounder than the grid icon — near-circular —
            // no matter what clip the preview view itself
            // carried (bare icon, outer clipShape, background
            // shape all tried). UIContextMenuInteraction lets
            // the targeted preview's visiblePath be the icon's
            // own rounded rect, so the platter follows the
            // icon silhouette exactly at any scale.
            LCIconContextMenuView(
                icon: icon,
                iconSize: iconSize,
                shadowOpacity: onCustomBackground ? 0.25 : 0.12,
                model: model,
                dragTracker: menuDragTracker,
                onTap: { launch() },
                menuProvider: { makeContextMenu() }
            )
            .frame(width: iconSize, height: iconSize)
        }
    }

    // MARK: - Context menu (same actions as the old banner menu)

    private func makeContextMenu() -> UIMenu {
        var children: [UIMenuElement] = []

        if model.uiContainers.count > 1 {
            let containerActions = model.uiContainers.map { container in
                UIAction(
                    title: container.name,
                    state: container == model.uiSelectedContainer ? .on : .off
                ) { _ in
                    model.uiSelectedContainer = container
                }
            }
            children.append(UIMenu(
                title: "Containers",
                options: .displayInline,
                children: containerActions
            ))
        }

        var actions: [UIMenuElement] = []
        actions.append(UIAction(
            title: "\("lc.sources.detail.version".loc) \(model.version)",
            image: UIImage(systemName: "info.circle"),
            attributes: .disabled
        ) { _ in })
        if !model.uiIsShared, model.uiSelectedContainer != nil {
            actions.append(UIAction(
                title: "lc.appBanner.openDataFolder".loc,
                image: UIImage(systemName: "folder")
            ) { _ in
                openDataFolder()
            })
        }

        if #available(iOS 16.0, *) {
            let shouldLaunchInMultitaskMode = model.shouldLaunchInMultitaskMode
            actions.append(UIAction(
                title: shouldLaunchInMultitaskMode
                    ? "lc.appBanner.run".loc
                    : "lc.appBanner.multitask".loc,
                image: UIImage(systemName: shouldLaunchInMultitaskMode ? "play.fill" : "macwindow.badge.plus")
            ) { _ in
                Task { await runApp(multitask: !shouldLaunchInMultitaskMode) }
            })
        }

        actions.append(UIMenu(
            title: "lc.appBanner.addToHomeScreen".loc,
            image: UIImage(systemName: "plus.app"),
            children: [
                UIAction(
                    title: "lc.appBanner.copyLaunchUrl".loc,
                    image: UIImage(systemName: "link")
                ) { _ in
                    copyLaunchUrl()
                },
                UIAction(
                    title: "lc.appBanner.saveAppIcon".loc,
                    image: UIImage(systemName: "square.and.arrow.down")
                ) { _ in
                    Task { await saveIcon() }
                },
                UIAction(
                    title: "lc.appBanner.createAppClip".loc,
                    image: UIImage(systemName: "appclip")
                ) { _ in
                    Task { await createAppClip() }
                },
            ]
        ))

        actions.append(UIAction(
            title: "lc.tabView.settings".loc,
            image: UIImage(systemName: "gear")
        ) { _ in
            openSettings()
        })

        if !model.uiIsShared {
            actions.append(UIAction(
                title: "lc.appBanner.uninstall".loc,
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { _ in
                onUninstallRequest(model)
            })
        }

        children.append(UIMenu(
            title: model.appInfo.relativeBundlePath ?? "",
            options: .displayInline,
            children: actions
        ))
        return UIMenu(children: children)
    }

    // MARK: - Actions (ported from LCAppBannerViewController)

    private func launch() {
        model.launchFromHomeScreen(onError: onError)
    }

    private func runApp(multitask: Bool? = nil) async {
        if model.appInfo.isLocked && !DataManager.shared.model.isHiddenAppUnlocked {
            do {
                if !(try await LCUtils.authenticateUser()) {
                    return
                }
            } catch {
                onError(error.localizedDescription)
                return
            }
        }

        do {
            try await model.runApp(multitask: multitask)
        } catch {
            onError(error.localizedDescription)
        }
    }

    private func openSettings() {
        delegate.openNavigationView(view: AnyView(LCAppSettingsView(model: model)))
    }

    private func openDataFolder() {
        guard let folderName = model.uiSelectedContainer?.folderName,
              let url = URL(string: "shareddocuments://\(LCPath.dataPath.path)/\(folderName)") else {
            return
        }
        UIApplication.shared.open(url)
    }

    private func copyLaunchUrl() {
        guard let relativeBundlePath = model.appInfo.relativeBundlePath else {
            return
        }

        if let folderName = model.uiSelectedContainer?.folderName {
            UIPasteboard.general.string = "livecontainer://livecontainer-launch?bundle-name=\(relativeBundlePath)&container-folder-name=\(folderName)"
        } else {
            UIPasteboard.general.string = "livecontainer://livecontainer-launch?bundle-name=\(relativeBundlePath)"
        }
    }

    private func createAppClip() async {
        guard let style = await delegate.promptForGeneratedIconStyle() else {
            return
        }

        do {
            guard let profile = model.appInfo.generateWebClipConfig(
                withContainerId: model.uiSelectedContainer?.folderName,
                iconStyle: style
            ) else {
                throw CocoaError(.propertyListWriteInvalid)
            }
            let data = try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
            delegate.installMdm(data: data)
        } catch {
            onError(error.localizedDescription)
        }
    }

    private func saveIcon() async {
        guard let style = await delegate.promptForGeneratedIconStyle() else {
            return
        }

        do {
            guard let image = model.appInfo.generateLiveContainerWrappedIcon(with: style),
                  let imageData = image.pngData() else {
                throw CocoaError(.fileWriteUnknown)
            }
            let displayName = model.displayName.replacingOccurrences(of: "/", with: "_")
            exportDocument = LCIconExportDocument(data: imageData)
            exportFileName = "\(displayName) Icon"
            // Let the icon style selector alert finish dismissing first,
            // otherwise the exporter presentation can be dropped.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                exportPresented = true
            }
        } catch {
            onError(error.localizedDescription)
        }
    }
}

/// Placeholder cell shown for hidden apps before authentication.
struct LCAppSkeletonGridCell: View {
    let iconSize: CGFloat

    var body: some View {
        VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: iconSize * IconImageView.cornerRadiusRatio)
                .fill(Color.gray.opacity(0.3))
                .frame(width: iconSize, height: iconSize)
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.gray.opacity(0.3))
                .frame(width: iconSize * 0.8, height: 12)
                .frame(height: 30, alignment: .top)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

/// Watches finger movement while an icon's context menu is open so a
/// long press can turn into a direct drag-reorder without lifting the
/// finger. The pan recognizer lives on the window rather than on the
/// icon cell: entering edit mode swaps the cell's view out, which would
/// tear down a recognizer hosted there and cancel the active touch.
/// Kept on the window, the same touch keeps reporting movement through
/// the whole drag.
final class LCAppMenuDragTracker: NSObject, ObservableObject, UIGestureRecognizerDelegate {
    private final class MenuSource {
        let app: LCAppModel
        weak var interaction: UIContextMenuInteraction?
        /// The icon's frame in window coordinates when its menu opened.
        /// A new touch elsewhere (for example tapping a menu item after
        /// lifting the first finger) must not continue this drag.
        let iconFrame: CGRect?

        init(app: LCAppModel, interaction: UIContextMenuInteraction) {
            self.app = app
            self.interaction = interaction
            if let view = interaction.view, let window = view.window {
                iconFrame = view.convert(view.bounds, to: window)
            } else {
                iconFrame = nil
            }
        }
    }

    private var panRecognizer: UIPanGestureRecognizer?
    private var source: MenuSource?
    private var isDraggingFromMenu = false

    /// Distance the finger must travel after the menu opens before the
    /// menu gives way to a drag.
    private let activationDistance: CGFloat = 12

    var canBeginDrag: ((LCAppModel) -> Bool)?
    /// All points are in window coordinates.
    var onDragBegan: ((LCAppModel, CGPoint) -> Void)?
    var onDragMoved: ((CGPoint) -> Void)?
    var onDragEnded: ((CGPoint) -> Void)?
    var onDragCancelled: (() -> Void)?

    func attach(to window: UIWindow) {
        if let panRecognizer, panRecognizer.view === window {
            return
        }
        if let panRecognizer {
            panRecognizer.view?.removeGestureRecognizer(panRecognizer)
        }
        let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        recognizer.minimumNumberOfTouches = 1
        recognizer.maximumNumberOfTouches = 1
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.delegate = self
        window.addGestureRecognizer(recognizer)
        panRecognizer = recognizer
    }

    func menuWillDisplay(for interaction: UIContextMenuInteraction, app: LCAppModel) {
        guard !isDraggingFromMenu else { return }
        if let source, source.interaction === interaction {
            // Repeated willDisplay for the same menu: keep the frame
            // captured when the original touch began on the icon.
            return
        }
        source = MenuSource(app: app, interaction: interaction)
    }

    func menuWillEnd(for interaction: UIContextMenuInteraction) {
        guard !isDraggingFromMenu,
              let source,
              source.interaction === interaction else {
            return
        }
        self.source = nil
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        let location = recognizer.location(in: nil)
        switch recognizer.state {
        case .began, .changed:
            if !isDraggingFromMenu {
                guard let source else { return }
                let translation = recognizer.translation(in: recognizer.view)
                guard translation.x * translation.x + translation.y * translation.y
                    >= activationDistance * activationDistance else {
                    return
                }
                // The touch that started this pan must be the one on
                // the menu's icon; otherwise it is a later touch (for
                // example on a menu item) and the menu source is stale.
                let touchDown = CGPoint(
                    x: location.x - translation.x,
                    y: location.y - translation.y
                )
                if let iconFrame = source.iconFrame,
                   !iconFrame.insetBy(dx: -4, dy: -4).contains(touchDown) {
                    self.source = nil
                    return
                }
                guard canBeginDrag?(source.app) ?? false else {
                    self.source = nil
                    return
                }
                isDraggingFromMenu = true
                source.interaction?.dismissMenu(animated: true)
                onDragBegan?(source.app, location)
            } else {
                onDragMoved?(location)
            }
        case .ended:
            if isDraggingFromMenu {
                isDraggingFromMenu = false
                source = nil
                onDragEnded?(location)
            } else {
                source = nil
            }
        case .cancelled, .failed:
            if isDraggingFromMenu {
                isDraggingFromMenu = false
                source = nil
                onDragCancelled?()
            } else {
                source = nil
            }
        default:
            break
        }
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

/// Grid icon with a UIKit context menu. The preview is the icon
/// at 1.25x (60pt -> 75pt, the home screen's modest lift; 1.8x
/// dwarfed the menu), and both the highlight and dismiss
/// targeted previews carry a visiblePath matching the icon's
/// own continuous rounded rect, so the system platter mask
/// follows the icon silhouette instead of imposing its rounder
/// default shape. Tap is handled here with a duration check so
/// a long press that opens the menu does not also launch.
private struct LCIconContextMenuView: UIViewRepresentable {
    let icon: UIImage
    let iconSize: CGFloat
    let shadowOpacity: Double
    let model: LCAppModel
    let dragTracker: LCAppMenuDragTracker?
    let onTap: () -> Void
    let menuProvider: () -> UIMenu

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> LCIconMenuUIView {
        let view = LCIconMenuUIView()
        view.coordinator = context.coordinator
        view.dragTracker = dragTracker
        view.onTap = onTap
        view.addInteraction(UIContextMenuInteraction(delegate: context.coordinator))
        update(view)
        return view
    }

    func updateUIView(_ view: LCIconMenuUIView, context: Context) {
        context.coordinator.parent = self
        view.dragTracker = dragTracker
        view.onTap = onTap
        update(view)
    }

    private func update(_ view: LCIconMenuUIView) {
        view.imageView.image = icon
        view.iconSize = iconSize
        view.layer.shadowOpacity = Float(shadowOpacity)
        view.setNeedsLayout()
    }

    final class Coordinator: NSObject, UIContextMenuInteractionDelegate {
        var parent: LCIconContextMenuView

        init(parent: LCIconContextMenuView) {
            self.parent = parent
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            configurationForMenuAtLocation location: CGPoint
        ) -> UIContextMenuConfiguration? {
            let icon = parent.icon
            let previewSize = parent.iconSize * 1.25
            return UIContextMenuConfiguration(
                identifier: nil,
                previewProvider: {
                    let imageView = UIImageView(image: icon)
                    imageView.contentMode = .scaleAspectFit
                    imageView.layer.cornerRadius = previewSize * IconImageView.cornerRadiusRatio
                    imageView.layer.cornerCurve = .continuous
                    imageView.clipsToBounds = true
                    let viewController = UIViewController()
                    viewController.view = imageView
                    viewController.preferredContentSize = CGSize(
                        width: previewSize,
                        height: previewSize
                    )
                    return viewController
                },
                actionProvider: { [weak self] _ in
                    self?.parent.menuProvider()
                }
            )
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            willDisplayMenuFor configuration: UIContextMenuConfiguration,
            animator: UIContextMenuInteractionAnimating?
        ) {
            parent.dragTracker?.menuWillDisplay(for: interaction, app: parent.model)
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            willEndFor configuration: UIContextMenuConfiguration,
            animator: UIContextMenuInteractionAnimating?
        ) {
            parent.dragTracker?.menuWillEnd(for: interaction)
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration
        ) -> UITargetedPreview? {
            targetedPreview(for: interaction)
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration
        ) -> UITargetedPreview? {
            targetedPreview(for: interaction)
        }

        private func targetedPreview(for interaction: UIContextMenuInteraction) -> UITargetedPreview? {
            guard let view = interaction.view else {
                return nil
            }
            let parameters = UIPreviewParameters()
            parameters.backgroundColor = .clear
            parameters.visiblePath = UIBezierPath(
                roundedRect: view.bounds,
                cornerRadius: view.bounds.width * IconImageView.cornerRadiusRatio
            )
            return UITargetedPreview(view: view, parameters: parameters)
        }
    }
}

private final class LCIconMenuUIView: UIView {
    let imageView = UIImageView()
    var iconSize: CGFloat = 60
    var onTap: (() -> Void)?
    weak var dragTracker: LCAppMenuDragTracker?
    // Keeps the delegate alive for the interaction's lifetime.
    var coordinator: LCIconContextMenuView.Coordinator?

    private var touchBeganAt: Date?
    private var touchBeganLocation: CGPoint = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleAspectFit
        imageView.layer.cornerCurve = .continuous
        imageView.clipsToBounds = true
        addSubview(imageView)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: 2)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let window {
            dragTracker?.attach(to: window)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
        imageView.layer.cornerRadius = bounds.width * IconImageView.cornerRadiusRatio
        layer.shadowPath = UIBezierPath(
            roundedRect: bounds,
            cornerRadius: bounds.width * IconImageView.cornerRadiusRatio
        ).cgPath
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        touchBeganAt = Date()
        touchBeganLocation = touches.first?.location(in: self) ?? .zero
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        guard let beganAt = touchBeganAt,
              Date().timeIntervalSince(beganAt) < 0.4,
              let location = touches.first?.location(in: self),
              hypot(location.x - touchBeganLocation.x, location.y - touchBeganLocation.y) < 10,
              bounds.contains(location) else {
            return
        }
        touchBeganAt = nil
        onTap?()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        touchBeganAt = nil
    }
}
