//
//  LCSettingsView.swift
//  LiveContainerSwiftUI
//
//  Created by s s on 2024/8/21.
//

import Foundation
import SwiftUI
import UserNotifications

enum JITEnablerType : Int, CaseIterable, Identifiable {
    var id: Int { rawValue }
    case SideJITServer = 0
    case StikJIT = 1
    case JITStreamerEBLegacy = 2
    case StikJITLC = 3
    case SideStore = 4
    case StosDebug = 5
    case StosDebugLC = 6
    
    var displayName: String {
        switch self {
        case .StikJIT: "StikDebug"
        case .StikJITLC: "StikDebug (Another LiveContainer/Multitask)"
        case .StosDebug: "StosDebug"
        case .StosDebugLC: "StosDebug (Another LiveContainer/Multitask)"
        case .SideStore: "SideStore"
        case .JITStreamerEBLegacy: "JitStreamer-EB (Relaunch)"
        case .SideJITServer: "SideJITServer/JITStreamer 2.0"
        }
    }
}

struct LCSettingsView: View {
    @State var errorShow = false
    @State var errorInfo = ""
    @State var successShow = false
    @State var successInfo = ""

    @State private var certificateDataFound = false
    @State private var githubTokenInput = ""
    @State private var githubTokenIsSet = LCGitHubTokenStore.isSet
    @State private var ignoredUpdates = LCIgnoredUpdateStore.allIgnored
    
    @StateObject private var certificateImportAlert = YesNoHelper()
    @StateObject private var certificateImportFromBuiltInSideStoreAlert = YesNoHelper()
    @StateObject private var certificateRemoveAlert = YesNoHelper()
    @StateObject private var certificateImportFileAlert = AlertHelper<URL>()
    @StateObject private var certificateImportPasswordAlert = InputHelper()
    
    @AppStorage(LCTabBarSettings.minimizeOnScrollStorageKey) var tabBarMinimizeOnScroll = false
    @AppStorage("LCSwitchAppWithoutAsking") var silentSwitchApp = false
    @AppStorage("LCOpenWebPageWithoutAsking") var silentOpenWebPage = false
    @AppStorage("LCDontSignApp", store: LCUtils.appGroupUserDefault) var dontSignApp = false
    @AppStorage("LCDefaultOverwriteInstall", store: LCUtils.appGroupUserDefault) var defaultOverwriteInstall = false
    @AppStorage("LCStrictHiding", store: LCUtils.appGroupUserDefault) var strictHiding = false
    @AppStorage("dynamicColors", store: LCUtils.appGroupUserDefault) var dynamicColors = true
    @AppStorage("LCIconColumns", store: LCUtils.appGroupUserDefault) private var iconColumns = SharedModel.isPhone ? 4 : 6
    @AppStorage(LCFloatingReturnPrefs.enabledKey, store: LCUtils.appGroupUserDefault) var floatingReturnEnabled = true
    @AppStorage(LCIconAppearanceMode.storageKey, store: LCUtils.appGroupUserDefault) var iconAppearanceModeRaw: String = ""
    @AppStorage(LCIconAppearanceMode.legacyStorageKey, store: LCUtils.appGroupUserDefault) var legacyDarkModeIcon = false

    private var iconAppearanceMode: Binding<LCIconAppearanceMode> {
        Binding(
            get: {
                LCIconAppearanceMode.currentMode(
                    modeRawValue: iconAppearanceModeRaw,
                    legacyDarkModeIcon: legacyDarkModeIcon
                )
            },
            set: { newMode in
                iconAppearanceModeRaw = newMode.rawValue
                // Keep the legacy toggle in sync for readers that only
                // understand the old boolean (e.g. older share extension).
                legacyDarkModeIcon = newMode == .dark
            }
        )
    }
    
    @AppStorage("LCSideJITServerAddress", store: LCUtils.appGroupUserDefault) var sideJITServerAddress : String = ""
    @AppStorage("LCDeviceUDID", store: LCUtils.appGroupUserDefault) var deviceUDID: String = ""
    @AppStorage("LCJITEnablerType", store: LCUtils.appGroupUserDefault) var JITEnabler: JITEnablerType = .SideJITServer
    
    @State var store : Store = .Unknown
    
    @AppStorage("LCLoadTweaksToSelfv2") var injectToLCItelf = false
    @AppStorage("LCIgnoreJITOnLaunch") var ignoreJITOnLaunch = false
    @AppStorage("LCSelected32BitEmulator", store: LCUtils.appGroupUserDefault) var selected32BitEmulator : String = ""
    @AppStorage("LCKeepSelectedWhenQuit") var keepSelectedWhenQuit = false
    @AppStorage("LCWaitForDebugger") var waitForDebugger = false
    @AppStorage("LCSharePrivateDataWithLiveProcess") var sharePrivateDataWithLiveProcess = false
    @AppStorage("BKNoWatchdogs") var disableLiveProcessWatchdog = false
    
    @EnvironmentObject private var sharedModel : SharedModel
    
    @State private var isViewAppeared = false
    
    let storeName = LCUtils.getStoreName()

    // Settings alerts must be attached to both the root form and the
    // pushed installation & signing page: an alert bound to a covered
    // parent view does not present until the user navigates back.
    private var settingsAlerts: LCSettingsAlertsModifier {
        LCSettingsAlertsModifier(
            errorShow: $errorShow,
            errorInfo: errorInfo,
            successShow: $successShow,
            successInfo: successInfo,
            certificateImportAlert: certificateImportAlert,
            certificateRemoveAlert: certificateRemoveAlert,
            certificateImportFromBuiltInSideStoreAlert: certificateImportFromBuiltInSideStoreAlert,
            certificateImportFileAlert: certificateImportFileAlert,
            certificateImportPasswordAlert: certificateImportPasswordAlert
        )
    }
    
    init() {
        _certificateDataFound = State(initialValue: LCSharedUtils.certificatePassword() != nil)
        _store = State(initialValue: LCUtils.store())
    }
    
    var body: some View {
        NavigationView {
            Form {
                // MARK: - Appearance (its own page, everything
                // expanded there)
                Section {
                    NavigationLink {
                        appearanceSettingsPage
                    } label: {
                        Text("lc.settings.interface".loc)
                    }
                } header: {
                    Text("lc.settings.category.appearance".loc)
                }

                // MARK: - Installation, sources & updates
                Section {
                    NavigationLink {
                        installSigningSettingsPage
                    } label: {
                        categoryRow(
                            title: "lc.settings.category.installSigning".loc,
                            summary: installSigningSummary
                        )
                    }
                    NavigationLink {
                        githubTokenSettingsPage
                    } label: {
                        categoryRow(
                            title: "lc.settings.githubToken".loc,
                            summary: githubTokenIsSet
                                ? "lc.settings.githubToken.set".loc
                                : "lc.settings.githubToken.notSet".loc
                        )
                    }
                    if !ignoredUpdates.isEmpty {
                        NavigationLink {
                            ignoredUpdatesPage
                        } label: {
                            categoryRow(
                                title: "lc.settings.ignoredUpdates".loc,
                                summary: "\(ignoredUpdates.count)"
                            )
                        }
                    }
                } header: {
                    Text("lc.settings.category.installSources".loc)
                }

                // MARK: - Runtime & containers
                Section {
                    NavigationLink {
                        jitSettingsPage
                    } label: {
                        categoryRow(
                            title: "JIT",
                            summary: JITEnabler.displayName
                        )
                    }
                    NavigationLink {
                        appContainerSettingsPage
                    } label: {
                        categoryRow(
                            title: "lc.settings.category.appContainer".loc,
                            summary: appContainerSummary
                        )
                    }
                    NavigationLink {
                        LCFloatingReturnSettingsView()
                    } label: {
                        categoryRow(
                            title: "lc.floatingReturn.title".loc,
                            summary: floatingReturnEnabled
                                ? "lc.floatingReturn.on".loc
                                : "lc.floatingReturn.off".loc
                        )
                    }
                    if #available(iOS 16.1, *) {
                        NavigationLink {
                            LCMultitaskSettingView()
                        } label: {
                            Text("lc.appBanner.multitask".loc)
                        }
                    }
                    NavigationLink("lc.addOns.title".loc) {
                        LCAddOnsView()
                    }
                    if LCSharedUtils.appGroupID() != nil {
                        NavigationLink {
                            LCMultiLCManagementView()
                        } label: {
                            if sharedModel.multiLCStatus == 0 {
                                Text("lc.settings.multiLC".loc)
                            } else if sharedModel.multiLCStatus == 2 {
                                Text("lc.settings.multiLCIsSecond".loc)
                            }
                        }
                        .disabled(sharedModel.multiLCStatus == 2)
                    }
                    if sharedModel.multiLCStatus == 2 {
                        NavigationLink {
                            LCJITLessDiagnoseView()
                        } label: {
                            Text("lc.settings.jitlessDiagnose".loc)
                        }
                    }
                } header: {
                    Text("lc.settings.category.runtimeContainer".loc)
                }

                // MARK: - Data & storage
                Section {
                    if sharedModel.multiLCStatus != 2 {
                        NavigationLink {
                            LCStorageManagementView()
                        } label: {
                            Text("lc.settings.storageManagement".loc)
                        }
                    }
                    NavigationLink {
                        LCDataManagementView()
                    } label: {
                        Text("lc.settings.dataManagement".loc)
                    }
                    Button {
                        clearNotifications()
                    } label: {
                        Text("lc.settings.clearNotifications".loc)
                    }
                } header: {
                    Text("lc.settings.category.dataStorage".loc)
                }

                // MARK: - About
                Section {
                    HStack {
                        Image("GitHub")
                        Button("LiveContainer/LiveContainer") {
                            openGitHub()
                        }
                    }
                    HStack {
                        Image("Twitter")
                        Button("khanhduytran0") {
                            openTwitter()
                        }
                    }
                    HStack {
                        Image("GitHub")
                        Button("Huge_Black") {
                            openGitHub2()
                        }
                    }
                } header: {
                    Text("lc.settings.about".loc)
                } footer: {
                    Text("lc.settings.warning".loc)
                }

                VStack{
                    Text(LCUtils.getVersionInfo())
                        .foregroundStyle(.gray)
                        .onTapGesture(count: 5) {
                            sharedModel.developerMode = true
                        }
                }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .background(Color(UIColor.systemGroupedBackground))
                    .listRowInsets(EdgeInsets())

                if sharedModel.developerMode {
                    Section {
                        Toggle(isOn: $injectToLCItelf) {
                            Text("lc.settings.injectLCItself".loc)
                        }
                        Toggle(isOn: $ignoreJITOnLaunch) {
                            Text("Ignore JIT on Launching App")
                        }
                        Toggle(isOn: $keepSelectedWhenQuit) {
                            Text("Keep Selected App when Quit")
                        }
                        Toggle(isOn: $waitForDebugger) {
                            Text("Wait For Debugger")
                        }
                        Toggle(isOn: $sharePrivateDataWithLiveProcess) {
                            Text("Allow Private Data access from LiveProcess")
                        }
                        Toggle(isOn: $disableLiveProcessWatchdog) {
                            Text("Disable LiveProcess watchdog termination")
                        }
                        Button {
                            export()
                        } label: {
                            Text("Export Cert")
                        }
                        Button {
                            exportDyld()
                        } label: {
                            Text("Export Dyld")
                        }
                        Button {
                            Task { await nukeSideStore() }
                        } label: {
                            Text("Nuke SideStore")
                        }
                        Button {
                            exportMainBundle()
                        } label: {
                            Text("Export Main Bundle")
                        }
                        Button {
                            resetSymbolOffsets()
                        } label: {
                            Text("Reset Symbol Offsets")
                        }
                        Button {
                            presentFLEXOverlay()
                        } label: {
                            Text("Show FLEX Overlay")
                        }
                        .disabled(NSClassFromString("FLEXManager") == nil)
                    } header: {
                        Text("Developer Settings")
                    } footer: {
                        Text("lc.settings.injectLCItselfDesc".loc)
                    }
                }
            }
            .softTopScrollEdge()
            .navigationBarTitle("lc.tabView.settings".loc)
            .modifier(settingsAlerts)
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .onReceive(NotificationCenter.default.publisher(for: LCIgnoredUpdateStore.didChangeNotification)) { _ in
            ignoredUpdates = LCIgnoredUpdateStore.allIgnored
        }
        .onAppear() {
            ignoredUpdates = LCIgnoredUpdateStore.allIgnored
            if !isViewAppeared {
                guard sharedModel.selectedTab == "settings", let link = sharedModel.deepLink else { return }
                sharedModel.deepLink = nil
                handleURL(url: link)
                isViewAppeared = true
            }
        }
        .onChange(of: sharedModel.deepLink) { link in
            guard sharedModel.selectedTab == "settings", let link else { return }
            sharedModel.deepLink = nil
            handleURL(url: link)
        }
    }
    
    // MARK: - Category rows & summaries

    private func categoryRow(title: String, summary: String?) -> some View {
        HStack {
            Text(title)
            Spacer()
            if let summary {
                Text(summary)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var installSigningSummary: String? {
        // The second LiveContainer has no certificate section.
        if sharedModel.multiLCStatus == 2 {
            return nil
        }
        return certificateDataFound
            ? "lc.settings.certificate.imported".loc
            : "lc.settings.certificate.notImported".loc
    }

    private var appContainerSummary: String? {
        guard !selected32BitEmulator.isEmpty else { return nil }
        return sharedModel.arm32EmuApps
            .first { $0.appInfo.relativeBundlePath == selected32BitEmulator }?
            .appInfo.displayName()
    }

    // MARK: - Installation & signing

    /// Installed app name for a bundle-identifier key, the
    /// repository name for a GitHub key, else the key itself.
    private func ignoredUpdateDisplayName(for key: String) -> String {
        if key.hasPrefix("github:") {
            return String(key.dropFirst("github:".count))
        }
        let installed = sharedModel.apps + sharedModel.hiddenApps + sharedModel.arm32EmuApps
        return installed.first {
            $0.bundleIdentifier.lowercased() == key
        }?.displayName ?? key
    }

    /// Appearance on its own page: dynamic colors, icon
    /// appearance, tab bar minimizing, and the home background
    /// preview and sliders expanded inline.
    private var appearanceSettingsPage: some View {
        Form {
            Section {
                NavigationLink("lc.addOns.tabs".loc) {
                    LCTabManagementView()
                }
                Stepper("lc.settings.iconColumns %lld".localizeWithFormat(iconColumns), value: $iconColumns, in: 3...(SharedModel.isPhone ? 6 : 10))
            }

            Section {
                Toggle(isOn: $dynamicColors) {
                    Text("lc.settings.dynamicColors".loc)
                }
                if #available(iOS 18.0, *) {
                    Picker(selection: iconAppearanceMode) {
                        ForEach(LCIconAppearanceMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    } label: {
                        Text("lc.settings.iconAppearance".loc)
                    }
                }
                if #available(iOS 26.0, *) {
                    Toggle(isOn: $tabBarMinimizeOnScroll) {
                        Text("lc.settings.tabBarMinimize".loc)
                    }
                }
            } footer: {
                Text("lc.settings.dynamicColors.desc".loc)
            }

            Section {
                LCHomeBackgroundContentView { message in
                    errorInfo = message
                    errorShow = true
                }
                .modifier(settingsAlerts)
            } header: {
                Text("lc.settings.homeBackground".loc)
            }
        }
        .navigationTitle("lc.settings.interface".loc)
        .navigationBarTitleDisplayMode(.inline)
        .background(LCInteractivePopDisabler())
    }

    /// Ignored updates on their own page: app name, the bundle
    /// identifier the record is keyed by, and the ignored
    /// version. Swipe to remove a record.
    private var ignoredUpdatesPage: some View {
        Form {
            Section {
                ForEach(ignoredUpdates, id: \.key) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(ignoredUpdateDisplayName(for: entry.key))
                                .lineLimit(1)
                            Spacer()
                            Text(entry.version == LCIgnoredUpdateStore.ignoreAllVersions
                                 ? "lc.settings.ignoredUpdates.allVersions".loc
                                 : entry.version)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Text(entry.key.hasPrefix("github:")
                             ? String(entry.key.dropFirst("github:".count))
                             : entry.key)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            LCIgnoredUpdateStore.unignore(key: entry.key)
                        } label: {
                            Label("lc.common.delete".loc, systemImage: "trash")
                        }
                    }
                }
            }
        }
        .navigationTitle("lc.settings.ignoredUpdates".loc)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            ignoredUpdates = LCIgnoredUpdateStore.allIgnored
        }
        .onReceive(NotificationCenter.default.publisher(for: LCIgnoredUpdateStore.didChangeNotification)) { _ in
            ignoredUpdates = LCIgnoredUpdateStore.allIgnored
        }
    }

    private var installSigningSettingsPage: some View {
        Form {
            if sharedModel.multiLCStatus != 2 {
                Section{
                    if !certificateDataFound {
                        Button {
                            Task{ await importCertificate() }
                        } label: {
                            Text("lc.settings.importCertificate".loc)
                        }
                    } else {
                        Button {
                            Task{ await removeCertificate() }
                        } label: {
                            Text("lc.settings.removeCertificate".loc)
                        }
                    }
                    if store == .AltStore || store == .SideStore {
                        Button {
                            Task{ await importCertificateFromSideStore() }
                        } label: {
                            if certificateDataFound {
                                Text("lc.settings.refreshCertificateFromStore %@".localizeWithFormat(storeName))
                            } else {
                                Text("lc.settings.importCertificateFromStore %@".localizeWithFormat(storeName))
                            }
                        }
                    }

                    NavigationLink {
                        LCJITLessDiagnoseView()
                    } label: {
                        Text("lc.settings.jitlessDiagnose".loc)
                    }

                } header: {
                    Text("lc.settings.jitLess".loc)
                } footer: {
                    Text("lc.settings.jitLessDesc".loc)
                }
            }

            Section {
                Toggle(isOn: $dontSignApp) {
                    Text("lc.settings.dontSign".loc)
                }
            } footer: {
                Text("lc.settings.dontSignDesc".loc)
            }

            Section {
                Toggle(isOn: $defaultOverwriteInstall) {
                    Text("lc.settings.defaultOverwriteInstall".loc)
                }
            } footer: {
                Text("lc.settings.defaultOverwriteInstallDesc".loc)
            }
        }
        .softTopScrollEdge()
        .navigationTitle("lc.settings.category.installSigning".loc)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(settingsAlerts)
    }

    // MARK: - GitHub token

    private var githubTokenSettingsPage: some View {
        Form {
            Section {
                if githubTokenIsSet {
                    HStack {
                        Text("lc.settings.githubToken".loc)
                        Spacer()
                        Text("lc.settings.githubToken.set".loc)
                            .foregroundStyle(.secondary)
                    }
                    Button(role: .destructive) {
                        LCGitHubTokenStore.clear()
                        githubTokenIsSet = false
                        githubTokenInput = ""
                    } label: {
                        Text("lc.settings.githubToken.clear".loc)
                    }
                } else {
                HStack {
                    SecureField("lc.settings.githubToken".loc, text: $githubTokenInput)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    Button {
                        LCGitHubTokenStore.setToken(githubTokenInput)
                        githubTokenIsSet = LCGitHubTokenStore.isSet
                        githubTokenInput = ""
                    } label: {
                        Text("lc.settings.githubToken.save".loc)
                    }
                    .disabled(githubTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                }
            } header: {
                Text("GitHub")
            } footer: {
                Text("lc.settings.githubToken.desc".loc)
            }

            Section {
                githubTokenStep(1, "lc.settings.githubToken.create.step1".loc)
                githubTokenStep(2, "lc.settings.githubToken.create.step2".loc)
                githubTokenStep(3, "lc.settings.githubToken.create.step3".loc)
                Link(destination: URL(string: "https://github.com/settings/personal-access-tokens/new?name=LiveContainer&description=Read+releases+and+download+IPAs+in+LiveContainer&expires_in=366&contents=read&metadata=read")!) {
                    Label("lc.settings.githubToken.create.link".loc, systemImage: "arrow.up.forward.square")
                        .font(.body.weight(.semibold))
                }
            } header: {
                Text("lc.settings.githubToken.create".loc)
            }
        }
        .softTopScrollEdge()
        .navigationTitle("lc.settings.githubToken".loc)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func githubTokenStep(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.footnote.weight(.bold))
                .foregroundStyle(Color.white)
                .frame(width: 22, height: 22)
                .background(Color.accentColor, in: Circle())
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }

    // MARK: - JIT

    private var jitSettingsPage: some View {
        Form {
            Section {
                if JITEnabler == .SideJITServer || JITEnabler == .JITStreamerEBLegacy {
                    HStack {
                        Text("lc.settings.JitAddress".loc)
                        Spacer()
                        TextField(JITEnabler == .SideJITServer ? "http://x.x.x.x:8080" : "http://[fd00::]:9172", text: $sideJITServerAddress)
                            .multilineTextAlignment(.trailing)
                    }
                }
                if JITEnabler == .SideJITServer {
                    HStack {
                        Text("lc.settings.JitUDID".loc)
                        Spacer()
                        TextField("", text: $deviceUDID)
                            .multilineTextAlignment(.trailing)
                    }
                }
                Picker(selection: $JITEnabler) {
                    ForEach(JITEnablerType.allCases) { enablerType in
                        Text(enablerType.displayName).tag(enablerType)
                    }
                } label: {
                    Text("lc.settings.jitEnabler".loc)
                }

            } header: {
                Text("JIT")
            } footer: {
                Text("lc.settings.JitDesc".loc)
            }
        }
        .softTopScrollEdge()
        .navigationTitle("JIT")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Apps & containers

    private var appContainerSettingsPage: some View {
        Form {
            Section {
                Toggle(isOn: $silentSwitchApp) {
                    Text("lc.settings.silentSwitchApp".loc)
                }
            } footer: {
                Text("lc.settings.silentSwitchAppDesc".loc)
            }

            Section {
                Toggle(isOn: $silentOpenWebPage) {
                    Text("lc.settings.silentOpenWebPage".loc)
                }
            } footer: {
                Text("lc.settings.silentOpenWebPageDesc".loc)
            }

            if sharedModel.isHiddenAppUnlocked {
                Section {
                    Toggle(isOn: $strictHiding) {
                        Text("lc.settings.strictHiding".loc)
                    }
                } footer: {
                    Text("lc.settings.strictHidingDesc".loc)
                }
            }

            Section {
                Picker(selection: $selected32BitEmulator) {
                    ForEach(sharedModel.arm32EmuApps, id: \.self) { app in
                        Text("lc.common.none".loc).tag("")
                        Text(app.appInfo.displayName()).tag(app.appInfo.relativeBundlePath!)
                    }
                } label: {
                    Text("lc.settings.selected32BitEmulator".loc)
                }
            }
        }
        .softTopScrollEdge()
        .navigationTitle("lc.settings.category.appContainer".loc)
        .navigationBarTitleDisplayMode(.inline)
    }

    func openGitHub() {
        UIApplication.shared.open(URL(string: "https://github.com/LiveContainer/LiveContainer")!)
    }
    
    func openGitHub2() {
        UIApplication.shared.open(URL(string: "https://github.com/hugeBlack")!)
    }
    
    func openTwitter() {
        UIApplication.shared.open(URL(string: "https://twitter.com/khanhduytran0")!)
    }

    func clearNotifications() {
        let notificationCenter = UNUserNotificationCenter.current()
        notificationCenter.removeAllDeliveredNotifications()
        notificationCenter.removeAllPendingNotificationRequests()
        if #available(iOS 16.0, *) {
            notificationCenter.setBadgeCount(0)
        } else {
            UIApplication.shared.applicationIconBadgeNumber = 0
        }
    }

    func export() {
        let fileManager = FileManager.default
        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        
        // 1. Copy embedded.mobileprovision from the main bundle to Documents
        if let embeddedURL = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") {
            let destinationURL = documentsURL.appendingPathComponent("embedded.mobileprovision")
            do {
                try fileManager.copyItem(at: embeddedURL, to: destinationURL)
                print("Successfully copied embedded.mobileprovision to Documents.")
            } catch {
                print("Error copying embedded.mobileprovision: \(error)")
            }
        } else {
            print("embedded.mobileprovision not found in the main bundle.")
        }
        
        // 2. Read "certData" from UserDefaults and save to cert.p12 in Documents
        if let certData = LCUtils.certificateData() {
            let certFileURL = documentsURL.appendingPathComponent("cert.p12")
            do {
                try certData.write(to: certFileURL)
                print("Successfully wrote certData to cert.p12 in Documents.")
            } catch {
                print("Error writing certData to cert.p12: \(error)")
            }
        } else {
            print("certData not found in UserDefaults.")
        }
        
        // 3. Read "certPassword" from UserDefaults and save to pass.txt in Documents
        if let certPassword = LCSharedUtils.certificatePassword() {
            let passwordFileURL = documentsURL.appendingPathComponent("pass.txt")
            do {
                try certPassword.write(to: passwordFileURL, atomically: true, encoding: .utf8)
                print("Successfully wrote certPassword to pass.txt in Documents.")
            } catch {
                print("Error writing certPassword to pass.txt: \(error)")
            }
        } else {
            print("certPassword not found in UserDefaults.")
        }
    }
    
    func exportMainBundle() {
        let url = Bundle.main.bundleURL
        let fileManager = FileManager.default
        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        do {
            let destinationURL = documentsURL.appendingPathComponent(url.lastPathComponent)
            try fileManager.copyItem(at: url, to: destinationURL)
            print("Successfully copied main bundle to Documents.")
        } catch {
            print("Error copying main bundle \(error)")
        }
    }
    
    func resetSymbolOffsets() {
        LCUtils.appGroupUserDefault.removeObject(forKey: "symbolOffsetCache")
    }
    
    func presentFLEXOverlay() {
        let manager = (NSClassFromString("FLEXManager") as? NSObject.Type)?.perform(NSSelectorFromString("sharedManager"))
            .takeUnretainedValue() as? NSObject
        manager?.perform(NSSelectorFromString("showExplorer"))
    }
    
    func importCertificate() async {
        guard let doImport = await certificateImportAlert.open(), doImport else {
            return
        }
        guard let certificateURL = await certificateImportFileAlert.open() else {
            return
        }
        guard let certificatePassword = await certificateImportPasswordAlert.open() else {
            return
        }
        let certificateData : Data
        do {
            certificateData = try Data(contentsOf: certificateURL)
        } catch {
            errorInfo = error.localizedDescription
            errorShow = true
            return
        }
        
        guard let certTeamId = LCUtils.getCertTeamId(withKeyData: certificateData, password: certificatePassword),
              certTeamId == LCSharedUtils.teamIdentifier() else {
            errorInfo = "lc.settings.invalidCertError".loc
            errorShow = true
            return
        }

        LCUtils.appGroupUserDefault.set(certificateData, forKey: "LCCertificateData")
        LCUtils.appGroupUserDefault.set(certificatePassword, forKey: "LCCertificatePassword")
        LCUtils.appGroupUserDefault.set(NSDate.now, forKey: "LCCertificateUpdateDate")
        certificateDataFound = true

        UserDefaults.standard.set(LCSharedUtils.appGroupID(), forKey: "LCAppGroupID")
    }
    
    func importCertificateFromSideStore() async {
        if UserDefaults.sideStoreExist() {
            if let ans = await certificateImportFromBuiltInSideStoreAlert.open(), ans {
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrAccount as String: "signingCertificate",
                    kSecReturnData as String: true,
                    kSecMatchLimit as String: kSecMatchLimitOne,
                    kSecAttrService as String: "com.kdt.livecontainer",
                    kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
                ]
                
                var item: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &item)
                
                guard status == errSecSuccess else {
                    if status == errSecItemNotFound {
                        errorInfo = "lc.settings.importCertFromBuiltinSideStore.certNotFounndErr".loc
                        errorShow = true
                    } else {
                        errorInfo = "Keychain read error: \(status)"
                        errorShow = true
                    }
                    return
                }
                
                guard let data = item as? Data else {
                    errorInfo = "Failed to decode certificate data"
                    errorShow = true
                    return
                }
                
                let passwordQuery: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrAccount as String: "signingCertificatePassword",
                    kSecReturnData as String: true,
                    kSecMatchLimit as String: kSecMatchLimitOne,
                    kSecAttrService as String: "com.kdt.livecontainer",
                    kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
                ]
                
                var passwordItem: CFTypeRef?
                let passwordStatus = SecItemCopyMatching(passwordQuery as CFDictionary, &passwordItem)
                var password = ""
                if passwordStatus == errSecSuccess,
                   let passwordData = passwordItem as? Data,
                   let pwd = String(data: passwordData, encoding: .utf8) {
                    password = pwd
                }
                
                onSideStoreCertificateCallback(certificateData: data, password: password)
                
                return
            }
        }
        
        let storeScheme : String
        if store == .AltStore {
            storeScheme = "altstore-classic"
        } else {
            storeScheme = "sidestore"
        }
        
        guard let url = URL(string: "\(storeScheme.lowercased())://certificate?callback_template=livecontainer%3A%2F%2Fcertificate%3Fcert%3D%24%28BASE64_CERT%29%26password%3D%24%28PASSWORD%29") else {
            errorInfo = "Failed to initialize certificate import URL."
            errorShow = true
            return
        }
        await UIApplication.shared.open(url)
    }
    func onSideStoreCertificateCallback(certificateData: Data, password: String) {
        LCUtils.appGroupUserDefault.set(certificateData, forKey: "LCCertificateData")
        LCUtils.appGroupUserDefault.set(password, forKey: "LCCertificatePassword")
        LCUtils.appGroupUserDefault.set(NSDate.now, forKey: "LCCertificateUpdateDate")
        certificateDataFound = true
    }
    
    func removeCertificate() async {
        guard let doRemove = await certificateRemoveAlert.open(), doRemove else {
            return
        }

        LCUtils.appGroupUserDefault.set(nil, forKey: "LCCertificateData")
        LCUtils.appGroupUserDefault.set(nil, forKey: "LCCertificatePassword")
        LCUtils.appGroupUserDefault.set(nil, forKey: "LCCertificateUpdateDate")
        certificateDataFound = false

        UserDefaults.standard.set(nil, forKey: "LCAppGroupID")
    }
    
    func nukeSideStore() async {
        guard let doRemove = await certificateRemoveAlert.open(), doRemove else {
            return
        }
        do {
            let fm = FileManager.default
            let sidestoreAppGroupURL = LCPath.lcGroupDocPath.deletingLastPathComponent()
            try fm.removeItem(at: sidestoreAppGroupURL.appendingPathComponent("Database"))
            try fm.removeItem(at: sidestoreAppGroupURL.appendingPathComponent("Apps"))
        } catch {
            print("wtf \(error)")
        }
    }
    
    func exportDyld() {
        let url = URL(fileURLWithPath: "/usr/lib/dyld")
        let fileManager = FileManager.default
        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        do {
            let destinationURL = documentsURL.appendingPathComponent(url.lastPathComponent)
            try fileManager.copyItem(at: url, to: destinationURL)
            print("Successfully copied dyld to Documents.")
        } catch {
            print("Error copying dyld \(error)")
        }
    }
    
    func handleURL(url: URL) {
        if url.host == "certificate" {
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                let queryItems = components.queryItems?.reduce(into: [String: String]()) { $0[$1.name.lowercased()] = $1.value } ?? [:]
                guard let encodedCert = queryItems["cert"]?.removingPercentEncoding,
                      let password = queryItems["password"],
                      let certData = Data(base64Encoded: encodedCert)
                else { return }
                
                onSideStoreCertificateCallback(certificateData: certData, password: password)
                
            }
        }
    }
}

// MARK: - Settings alerts

private struct LCSettingsAlertsModifier: ViewModifier {
    @Binding var errorShow: Bool
    let errorInfo: String
    @Binding var successShow: Bool
    let successInfo: String
    @ObservedObject var certificateImportAlert: YesNoHelper
    @ObservedObject var certificateRemoveAlert: YesNoHelper
    @ObservedObject var certificateImportFromBuiltInSideStoreAlert: YesNoHelper
    @ObservedObject var certificateImportFileAlert: AlertHelper<URL>
    @ObservedObject var certificateImportPasswordAlert: InputHelper

    func body(content: Content) -> some View {
        content
            .alert("lc.common.error".loc, isPresented: $errorShow){
            } message: {
                Text(errorInfo)
            }
            .alert("lc.common.success".loc, isPresented: $successShow){
            } message: {
                Text(successInfo)
            }
            .alert("lc.settings.importCertificate".loc, isPresented: $certificateImportAlert.show) {
                Button {
                    certificateImportAlert.close(result: true)
                } label: {
                    Text("lc.common.ok".loc)
                }

                Button("lc.common.cancel".loc, role: .cancel) {
                    certificateImportAlert.close(result: false)
                }
            } message: {
                Text("lc.settings.importCertificateDesc".loc)
            }
            .alert("lc.settings.removeCertificate".loc, isPresented: $certificateRemoveAlert.show) {
                Button(role: .destructive) {
                    certificateRemoveAlert.close(result: true)
                } label: {
                    Text("lc.common.ok".loc)
                }

                Button("lc.common.cancel".loc, role: .cancel) {
                    certificateRemoveAlert.close(result: false)
                }
            } message: {
                Text("lc.settings.removeCertificateDesc".loc)
            }
            .alert("lc.settings.importCertFromBuiltinSideStore".loc, isPresented: $certificateImportFromBuiltInSideStoreAlert.show) {
                Button {
                    certificateImportFromBuiltInSideStoreAlert.close(result: true)
                } label: {
                    Text("lc.common.ok".loc)
                }
                Button("lc.common.cancel".loc, role: .cancel) {
                    certificateImportFromBuiltInSideStoreAlert.close(result: false)
                }
            } message: {
                Text("lc.settings.importCertFromBuiltinSideStoreDesc".loc)
            }
            .betterFileImporter(isPresented: $certificateImportFileAlert.show, types: [.p12], multiple: false, callback: { fileUrls in
                certificateImportFileAlert.close(result: fileUrls[0])
            }, onDismiss: {
                certificateImportFileAlert.close(result: nil)
            })
            .textFieldAlert(
                isPresented: $certificateImportPasswordAlert.show,
                title: "lc.settings.importCertificateInputPassword".loc,
                text: $certificateImportPasswordAlert.initVal,
                placeholder: "",
                action: { newText in
                    certificateImportPasswordAlert.close(result: newText)
                },
                actionCancel: {_ in
                    certificateImportPasswordAlert.close(result: nil)
                    certificateImportPasswordAlert.show = false
                }
            )
    }
}

/// Disables only the iOS 26+ full-screen content swipe-back
/// gesture while the view is on screen, so horizontal slider
/// drags (blur/dim) starting mid-screen do not pop the page.
/// The classic left-edge swipe-back stays enabled. Restored on
/// disappear.
private struct LCInteractivePopDisabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController {
        UIViewController()
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        DispatchQueue.main.async {
            Self.setContentPopGestureEnabled(false, for: uiViewController)
        }
    }

    static func dismantleUIViewController(_ uiViewController: UIViewController, coordinator: ()) {
        setContentPopGestureEnabled(true, for: uiViewController)
    }

    private static func setContentPopGestureEnabled(_ enabled: Bool, for viewController: UIViewController) {
        guard let navigationController = viewController.navigationController else {
            return
        }
        let selector = NSSelectorFromString("interactiveContentPopGestureRecognizer")
        guard navigationController.responds(to: selector),
              let gesture = navigationController.perform(selector)?.takeUnretainedValue() as? UIGestureRecognizer else {
            return
        }
        gesture.isEnabled = enabled
    }
}
