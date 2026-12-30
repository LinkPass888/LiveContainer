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

/// PNG document used by the per-app "Save Icon" action (`fileExporter`).
struct LCIconExportDocument: FileDocument {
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

    // Edit layout mode: entered from the toolbar button or by
    // long-pressing blank space on the home screen. Icons wiggle and
    // the native collection view handles drag-and-drop reordering.
    @State private var isRearranging = false

    // Save-icon exporter (the old SwiftUI grid cell owned this; the
    // UIKit grid triggers it through the shared state below).
    @State private var exportDocument = LCIconExportDocument(data: Data())
    @State private var exportFileName = "Icon"
    @State private var exportPresented = false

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
        LCAppGridLayout.clampedColumns(iconColumns)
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

    private var canEditLayout: Bool {
        sharedModel.pendingInstall == nil &&
        searchContext.query.isEmpty &&
        searchContext.debouncedQuery.isEmpty &&
        !filteredApps.isEmpty
    }

    private func beginRearranging() {
        guard !isRearranging, canEditLayout else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            isRearranging = true
        }
    }

    private func endRearranging() {
        guard isRearranging else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            isRearranging = false
        }
    }

    /// Persist the compact main-grid order into LCCustomSortOrder,
    /// keeping ids that were not on screen (hidden apps) in their
    /// previous relative order after the grid. Empty placeholder
    /// entries from old free-placement layouts are dropped.
    private func saveGridOrder(_ orderedApps: [LCAppModel]) {
        let manager = layoutManager
        let ids: [String] = orderedApps.compactMap { manager.identifier(for: $0) }
        let placed = Set(ids)
        let remaining = manager.layoutOrder.filter { !$0.isEmpty && !placed.contains($0) }
        manager.layoutOrder = ids + remaining
    }

    /// Snapshot handed to the UIKit collection grid.
    private var gridState: LCAppGridState {
        let strictHiding = LCUtils.appGroupUserDefault.bool(forKey: "LCStrictHiding")
        let unlocked = sharedModel.isHiddenAppUnlocked
        let showHidden = strictHiding ? unlocked : !sharedModel.hiddenApps.isEmpty
        let hidden = unlocked ? filteredHiddenApps : []
        let skeletons = (showHidden && !unlocked) ? filteredHiddenApps.count : 0

        var footerParts: [String] = []
        if showHidden && sharedModel.hiddenApps.isEmpty {
            footerParts.append("lc.appList.hideAppTip".loc)
        }
        let appCount = unlocked ? filteredApps.count + filteredHiddenApps.count : filteredApps.count
        if appCount > 0 || !searchContext.debouncedQuery.isEmpty {
            footerParts.append("lc.appList.appCounter %lld".localizeWithFormat(appCount))
        } else {
            footerParts.append((sharedModel.multiLCStatus == 2 ? "lc.appList.convertToSharedToShowInLC2" : "lc.appList.installTip").loc)
        }
        if sharedModel.multiLCStatus == 2 {
            footerParts.append("lc.appList.manageInPrimaryTip".loc)
        }

        let pending = sharedModel.pendingInstall
        return LCAppGridState(
            apps: filteredApps,
            hiddenApps: hidden,
            showHiddenSection: showHidden,
            hiddenUnlocked: unlocked,
            hiddenSkeletonCount: skeletons,
            placeholder: placeholderPendingInstall,
            overlayTarget: overlayTargetApp,
            pendingPhase: pending?.phase,
            pendingProgress: pending.flatMap { pendingRingProgress($0) },
            footerText: footerParts.joined(separator: "\n\n"),
            darkIcon: darkModeIcon,
            columns: clampedIconColumns,
            hasCustomBackground: hasCustomBackground,
            isEditing: isRearranging,
            canEditLayout: canEditLayout
        )
    }

    private var gridCallbacks: LCAppGridCallbacks {
        LCAppGridCallbacks(
            menu: { model in makeAppContextMenu(for: model) },
            launch: { model in launchFromGrid(model) },
            unlockHidden: { Task { await authenticateUser() } },
            requestEdit: { beginRearranging() },
            exitEdit: { endRearranging() },
            reorder: { ordered in saveGridOrder(ordered) },
            cancelDownload: { downloadHelper.cancel() },
            openDroppedURL: { url in handleDroppedGridURL(url) }
        )
    }

    private func handleDroppedGridURL(_ url: URL) {
        Task {
            guard let urlToOpen = await webViewUrlInput.open(initVal: url.absoluteString), urlToOpen != "" else {
                return
            }
            await openWebView(urlString: urlToOpen)
        }
    }

    // MARK: - Grid actions (ported from the old SwiftUI grid cell)

    private func launchFromGrid(_ model: LCAppModel) {
        model.launchFromHomeScreen { message in
            errorInfo = message
            errorShow = true
        }
    }

    private func runGridApp(_ model: LCAppModel, multitask: Bool? = nil) async {
        if model.appInfo.isLocked && !DataManager.shared.model.isHiddenAppUnlocked {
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
            try await model.runApp(multitask: multitask)
        } catch {
            errorInfo = error.localizedDescription
            errorShow = true
        }
    }

    private func openDataFolder(for model: LCAppModel) {
        guard let folderName = model.uiSelectedContainer?.folderName,
              let url = URL(string: "shareddocuments://\(LCPath.dataPath.path)/\(folderName)") else {
            return
        }
        UIApplication.shared.open(url)
    }

    private func copyLaunchUrl(for model: LCAppModel) {
        guard let relativeBundlePath = model.appInfo.relativeBundlePath else {
            return
        }
        if let folderName = model.uiSelectedContainer?.folderName {
            UIPasteboard.general.string = "livecontainer://livecontainer-launch?bundle-name=\(relativeBundlePath)&container-folder-name=\(folderName)"
        } else {
            UIPasteboard.general.string = "livecontainer://livecontainer-launch?bundle-name=\(relativeBundlePath)"
        }
    }

    private func createAppClip(for model: LCAppModel) async {
        guard let style = await promptForGeneratedIconStyle() else {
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
            installMdm(data: data)
        } catch {
            errorInfo = error.localizedDescription
            errorShow = true
        }
    }

    private func saveAppIcon(for model: LCAppModel) async {
        guard let style = await promptForGeneratedIconStyle() else {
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
            errorInfo = error.localizedDescription
            errorShow = true
        }
    }

    private func openAppSettings(_ model: LCAppModel) {
        openNavigationView(view: AnyView(LCAppSettingsView(model: model)))
    }

    /// Full long-press menu: multi-container switch, version, open data
    /// folder, run/multitask, add-to-home-screen submenu, settings and
    /// uninstall. Same items and order as the old SwiftUI grid cell.
    private func makeAppContextMenu(for model: LCAppModel) -> UIMenu {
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
            title: "\(("lc.sources.detail.version").loc) \(model.version)",
            image: UIImage(systemName: "info.circle"),
            attributes: .disabled
        ) { _ in })
        if !model.uiIsShared, model.uiSelectedContainer != nil {
            actions.append(UIAction(
                title: "lc.appBanner.openDataFolder".loc,
                image: UIImage(systemName: "folder")
            ) { _ in
                openDataFolder(for: model)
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
                Task { await runGridApp(model, multitask: !shouldLaunchInMultitaskMode) }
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
                    copyLaunchUrl(for: model)
                },
                UIAction(
                    title: "lc.appBanner.saveAppIcon".loc,
                    image: UIImage(systemName: "square.and.arrow.down")
                ) { _ in
                    Task { await saveAppIcon(for: model) }
                },
                UIAction(
                    title: "lc.appBanner.createAppClip".loc,
                    image: UIImage(systemName: "appclip")
                ) { _ in
                    Task { await createAppClip(for: model) }
                },
            ]
        ))

        actions.append(UIAction(
            title: "lc.tabView.settings".loc,
            image: UIImage(systemName: "gear")
        ) { _ in
            openAppSettings(model)
        })

        if !model.uiIsShared {
            actions.append(UIAction(
                title: "lc.appBanner.uninstall".loc,
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { _ in
                uninstallTarget = model
                uninstallConfirmPresented = true
            })
        }

        children.append(UIMenu(
            title: model.appInfo.relativeBundlePath ?? "",
            options: .displayInline,
            children: actions
        ))
        return UIMenu(children: children)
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

            NavigationLink(
                destination: navigateTo,
                isActive: $isNavigationActive,
                label: {
                    EmptyView()
                })
            .hidden()

            LCAppGridHost(state: gridState, callbacks: gridCallbacks)
                .ignoresSafeArea(.container, edges: .all)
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
                .onAppear {
                    if !didAppear {
                        onAppear()
                    }
                    // A source install may have claimed the placeholder
                    // before this view ever mounted; pick it up now.
                    consumePendingInstall()
                    consumeAppRequest()
                }
                .onChange(of: sharedModel.pendingInstall?.id) { _ in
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
            } // ZStack
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .fileExporter(
            isPresented: $exportPresented,
            document: exportDocument,
            contentType: .png,
            defaultFilename: exportFileName
        ) { result in
            if case .failure(let error) = result {
                errorInfo = error.localizedDescription
                errorShow = true
            }
        }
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
            if sharedModel.pendingInstall?.id == pendingId {
                if installOptionChosen.isReplace {
                    // Progress moves onto the replaced app's icon for
                    // the rest of the install.
                    sharedModel.pendingInstall?.targetFolder = installOptionChosen.nameOfFolderToInstall
                } else {
                    // Installing alongside: drop any target folder
                    // prefilled for a name-matched GitHub update so
                    // the progress does not stay on the old icon.
                    sharedModel.pendingInstall?.targetFolder = nil
                }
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
