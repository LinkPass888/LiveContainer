//
//  ContentView.swift
//  LiveContainerSwiftUI
//
//  Created by s s on 2024/8/21.
//

import Combine
import SwiftUI
import UniformTypeIdentifiers

class SearchContext: ObservableObject {
    @Published var query: String = ""
    @Published var debouncedQuery: String = ""
    @Published var isTyping: Bool = false

    private var cancellables = Set<AnyCancellable>()

    init() {
        $query
            .debounce(for: .seconds(0.2), scheduler: DispatchQueue.main)
            .sink { [weak self] value in
                self?.isTyping = true
                self?.debouncedQuery = value
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    self?.isTyping = false
                }
            }
            .store(in: &cancellables)
    }
}

/// Class-based shim for `LCAppModelDelegate`. Upstream made that
/// protocol class-bound for add-ons, while this SwiftUI view is a
/// struct and cannot conform to it. The closures forward to the
/// view's state, so one shim kept in `@StateObject` serves every app.
@MainActor
final class LCAppListModelDelegate: NSObject, ObservableObject, LCAppModelDelegate {
    var onCloseNavigationView: (() -> Void)?
    var onJitLaunch: ((String, UInt) async -> Void)?
    var onJitLaunchScript: ((String, String, UInt) async -> Void)?
    var onJitLaunchPID: ((Int, String?, String) async -> Void)?
    var onShowRunWhenMultitaskAlert: (() async -> Bool)?

    func closeNavigationView() {
        onCloseNavigationView?()
    }

    func jitLaunch(appName: String, classicMode: UInt) async {
        await onJitLaunch?(appName, classicMode)
    }

    func jitLaunch(withScript script: String, appName: String, classicMode: UInt) async {
        await onJitLaunchScript?(script, appName, classicMode)
    }

    func jitLaunch(withPID pid: Int, withScript script: String?, appName: String) async {
        await onJitLaunchPID?(pid, script, appName)
    }

    func showRunWhenMultitaskAlert() async -> Bool {
        await onShowRunWhenMultitaskAlert?() ?? false
    }
}

/// Tracks the app grid container's view so its frame in window
/// coordinates can be read on demand. A window-level pan recognizer
/// reports window points; converting them through the live view (rather
/// than a cached SwiftUI frame) keeps hit testing accurate after scroll
/// and rotation, and avoids relying on SwiftUI's `.global` space on
/// iPad split view. The anchor reader is a background view on each grid
/// branch; only the branch currently rendered stays registered.
final class LCGridWindowAnchor {
    weak var view: UIView?

    var windowFrame: CGRect? {
        guard let view, let window = view.window else { return nil }
        return view.convert(view.bounds, to: window)
    }
}

private struct LCWindowFrameReader: UIViewRepresentable {
    let anchor: LCGridWindowAnchor

    func makeUIView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.anchor = anchor
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: ReaderView, context: Context) {
        view.anchor = anchor
    }

    final class ReaderView: UIView {
        weak var anchor: LCGridWindowAnchor?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                anchor?.view = self
            } else if anchor?.view === self {
                anchor?.view = nil
            }
        }

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            nil
        }
    }
}

/// One fixed grid slot in the free-placement layout; `app` is nil for an
/// empty slot. Identity follows the app so a dropped icon animates to
/// its new slot instead of swapping contents in place.
private struct LCAppGridSlot: Identifiable {
    let index: Int
    let app: LCAppModel?
    let id: String
}

/// Placeholder home-screen icon for the app currently downloading /
/// installing: dimmed icon (the source's remote icon, or the default
/// icon for URL/file installs) with a progress ring (percentage
/// centered inside it) and only the name below, sized exactly like
/// LCAppGridCell (icon + 6 + 30 name area).
/// Long-press offers cancel while downloading; once installing there
/// is no menu at all, since the install phase cannot be cancelled.
private struct LCPendingInstallCell: View {
    let pending: PendingInstall
    let iconSize: CGFloat
    let onCustomBackground: Bool
    /// Download fraction; negative means the total size is unknown.
    let downloadProgress: Float
    let installProgress: Float
    let onCancel: () -> Void

    /// Determinate fraction for the ring, or nil for a spinner
    /// (unknown download size, or waiting on a user choice).
    private var ringProgress: Float? {
        switch pending.phase {
        case .downloading:
            return downloadProgress >= 0 ? min(downloadProgress, 1) : nil
        case .installing:
            return min(max(installProgress, 0), 1)
        case .awaitingChoice:
            return nil
        }
    }

    var body: some View {
        if pending.phase == .downloading {
            content.contextMenu {
                Button(role: .destructive) {
                    onCancel()
                } label: {
                    Label("lc.common.cancel".loc, systemImage: "xmark.circle")
                }
            }
        } else {
            content
        }
    }

    private var content: some View {
        VStack(spacing: 6) {
            ZStack {
                SourceIconView(url: pending.iconURL)
                    .frame(width: iconSize, height: iconSize)
                    .clipShape(RoundedRectangle(cornerRadius: iconSize * IconImageView.cornerRadiusRatio, style: .continuous))
                RoundedRectangle(cornerRadius: iconSize * IconImageView.cornerRadiusRatio, style: .continuous)
                    .fill(Color.black.opacity(0.38))
                    .frame(width: iconSize, height: iconSize)
                LCInstallProgressRing(progress: ringProgress, iconSize: iconSize)
            }
            .shadow(color: .black.opacity(onCustomBackground ? 0.25 : 0.12), radius: 3, x: 0, y: 2)
            Text(pending.name)
                .font(.system(size: 12))
                .lineLimit(2)
                .truncationMode(.tail)
                .foregroundColor(onCustomBackground ? .white : .primary)
                .shadow(color: .black.opacity(onCustomBackground ? 0.45 : 0), radius: 2, x: 0, y: 1)
                .multilineTextAlignment(.center)
                .frame(height: 30, alignment: .top)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

/// Progress ring with the percentage centered inside it, shared by
/// the install placeholder icon and the overlay on an app being
/// updated. Nil progress shows an indeterminate spinner instead.
private struct LCInstallProgressRing: View {
    let progress: Float?
    let iconSize: CGFloat

    var body: some View {
        if let progress {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.35), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: CGFloat(progress))
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.2), value: progress)
                Text("\(Int(progress * 100))%")
                    .font(.system(size: max(9, iconSize * 0.18), weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(width: iconSize * 0.52, height: iconSize * 0.52)
        } else {
            ProgressView()
                .progressViewStyle(.circular)
                .tint(.white)
        }
    }
}

struct AppReplaceOption : Hashable {
    var isReplace: Bool
    var nameOfFolderToInstall: String
    var appToReplace: LCAppModel?
}

struct LCAppListView : View, LCAppBannerDelegate {
    @StateObject private var modelDelegate = LCAppListModelDelegate()
    @State var didAppear = false
    // ipa choosing stuff
    @State var choosingIPA = false
    @State var errorShow = false
    @State var errorInfo = ""
    
    // ipa installing stuff. Busyness and the placeholder icon live
    // in sharedModel.pendingInstall (shared with the sources tab);
    // only the install-phase fraction is local to this view.
    @State var installProgressPercentage : Float = 0.0
    @State var installObserver : NSKeyValueObservation?
    
    @State var installOptions: [AppReplaceOption]
    @StateObject var installReplaceAlert = AlertHelper<AppReplaceOption>()
    
    @State var webViewOpened = false
    @State var webViewURL : URL = URL(string: "about:blank")!
    @StateObject private var webViewUrlInput = InputHelper()
    
    @EnvironmentObject var downloadHelper: DownloadHelper
    @StateObject private var installUrlInput = InputHelper()
    
    @State private var jitLog = ""
    @StateObject private var jitAlert = YesNoHelper()
    
    @StateObject private var runWhenMultitaskAlert = YesNoHelper()
    
    @StateObject private var generatedIconStyleSelector = AlertHelper<GeneratedIconStyle>()
    
    @State var safariViewOpened = false
    @State var safariViewURL = URL(string: "https://google.com")!
    
    @State private var navigateTo : AnyView?
    @State private var isNavigationActive = false
    
    @State private var helpPresent = false

    // Rearrange (edit layout) mode: entered from the toolbar button or
    // by long-pressing blank space on the home screen, icons wiggle and
    // can be dropped on any fixed grid slot, leaving empty slots behind
    // (free placement, no compaction or shifting of other icons). Slots
    // persist in the saved layout order, where an empty-string entry is
    // an empty slot: the layout manager skips entries matching no app
    // while the slot-aware grid renders gaps for them.
    @State private var isRearranging = false
    @State private var rearrangeSlots: [LCAppModel?] = []
    @State private var rearrangeDirty = false
    @State private var draggingSlotIndex: Int?
    @State private var dragLocation: CGPoint?
    @State private var dragTargetSlotIndex: Int?
    /// Offset that keeps the icon's cell center at the same distance from
    /// the finger it had when a context-menu long press turned into a
    /// drag, so entering edit mode does not make the icon jump.
    @State private var menuDragLocationOffset: CGSize = .zero
    @State private var gridAnchor = LCGridWindowAnchor()
    @StateObject private var menuDragTracker = LCAppMenuDragTracker()
    
    @EnvironmentObject private var sharedModel : SharedModel
    @EnvironmentObject private var layoutManager : LCAppLayoutManager
    
    @AppStorage("LCMultitaskMode", store: LCUtils.appGroupUserDefault) var multitaskMode: MultitaskMode = .virtualWindow
    @AppStorage("LCIconColumns", store: LCUtils.appGroupUserDefault) private var iconColumns = SharedModel.isPhone ? 4 : 6
    @LCDarkModeIcon private var darkModeIcon: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(LCHomeBackgroundAppearance.light.storageKey, store: LCUtils.appGroupUserDefault) private var homeBackgroundLightFile: String = ""
    @AppStorage(LCHomeBackgroundAppearance.dark.storageKey, store: LCUtils.appGroupUserDefault) private var homeBackgroundDarkFile: String = ""
    @AppStorage(LCHomeBackgroundStore.blurStorageKey, store: LCUtils.appGroupUserDefault) private var homeBackgroundBlur: Double = 0
    @AppStorage(LCHomeBackgroundStore.dimStorageKey, store: LCUtils.appGroupUserDefault) private var homeBackgroundDim: Double = 0

    // uninstall confirmation (two stages, same as the old banner flow)
    @State private var uninstallTarget: LCAppModel?
    @State private var uninstallConfirmPresented = false
    @State private var uninstallDeleteDataPresented = false
    
    @State private var isViewAppeared = false
    
    @ObservedObject var searchContext: SearchContext = SearchContext()
    var orderedApps: [LCAppModel] {
        return layoutManager.apps
    }
    
    var orderedHiddenApps: [LCAppModel] {
        return layoutManager.hiddenApps
    }
    
    var filteredApps: [LCAppModel] {
        let apps = orderedApps
        if searchContext.debouncedQuery.isEmpty {
            return apps
        } else {
            return apps.filter { app in
                app.appInfo.displayName().localizedCaseInsensitiveContains(searchContext.debouncedQuery) ||
                app.appInfo.bundleIdentifier()!.localizedCaseInsensitiveContains(searchContext.debouncedQuery)
            }
        }
    }
    
    var filteredHiddenApps: [LCAppModel] {
        let apps = orderedHiddenApps
        if searchContext.debouncedQuery.isEmpty || !sharedModel.isHiddenAppUnlocked {
            return apps
        } else {
            return apps.filter { app in
                app.appInfo.displayName().localizedCaseInsensitiveContains(searchContext.debouncedQuery) ||
                app.appInfo.bundleIdentifier()!.localizedCaseInsensitiveContains(searchContext.debouncedQuery)
            }
        }
    }
    
    // MARK: - Home screen grid / background

    private var clampedIconColumns: Int {
        let maxColumns = SharedModel.isPhone ? 6 : 10
        return min(max(iconColumns, 3), maxColumns)
    }

    private var gridColumnSpacing: CGFloat {
        SharedModel.isPhone
            ? (clampedIconColumns >= 6 ? 10 : (clampedIconColumns == 5 ? 12 : 16))
            : 20
    }

    private var gridColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: gridColumnSpacing), count: clampedIconColumns)
    }

    private let gridHorizontalPadding: CGFloat = 20
    private let gridTopPadding: CGFloat = 12
    private let gridRowSpacing: CGFloat = 20

    /// Height of one grid cell: icon + 6 + two-line name area (30).
    private var gridCellHeight: CGFloat {
        gridIconSize + 36
    }

    /// Width of one column for the grid's padded container width.
    private func rearrangeCellWidth(containerWidth: CGFloat) -> CGFloat {
        let columns = CGFloat(max(clampedIconColumns, 1))
        let spacingTotal = gridColumnSpacing * (columns - 1)
        let available = containerWidth - gridHorizontalPadding * 2 - spacingTotal
        return max(1, available / columns)
    }

    /// Frame of a fixed grid slot in the edit grid's local coordinate
    /// space (origin at the padded container's top-left). Computed
    /// directly instead of measured, so hit testing never sees stale or
    /// mid-animation frames.
    private func rearrangeCellFrame(index: Int, containerWidth: CGFloat) -> CGRect {
        let columns = max(clampedIconColumns, 1)
        let cellWidth = rearrangeCellWidth(containerWidth: containerWidth)
        let row = index / columns
        let column = index % columns
        let x = gridHorizontalPadding + CGFloat(column) * (cellWidth + gridColumnSpacing)
        let y = gridTopPadding + CGFloat(row) * (gridCellHeight + gridRowSpacing)
        return CGRect(x: x, y: y, width: cellWidth, height: gridCellHeight)
    }

    /// Total height of the edit grid for the slots currently shown.
    private var rearrangeGridHeight: CGFloat {
        let columns = max(clampedIconColumns, 1)
        let count = renderedRearrangeSlots.count
        let rows = max(1, (count + columns - 1) / columns)
        return gridTopPadding
            + CGFloat(rows) * gridCellHeight
            + CGFloat(max(0, rows - 1)) * gridRowSpacing
    }

    private var gridIconSize: CGFloat {
        if SharedModel.isPhone {
            switch clampedIconColumns {
            case 3: return 68
            case 5: return 54
            case 6: return 46
            default: return 60
            }
        }
        return clampedIconColumns >= 9 ? 64 : 76
    }

    private var homeBackgroundFileName: String {
        colorScheme == .dark ? homeBackgroundDarkFile : homeBackgroundLightFile
    }

    private var hasCustomBackground: Bool {
        guard let url = LCHomeBackgroundStore.fileURL(fileName: homeBackgroundFileName) else {
            return false
        }
        return FileManager.default.fileExists(atPath: url.path)
    }

    private func makeSlots(_ slots: [LCAppModel?]) -> [LCAppGridSlot] {
        slots.enumerated().map { index, app in
            LCAppGridSlot(
                index: index,
                app: app,
                id: app.map { "app-\(ObjectIdentifier($0))" } ?? "empty-\(index)"
            )
        }
    }

    /// Free-placement slots derived from the saved layout order, or nil
    /// when free placement is not in effect (an active search, or no
    /// empty slot was ever saved) and the compact grid should show
    /// instead. Hidden apps never take part: their ids in the saved
    /// layout order are skipped here and their own section below stays
    /// compact.
    private var customLayoutSlots: [LCAppModel?]? {
        let manager = layoutManager
        guard searchContext.query.isEmpty,
              searchContext.debouncedQuery.isEmpty,
              manager.layoutOrder.contains("") else {
            return nil
        }
        var visibleById: [String: LCAppModel] = [:]
        for app in filteredApps {
            if let id = manager.identifier(for: app) {
                visibleById[id] = app
            }
        }
        var slots: [LCAppModel?] = []
        var placedIds = Set<String>()
        for entry in manager.layoutOrder {
            if entry.isEmpty {
                slots.append(nil)
            } else if let app = visibleById[entry], !placedIds.contains(entry) {
                placedIds.insert(entry)
                slots.append(app)
            }
            // Entries for hidden or uninstalled apps take no slot.
        }
        // Apps missing from the saved layout (new installs) land in the
        // first empty slot, or at the end when there is none. This is
        // computed on every render, so it is stable, and entering edit
        // mode materializes it into the saved layout.
        var unplaced = filteredApps.filter { app in
            guard let id = manager.identifier(for: app) else {
                return true
            }
            return !placedIds.contains(id)
        }
        for index in slots.indices where slots[index] == nil && !unplaced.isEmpty {
            slots[index] = unplaced.removeFirst()
        }
        slots.append(contentsOf: unplaced.map { Optional($0) })
        while let last = slots.last, last == nil {
            slots.removeLast()
        }
        return slots
    }

    @ViewBuilder
    private func gridCell(for app: LCAppModel, allowsMenuDrag: Bool = false) -> some View {
        let isUpdateTarget = overlayTargetApp == app
        let cell = ZStack(alignment: .top) {
            LCAppGridCell(
            model: app,
            delegate: self,
            darkModeIcon: darkModeIcon,
            onCustomBackground: hasCustomBackground,
            iconSize: gridIconSize,
            onError: { message in
                errorInfo = message
                errorShow = true
            },
            onUninstallRequest: { app in
                uninstallTarget = app
                uninstallConfirmPresented = true
            },
            menuDragTracker: allowsMenuDrag ? menuDragTracker : nil
            )
            .allowsHitTesting(!isUpdateTarget)
            if isUpdateTarget, let pending = sharedModel.pendingInstall {
                // Updating in place, like iOS: dim the original icon
                // and show progress on it. The overlay swallows taps
                // so the half-replaced app cannot launch.
                RoundedRectangle(cornerRadius: gridIconSize * IconImageView.cornerRadiusRatio, style: .continuous)
                    .fill(Color.black.opacity(0.38))
                    .frame(width: gridIconSize, height: gridIconSize)
                LCInstallProgressRing(
                    progress: pendingRingProgress(pending),
                    iconSize: gridIconSize
                )
                .frame(width: gridIconSize, height: gridIconSize)
            }
        }
        if isUpdateTarget, let pending = sharedModel.pendingInstall {
            if pending.phase == .downloading {
                cell
                    .contentShape(Rectangle())
                    .contextMenu {
                        Button(role: .destructive) {
                            downloadHelper.cancel()
                        } label: {
                            Label("lc.common.cancel".loc, systemImage: "xmark.circle")
                        }
                    }
                    .id(pending.id)
            } else {
                cell
                    .contentShape(Rectangle())
                    .id(pending.id)
            }
        } else {
            cell
        }
    }

    // MARK: - Pending install placeholder

    /// The pending install to show in the grid: hidden while
    /// searching unless its name (or bundle id) matches the query,
    /// mirroring filteredApps.
    private var visiblePendingInstall: PendingInstall? {
        guard let pending = sharedModel.pendingInstall else {
            return nil
        }
        let query = searchContext.debouncedQuery
        if query.isEmpty
            || pending.name.localizedCaseInsensitiveContains(query)
            || (pending.bundleId?.localizedCaseInsensitiveContains(query) ?? false) {
            return pending
        }
        return nil
    }

    /// The installed app whose icon carries the progress instead of
    /// a placeholder: the copy chosen for overwrite once known, or
    /// — before that — the single same-bundleId copy when default
    /// overwrite will pick it without asking. Multiple copies (same
    /// bundleId, folder name suffixed) stay a placeholder until the
    /// user picks which one to replace; hidden copies never overlay
    /// (that would reveal where they sit). Only overlays while the
    /// target is actually in the visible grid.
    private var overlayTargetApp: LCAppModel? {
        guard let pending = sharedModel.pendingInstall else {
            return nil
        }
        let target: LCAppModel?
        if let targetFolder = pending.targetFolder {
            target = sharedModel.apps.first {
                $0.appInfo.relativeBundlePath == targetFolder
            }
        } else if let bundleId = pending.bundleId,
                  LCUtils.appGroupUserDefault.bool(forKey: "LCDefaultOverwriteInstall") {
            let matches = sharedModel.apps.filter {
                $0.appInfo.bundleIdentifier() == bundleId
            }
            target = matches.count == 1 ? matches[0] : nil
        } else {
            target = nil
        }
        guard let target, filteredApps.contains(where: { $0 == target }) else {
            return nil
        }
        return target
    }

    /// Pending install shown as its own placeholder icon: whenever
    /// progress is not overlaying an existing app's icon.
    private var placeholderPendingInstall: PendingInstall? {
        guard overlayTargetApp == nil else {
            return nil
        }
        return visiblePendingInstall
    }

    private func pendingRingProgress(_ pending: PendingInstall) -> Float? {
        switch pending.phase {
        case .downloading:
            let progress = downloadHelper.downloadProgress
            return progress >= 0 ? min(progress, 1) : nil
        case .installing:
            return min(max(installProgressPercentage, 0), 1)
        case .awaitingChoice:
            return nil
        }
    }

    private func pendingInstallCell(_ pending: PendingInstall) -> some View {
        LCPendingInstallCell(
            pending: pending,
            iconSize: gridIconSize,
            onCustomBackground: hasCustomBackground,
            downloadProgress: downloadHelper.downloadProgress,
            installProgress: installProgressPercentage,
            onCancel: {
                downloadHelper.cancel()
            }
        )
        // Per-install identity so the next install gets a fresh cell
        // (icon state included) instead of reusing the previous one.
        .id(pending.id)
    }

    /// Handle a request queued by an add-on or the InstallAppNotification
    /// handler (open a URL or install an IPA). Our own URL dispatch keeps
    /// using `deepLink`; this path is what upstream's tab view uses.
    private func consumeAppRequest() {
        guard let request = sharedModel.appRequest else { return }
        sharedModel.appRequest = nil
        switch request {
        case .open(let url):
            handleURL(url: url)
        case .install(let url):
            Task { await installFromUrl(urlStr: url.absoluteString) }
        }
    }

    /// Clear the placeholder only if it is still the install that
    /// asked: a finishing install must never clear a newer one's
    /// placeholder.
    private func clearPendingInstall(id: UUID) {
        if sharedModel.pendingInstall?.id == id {
            sharedModel.pendingInstall = nil
        }
    }

    private func setPendingPhase(_ phase: PendingInstall.Phase, id: UUID) {
        if sharedModel.pendingInstall?.id == id {
            sharedModel.pendingInstall?.phase = phase
        }
    }

    private func showInstallBusy() {
        errorInfo = "lc.appList.installBusy".loc
        errorShow = true
    }

    /// Pick up a download request the sources tab left in
    /// pendingInstall. Called on appear and whenever a new pending
    /// install appears, so it works whether this view was already
    /// mounted (tab visited before) or mounts only when the user
    /// lands on the apps tab. Clearing downloadURL first marks the
    /// request consumed, so the two call sites cannot double-run it.
    private func consumePendingInstall() {
        guard let pending = sharedModel.pendingInstall,
              let downloadURL = pending.downloadURL else {
            return
        }
        sharedModel.pendingInstall?.downloadURL = nil
        if isRearranging {
            endRearranging()
        }
        Task { await installFromUrl(urlStr: downloadURL.absoluteString, metadata: pending) }
    }

    @ViewBuilder
    private func normalSlotCell(slot: LCAppGridSlot) -> some View {
        if let app = slot.app {
            gridCell(for: app, allowsMenuDrag: true)
        } else {
            emptySlotCell(editing: false)
        }
    }

    /// An empty slot keeps the exact height of an icon cell (icon +
    /// spacing + two-line name) so rows stay aligned. In edit mode it
    /// shows a dashed placeholder as a drop target; outside edit mode
    /// it is invisible blank space that still long-presses into edit
    /// mode like any other blank area.
    private func emptySlotCell(editing: Bool) -> some View {
        VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: gridIconSize * IconImageView.cornerRadiusRatio)
                .strokeBorder(
                    Color.secondary.opacity(editing ? 0.35 : 0),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                )
                .background(
                    RoundedRectangle(cornerRadius: gridIconSize * IconImageView.cornerRadiusRatio)
                        .fill(Color.secondary.opacity(editing ? 0.08 : 0))
                )
                .frame(width: gridIconSize, height: gridIconSize)
            Color.clear
                .frame(height: 30)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            if isRearranging {
                endRearranging()
            }
        }
        .onLongPressGesture(minimumDuration: 0.45, maximumDistance: 12) {
            if !isRearranging {
                beginRearranging()
            }
        }
    }

    /// Blank-area behavior, home-screen style: long-press enters edit
    /// mode, tap while editing leaves it. Applied to the grid's
    /// background (the gaps between icons) and the blank area below
    /// the grid; icon cells cover their own frames, so their tap and
    /// context menu are unaffected. Movement cancels both gestures,
    /// so scrolling still wins over a moving finger.
    private func blankArea<Content: View>(_ content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onTapGesture {
                if isRearranging {
                    endRearranging()
                }
            }
            .onLongPressGesture(minimumDuration: 0.45, maximumDistance: 12) {
                if !isRearranging {
                    beginRearranging()
                }
            }
    }

    private func rearrangeSlotCell(slot: LCAppGridSlot, frame: CGRect, containerWidth: CGFloat) -> some View {
        let isDragging = draggingSlotIndex == slot.index
        var offset = CGSize.zero
        if isDragging, let dragLocation {
            offset = CGSize(
                width: dragLocation.x - frame.midX,
                height: dragLocation.y - frame.midY
            )
        }
        let isDragTarget = dragTargetSlotIndex == slot.index && draggingSlotIndex != slot.index
        return Group {
            if let app = slot.app {
                LCAppGridCell(
                    model: app,
                    delegate: self,
                    darkModeIcon: darkModeIcon,
                    onCustomBackground: hasCustomBackground,
                    iconSize: gridIconSize,
                    onError: { message in
                        errorInfo = message
                        errorShow = true
                    },
                    onUninstallRequest: { app in
                        uninstallTarget = app
                        uninstallConfirmPresented = true
                    },
                    isEditing: true,
                    isDragging: isDragging,
                    dragOffset: offset,
                    wigglePhase: slot.index % 2 == 0,
                    onDragChanged: { location in
                        updateDrag(slotIndex: slot.index, location: location, containerWidth: containerWidth)
                    },
                    onDragEnded: {
                        endDrag()
                    }
                )
            } else {
                emptySlotCell(editing: true)
            }
        }
        // Drag-target wash covers only the icon square (top-centered),
        // not the whole cell incl. the name; fades in/out as the
        // target slot changes.
        .overlay(alignment: .top) {
            RoundedRectangle(cornerRadius: gridIconSize * IconImageView.cornerRadiusRatio, style: .continuous)
                .fill(Color.accentColor.opacity(isDragTarget ? 0.18 : 0))
                .frame(width: gridIconSize, height: gridIconSize)
                .allowsHitTesting(false)
                .animation(.easeInOut(duration: 0.15), value: isDragTarget)
        }
        .zIndex(isDragging ? 1 : 0)
    }

    /// Extra empty slots shown below the layout in edit mode so icons
    /// can be dropped past the current end, leaving empty rows behind.
    /// One phone row; iPad columns are adaptive, so show more.
    private var editExtraSlotCount: Int {
        SharedModel.isPhone ? 4 : 8
    }

    private var renderedRearrangeSlots: [LCAppModel?] {
        rearrangeSlots + Array<LCAppModel?>(repeating: nil, count: editExtraSlotCount)
    }

    private var canEditLayout: Bool {
        sharedModel.pendingInstall == nil &&
        searchContext.query.isEmpty &&
        searchContext.debouncedQuery.isEmpty &&
        !filteredApps.isEmpty
    }

    private func beginRearranging() {
        // Searching shows the compact filtered grid and never enters
        // edit mode; the hidden section does not take part either.
        // No rearranging while an install placeholder is up: the
        // placeholder is not a rearrangeable slot, and dropping an
        // icon where the new app will land would fight the layout
        // the install is about to join.
        guard !isRearranging, canEditLayout else {
            return
        }
        // From a layout with blank slots, edit those slots; otherwise
        // snapshot the order on screen. Nothing is saved until an icon
        // actually moves.
        rearrangeSlots = customLayoutSlots ?? filteredApps.map { Optional($0) }
        rearrangeDirty = false
        draggingSlotIndex = nil
        dragLocation = nil
        dragTargetSlotIndex = nil
        menuDragLocationOffset = .zero
        withAnimation(.easeInOut(duration: 0.2)) {
            isRearranging = true
        }
    }

    private func endRearranging() {
        if rearrangeDirty {
            saveRearrangeSlots()
        }
        rearrangeDirty = false
        draggingSlotIndex = nil
        dragLocation = nil
        dragTargetSlotIndex = nil
        menuDragLocationOffset = .zero
        withAnimation(.easeInOut(duration: 0.2)) {
            isRearranging = false
        }
    }

    /// The slot under the finger: frames expanded by half the grid
    /// spacing so the gaps belong to the nearest slot. Outside every
    /// expanded frame there is no target and the icon snaps back.
    private func targetSlotIndex(at location: CGPoint, containerWidth: CGFloat) -> Int? {
        guard containerWidth > 0 else {
            return nil
        }
        var bestIndex: Int?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        let count = renderedRearrangeSlots.count
        for index in 0..<count {
            let frame = rearrangeCellFrame(index: index, containerWidth: containerWidth)
            guard frame.insetBy(dx: -10, dy: -10).contains(location) else {
                continue
            }
            let dx = location.x - frame.midX
            let dy = location.y - frame.midY
            let distance = dx * dx + dy * dy
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = index
            }
        }
        return bestIndex
    }

    private func updateDrag(slotIndex: Int, location: CGPoint, containerWidth: CGFloat) {
        // The cell's high-priority drag gesture wins over the scroll
        // view's pan when the touch starts on an icon, so dragging an
        // icon never scrolls; scrolling still works from empty slots
        // and blank areas. Other icons do not move out of the way.
        if draggingSlotIndex == nil {
            draggingSlotIndex = slotIndex
        }
        guard draggingSlotIndex == slotIndex else {
            return
        }
        dragLocation = location
        dragTargetSlotIndex = targetSlotIndex(at: location, containerWidth: containerWidth)
    }

    private var gridContainerWidth: CGFloat {
        gridAnchor.windowFrame?.width ?? 0
    }

    /// Convert a window-coordinate point (the window pan recognizer
    /// that takes over from the context menu) to the grid container's
    /// local coordinate space.
    private func gridLocalPoint(fromWindowPoint point: CGPoint) -> CGPoint? {
        guard let origin = gridAnchor.windowFrame?.origin else { return nil }
        return CGPoint(x: point.x - origin.x, y: point.y - origin.y)
    }

    private func configureMenuDragTracker() {
        menuDragTracker.canBeginDrag = { _ in
            self.canEditLayout
        }
        menuDragTracker.onDragBegan = { app, windowPoint in
            self.beginMenuDrag(for: app, windowPoint: windowPoint)
        }
        menuDragTracker.onDragMoved = { windowPoint in
            guard let sourceIndex = self.draggingSlotIndex,
                  let location = self.gridDragLocation(fromWindowPoint: windowPoint) else {
                return
            }
            self.updateDrag(
                slotIndex: sourceIndex,
                location: location,
                containerWidth: self.gridContainerWidth
            )
        }
        menuDragTracker.onDragEnded = { windowPoint in
            if let sourceIndex = self.draggingSlotIndex,
               let location = self.gridDragLocation(fromWindowPoint: windowPoint) {
                self.updateDrag(
                    slotIndex: sourceIndex,
                    location: location,
                    containerWidth: self.gridContainerWidth
                )
            }
            self.endDrag()
        }
        menuDragTracker.onDragCancelled = {
            self.cancelDrag()
        }
    }

    /// Long press opened the menu and the finger kept moving: enter
    /// edit mode and immediately pick up that icon as the dragged one,
    /// so the same continuous touch keeps reordering the grid.
    private func beginMenuDrag(for app: LCAppModel, windowPoint: CGPoint) {
        guard !isRearranging, canEditLayout else {
            return
        }
        beginRearranging()
        guard isRearranging,
              let sourceIndex = rearrangeSlots.firstIndex(where: { $0 === app }) else {
            if isRearranging {
                endRearranging()
            }
            return
        }
        guard let pointer = gridLocalPoint(fromWindowPoint: windowPoint) else {
            return
        }
        // Keep the relative grab position: the cell center stays where
        // it was and follows the finger's translation from here on.
        let frame = rearrangeCellFrame(index: sourceIndex, containerWidth: gridContainerWidth)
        menuDragLocationOffset = CGSize(
            width: frame.midX - pointer.x,
            height: frame.midY - pointer.y
        )
        let location = CGPoint(x: frame.midX, y: frame.midY)
        draggingSlotIndex = sourceIndex
        dragLocation = location
        dragTargetSlotIndex = targetSlotIndex(at: location, containerWidth: gridContainerWidth)
    }

    /// Pointer position in grid coordinates, shifted by the grab offset
    /// captured when the drag started so the icon tracks the finger.
    private func gridDragLocation(fromWindowPoint point: CGPoint) -> CGPoint? {
        guard let local = gridLocalPoint(fromWindowPoint: point) else { return nil }
        return CGPoint(
            x: local.x + menuDragLocationOffset.width,
            y: local.y + menuDragLocationOffset.height
        )
    }

    /// Cancel an in-flight drag without moving anything (edit mode,
    /// with any already-made changes still pending, stays active).
    private func cancelDrag() {
        draggingSlotIndex = nil
        dragLocation = nil
        dragTargetSlotIndex = nil
        menuDragLocationOffset = .zero
    }

    private func endDrag() {
        defer {
            draggingSlotIndex = nil
            dragLocation = nil
            dragTargetSlotIndex = nil
            menuDragLocationOffset = .zero
        }
        guard let source = draggingSlotIndex,
              let target = dragTargetSlotIndex,
              target != source,
              rearrangeSlots.indices.contains(source),
              rearrangeSlots[source] != nil,
              // Frames can briefly outlive a layout that just shrank.
              target < renderedRearrangeSlots.count else {
            return
        }
        // Drop on an empty slot: the icon moves there and its old slot
        // stays empty. Drop on another icon: the icons between the
        // target and the nearest free slot (the dragged icon's own
        // vacated slot at the latest) shift aside one step and the
        // icon takes the target slot. Dragging toward the start
        // pushes the icons up to the nearest gap later; dragging
        // toward the end pulls the icons from the nearest gap
        // earlier. Dropping on an extra slot past the end extends the
        // layout, keeping the gap before it.
        var slots = renderedRearrangeSlots
        let moved = slots[source]
        slots[source] = nil
        if slots[target] == nil {
            slots[target] = moved
        } else if target < source {
            // The vacated slot is to the right, so a gap exists.
            var gap = target
            while slots[gap] != nil {
                gap += 1
            }
            for i in stride(from: gap, to: target, by: -1) {
                slots[i] = slots[i - 1]
            }
            slots[target] = moved
        } else {
            // The vacated slot is to the left, so a gap exists.
            var gap = target
            while slots[gap] != nil {
                gap -= 1
            }
            for i in gap..<target {
                slots[i] = slots[i + 1]
            }
            slots[target] = moved
        }
        while let last = slots.last, last == nil {
            slots.removeLast()
        }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            rearrangeSlots = slots
        }
        rearrangeDirty = true
        saveRearrangeSlots()
    }

    private func saveRearrangeSlots() {
        let manager = layoutManager
        var slots = rearrangeSlots
        while let last = slots.last, last == nil {
            slots.removeLast()
        }
        // Empty slots persist as empty-string entries. An app without a
        // unique identifier also lands here as an empty entry and is
        // then refilled into the first empty slot on the next render,
        // same as a new install.
        let slotIds: [String] = slots.map { slot in
            slot.flatMap { manager.identifier(for: $0) } ?? ""
        }
        let placedIds = Set(slotIds.filter { !$0.isEmpty })
        // Keep ids that were not on screen (hidden apps) in their
        // previous relative order after the slots.
        let remainingIds = manager.layoutOrder.filter {
            !$0.isEmpty && !placedIds.contains($0)
        }
        manager.layoutOrder = slotIds + remainingIds
    }

    private var hiddenAppsGrid: some View {
        LazyVGrid(columns: gridColumns, spacing: 20) {
            ForEach(filteredHiddenApps, id: \.self) { app in
                if sharedModel.isHiddenAppUnlocked {
                    gridCell(for: app)
                } else {
                    LCAppSkeletonGridCell(iconSize: gridIconSize)
                        .onTapGesture {
                            Task { await authenticateUser() }
                        }
                }
            }
            .animation(.easeInOut, value: sharedModel.isHiddenAppUnlocked)
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        HStack {
            Text(title)
                .font(.system(.title2).bold())
                .foregroundColor(hasCustomBackground ? .white : .primary)
                .shadow(color: .black.opacity(hasCustomBackground ? 0.45 : 0), radius: 2, x: 0, y: 1)
            Spacer()
        }
    }

    init() {
        _installOptions = State(initialValue: [])
    }
    
    var body: some View {
        NavigationView {
            ZStack {
                LCHomeBackgroundView(
                    fileName: homeBackgroundFileName,
                    blur: homeBackgroundBlur,
                    dim: homeBackgroundDim
                )

            // ScrollViewReader only exists so a new install
            // placeholder can be scrolled into view.
            ScrollViewReader { scrollProxy in
                ScrollView {
                    NavigationLink(
                        destination: navigateTo,
                        isActive: $isNavigationActive,
                        label: {
                            EmptyView()
                    })
                    .hidden()

                    if isRearranging {
                        // All slots live in the view tree at once (no
                        // LazyVGrid), so every icon already exists when
                        // the drop animation starts and slides from its
                        // old slot instead of being lazily created and
                        // flying in from offscreen. Positions come from
                        // the same grid math as the non-edit arrangements.
                        GeometryReader { geo in
                            let width = max(geo.size.width, 1)
                            let cellWidth = rearrangeCellWidth(containerWidth: width)
                            ZStack(alignment: .topLeading) {
                                ForEach(makeSlots(renderedRearrangeSlots)) { slot in
                                    let frame = rearrangeCellFrame(index: slot.index, containerWidth: width)
                                    rearrangeSlotCell(slot: slot, frame: frame, containerWidth: width)
                                        .frame(width: cellWidth, height: gridCellHeight)
                                        .offset(x: frame.minX, y: frame.minY)
                                }
                            }
                            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                            .background(blankArea(Color.clear))
                            .coordinateSpace(name: LCAppGridCoordinateSpace.name)
                        }
                        .frame(height: rearrangeGridHeight)
                        .background(LCWindowFrameReader(anchor: gridAnchor))
                    } else if let slots = customLayoutSlots {
                        // Free placement in effect: empty slots stay
                        // empty instead of icons compacting forward.
                        // The install placeholder takes the first
                        // empty slot — where the new app will land —
                        // or a new slot at the end when there is none.
                        let pending = placeholderPendingInstall
                        let pendingSlotIndex = pending == nil
                            ? nil
                            : (slots.firstIndex(where: { $0 == nil }) ?? slots.count)
                        let displaySlots = pendingSlotIndex == slots.count
                            ? slots + [nil]
                            : slots
                        LazyVGrid(columns: gridColumns, spacing: 20) {
                            ForEach(makeSlots(displaySlots)) { slot in
                                if slot.index == pendingSlotIndex, let pending {
                                    pendingInstallCell(pending)
                                } else {
                                    normalSlotCell(slot: slot)
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                        .background(blankArea(Color.clear))
                        .background(LCWindowFrameReader(anchor: gridAnchor))
                        .animation(searchContext.isTyping ? nil : .easeInOut, value: filteredApps)
                    } else {
                        LazyVGrid(columns: gridColumns, spacing: 20) {
                            ForEach(filteredApps, id: \.self) { app in
                                gridCell(for: app, allowsMenuDrag: true)
                            }
                            .transition(.scale)
                            if let pending = placeholderPendingInstall {
                                pendingInstallCell(pending)
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                        .background(blankArea(Color.clear))
                        .background(LCWindowFrameReader(anchor: gridAnchor))
                        .animation(searchContext.isTyping ? nil : .easeInOut, value: filteredApps)
                    }

                    VStack {
                        if LCUtils.appGroupUserDefault.bool(forKey: "LCStrictHiding") {
                            if sharedModel.isHiddenAppUnlocked {
                                VStack(spacing: 12) {
                                    sectionHeader("lc.appList.hiddenApps".loc)

                                    LazyVGrid(columns: gridColumns, spacing: 20) {
                                        ForEach(filteredHiddenApps, id: \.self) { app in
                                            gridCell(for: app)
                                        }
                                        .transition(.scale)
                                    }
                                }
                                .padding(.horizontal, 20)
                                .padding(.top, 24)
                                .transition(.opacity)
                                .animation(searchContext.isTyping ? nil : .easeInOut, value: filteredHiddenApps)

                                if sharedModel.hiddenApps.count == 0 {
                                    Text("lc.appList.hideAppTip".loc)
                                        .foregroundColor(hasCustomBackground ? .white.opacity(0.85) : .gray)
                                        .shadow(color: .black.opacity(hasCustomBackground ? 0.45 : 0), radius: 2, x: 0, y: 1)
                                        .padding(.top, 8)
                                }
                            }
                        } else if sharedModel.hiddenApps.count > 0 {
                            VStack(spacing: 12) {
                                sectionHeader("lc.appList.hiddenApps".loc)

                                hiddenAppsGrid
                            }
                            .padding(.horizontal, 20)
                            .padding(.top, 24)
                            .animation(searchContext.isTyping ? nil : .easeInOut, value: filteredHiddenApps)
                        }

                        let appCount = sharedModel.isHiddenAppUnlocked ? filteredApps.count + filteredHiddenApps.count : filteredApps.count
                        Text(appCount > 0 || searchContext.debouncedQuery != "" ? "lc.appList.appCounter %lld".localizeWithFormat(appCount) : (sharedModel.multiLCStatus == 2 ? "lc.appList.convertToSharedToShowInLC2".loc : "lc.appList.installTip".loc))
                            .padding(.horizontal)
                            .padding(.top, 24)
                            .padding(.bottom, 12)
                            .foregroundColor(hasCustomBackground ? .white.opacity(0.85) : .gray)
                            .shadow(color: .black.opacity(hasCustomBackground ? 0.45 : 0), radius: 2, x: 0, y: 1)
                            .animation(searchContext.isTyping ? nil : .easeInOut, value: appCount)
                            .onTapGesture(count: 3) {
                                Task { await authenticateUser() }
                            }
                    }.animation(searchContext.isTyping ? nil : .easeInOut, value: LCUtils.appGroupUserDefault.bool(forKey: "LCStrictHiding"))
                    // The hidden section does not take part in free
                    // placement; freeze it while editing so a drag
                    // ending over it cannot launch or open a menu.
                    .allowsHitTesting(!isRearranging)

                    // Blank area below the grid: long-press enters edit
                    // mode, tap while editing leaves it. This is the
                    // reliable blank target when icons fill the grid
                    // and only thin gaps remain between them.
                    blankArea(
                        Color.clear
                            .frame(maxWidth: .infinity)
                            .frame(height: 72)
                    )

                    if sharedModel.multiLCStatus == 2 {
                        Text("lc.appList.manageInPrimaryTip".loc)
                            .foregroundColor(hasCustomBackground ? .white.opacity(0.85) : .gray)
                            .shadow(color: .black.opacity(hasCustomBackground ? 0.45 : 0), radius: 2, x: 0, y: 1)
                            .padding()
                    }

                }
                .softTopScrollEdge()
            // Searchable must live on the content inside the navigation
            // view (not on the NavigationView itself) with the automatic
            // drawer placement, otherwise the search bar never hides
            // again when scrolling up.
            .searchable(
                text: $searchContext.query,
                placement: .navigationBarDrawer(displayMode: .automatic)
            )
            .homeNavigationBarMaterial(hasCustomBackground)
            .coordinateSpace(name: "scroll")
            .onAppear {
                configureMenuDragTracker()
                if !didAppear {
                    onAppear()
                }
                // A source install may have claimed the placeholder
                // before this view ever mounted; pick it up now and
                // bring the placeholder into view once the tab
                // switch has settled.
                consumePendingInstall()
                consumeAppRequest()
                if let pendingId = sharedModel.pendingInstall?.id {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        withAnimation {
                            scrollProxy.scrollTo(pendingId, anchor: .center)
                        }
                    }
                }
            }
            .onChange(of: sharedModel.pendingInstall?.id) { pendingId in
                if sharedModel.pendingInstall?.phase == .downloading {
                    // Indeterminate until the first progress callback,
                    // not whatever the previous download ended at.
                    downloadHelper.downloadProgress = -1
                }
                // New install, or the last one cleared: drop the old
                // observer and percentage so nothing stale carries
                // over to the next install.
                installObserver?.invalidate()
                installObserver = nil
                installProgressPercentage = 0.0
                consumePendingInstall()
                if let pendingId {
                    // Let the placeholder land in the grid first.
                    DispatchQueue.main.async {
                        withAnimation {
                            scrollProxy.scrollTo(pendingId, anchor: .center)
                        }
                    }
                }
            }
            .onChange(of: sharedModel.appRequest) { _ in
                consumeAppRequest()
            }
            .onChange(of: searchContext.query) { query in
                // Searching always shows the compact filtered grid.
                if !query.isEmpty && isRearranging {
                    endRearranging()
                }
            }

            .navigationTitle("lc.appList.myApps".loc)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if sharedModel.multiLCStatus != 2 {
                        // The placeholder icon carries the progress
                        // now, so the + menu stays put while
                        // installing; tapping an entry while busy
                        // explains itself instead of vanishing into
                        // a spinner.
                        Menu {
                            Button("lc.appList.installFromIpa".loc, systemImage: "doc.badge.plus", action: {
                                if sharedModel.pendingInstall != nil {
                                    showInstallBusy()
                                } else {
                                    choosingIPA = true
                                }
                            })
                            Button("lc.appList.installFromUrl".loc, systemImage: "link.badge.plus", action: {
                                Task{ await startInstallFromUrl() }
                            })
                        } label: {
                            Label("add", systemImage: "plus")
                        }
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    if(UserDefaults.sideStoreExist()) {
                        Button {
                            LCUtils.openSideStore(delegate: modelDelegate)
                        } label: {
                            IconImageView(icon: BuiltInSideStoreAppInfo.shared.iconIsDarkIcon(darkModeIcon))
                                .frame(width: UIFont.preferredFont(forTextStyle: .body).lineHeight, height: UIFont.preferredFont(forTextStyle: .body).lineHeight)

                        }
                    } else {
                        Button("Help", systemImage: "questionmark") {
                            helpPresent = true
                        }
                    }
                    

                }
                
                ToolbarItem(placement: .topBarTrailing) {
                    Button("lc.appList.openLink".loc, systemImage: "link", action: {
                        Task { await onOpenWebViewTapped() }
                    })
                }
                
                ToolbarItem(placement: .topBarTrailing) {
                    if isRearranging {
                        Button("lc.common.done".loc) {
                            endRearranging()
                        }
                        .font(.body.bold())
                    } else {
                        Button("lc.appList.editLayout".loc, systemImage: "square.grid.2x2") {
                            beginRearranging()
                        }
                        .disabled(!canEditLayout)
                    }
                }
            }
            } // ScrollViewReader
            } // ZStack
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .alert("lc.common.error".loc, isPresented: $errorShow){
            Button("lc.common.ok".loc, action: {
            })
            Button("lc.common.copy".loc, action: {
                copyError()
            })
        } message: {
            Text(errorInfo)
        }
        .alert("lc.appBanner.confirmUninstallTitle".loc, isPresented: $uninstallConfirmPresented) {
            Button(role: .destructive) {
                confirmUninstall()
            } label: {
                Text("lc.appBanner.uninstall".loc)
            }
            Button("lc.common.cancel".loc, role: .cancel) {
                uninstallTarget = nil
            }
        } message: {
            Text("lc.appBanner.confirmUninstallMsg %@".localizeWithFormat(uninstallTarget?.displayName ?? ""))
        }
        .alert("lc.appBanner.deleteDataTitle".loc, isPresented: $uninstallDeleteDataPresented) {
            Button(role: .destructive) {
                performUninstall(removeData: true)
            } label: {
                Text("lc.common.delete".loc)
            }
            Button("lc.common.no".loc, role: .cancel) {
                performUninstall(removeData: false)
            }
        } message: {
            Text("lc.appBanner.deleteDataMsg %@".localizeWithFormat(uninstallTarget?.displayName ?? ""))
        }
        .betterFileImporter(isPresented: $choosingIPA, types: [.ipa, .tipa], multiple: false, callback: { fileUrls in
            Task { await startInstallApp(fileUrls[0]) }
        }, onDismiss: {
            choosingIPA = false
        })
        .alert("lc.appList.installation".loc, isPresented: $installReplaceAlert.show) {
            ForEach(installOptions, id: \.self) { installOption in
                Button(role: installOption.isReplace ? .destructive : nil, action: {
                    installReplaceAlert.close(result: installOption)
                }, label: {
                    Text(installOption.isReplace ? installOption.nameOfFolderToInstall : "lc.appList.installAsNew".loc)
                })
            
            }
            Button(role: .cancel, action: {
                installReplaceAlert.close(result: nil)
            }, label: {
                Text("lc.appList.abortInstallation".loc)
            })
        } message: {
            Text("lc.appList.installReplaceTip".loc)
        }
        .alert("lc.webView.runApp".loc, isPresented: $runWhenMultitaskAlert.show) {
            Button(role: .destructive) {
                runWhenMultitaskAlert.close(result: true)
            } label: {
                Text("lc.common.continue".loc)
            }
            Button("lc.common.cancel".loc, role: .cancel) {
                runWhenMultitaskAlert.close(result: false)
            }
        } message: {
            Text("lc.appBanner.confirmRunWhenMultitasking".loc)
        }
        .alert("lc.appList.generatedIconStyleSelector.title".loc, isPresented:$generatedIconStyleSelector.show) {
            Button {
                generatedIconStyleSelector.close(result: .Light)
            } label: {
                Text("lc.appList.generatedIconStyleSelector.light".loc)
            }
            Button {
                generatedIconStyleSelector.close(result: .Dark)
            } label: {
                Text("lc.appList.generatedIconStyleSelector.dark".loc)
            }
            Button {
                generatedIconStyleSelector.close(result: .Original)
            } label: {
                Text("lc.appList.generatedIconStyleSelector.original".loc)
            }
            Button("lc.common.cancel".loc, role: .cancel) {
                generatedIconStyleSelector.close(result: nil)
            }
        }
        .textFieldAlert(
            isPresented: $webViewUrlInput.show,
            title:  "lc.appList.enterUrlTip".loc,
            text: $webViewUrlInput.initVal,
            placeholder: "scheme://",
            action: { newText in
                webViewUrlInput.close(result: newText)
            },
            actionCancel: {_ in
                webViewUrlInput.close(result: nil)
            }
        )
        .textFieldAlert(
            isPresented: $installUrlInput.show,
            title:  "lc.appList.installUrlInputTip".loc,
            text: $installUrlInput.initVal,
            placeholder: "https://",
            action: { newText in
                installUrlInput.close(result: newText)
            },
            actionCancel: {_ in
                installUrlInput.close(result: nil)
            }
        )
        .sheet(isPresented: $jitAlert.show, onDismiss: {
            jitAlert.close(result: false)
        }) {
            JITEnablingModal
        }
        .onChange(of: jitAlert.show) { newValue in
            sharedModel.isJITModalOpen = newValue
        }
        .fullScreenCover(isPresented: $webViewOpened) {
            LCWebView(url: $webViewURL, isPresent: $webViewOpened, itmsServicesHandler: { urlStr in
                await installFromPlist(urlStr: urlStr)
            })
        }
        .fullScreenCover(isPresented: $safariViewOpened) {
            SafariView(url: $safariViewURL)
        }
        .sheet(isPresented: $helpPresent) {
            LCHelpView(isPresent: $helpPresent)
        }
        .onAppear() {
            configureMenuDragTracker()
            if !isViewAppeared {
                if let webpageUrlStr = UserDefaults.standard.string(forKey: "webPageToOpen") {
                    Task { await openWebView(urlString: webpageUrlStr) }
                    UserDefaults.standard.set(nil, forKey: "webPageToOpen")
                }
                
                guard sharedModel.selectedTab == "apps", let link = sharedModel.deepLink else { return }
                sharedModel.deepLink = nil
                handleURL(url: link)
                isViewAppeared = true
            }
        }
        .onChange(of: sharedModel.deepLink) { link in
            guard sharedModel.selectedTab == "apps", let link else { return }
            sharedModel.deepLink = nil
            handleURL(url: link)
        }
        .onDrop(of: [.url], isTargeted: nil) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, error in
                guard let url else { return }
                Task {
                    guard let urlToOpen = await webViewUrlInput.open(initVal: url.absoluteString), urlToOpen != "" else {
                        return
                    }
                    await openWebView(urlString: urlToOpen)
                }
            }
            return true
        }
    }
    
    var JITEnablingModal : some View {
        NavigationView {
            ScrollViewReader { proxy in
                ScrollView {
                    Text("lc.appBanner.waitForJitMsg".loc)
                        .padding(.vertical)
                        .id(0)
                    
                    HStack {
                        Text(jitLog)
                            .font(.system(size: 12).monospaced())
                            .fixedSize(horizontal: false, vertical: false)
                            .textSelection(.enabled)
                        Spacer()
                    }
                    
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal)
                .onAppear {
                    proxy.scrollTo(0)
                }
            }
            .navigationTitle("lc.appBanner.waitForJitTitle".loc)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("lc.common.cancel".loc, role: .cancel) {
                        jitAlert.close(result: false)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        jitAlert.close(result: true)
                    } label: {
                        Text("lc.appBanner.jitLaunchNow".loc)
                    }
                }
            }
        }
    }
    
    func onOpenWebViewTapped() async {
        guard let urlToOpen = await webViewUrlInput.open(), urlToOpen != "" else {
            return
        }
        await openWebView(urlString: urlToOpen)
        
    }
    func onAppear() {
        modelDelegate.onCloseNavigationView = {
            closeNavigationView()
        }
        modelDelegate.onJitLaunch = { appName, classicMode in
            await jitLaunch(appName: appName, classicMode: classicMode)
        }
        modelDelegate.onJitLaunchScript = { script, appName, classicMode in
            await jitLaunch(withScript: script, appName: appName, classicMode: classicMode)
        }
        modelDelegate.onJitLaunchPID = { pid, script, appName in
            await jitLaunch(withPID: pid, withScript: script, appName: appName)
        }
        modelDelegate.onShowRunWhenMultitaskAlert = {
            await showRunWhenMultitaskAlert()
        }
        for app in sharedModel.apps {
            app.delegate = modelDelegate
        }
        for app in sharedModel.hiddenApps {
            app.delegate = modelDelegate
        }
        didAppear = true
    }
    
    
    func openWebView(urlString: String) async {
        guard var urlToOpen = URLComponents(string: urlString), urlToOpen.url != nil else {
            errorInfo = "lc.appList.urlInvalidError".loc
            errorShow = true
            return
        }
        if urlToOpen.scheme == nil || urlToOpen.scheme! == "" {
            urlToOpen.scheme = "https"
        }
        
        if urlToOpen.scheme?.lowercased() == "itms-services" {
            await installFromPlist(urlStr: urlString)
            return
        }
        
        if urlToOpen.scheme != "https" && urlToOpen.scheme != "http" {
            var appToLaunch : LCAppModel? = nil
            var appListsToConsider = [sharedModel.apps]
            if sharedModel.isHiddenAppUnlocked || !LCUtils.appGroupUserDefault.bool(forKey: "LCStrictHiding") {
                appListsToConsider.append(sharedModel.hiddenApps)
            }
            appLoop:
            for appList in appListsToConsider {
                for app in appList {
                    if let schemes = app.appInfo.urlSchemes() {
                        for scheme in schemes {
                            if let scheme = scheme as? String, scheme == urlToOpen.scheme {
                                appToLaunch = app
                                break appLoop
                            }
                        }
                    }
                }
            }


            guard let appToLaunch = appToLaunch else {
                errorInfo = "lc.appList.schemeCannotOpenError %@".localizeWithFormat(urlToOpen.scheme!)
                errorShow = true
                return
            }
            
            if appToLaunch.appInfo.isLocked && !sharedModel.isHiddenAppUnlocked {
                do {
                    if !(try await LCUtils.authenticateUser()) {
                        return
                    }
                } catch {
                    errorInfo = error.localizedDescription
                    errorShow = true
                    return
                }
            }
            
            do {
                try await appToLaunch.runApp(urlStr: urlToOpen.url!.absoluteString)
            } catch {
                errorInfo = error.localizedDescription
                errorShow = true
            }
            
            return
        }
        webViewURL = urlToOpen.url!
        if webViewOpened {
            webViewOpened = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: {
                webViewOpened = true
            })
        } else {
            webViewOpened = true
        }
    }


    
    func startInstallApp(_ fileUrl:URL) async {
        guard sharedModel.pendingInstall == nil else {
            showInstallBusy()
            return
        }
        let pending = PendingInstall(
            name: fileUrl.deletingPathExtension().lastPathComponent,
            iconURL: nil,
            bundleId: nil,
            phase: .installing
        )
        sharedModel.pendingInstall = pending
        if isRearranging {
            endRearranging()
        }
        var installed = false
        defer {
            // On success installIpaFile clears the placeholder in
            // the same block that appends the app; every other exit
            // clears it here.
            if !installed {
                clearPendingInstall(id: pending.id)
            }
        }
        do {
            installed = try await installIpaFile(fileUrl, pendingId: pending.id)
            try FileManager.default.removeItem(at: fileUrl)
        } catch {
            errorInfo = error.localizedDescription
            errorShow = true
        }
    }
    
    nonisolated func decompress(_ path: String, _ destination: String ,_ progress: Progress) async -> Int32 {
        extract(path, destination, progress)
    }
    
    /// Returns true only when the app was appended (the placeholder
    /// is cleared in that same main-queue block, so the icon swaps
    /// atomically). False means the user cancelled a choice or an
    /// error was already shown; the caller clears the placeholder.
    func installIpaFile(_ url:URL, pendingId: UUID) async throws -> Bool {
        let fm = FileManager()
        setPendingPhase(.installing, id: pendingId)

        let installProgress = Progress.discreteProgress(totalUnitCount: 100)
        self.installObserver?.invalidate()
        self.installObserver = nil
        self.installProgressPercentage = 0.0
        self.installObserver = installProgress.observe(\.fractionCompleted) { p, v in
            DispatchQueue.main.async {
                // Ignore callbacks from an install that is no longer
                // the pending one, so a late update cannot overwrite
                // the next install's progress.
                guard sharedModel.pendingInstall?.id == pendingId else { return }
                self.installProgressPercentage = Float(p.fractionCompleted)
            }
        }
        defer {
            self.installObserver?.invalidate()
            self.installObserver = nil
            self.installProgressPercentage = 0.0
        }
        let decompressProgress = Progress.discreteProgress(totalUnitCount: 100)
        installProgress.addChild(decompressProgress, withPendingUnitCount: 80)
        let payloadPath = fm.temporaryDirectory.appendingPathComponent("Payload")
        if fm.fileExists(atPath: payloadPath.path) {
            try fm.removeItem(at: payloadPath)
        }
        
        // decompress
        guard await decompress(url.path, fm.temporaryDirectory.path, decompressProgress) == 0 else {
            throw "lc.appList.urlFileIsNotIpaError".loc
        }
        // extract() adds the archive sizes onto the initial total, so
        // its fraction stops just short of 1.0 (the ring read 99%)
        // even when every entry was written. Close the stage here.
        decompressProgress.completedUnitCount = decompressProgress.totalUnitCount

        // A package without a Payload directory (or an extraction
        // that produced nothing) is "bundle not found", not the raw
        // CocoaError from listing a missing directory.
        var payloadIsDirectory: ObjCBool = false
        guard fm.fileExists(atPath: payloadPath.path, isDirectory: &payloadIsDirectory),
              payloadIsDirectory.boolValue else {
            throw "lc.appList.bundleNotFondError".loc
        }
        let payloadContents = try fm.contentsOfDirectory(atPath: payloadPath.path)
        var appBundleName : String? = nil
        for fileName in payloadContents {
            if fileName.hasSuffix(".app") {
                appBundleName = fileName
                break
            }
        }
        guard let appBundleName = appBundleName else {
            throw "lc.appList.bundleNotFondError".loc
        }

        let appFolderPath = payloadPath.appendingPathComponent(appBundleName)
        
        guard let newAppInfo = LCAppInfo(bundlePath: appFolderPath.path) else {
            throw "lc.appList.infoPlistCannotReadError".loc
        }

        var appRelativePath = "\(newAppInfo.bundleIdentifier()!.sanitizeNonACSII()).app"
        var outputFolder = LCPath.bundlePath.appendingPathComponent(appRelativePath)
        var appToReplace : LCAppModel? = nil
        // Folder exist! show alert for user to choose which bundle to replace
        var sameBundleIdApp = sharedModel.apps.filter { app in
            return app.appInfo.bundleIdentifier()! == newAppInfo.bundleIdentifier()
        }
        if sameBundleIdApp.count == 0 {
            sameBundleIdApp = sharedModel.hiddenApps.filter { app in
                return app.appInfo.bundleIdentifier()! == newAppInfo.bundleIdentifier()
            }
            
            // we found a hidden app, we need to authenticate before proceeding
            if sameBundleIdApp.count > 0 && !sharedModel.isHiddenAppUnlocked {
                setPendingPhase(.awaitingChoice, id: pendingId)
                do {
                    if !(try await LCUtils.authenticateUser()) {
                        return false
                    }
                } catch {
                    errorInfo = error.localizedDescription
                    errorShow = true
                    return false
                }
                setPendingPhase(.installing, id: pendingId)
            }
            
        }
        
        if fm.fileExists(atPath: outputFolder.path) || sameBundleIdApp.count > 0 {
            appRelativePath = "\(newAppInfo.bundleIdentifier()!)_\(Int(CFAbsoluteTimeGetCurrent())).app"
            
            self.installOptions = [AppReplaceOption(isReplace: false, nameOfFolderToInstall: appRelativePath)]
            
            for app in sameBundleIdApp {
                self.installOptions.append(AppReplaceOption(isReplace: true, nameOfFolderToInstall: app.appInfo.relativeBundlePath, appToReplace: app))
            }

            let installOptionChosen: AppReplaceOption?
            if LCUtils.appGroupUserDefault.bool(forKey: "LCDefaultOverwriteInstall"),
               !sameBundleIdApp.isEmpty {
                // Default overwrite: no alert, no awaitingChoice phase.
                // Prefer the copy whose bundle folder matches the new
                // package's default folder name; fall back to the first.
                let defaultFolder = "\(newAppInfo.bundleIdentifier()!.sanitizeNonACSII()).app"
                let target = sameBundleIdApp.first {
                    $0.appInfo.relativeBundlePath == defaultFolder
                } ?? sameBundleIdApp[0]
                installOptionChosen = AppReplaceOption(
                    isReplace: true,
                    nameOfFolderToInstall: target.appInfo.relativeBundlePath,
                    appToReplace: target
                )
            } else {
                setPendingPhase(.awaitingChoice, id: pendingId)
                installOptionChosen = await installReplaceAlert.open()
                setPendingPhase(.installing, id: pendingId)
            }
            guard let installOptionChosen else {
                // user cancelled
                try fm.removeItem(at: payloadPath)
                return false
            }
            
            if let appToReplace = installOptionChosen.appToReplace, appToReplace.uiIsShared {
                outputFolder = LCPath.lcGroupBundlePath.appendingPathComponent(installOptionChosen.nameOfFolderToInstall)
            } else {
                outputFolder = LCPath.bundlePath.appendingPathComponent(installOptionChosen.nameOfFolderToInstall)
            }
            appRelativePath = installOptionChosen.nameOfFolderToInstall
            appToReplace = installOptionChosen.appToReplace
            if installOptionChosen.isReplace,
               sharedModel.pendingInstall?.id == pendingId {
                // Progress moves onto the replaced app's icon for
                // the rest of the install.
                sharedModel.pendingInstall?.targetFolder = installOptionChosen.nameOfFolderToInstall
                sharedModel.pendingInstall?.bundleId = newAppInfo.bundleIdentifier()
            }
            if installOptionChosen.isReplace {
                try fm.removeItem(at: outputFolder)
            }
        }
        // Move it!
        try fm.moveItem(at: appFolderPath, to: outputFolder)
        let finalNewApp = LCAppInfo(bundlePath: outputFolder.path)
        finalNewApp?.relativeBundlePath = appRelativePath
        
        guard let finalNewApp else {
            errorInfo = "lc.appList.appInfoInitError".loc
            errorShow = true
            return false
        }
        
        // patch and sign it
        var signError : String? = nil
        var signSuccess = false
        var signProgress : Progress? = nil
        await withUnsafeContinuation({ c in
            if appToReplace?.uiDontSign ?? false || LCUtils.appGroupUserDefault.bool(forKey: "LCDontSignApp") {
                finalNewApp.dontSign = true
            }
            finalNewApp.patchExecAndSignIfNeed(completionHandler: { success, error in
                signError = error
                signSuccess = success
                c.resume()
            }, progressHandler: { progress in
                guard let progress else { return }
                signProgress = progress
                installProgress.addChild(progress, withPendingUnitCount: 20)
            }, forceSign: false)
        })
        if let signProgress {
            // Close the signing stage explicitly: the progress
            // callback is throttled/possibly skipped on some paths,
            // which used to leave the ring stuck right below 100%.
            if signProgress.completedUnitCount < signProgress.totalUnitCount {
                signProgress.completedUnitCount = signProgress.totalUnitCount
            }
        } else {
            // Signing was skipped (no certificate, don't sign, or the
            // app was already signed): no sign progress was handed
            // over, so account for the remaining stage ourselves.
            let skippedSignProgress = Progress.discreteProgress(totalUnitCount: 1)
            skippedSignProgress.completedUnitCount = 1
            installProgress.addChild(skippedSignProgress, withPendingUnitCount: 20)
        }
        
        // we leave it unsigned even if signing failed
        if let signError {
            if signSuccess {
                errorInfo = "\("lc.appList.signSuccessWithError".loc)\n\n\(signError)"
            } else {
                errorInfo = signError.loc
            }
            errorShow = true
        }
        
        if let appToReplace {
            LCAppModel.copy(fromApp: appToReplace, toAppInfo: finalNewApp)
        } else {
            // enable SDK version spoof by defalut
            finalNewApp.spoofSDKVersion = true
        }
        finalNewApp.installationDate = Date.now
        
        DispatchQueue.main.async {
            if let appToReplace {
                let newAppModel = LCAppModel(appInfo: finalNewApp, delegate: modelDelegate)
                
                if appToReplace.uiIsHidden {
                    sharedModel.hiddenApps.removeAll { $0 == appToReplace }
                    sharedModel.hiddenApps.append(newAppModel)
                } else {
                    sharedModel.apps.removeAll { $0 == appToReplace }
                    sharedModel.apps.append(newAppModel)
                }

            } else {
                let newAppModel = LCAppModel(appInfo: finalNewApp, delegate: modelDelegate)
                sharedModel.apps.append(newAppModel)
                
                // add url schemes
                if let urlSchemes = finalNewApp.urlSchemes(), urlSchemes.count > 0 {
                    UserDefaults.lcShared().mutableArrayValue(forKey: "LCGuestURLSchemes")
                        .addObjects(from: urlSchemes as! [Any])
                }
            }

            // Clear the placeholder in the same block that appends
            // the app, so the two swap in one render.
            self.clearPendingInstall(id: pendingId)
        }
        return true
    }

    func startInstallFromUrl() async {
        guard sharedModel.pendingInstall == nil else {
            showInstallBusy()
            return
        }
        guard let installUrlStr = await installUrlInput.open(), installUrlStr.count > 0 else {
            return
        }
        if let url = URL(string:installUrlStr), url.scheme?.lowercased() == "itms-services" {
            await installFromPlist(urlStr: installUrlStr)
            return
        }
        await installFromUrl(urlStr: installUrlStr)
    }
    
    func installFromPlist(urlStr: String) async {
        guard sharedModel.pendingInstall == nil else {
            showInstallBusy()
            return
        }

        if sharedModel.multiLCStatus == 2 {
            errorInfo = "lc.appList.manageInPrimaryTip".loc
            errorShow = true
            return
        }
        
        var plistUrlStr = urlStr.trimmingCharacters(in: .whitespacesAndNewlines)
        
        if plistUrlStr.lowercased().hasPrefix("itms-services://") {
            if let urlComponents = URLComponents(string: plistUrlStr),
               let queryItems = urlComponents.queryItems,
               let urlParam = queryItems.first(where: { $0.name == "url" })?.value {
                plistUrlStr = urlParam
            } else {
                errorInfo = "lc.appList.plistInvalidError".loc
                errorShow = true
                return
            }
        }
        
        guard let plistUrl = URL(string: plistUrlStr) else {
            errorInfo = "lc.appList.urlInvalidError".loc
            errorShow = true
            return
        }

        // Claim the placeholder before fetching the plist; it is
        // handed to installFromUrl once the IPA URL is known, and
        // cleared here on every failure before that.
        let pending = PendingInstall(
            name: plistUrl.deletingPathExtension().lastPathComponent,
            iconURL: nil,
            bundleId: nil,
            phase: .downloading
        )
        sharedModel.pendingInstall = pending
        downloadHelper.downloadProgress = -1
        if isRearranging {
            endRearranging()
        }
        var handedOff = false
        defer {
            if !handedOff {
                clearPendingInstall(id: pending.id)
            }
        }

        do {
            let (data, _) = try await URLSession.shared.data(from: plistUrl)
            
            guard let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                  let items = plist["items"] as? [[String: Any]],
                  let firstItem = items.first,
                  let assets = firstItem["assets"] as? [[String: Any]] else {
                errorInfo = "lc.appList.plistParseError".loc
                errorShow = true
                return
            }
            
            var ipaUrlStr: String?
            for asset in assets {
                if let kind = asset["kind"] as? String, kind == "software-package",
                   let url = asset["url"] as? String {
                    ipaUrlStr = url
                    break
                }
            }
            
            guard let ipaUrlStr else {
                errorInfo = "lc.appList.plistNoIpaError".loc
                errorShow = true
                return
            }
            
            if let ipaName = URL(string: ipaUrlStr)?.deletingPathExtension().lastPathComponent,
               !ipaName.isEmpty {
                sharedModel.pendingInstall?.name = ipaName
            }
            handedOff = true
            await installFromUrl(urlStr: ipaUrlStr, metadata: pending)

        } catch {
            errorInfo = error.localizedDescription
            errorShow = true
        }
    }
    
    /// `metadata` is the placeholder the caller already claimed
    /// (sources tab, plist flow); nil means this call claims it,
    /// after checking no other install is running. Busy requests
    /// are told so, never silently dropped.
    func installFromUrl(urlStr: String, metadata: PendingInstall? = nil) async {
        if metadata == nil && sharedModel.pendingInstall != nil {
            showInstallBusy()
            return
        }

        if sharedModel.multiLCStatus == 2 {
            if let metadata {
                clearPendingInstall(id: metadata.id)
            }
            errorInfo = "lc.appList.manageInPrimaryTip".loc
            errorShow = true
            return
        }

        guard var installUrl = URL(string: urlStr) else {
            if let metadata {
                clearPendingInstall(id: metadata.id)
            }
            errorInfo = "lc.appList.urlInvalidError".loc
            errorShow = true
            return
        }

        let pending: PendingInstall
        if let metadata {
            pending = metadata
        } else {
            pending = PendingInstall(
                name: installUrl.deletingPathExtension().lastPathComponent,
                iconURL: nil,
                bundleId: nil,
                phase: installUrl.isFileURL ? .installing : .downloading
            )
            sharedModel.pendingInstall = pending
            downloadHelper.downloadProgress = -1
            if isRearranging {
                endRearranging()
            }
        }
        var installed = false
        defer {
            // Success clears the placeholder atomically with the
            // append inside installIpaFile; failure, cancellation
            // and aborted choices clear it here, so no dead
            // placeholder is left behind.
            if !installed {
                clearPendingInstall(id: pending.id)
            }
        }

        if installUrl.isFileURL {
            // install from local, we directly call local install method
            let fileExtension = installUrl.pathExtension.lowercased()
            if fileExtension != "ipa" && fileExtension != "tipa" {
                errorInfo = "lc.appList.urlFileIsNotIpaError".loc
                errorShow = true
                return
            }
            
            let fm = FileManager.default
            var didStartAccessing = false
            if !fm.isReadableFile(atPath: installUrl.path),
               let bookmarkData = LCUtils.appGroupUserDefault.data(forKey: "LCLaunchExtensionFileBookmark") {
                do {
                    var isStale = false
                    let resolvedURL = try URL(
                        resolvingBookmarkData: bookmarkData,
                        options: URL.BookmarkResolutionOptions(rawValue: 1 << 10),
                        relativeTo: nil,
                        bookmarkDataIsStale: &isStale
                    )
                    installUrl = resolvedURL
                    didStartAccessing = resolvedURL.startAccessingSecurityScopedResource()
                } catch {
                    errorInfo =  "Failed to resolve shared IPA bookmark: \(error.localizedDescription)"
                    errorShow = true
                    return
                }
            }

            if !fm.isReadableFile(atPath: installUrl.path) && !didStartAccessing {
                didStartAccessing = installUrl.startAccessingSecurityScopedResource()
            }

            if !fm.isReadableFile(atPath: installUrl.path) && !didStartAccessing {
                errorInfo = "lc.appList.ipaAccessError".loc
                errorShow = true
                return
            }
            
            defer {
                if didStartAccessing {
                    installUrl.stopAccessingSecurityScopedResource()
                }
            }
            
            do {
                installed = try await installIpaFile(installUrl, pendingId: pending.id)
            } catch {
                errorInfo = error.localizedDescription
                errorShow = true
            }
            
            do {
                // delete ipa if it's in inbox
                var shouldDelete = false
                if let documentsDirectory = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
                    let inboxURL = documentsDirectory.appendingPathComponent("Inbox")
                    shouldDelete = installUrl.deletingLastPathComponent().standardizedFileURL == inboxURL.standardizedFileURL
                }
                if shouldDelete {
                    try fm.removeItem(at: installUrl)
                }
            } catch {
                errorInfo = error.localizedDescription
                errorShow = true
            }
            return
        }
        
        do {
            let fileManager = FileManager.default
            let destinationURL = fileManager.temporaryDirectory.appendingPathComponent(installUrl.lastPathComponent)
            if fileManager.fileExists(atPath: destinationURL.path) {
                try fileManager.removeItem(at: destinationURL)
            }
            
            try await downloadHelper.download(url: installUrl, to: destinationURL)
            if downloadHelper.cancelled {
                return
            }
            installed = try await installIpaFile(destinationURL, pendingId: pending.id)
            try fileManager.removeItem(at: destinationURL)
        } catch {
            // A user-cancelled download can also surface as a thrown
            // URLSession error; that is not an error to report.
            if downloadHelper.cancelled {
                return
            }
            errorInfo = error.localizedDescription
            errorShow = true
        }
        
    }
    
    func removeApp(app: LCAppModel) {
        DispatchQueue.main.async {
            sharedModel.apps.removeAll { now in
                return app == now
            }
            sharedModel.hiddenApps.removeAll { now in
                return app == now
            }
            
        }
    }
    
    private func confirmUninstall() {
        guard let target = uninstallTarget else {
            return
        }
        if target.appInfo.containers.isEmpty {
            performUninstall(removeData: false)
        } else {
            // Let the first alert finish dismissing before presenting the
            // second one, otherwise SwiftUI drops the second presentation.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                uninstallDeleteDataPresented = true
            }
        }
    }

    private func performUninstall(removeData: Bool) {
        guard let target = uninstallTarget else {
            return
        }
        uninstallTarget = nil
        let appInfo = target.appInfo
        let containers = appInfo.containers
        do {
            guard let bundlePath = appInfo.bundlePath() else {
                throw CocoaError(.fileNoSuchFile)
            }

            let fileManager = FileManager.default
            try fileManager.removeItem(atPath: bundlePath)
            removeApp(app: target)

            if removeData {
                for container in containers {
                    let dataUUID = container.folderName
                    try fileManager.removeItem(at: LCPath.dataPath.appendingPathComponent(dataUUID))
                    LCUtils.removeAppKeychain(dataUUID: dataUUID)
                    sharedModel.appDataFolderNames.removeAll { $0 == dataUUID }
                }
            }
        } catch {
            errorInfo = error.localizedDescription
            errorShow = true
        }
    }

    func launchAppWithBundleId(bundleId : String, container : String?, urlStr: String? = nil, forceJIT: Bool? = nil) async {
        if bundleId == "" {
            return
        }
        var appFound : LCAppModel? = nil
        var isFoundAppLocked = false
        for app in sharedModel.apps {
            if app.appInfo.relativeBundlePath == bundleId {
                appFound = app
                if app.appInfo.isLocked {
                    isFoundAppLocked = true
                }
                break
            }
        }
        if appFound == nil && !LCUtils.appGroupUserDefault.bool(forKey: "LCStrictHiding") {
            for app in sharedModel.hiddenApps {
                if app.appInfo.relativeBundlePath == bundleId {
                    appFound = app
                    isFoundAppLocked = true
                    break
                }
            }
        }
        
        if appFound == nil && bundleId == "builtinSideStore" {
            appFound = LCAppModel(appInfo: BuiltInSideStoreAppInfo.shared)
        }
        
        if isFoundAppLocked && !sharedModel.isHiddenAppUnlocked {
            do {
                let result = try await LCUtils.authenticateUser()
                if !result {
                    return
                }
            } catch {
                errorInfo = error.localizedDescription
                errorShow = true
                return
            }
        }
        
        guard let appFound else {
            errorInfo = "lc.appList.appNotFoundError".loc
            errorShow = true
            return
        }

        do {
            try await appFound.runApp(multitask: nil, containerFolderName: container, urlStr: urlStr, forceJIT: forceJIT)
        } catch {
            errorInfo = error.localizedDescription
            errorShow = true
        }
        
    }
    
    func authenticateUser() async {
        do {
            if !(try await LCUtils.authenticateUser()) {
                return
            }
        } catch {
            errorInfo = error.localizedDescription
            errorShow = true
            return
        }
    }
    
    func jitLaunch(appName: String, classicMode: UInt) async {
        await jitLaunch(withScript: "", appName: appName, classicMode: classicMode)
    }

    func jitLaunch(withScript script: String, appName: String, classicMode: UInt) async {
        await MainActor.run {
            jitLog = ""
        }
        let enableJITTask = Task {
            
            let _ = await LCUtils.askForJIT(withScript: script, appName: appName, classicMode: classicMode) { newMsg in
                Task { await MainActor.run {
                    self.jitLog += "\(newMsg)\n"
                }}
            }
            guard let _ = JITEnablerType(rawValue: LCUtils.appGroupUserDefault.integer(forKey: "LCJITEnablerType")) else {
                return
            }
        }
        guard let result = await jitAlert.open(), result else {
            UserDefaults.standard.removeObject(forKey: "selected")
            enableJITTask.cancel()
            return
        }
        LCSharedUtils.launchToGuestApp(withClassicMode: classicMode)

    }
    
    func jitLaunch(withPID pid: Int, withScript script: String? = nil, appName: String) async {
        await MainActor.run {
            let encodedData = script?.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
                
            
            if let jitEnabler = JITEnablerType(rawValue: LCUtils.appGroupUserDefault.integer(forKey: "LCJITEnablerType")) {
                if jitEnabler == .StosDebug || jitEnabler == .StosDebugLC {
                    let encoded = encodedData.map { "&script=\($0)" } ?? ""
                    if jitEnabler == .StosDebugLC {
                        if let app = sharedModel.apps.first(where: { app in
                            return app.appInfo.urlSchemes().contains("stosdebug") &&
                            (sharedModel.multiLCStatus != 2 || app.appInfo.isShared)
                        }) {
                            if var url = URL(string: "stosdebug://enableJIT?bundleId=\(Bundle.main.bundleIdentifier!)&appName=\(appName)&pid=\(pid)&relaunchApp=false& forcePID=true\(encoded)") {
                                Task { await openWebView(urlString: url.absoluteString) }
                            }
                        } else {
                            errorInfo = "StosDebug is not found. Please install it first and switch it to shared app."
                            errorShow = true
                            return
                        }
                    } else {
                        if var url = URL(string: "stosdebug://enableJIT?bundleId=\(Bundle.main.bundleIdentifier!)&appName=\(appName)&pid=\(pid)&forcePID=true\(encoded)") {
                            UIApplication.shared.open(url)
                        }
                    }
                    return
                }
                
                let encoded = encodedData.map { "&script-data=\($0)" } ?? ""
                if let url = URL(string: "stikjit://enable-jit?bundle-id=\(Bundle.main.bundleIdentifier!)&pid=\(pid)\(encoded)") {
                    if jitEnabler == .StikJITLC {
                        if let app = sharedModel.apps.first(where: { app in
                            return app.appInfo.urlSchemes().contains("stikjit") &&
                            (sharedModel.multiLCStatus != 2 || app.appInfo.isShared)
                        }) {
                            Task { await openWebView(urlString: url.absoluteString) }
                        } else {
                            errorInfo = "StikDebug is not found. Please install it first and switch it to shared app."
                            errorShow = true
                            return
                        }
                    } else {
                        UIApplication.shared.open(url)
                    }
                }
            }
        }
    }

    func showRunWhenMultitaskAlert() async -> Bool {
        return await runWhenMultitaskAlert.open() ?? false
    }
    
    func installMdm(data: Data) {
        safariViewURL = URL(string:"data:application/x-apple-aspen-config;base64,\(data.base64EncodedString())")!
        safariViewOpened = true
    }
    
    func openNavigationView(view: AnyView) {
        navigateTo = view
        isNavigationActive = true
    }
    
    func promptForGeneratedIconStyle() async -> GeneratedIconStyle? {
        if #available(iOS 18.0, *) {
            return await generatedIconStyleSelector.open()
        } else {
            return .Light
        }
        
    }
    
    func closeNavigationView() {
        isNavigationActive = false
        navigateTo = nil
    }
    
    func copyError() {
        UIPasteboard.general.string = errorInfo
    }
    
    func handleURL(url : URL) {
        if url.isFileURL {
            Task { await installFromUrl(urlStr: url.absoluteString) }
            return
        }
        
        if url.scheme == "sidestore" && UserDefaults.sideStoreExist() {
            UserDefaults.standard.setValue(url.absoluteString, forKey: "launchAppUrlScheme")
            LCUtils.openSideStore(delegate: modelDelegate)
            return
        }
        
        if url.host == "open-web-page" || url.host == "open-url" {
            if let urlComponent = URLComponents(url: url, resolvingAgainstBaseURL: false), let queryItem = urlComponent.queryItems?.first {
                if queryItem.value?.isEmpty ?? true {
                    return
                }
                
                if let decodedData = Data(base64Encoded: queryItem.value ?? ""),
                   let decodedUrl = String(data: decodedData, encoding: .utf8) {
                    Task { await openWebView(urlString: decodedUrl) }
                }
            }
        } else if url.host == "livecontainer-launch" {
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                var bundleId : String? = nil
                var containerName : String? = nil
                var forceJIT: Bool? = nil
                var urlStr: String? = nil
                for queryItem in components.queryItems ?? [] {
                    if queryItem.name == "bundle-name", let bundleId1 = queryItem.value {
                        bundleId = bundleId1
                    } else if queryItem.name == "container-folder-name", let containerName1 = queryItem.value {
                        containerName = containerName1
                    } else if queryItem.name == "jit", let forceJIT1 = queryItem.value {
                        if forceJIT1 == "true" {
                            forceJIT = true
                        } else if forceJIT1 == "false" {
                            forceJIT = false
                        }
                    } else if queryItem.name == "open-url" {
                        if let decodedData = Data(base64Encoded: queryItem.value ?? ""),
                           let decodedUrl = String(data: decodedData, encoding: .utf8) {
                            urlStr = decodedUrl
                        }
                    }
                }
                if let bundleId, bundleId != "ui"{
                    Task { await launchAppWithBundleId(bundleId: bundleId, container: containerName, urlStr: urlStr, forceJIT: forceJIT) }
                }
            }
        } else if url.host == "install" {
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                var installUrl : String? = nil
                for queryItem in components.queryItems ?? [] {
                    if queryItem.name == "url", let installUrl1 = queryItem.value {
                        installUrl = installUrl1
                    }
                }
                if let installUrl {
                    Task { await installFromUrl(urlStr: installUrl) }
                }
            }
        }
    }
    
}

extension View {
    func apply<V: View>(@ViewBuilder _ block: (Self) -> V) -> V { block(self) }
}
