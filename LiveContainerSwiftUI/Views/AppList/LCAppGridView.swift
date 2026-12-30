//
//  LCAppGridView.swift
//  LiveContainerSwiftUI
//
//  Native UIKit UICollectionView home grid, modelled after upstream
//  LiveContainer's LCAppGridView: a compositional-layout collection
//  view with native drag-and-drop reordering and UIKit context menus.
//  The fork's customizations are kept: clear background over the
//  custom wallpaper, transparent icon-and-badge context-menu preview
//  (clear background, visiblePath union of the icon's continuous
//  rounded corners and the status badge circles, 1.25x zoom preview
//  so no system platter appears), dark icons, column setting and icon
//  sizes, bottom-right status badges (shared, JIT, 32-bit, locked;
//  grouped with the icon in a transparent previewContainer so
//  context-menu and drag previews include them), pending-install
//  progress placeholder, hidden-app skeleton section, full app action
//  menu and the LCCustomSortOrder layout persistence (empty slots
//  ignored).
//

import Combine
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - State passed from SwiftUI

enum LCAppGridProgress {
    case indeterminate
    case value(Float)
}

enum LCAppGridItem: Equatable {
    case app(LCAppModel)
    case pending(UUID)
    case skeleton
}

struct LCAppGridState {
    var apps: [LCAppModel] = []
    var hiddenApps: [LCAppModel] = []
    var showHiddenSection: Bool = false
    var hiddenUnlocked: Bool = false
    var hiddenSkeletonCount: Int = 0
    var placeholder: PendingInstall? = nil
    var overlayTarget: LCAppModel? = nil
    var pendingPhase: PendingInstall.Phase? = nil
    var pendingProgress: Float? = nil
    var footerText: String = ""
    var darkIcon: Bool = false
    var columns: Int = LCAppGridLayout.defaultColumns
    var hasCustomBackground: Bool = false
    var isEditing: Bool = false
    var canEditLayout: Bool = false
}

struct LCAppGridCallbacks {
    var menu: (LCAppModel) -> UIMenu = { _ in UIMenu() }
    var launch: (LCAppModel) -> Void = { _ in }
    var unlockHidden: () -> Void = {}
    var requestEdit: () -> Void = {}
    var exitEdit: () -> Void = {}
    var reorder: ([LCAppModel]) -> Void = { _ in }
    var cancelDownload: () -> Void = {}
    var openDroppedURL: (URL) -> Void = { _ in }
}

// MARK: - SwiftUI bridge

struct LCAppGridHost: UIViewControllerRepresentable {
    let state: LCAppGridState
    let callbacks: LCAppGridCallbacks

    func makeUIViewController(context: Context) -> LCAppGridViewController {
        let controller = LCAppGridViewController()
        controller.grid.callbacks = callbacks
        controller.grid.display(state)
        return controller
    }

    func updateUIViewController(_ uiViewController: LCAppGridViewController, context: Context) {
        uiViewController.grid.callbacks = callbacks
        uiViewController.grid.display(state)
    }
}

final class LCAppGridViewController: UIViewController {
    let grid = LCAppGrid()

    override func loadView() {
        view = grid.collection
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        attachScrollView()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        attachScrollView()
    }

    private func attachScrollView() {
        // Lets the SwiftUI navigation bar collapse its large title and
        // hide the search bar while the grid scrolls.
        navigationController?.setContentScrollView(grid.collection, for: .top)
    }
}

// MARK: - Collection view controller role (data source, delegate, drag & drop)

@MainActor
final class LCAppGrid: NSObject, UICollectionViewDataSource, UICollectionViewDelegate,
                      UICollectionViewDragDelegate, UICollectionViewDropDelegate,
                      UIGestureRecognizerDelegate {
    private static let iconReuseIdentifier = "icon"
    private static let pendingReuseIdentifier = "pending"
    private static let skeletonReuseIdentifier = "skeleton"
    private static let headerReuseIdentifier = "header"
    private static let footerReuseIdentifier = "footer"

    var callbacks = LCAppGridCallbacks()

    private(set) var collection: UICollectionView! = nil
    private var state = LCAppGridState()
    private var sections: [[LCAppGridItem]] = [[]]
    private var editingLayout = false
    private var lastScrolledPendingId: UUID?

    override init() {
        super.init()
        let inset = LCAppGridLayout.horizontalInset
        let counter = NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(72)),
            elementKind: UICollectionView.elementKindSectionFooter,
            alignment: .bottom
        )
        counter.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: inset, bottom: 0, trailing: inset)
        let configuration = UICollectionViewCompositionalLayoutConfiguration()
        configuration.boundarySupplementaryItems = [counter]
        let layout = UICollectionViewCompositionalLayout(sectionProvider: { [weak self] index, _ in
            self?.makeSection(index)
        }, configuration: configuration)

        let collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.keyboardDismissMode = .onDrag
        collectionView.contentInsetAdjustmentBehavior = .always
        // Blank area below the grid: long-press enters edit mode, tap
        // while editing leaves it (matches the old 72pt blank spacer).
        collectionView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: 72, right: 0)
        collectionView.register(LCAppIconCell.self, forCellWithReuseIdentifier: LCAppGrid.iconReuseIdentifier)
        collectionView.register(LCAppPendingCell.self, forCellWithReuseIdentifier: LCAppGrid.pendingReuseIdentifier)
        collectionView.register(LCAppSkeletonCell.self, forCellWithReuseIdentifier: LCAppGrid.skeletonReuseIdentifier)
        collectionView.register(LCAppGridHeaderView.self,
                                forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
                                withReuseIdentifier: LCAppGrid.headerReuseIdentifier)
        collectionView.register(LCAppGridFooterView.self,
                                forSupplementaryViewOfKind: UICollectionView.elementKindSectionFooter,
                                withReuseIdentifier: LCAppGrid.footerReuseIdentifier)
        collection = collectionView
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.dragInteractionEnabled = false

        let hold = UILongPressGestureRecognizer(target: self, action: #selector(holdBackground(_:)))
        hold.minimumPressDuration = 0.45
        hold.allowableMovement = 12
        hold.delegate = self
        collectionView.addGestureRecognizer(hold)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapBackground))
        tap.delegate = self
        collectionView.addGestureRecognizer(tap)
    }

    // MARK: Display / diffing

    func display(_ newState: LCAppGridState) {
        let previous = state
        let previousSections = sections
        let nextSections = makeSections(from: newState)
        let previousColumns = LCAppGridLayout.clampedColumns(previous.columns)
        let nextColumns = LCAppGridLayout.clampedColumns(newState.columns)
        let columnsChanged = previousColumns != nextColumns
        let appearanceChanged = newState.darkIcon != previous.darkIcon
            || newState.hasCustomBackground != previous.hasCustomBackground
            || newState.footerText != previous.footerText
        let placeholderContentChanged = newState.placeholder?.id != previous.placeholder?.id
            || newState.placeholder?.name != previous.placeholder?.name
            || newState.placeholder?.iconURL != previous.placeholder?.iconURL
        let sectionsChanged = nextSections != sections
        let structureChanged = sectionsChanged || columnsChanged || appearanceChanged || placeholderContentChanged
        let editingChanged = newState.isEditing != editingLayout

        state = newState
        collection.dragInteractionEnabled = newState.canEditLayout

        if editingChanged {
            editingLayout = newState.isEditing
            applyEditingState()
        }

        if structureChanged {
            let canAnimate = collection.window != nil
                && !UIAccessibility.isReduceMotionEnabled
                && !columnsChanged
                && !appearanceChanged
                && !placeholderContentChanged
                && sectionsChanged
                && !(previousSections.count == 1 && previousSections[0].isEmpty)
            if canAnimate {
                collection.layoutIfNeeded()
                collection.performBatchUpdates({
                    sections = nextSections
                    if nextSections.count > previousSections.count {
                        collection.insertSections(IndexSet(integersIn: previousSections.count..<nextSections.count))
                    } else if nextSections.count < previousSections.count {
                        collection.deleteSections(IndexSet(integersIn: nextSections.count..<previousSections.count))
                    }
                    for section in 0..<min(previousSections.count, nextSections.count) {
                        for change in nextSections[section].difference(from: previousSections[section]) {
                            switch change {
                            case .remove(let index, _, _):
                                collection.deleteItems(at: [IndexPath(item: index, section: section)])
                            case .insert(let index, _, _):
                                collection.insertItems(at: [IndexPath(item: index, section: section)])
                            }
                        }
                    }
                }, completion: { [weak self] _ in
                    self?.refreshVisibleCells()
                })
            } else {
                sections = nextSections
                collection.collectionViewLayout.invalidateLayout()
                collection.reloadData()
            }
        } else {
            refreshVisibleCells()
        }

        if let placeholder = newState.placeholder, placeholder.id != lastScrolledPendingId {
            lastScrolledPendingId = placeholder.id
            scrollToPendingPlaceholder()
        } else if newState.placeholder == nil {
            lastScrolledPendingId = nil
        }
    }

    private func makeSections(from state: LCAppGridState) -> [[LCAppGridItem]] {
        var main = state.apps.map { LCAppGridItem.app($0) }
        if let placeholder = state.placeholder {
            main.append(.pending(placeholder.id))
        }
        var result: [[LCAppGridItem]] = [main]
        if state.showHiddenSection {
            if state.hiddenUnlocked {
                result.append(state.hiddenApps.map { LCAppGridItem.app($0) })
            } else {
                result.append(Array(repeating: LCAppGridItem.skeleton, count: state.hiddenSkeletonCount))
            }
        }
        return result
    }

    private func makeSection(_ index: Int) -> NSCollectionLayoutSection {
        let columns = LCAppGridLayout.clampedColumns(state.columns)
        let rowHeight = LCAppGridLayout.cellHeight(columns: columns)
        let spacing = LCAppGridLayout.columnSpacing(columns: columns)
        let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(rowHeight))
        let item = NSCollectionLayoutItem(layoutSize: size)
        let row = NSCollectionLayoutGroup.horizontal(layoutSize: size, subitem: item, count: columns)
        if #available(iOS 16.0, *) {
            row.interItemSpacing = .fixed(spacing)
        }
        let section = NSCollectionLayoutSection(group: row)
        let inset = LCAppGridLayout.horizontalInset
        if index == 0 {
            section.contentInsets = NSDirectionalEdgeInsets(top: LCAppGridLayout.topPadding, leading: inset, bottom: 0, trailing: inset)
        } else {
            section.contentInsets = NSDirectionalEdgeInsets(top: LCAppGridLayout.hiddenSectionTopPadding, leading: inset, bottom: 0, trailing: inset)
            section.boundarySupplementaryItems = [NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(LCAppGridLayout.hiddenHeaderHeight)),
                elementKind: UICollectionView.elementKindSectionHeader,
                alignment: .top
            )]
        }
        return section
    }

    private func refreshVisibleCells() {
        for cell in collection.visibleCells {
            guard let indexPath = collection.indexPath(for: cell) else { continue }
            configureVisibleCell(cell, at: indexPath)
        }
    }

    private func configureVisibleCell(_ cell: UICollectionViewCell, at indexPath: IndexPath) {
        if let appCell = cell as? LCAppIconCell {
            appCell.setEditingLayout(editingLayout && indexPath.section == 0)
            if let model = model(at: indexPath), model === state.overlayTarget {
                appCell.setOverlayProgress(currentProgress())
            } else {
                appCell.setOverlayProgress(nil)
            }
        } else if let pendingCell = cell as? LCAppPendingCell {
            pendingCell.setOverlayProgress(currentProgress())
        }
    }

    private func applyEditingState() {
        for cell in collection.visibleCells {
            guard let indexPath = collection.indexPath(for: cell) else { continue }
            if let appCell = cell as? LCAppIconCell {
                appCell.setEditingLayout(editingLayout && indexPath.section == 0)
            }
        }
    }

    private func currentProgress() -> LCAppGridProgress? {
        guard state.pendingPhase != nil else { return nil }
        if let value = state.pendingProgress {
            return .value(value)
        }
        return .indeterminate
    }

    private func scrollToPendingPlaceholder() {
        guard let placeholder = state.placeholder, state.overlayTarget == nil else { return }
        let item = state.apps.count
        guard item < (sections.first?.count ?? 0) else { return }
        let indexPath = IndexPath(item: item, section: 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self,
                  self.state.placeholder?.id == placeholder.id,
                  self.state.overlayTarget == nil,
                  indexPath.item < (self.sections.first?.count ?? 0) else { return }
            self.collection.scrollToItem(at: indexPath, at: .centeredVertically, animated: true)
        }
    }

    // MARK: Data source

    func numberOfSections(in collectionView: UICollectionView) -> Int {
        sections.count
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        guard sections.indices.contains(section) else { return 0 }
        return sections[section].count
    }

    private func item(at indexPath: IndexPath) -> LCAppGridItem? {
        guard sections.indices.contains(indexPath.section),
              sections[indexPath.section].indices.contains(indexPath.item) else { return nil }
        return sections[indexPath.section][indexPath.item]
    }

    private func model(at indexPath: IndexPath) -> LCAppModel? {
        guard case .app(let model)? = item(at: indexPath) else { return nil }
        return model
    }

    private func currentIconSide() -> CGFloat {
        LCAppGridLayout.iconSide(columns: LCAppGridLayout.clampedColumns(state.columns))
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let item = item(at: indexPath) else {
            return collectionView.dequeueReusableCell(withReuseIdentifier: LCAppGrid.skeletonReuseIdentifier, for: indexPath)
        }
        switch item {
        case .app(let model):
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: LCAppGrid.iconReuseIdentifier, for: indexPath) as! LCAppIconCell
            cell.configure(model: model, darkIcon: state.darkIcon, onCustomBackground: state.hasCustomBackground, iconSide: currentIconSide())
            cell.setEditingLayout(editingLayout && indexPath.section == 0)
            if model === state.overlayTarget {
                cell.setOverlayProgress(currentProgress())
            } else {
                cell.setOverlayProgress(nil)
            }
            return cell
        case .pending(let id):
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: LCAppGrid.pendingReuseIdentifier, for: indexPath) as! LCAppPendingCell
            if let placeholder = state.placeholder, placeholder.id == id {
                cell.configure(placeholder: placeholder, progress: currentProgress(), onCustomBackground: state.hasCustomBackground, iconSide: currentIconSide())
            }
            return cell
        case .skeleton:
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: LCAppGrid.skeletonReuseIdentifier, for: indexPath) as! LCAppSkeletonCell
            cell.iconSide = currentIconSide()
            cell.setNeedsLayout()
            return cell
        }
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String,
                        at indexPath: IndexPath) -> UICollectionReusableView {
        if kind == UICollectionView.elementKindSectionHeader {
            let view = collectionView.dequeueReusableSupplementaryView(
                ofKind: kind, withReuseIdentifier: LCAppGrid.headerReuseIdentifier, for: indexPath
            ) as! LCAppGridHeaderView
            view.configure("lc.appList.hiddenApps".loc, onCustomBackground: state.hasCustomBackground)
            return view
        }
        let view = collectionView.dequeueReusableSupplementaryView(
            ofKind: kind, withReuseIdentifier: LCAppGrid.footerReuseIdentifier, for: indexPath
        ) as! LCAppGridFooterView
        view.configure(state.footerText, onCustomBackground: state.hasCustomBackground)
        view.onTripleTap = { [weak self] in
            self?.callbacks.unlockHidden()
        }
        return view
    }

    // MARK: Selection

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard !editingLayout, let item = item(at: indexPath) else { return }
        switch item {
        case .app(let model):
            guard model !== state.overlayTarget else { return }
            callbacks.launch(model)
        case .skeleton:
            callbacks.unlockHidden()
        case .pending:
            break
        }
    }

    // MARK: Context menus

    func collectionView(_ collectionView: UICollectionView,
                        contextMenuConfigurationForItemAt indexPath: IndexPath,
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard !editingLayout, let item = item(at: indexPath) else { return nil }
        switch item {
        case .skeleton:
            return nil
        case .pending:
            guard state.pendingPhase == .downloading else { return nil }
            let icon = (collectionView.cellForItem(at: indexPath) as? LCAppPendingCell)?.iconView.image
                ?? UIImage(named: "DefaultIcon")
            return makeContextMenuConfiguration(identifier: indexPath, icon: icon, previewCell: nil, iconSide: currentIconSide()) { [weak self] in
                self?.cancelDownloadMenu() ?? UIMenu()
            }
        case .app(let model):
            let cell = collectionView.cellForItem(at: indexPath) as? LCAppIconCell
            if model === state.overlayTarget {
                guard state.pendingPhase == .downloading else { return nil }
                let icon = cell?.iconView.image
                return makeContextMenuConfiguration(identifier: indexPath, icon: icon, previewCell: cell, iconSide: currentIconSide()) { [weak self] in
                    self?.cancelDownloadMenu() ?? UIMenu()
                }
            }
            let icon = model.appInfo.iconIsDarkIcon(state.darkIcon)
            return makeContextMenuConfiguration(identifier: indexPath, icon: icon, previewCell: cell, iconSide: currentIconSide()) { [weak self] in
                self?.callbacks.menu(model) ?? UIMenu()
            }
        }
    }

    /// Transparent margin (in displayed preview points) kept around the
    /// snapshot inside the previewProvider container. iOS wraps the
    /// provided view in a continuous-rounded-corner container; the
    /// bottom-right status badges touch the snapshot's corner, so without
    /// this margin the corner mask slices a curved bite out of them.
    private static let previewCornerInset: CGFloat = 14

    private func makeContextMenuConfiguration(identifier: IndexPath, icon: UIImage?,
                                              previewCell: LCAppIconCell?, iconSide: CGFloat,
                                              menu: @escaping () -> UIMenu) -> UIContextMenuConfiguration {
        let previewSize = iconSide * 1.25
        let previewSnapshot = previewCell?.makePreviewSnapshot(zoom: 1.25)
        return UIContextMenuConfiguration(
            identifier: identifier as NSIndexPath,
            previewProvider: {
                let controller = UIViewController()
                if let previewSnapshot {
                    // The snapshot already contains the rounded icon,
                    // status badges and any progress overlay on a
                    // transparent background. Host it inside a clear
                    // container with a transparent safe margin so the
                    // system's corner mask on the preview container only
                    // trims empty space and never reaches the protruding
                    // badge circles.
                    let inset = Self.previewCornerInset
                    let contentSize = CGSize(width: previewSnapshot.size.width * 1.25 + inset * 2,
                                             height: previewSnapshot.size.height * 1.25 + inset * 2)
                    let container = UIView(frame: CGRect(origin: .zero, size: contentSize))
                    container.backgroundColor = .clear
                    container.isOpaque = false
                    container.clipsToBounds = false
                    let imageView = UIImageView(image: previewSnapshot)
                    imageView.frame = container.bounds.insetBy(dx: inset, dy: inset)
                    imageView.contentMode = .scaleAspectFit
                    imageView.backgroundColor = .clear
                    imageView.isOpaque = false
                    imageView.clipsToBounds = false
                    container.addSubview(imageView)
                    controller.view = container
                    controller.preferredContentSize = contentSize
                } else {
                    let imageView = UIImageView(image: icon)
                    imageView.contentMode = .scaleAspectFit
                    imageView.backgroundColor = .clear
                    imageView.layer.cornerRadius = previewSize * IconImageView.cornerRadiusRatio
                    imageView.layer.cornerCurve = .continuous
                    imageView.clipsToBounds = true
                    controller.view = imageView
                    controller.preferredContentSize = CGSize(width: previewSize, height: previewSize)
                }
                return controller
            },
            actionProvider: { _ in menu() }
        )
    }

    private func cancelDownloadMenu() -> UIMenu {
        UIMenu(children: [
            UIAction(title: "lc.common.cancel".loc, image: UIImage(systemName: "xmark.circle"),
                     attributes: .destructive) { [weak self] _ in
                self?.callbacks.cancelDownload()
            }
        ])
    }

    func collectionView(_ collectionView: UICollectionView,
                        previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        targetedPreview(for: configuration, in: collectionView)
    }

    func collectionView(_ collectionView: UICollectionView,
                        previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        targetedPreview(for: configuration, in: collectionView)
    }

    /// Highlights the icon together with its status badges (not the
    /// name label): clear preview background and a visiblePath that is
    /// the union of the icon's rounded rect and every visible badge
    /// circle, so no system platter appears and protruding badges are
    /// not clipped. Leaving shadowPath nil makes the system derive the
    /// shadow from the same path instead of the rectangular bounds.
    private func targetedPreview(for configuration: UIContextMenuConfiguration, in collectionView: UICollectionView) -> UITargetedPreview? {
        guard let indexPath = configuration.identifier as? IndexPath else { return nil }
        if let cell = collectionView.cellForItem(at: indexPath) as? LCAppIconCell {
            let parameters = UIPreviewParameters()
            parameters.backgroundColor = .clear
            parameters.visiblePath = cell.previewVisiblePath
            parameters.shadowPath = nil
            return UITargetedPreview(view: cell.previewContainer, parameters: parameters)
        }
        if let cell = collectionView.cellForItem(at: indexPath) as? LCAppPendingCell {
            let iconView = cell.iconView
            let parameters = UIPreviewParameters()
            parameters.backgroundColor = .clear
            parameters.visiblePath = UIBezierPath(
                roundedRect: iconView.bounds,
                cornerRadius: iconView.bounds.width * IconImageView.cornerRadiusRatio
            )
            parameters.shadowPath = nil
            return UITargetedPreview(view: iconView, parameters: parameters)
        }
        return nil
    }

    // MARK: Drag & drop

    func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: UIDragSession,
                        at indexPath: IndexPath) -> [UIDragItem] {
        guard state.canEditLayout,
              indexPath.section == 0,
              let model = model(at: indexPath),
              model !== state.overlayTarget else { return [] }
        let item = UIDragItem(itemProvider: NSItemProvider())
        item.localObject = model
        session.localContext = self
        return [item]
    }

    func collectionView(_ collectionView: UICollectionView, dragSessionIsRestrictedToDraggingApplication session: UIDragSession) -> Bool {
        true
    }

    func collectionView(_ collectionView: UICollectionView, dragSessionWillBegin session: UIDragSession) {
        guard !editingLayout, state.canEditLayout else { return }
        editingLayout = true
        applyEditingState()
        callbacks.requestEdit()
    }

    func collectionView(_ collectionView: UICollectionView, dragPreviewParametersForItemAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        let parameters = UIDragPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.shadowPath = nil
        if let cell = collectionView.cellForItem(at: indexPath) as? LCAppIconCell {
            parameters.visiblePath = cell.previewPathInCellCoordinates
        } else if let cell = collectionView.cellForItem(at: indexPath) as? LCAppPendingCell {
            parameters.visiblePath = cell.iconPreviewPath
        }
        return parameters
    }

    func collectionView(_ collectionView: UICollectionView, canHandle session: UIDropSession) -> Bool {
        if session.localDragSession?.localContext as? LCAppGrid === self {
            return true
        }
        return session.canLoadObjects(ofClass: NSURL.self)
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidUpdate session: UIDropSession,
                        withDestinationIndexPath destinationIndexPath: IndexPath?) -> UICollectionViewDropProposal {
        if session.localDragSession?.localContext as? LCAppGrid === self {
            guard state.canEditLayout,
                  session.items.first?.localObject is LCAppModel,
                  let destinationIndexPath,
                  destinationIndexPath.section == 0,
                  destinationIndexPath.item < (sections.first?.count ?? 0) else {
                return UICollectionViewDropProposal(operation: .forbidden)
            }
            return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
        }
        if session.canLoadObjects(ofClass: NSURL.self) {
            return UICollectionViewDropProposal(operation: .copy, intent: .unspecified)
        }
        return UICollectionViewDropProposal(operation: .forbidden)
    }

    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        guard let item = coordinator.items.first else { return }
        guard coordinator.session.localDragSession?.localContext as? LCAppGrid === self else {
            _ = item.dragItem.itemProvider.loadObject(ofClass: URL.self) { [weak self] url, _ in
                guard let url else { return }
                Task { @MainActor in
                    self?.callbacks.openDroppedURL(url)
                }
            }
            return
        }
        guard state.canEditLayout,
              let source = item.sourceIndexPath,
              source.section == 0,
              let app = item.dragItem.localObject as? LCAppModel,
              let current = model(at: source),
              current === app,
              let proposed = coordinator.destinationIndexPath,
              proposed.section == 0,
              !state.apps.isEmpty else { return }
        let target = min(max(proposed.item, 0), state.apps.count - 1)
        let destination = IndexPath(item: target, section: 0)
        if target != source.item {
            var reordered = state.apps
            reordered.remove(at: source.item)
            reordered.insert(app, at: target)
            collectionView.performBatchUpdates({
                state.apps = reordered
                if !sections.isEmpty {
                    sections[0] = reordered.map { LCAppGridItem.app($0) }
                    if let placeholder = state.placeholder {
                        sections[0].append(.pending(placeholder.id))
                    }
                }
                collectionView.moveItem(at: source, to: destination)
            }, completion: nil)
            callbacks.reorder(reordered)
        }
        coordinator.drop(item.dragItem, toItemAt: destination)
    }

    // MARK: Background gestures (enter/leave edit mode)

    @objc private func holdBackground(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        guard state.canEditLayout, !editingLayout, !state.apps.isEmpty else { return }
        callbacks.requestEdit()
    }

    @objc private func tapBackground() {
        collection.window?.endEditing(true)
        if editingLayout {
            callbacks.exitEdit()
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let touched = touch.view {
            var view: UIView? = touched
            while let current = view {
                if current is UICollectionViewCell
                    || current is LCAppGridHeaderView
                    || current is LCAppGridFooterView {
                    return false
                }
                if current === collection {
                    break
                }
                view = current.superview
            }
        }
        return collection.indexPathForItem(at: touch.location(in: collection)) == nil
    }
}

// MARK: - App icon cell

final class LCAppIconCell: UICollectionViewCell {
    private static let editAnimationKey = "LCEditLayout"

    let iconView = UIImageView()
    private let shadowView = UIView()
    private let nameLabel = UILabel()
    let overlayView = LCAppProgressOverlayView()
    private let badges = UIStackView()
    let previewContainer = UIView()

    private var badgeObservation: AnyCancellable?
    private var signingObservation: AnyCancellable?
    private var badgeStatus = ""
    private var signingFraction: Double?
    private var badgeGeneration = 0
    private var editingLayout = false
    private var lifted = false
    private var iconSide: CGFloat = 60

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityTraits = .button

        shadowView.backgroundColor = .clear
        shadowView.isUserInteractionEnabled = false
        shadowView.layer.shadowColor = UIColor.black.cgColor
        shadowView.layer.shadowRadius = 3
        shadowView.layer.shadowOffset = CGSize(width: 0, height: 2)
        contentView.addSubview(shadowView)

        // Transparent container grouping the icon, its status badges and
        // the progress overlay so context-menu and drag previews lift
        // them together as one unit. Its frame is the union of the icon
        // and badge frames; previews clip with previewVisiblePath rather
        // than the rectangular bounds.
        previewContainer.backgroundColor = .clear
        previewContainer.isOpaque = false
        previewContainer.clipsToBounds = false
        previewContainer.isUserInteractionEnabled = false
        contentView.addSubview(previewContainer)

        iconView.contentMode = .scaleAspectFit
        iconView.clipsToBounds = true
        iconView.layer.cornerCurve = .continuous
        iconView.backgroundColor = .clear
        iconView.isUserInteractionEnabled = false
        previewContainer.addSubview(iconView)

        badges.axis = .horizontal
        badges.distribution = .fillEqually
        badges.alignment = .fill
        badges.isUserInteractionEnabled = false
        previewContainer.addSubview(badges)

        nameLabel.textAlignment = .center
        nameLabel.font = .systemFont(ofSize: 12)
        nameLabel.textColor = .label
        nameLabel.numberOfLines = 2
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.isUserInteractionEnabled = false
        contentView.addSubview(nameLabel)

        overlayView.isUserInteractionEnabled = false
        overlayView.isHidden = true
        previewContainer.addSubview(overlayView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        badgeGeneration += 1
        badgeObservation = nil
        signingObservation = nil
        badges.arrangedSubviews.forEach { $0.removeFromSuperview() }
        badgeStatus = ""
        signingFraction = nil
        iconView.image = nil
        nameLabel.text = nil
        accessibilityLabel = nil
        accessibilityValue = nil
        lifted = false
        editingLayout = false
        contentView.layer.removeAnimation(forKey: Self.editAnimationKey)
        overlayView.setProgress(nil)
    }

    func configure(model: LCAppModel, darkIcon: Bool, onCustomBackground: Bool, iconSide: CGFloat) {
        self.iconSide = iconSide
        iconView.image = model.appInfo.iconIsDarkIcon(darkIcon) ?? UIImage(systemName: "app")
        nameLabel.text = model.displayName
        accessibilityLabel = model.displayName
        applyBadges(shared: model.uiIsShared, jit: model.uiIsJITNeeded,
                    bit32: model.uiIs32bit, locked: model.uiIsLocked)
        applySigning(active: model.isSigningInProgress, progress: model.signProgress)
        // The UIKit grid is not re-rendered by SwiftUI when an app model
        // publishes a change, so the cell listens for the badge-relevant
        // flags and signing progress itself. A generation token drops any
        // delivery still queued from a previous model after reuse.
        badgeGeneration += 1
        let generation = badgeGeneration
        badgeObservation = Publishers.CombineLatest4(
            model.$uiIsShared, model.$uiIsJITNeeded, model.$uiIs32bit, model.$uiIsLocked
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] shared, jit, bit32, locked in
            guard let self, self.badgeGeneration == generation else { return }
            self.applyBadges(shared: shared, jit: jit, bit32: bit32, locked: locked)
        }
        signingObservation = model.$isSigningInProgress.combineLatest(model.$signProgress)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] active, progress in
                guard let self, self.badgeGeneration == generation else { return }
                self.applySigning(active: active, progress: progress)
            }
        shadowView.layer.shadowOpacity = Float(onCustomBackground ? 0.25 : 0.12)
        if onCustomBackground {
            nameLabel.textColor = .white
            nameLabel.layer.shadowColor = UIColor.black.cgColor
            nameLabel.layer.shadowOpacity = 0.45
            nameLabel.layer.shadowRadius = 2
            nameLabel.layer.shadowOffset = CGSize(width: 0, height: 1)
        } else {
            nameLabel.textColor = .label
            nameLabel.layer.shadowOpacity = 0
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = min(iconSide, max(1, bounds.width))
        let cornerRadius = side * IconImageView.cornerRadiusRatio
        let iconFrame = CGRect(x: floor((bounds.width - side) / 2), y: 0, width: side, height: side)
        let badgeCount = CGFloat(badges.arrangedSubviews.count)
        var badgeSize: CGFloat = 0
        var badgesFrame = CGRect.zero
        if badgeCount > 0 {
            badgeSize = min(21, max(15, round(side * 0.33)))
            badges.spacing = badgeCount > 2 ? -round(badgeSize * 0.31) : 1
            let badgeWidth = badgeSize * badgeCount + badges.spacing * max(0, badgeCount - 1)
            badgesFrame = CGRect(x: iconFrame.maxX + 4 - badgeWidth,
                                 y: iconFrame.maxY + 3 - badgeSize,
                                 width: badgeWidth, height: badgeSize)
        }
        let previewFrame = badgeCount > 0 ? iconFrame.union(badgesFrame) : iconFrame
        previewContainer.frame = previewFrame
        iconView.frame = iconFrame.offsetBy(dx: -previewFrame.minX, dy: -previewFrame.minY)
        iconView.layer.cornerRadius = cornerRadius
        overlayView.frame = iconView.frame
        shadowView.frame = iconFrame
        shadowView.layer.shadowPath = UIBezierPath(
            roundedRect: shadowView.bounds,
            cornerRadius: cornerRadius
        ).cgPath
        if badgeCount > 0 {
            badges.frame = badgesFrame.offsetBy(dx: -previewFrame.minX, dy: -previewFrame.minY)
            let borderColor = UIColor.systemBackground.resolvedColor(with: traitCollection).cgColor
            for badge in badges.arrangedSubviews {
                badge.layer.cornerRadius = badgeSize / 2
                badge.layer.borderColor = borderColor
            }
        } else {
            badges.frame = .zero
        }
        let nameWidth = max(0, bounds.width - 4)
        let fitted = nameLabel.sizeThatFits(CGSize(width: nameWidth, height: 30))
        nameLabel.frame = CGRect(x: 2, y: side + 6, width: nameWidth, height: min(30, ceil(fitted.height)))
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            setNeedsLayout()
        }
    }

    private func applyBadges(shared: Bool, jit: Bool, bit32: Bool, locked: Bool) {
        badges.arrangedSubviews.forEach { $0.removeFromSuperview() }
        badges.distribution = .fillEqually
        var labels = [String]()
        if shared {
            addBadge("arrowshape.turn.up.left.fill", color: UIColor(named: "BadgeColor") ?? .systemOrange)
            labels.append("lc.appList.shared".loc)
        }
        if jit {
            addBadge("bolt.fill", color: UIColor(named: "JITBadgeColor") ?? .systemPurple)
            labels.append("JIT")
        }
        if bit32 {
            addBadge(nil, color: UIColor(named: "32BitBadgeColor") ?? .systemBlue)
            labels.append("32-bit")
        }
        if locked {
            addBadge("lock.fill", color: .systemIndigo)
            labels.append("lc.appList.locked".loc)
        }
        badgeStatus = labels.joined(separator: ", ")
        badges.isHidden = labels.isEmpty
        updateAccessibilityValue()
        setNeedsLayout()
    }

    private func addBadge(_ symbol: String?, color: UIColor) {
        let badge = UILabel()
        badge.backgroundColor = color
        badge.textColor = .white
        badge.textAlignment = .center
        badge.font = .systemFont(ofSize: 9, weight: .bold)
        badge.clipsToBounds = true
        badge.layer.borderWidth = 1
        badge.isUserInteractionEnabled = false
        if let symbol {
            let attachment = NSTextAttachment()
            let config = UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)
            attachment.image = UIImage(systemName: symbol, withConfiguration: config)?
                .withTintColor(.white, renderingMode: .alwaysOriginal)
            badge.attributedText = NSAttributedString(attachment: attachment)
        } else {
            badge.text = "32"
        }
        badges.addArrangedSubview(badge)
    }

    private func applySigning(active: Bool, progress: Double) {
        signingFraction = active ? min(1, max(0, progress)) : nil
        updateAccessibilityValue()
    }

    private func updateAccessibilityValue() {
        if let fraction = signingFraction {
            accessibilityValue = fraction.formatted(.percent.precision(.fractionLength(0)))
        } else {
            accessibilityValue = badgeStatus
        }
    }

    func setOverlayProgress(_ progress: LCAppGridProgress?) {
        overlayView.setProgress(progress)
    }

    /// Rounded icon plus each visible badge circle, in previewContainer
    /// coordinates. Used for context-menu highlight/dismissal previews.
    var previewVisiblePath: UIBezierPath {
        let path = UIBezierPath(roundedRect: iconView.frame, cornerRadius: iconView.layer.cornerRadius)
        path.usesEvenOddFillRule = false
        appendBadgeCircles(to: path, in: previewContainer)
        return path
    }

    /// The same silhouette in the cell's content coordinate space, used
    /// for the drag preview parameters.
    var previewPathInCellCoordinates: UIBezierPath {
        let origin = previewContainer.frame.origin
        let iconFrame = iconView.frame.offsetBy(dx: origin.x, dy: origin.y)
        let path = UIBezierPath(roundedRect: iconFrame, cornerRadius: iconView.layer.cornerRadius)
        path.usesEvenOddFillRule = false
        appendBadgeCircles(to: path, in: contentView)
        return path
    }

    private func appendBadgeCircles(to path: UIBezierPath, in coordinateSpace: UIView) {
        guard !badges.isHidden else { return }
        for badge in badges.arrangedSubviews where !badge.isHidden {
            let rect = coordinateSpace.convert(badge.bounds, from: badge)
            guard rect.width > 0, rect.height > 0 else { continue }
            path.append(UIBezierPath(ovalIn: rect))
        }
    }

    /// Flattened snapshot of the icon, badges and progress overlay on a
    /// transparent background, rendered at `zoom` times the display
    /// scale so the enlarged context-menu preview stays sharp.
    func makePreviewSnapshot(zoom: CGFloat = 1.25) -> UIImage? {
        guard previewContainer.window != nil,
              previewContainer.bounds.width > 0,
              previewContainer.bounds.height > 0 else { return nil }
        let displayScale = window?.windowScene?.screen.scale ?? traitCollection.displayScale
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = false
        format.scale = max(1, displayScale > 0 ? displayScale : 3) * zoom
        let renderer = UIGraphicsImageRenderer(bounds: previewContainer.bounds, format: format)
        var complete = false
        let image = renderer.image { _ in
            complete = previewContainer.drawHierarchy(in: previewContainer.bounds, afterScreenUpdates: false)
        }
        return complete ? image : nil
    }

    override var isHighlighted: Bool {
        didSet {
            iconView.alpha = isHighlighted ? 0.65 : 1
        }
    }

    func setEditingLayout(_ editing: Bool) {
        editingLayout = editing
        if editing && !lifted && !UIAccessibility.isReduceMotionEnabled {
            guard contentView.layer.animation(forKey: Self.editAnimationKey) == nil else { return }
            let animation = CAKeyframeAnimation(keyPath: "transform.rotation.z")
            animation.values = [NSNumber(value: 0.0), NSNumber(value: 0.0227), NSNumber(value: 0.0),
                                NSNumber(value: -0.0227), NSNumber(value: 0.0)]
            animation.keyTimes = [0, 0.25, 0.5, 0.75, 1]
            animation.duration = 0.52
            animation.beginTime = CACurrentMediaTime() - TimeInterval.random(in: 0...0.52)
            animation.repeatCount = .infinity
            contentView.layer.add(animation, forKey: Self.editAnimationKey)
        } else {
            contentView.layer.removeAnimation(forKey: Self.editAnimationKey)
        }
    }

    override func dragStateDidChange(_ dragState: UICollectionViewCell.DragState) {
        super.dragStateDidChange(dragState)
        lifted = dragState != .none
        setEditingLayout(editingLayout)
    }
}

// MARK: - Pending install cell

final class LCAppPendingCell: UICollectionViewCell {
    let iconView = UIImageView()
    private let shadowView = UIView()
    private let nameLabel = UILabel()
    private let overlayView = LCAppProgressOverlayView()

    private var iconURL: URL?
    private var pendingId: UUID?
    private var loadTask: Task<Void, Never>?
    private var iconSide: CGFloat = 60

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        shadowView.backgroundColor = .clear
        shadowView.isUserInteractionEnabled = false
        shadowView.layer.shadowColor = UIColor.black.cgColor
        shadowView.layer.shadowRadius = 3
        shadowView.layer.shadowOffset = CGSize(width: 0, height: 2)
        shadowView.layer.shadowOpacity = 0.12
        contentView.addSubview(shadowView)

        iconView.contentMode = .scaleAspectFill
        iconView.clipsToBounds = true
        iconView.layer.cornerCurve = .continuous
        iconView.backgroundColor = .clear
        iconView.isUserInteractionEnabled = false
        contentView.addSubview(iconView)

        nameLabel.textAlignment = .center
        nameLabel.font = .systemFont(ofSize: 12)
        nameLabel.textColor = .label
        nameLabel.numberOfLines = 2
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.isUserInteractionEnabled = false
        contentView.addSubview(nameLabel)

        overlayView.isUserInteractionEnabled = false
        overlayView.isHidden = true
        contentView.addSubview(overlayView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        loadTask = nil
        iconURL = nil
        pendingId = nil
        iconView.image = nil
        nameLabel.text = nil
        overlayView.setProgress(nil)
    }

    func configure(placeholder: PendingInstall, progress: LCAppGridProgress?, onCustomBackground: Bool, iconSide: CGFloat) {
        self.iconSide = iconSide
        nameLabel.text = placeholder.name
        shadowView.layer.shadowOpacity = Float(onCustomBackground ? 0.25 : 0.12)
        if onCustomBackground {
            nameLabel.textColor = .white
            nameLabel.layer.shadowColor = UIColor.black.cgColor
            nameLabel.layer.shadowOpacity = 0.45
            nameLabel.layer.shadowRadius = 2
            nameLabel.layer.shadowOffset = CGSize(width: 0, height: 1)
        } else {
            nameLabel.textColor = .label
            nameLabel.layer.shadowOpacity = 0
        }
        if pendingId != placeholder.id || iconURL != placeholder.iconURL {
            pendingId = placeholder.id
            iconURL = placeholder.iconURL
            loadIcon(url: placeholder.iconURL)
        }
        overlayView.setProgress(progress)
        setNeedsLayout()
    }

    func setOverlayProgress(_ progress: LCAppGridProgress?) {
        overlayView.setProgress(progress)
    }

    private func loadIcon(url: URL?) {
        loadTask?.cancel()
        loadTask = nil
        guard let url else {
            iconView.image = UIImage(named: "DefaultIcon")
            return
        }
        if let cached = LCSourceIconCache.shared.cachedImage(for: url) {
            iconView.image = cached
            return
        }
        iconView.image = UIImage(named: "DefaultIcon")
        loadTask = Task { [weak self] in
            let image = await LCSourceIconCache.shared.image(for: url)
            guard !Task.isCancelled, let self, self.iconURL == url, let image else { return }
            self.iconView.image = image
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = min(iconSide, max(1, bounds.width))
        iconView.frame = CGRect(x: floor((bounds.width - side) / 2), y: 0, width: side, height: side)
        iconView.layer.cornerRadius = side * IconImageView.cornerRadiusRatio
        shadowView.frame = iconView.frame
        shadowView.layer.shadowPath = UIBezierPath(
            roundedRect: shadowView.bounds,
            cornerRadius: iconView.layer.cornerRadius
        ).cgPath
        overlayView.frame = iconView.frame
        let nameWidth = max(0, bounds.width - 4)
        let fitted = nameLabel.sizeThatFits(CGSize(width: nameWidth, height: 30))
        nameLabel.frame = CGRect(x: 2, y: side + 6, width: nameWidth, height: min(30, ceil(fitted.height)))
    }

    var iconPreviewPath: UIBezierPath {
        UIBezierPath(roundedRect: iconView.frame, cornerRadius: iconView.layer.cornerRadius)
    }
}

// MARK: - Hidden app skeleton cell

final class LCAppSkeletonCell: UICollectionViewCell {
    var iconSide: CGFloat = 60
    private let iconPlaceholder = UIView()
    private let namePlaceholder = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        iconPlaceholder.backgroundColor = UIColor.systemGray.withAlphaComponent(0.3)
        iconPlaceholder.layer.cornerCurve = .continuous
        namePlaceholder.backgroundColor = UIColor.systemGray.withAlphaComponent(0.3)
        namePlaceholder.layer.cornerRadius = 4
        contentView.addSubview(iconPlaceholder)
        contentView.addSubview(namePlaceholder)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = min(iconSide, max(1, bounds.width))
        iconPlaceholder.frame = CGRect(x: floor((bounds.width - side) / 2), y: 0, width: side, height: side)
        iconPlaceholder.layer.cornerRadius = side * IconImageView.cornerRadiusRatio
        let width = floor(side * 0.8)
        namePlaceholder.frame = CGRect(x: floor((bounds.width - width) / 2), y: side + 6, width: width, height: 12)
    }
}

// MARK: - Progress overlay (dimmed icon + ring / spinner)

final class LCAppProgressOverlayView: UIView {
    private let dimView = UIView()
    private let trackLayer = CAShapeLayer()
    private let progressLayer = CAShapeLayer()
    private let percentLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var progress: LCAppGridProgress?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        backgroundColor = .clear
        isUserInteractionEnabled = false
        dimView.backgroundColor = UIColor.black.withAlphaComponent(0.38)
        dimView.isUserInteractionEnabled = false
        addSubview(dimView)
        trackLayer.fillColor = nil
        trackLayer.strokeColor = UIColor.white.withAlphaComponent(0.35).cgColor
        trackLayer.lineWidth = 3
        layer.addSublayer(trackLayer)
        progressLayer.fillColor = nil
        progressLayer.strokeColor = UIColor.white.cgColor
        progressLayer.lineWidth = 3
        progressLayer.lineCap = .round
        layer.addSublayer(progressLayer)
        percentLabel.textColor = .white
        percentLabel.textAlignment = .center
        percentLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        percentLabel.adjustsFontSizeToFitWidth = true
        percentLabel.minimumScaleFactor = 0.7
        percentLabel.isHidden = true
        addSubview(percentLabel)
        spinner.color = .white
        spinner.hidesWhenStopped = true
        spinner.isHidden = true
        addSubview(spinner)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setProgress(_ progress: LCAppGridProgress?) {
        self.progress = progress
        guard let progress else {
            isHidden = true
            spinner.stopAnimating()
            spinner.isHidden = true
            return
        }
        isHidden = false
        switch progress {
        case .indeterminate:
            trackLayer.isHidden = true
            progressLayer.isHidden = true
            percentLabel.isHidden = true
            spinner.isHidden = false
            spinner.startAnimating()
        case .value(let fraction):
            trackLayer.isHidden = false
            progressLayer.isHidden = false
            spinner.stopAnimating()
            spinner.isHidden = true
            percentLabel.isHidden = false
            let clamped = min(max(fraction, 0), 1)
            percentLabel.text = "\(Int(clamped * 100))%"
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            progressLayer.strokeEnd = CGFloat(clamped)
            CATransaction.commit()
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        dimView.frame = bounds
        let ringSide = bounds.width * 0.52
        let ringFrame = CGRect(
            x: (bounds.width - ringSide) / 2,
            y: (bounds.height - ringSide) / 2,
            width: ringSide,
            height: ringSide
        )
        let radius = max(0, ringSide / 2 - 1.5)
        let center = CGPoint(x: ringFrame.midX, y: ringFrame.midY)
        let path = UIBezierPath(
            arcCenter: center,
            radius: radius,
            startAngle: -.pi / 2,
            endAngle: 1.5 * .pi,
            clockwise: true
        ).cgPath
        trackLayer.frame = bounds
        trackLayer.path = path
        progressLayer.frame = bounds
        progressLayer.path = path
        percentLabel.frame = ringFrame
        percentLabel.font = .systemFont(ofSize: max(9, bounds.width * 0.18), weight: .semibold)
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }
}

// MARK: - Section header / footer labels

final class LCAppGridHeaderView: UICollectionReusableView {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.topAnchor.constraint(equalTo: topAnchor),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(_ text: String, onCustomBackground: Bool) {
        label.text = text
        label.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .boldSystemFont(ofSize: 22))
        label.textColor = onCustomBackground ? .white : .label
        if onCustomBackground {
            label.layer.shadowColor = UIColor.black.cgColor
            label.layer.shadowOpacity = 0.45
            label.layer.shadowRadius = 2
            label.layer.shadowOffset = CGSize(width: 0, height: 1)
        } else {
            label.layer.shadowOpacity = 0
        }
    }
}

final class LCAppGridFooterView: UICollectionReusableView {
    private let label = UILabel()
    var onTripleTap: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        label.numberOfLines = 0
        label.textAlignment = .center
        label.adjustsFontForContentSizeCategory = true
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 24),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
        ])
        let tap = UITapGestureRecognizer(target: self, action: #selector(tripleTap))
        tap.numberOfTapsRequired = 3
        addGestureRecognizer(tap)
        isUserInteractionEnabled = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(_ text: String, onCustomBackground: Bool) {
        label.text = text
        label.font = UIFont.preferredFont(forTextStyle: .body)
        label.textColor = onCustomBackground ? UIColor.white.withAlphaComponent(0.85) : .systemGray
        if onCustomBackground {
            label.layer.shadowColor = UIColor.black.cgColor
            label.layer.shadowOpacity = 0.45
            label.layer.shadowRadius = 2
            label.layer.shadowOffset = CGSize(width: 0, height: 1)
        } else {
            label.layer.shadowOpacity = 0
        }
    }

    @objc private func tripleTap() {
        onTripleTap?()
    }
}
