//
//  Shared.swift
//  LiveContainerSwiftUI
//
//  Created by s s on 2024/8/22.
//

import SwiftUI
import UniformTypeIdentifiers
import SafariServices
import Security
import Combine
import CryptoKit

struct LCPath {
    public static let docPath = {
        let fm = FileManager()
        return fm.urls(for: .documentDirectory, in: .userDomainMask).last!
    }()
    public static let bundlePath = docPath.appendingPathComponent("Applications")
    public static let dataPath = docPath.appendingPathComponent("Data/Application")
    public static let appGroupPath = docPath.appendingPathComponent("Data/AppGroup")
    public static let tweakPath = docPath.appendingPathComponent("Tweaks")
    
    public static let lcGroupDocPath = {
        let fm = FileManager()
        // it seems that Apple don't want to create one for us, so we just borrow our Store's
        if let appGroupPathUrl = LCSharedUtils.appGroupPath() {
            return appGroupPathUrl.appendingPathComponent("LiveContainer")
        } else if let appGroupPathUrl =
                    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.SideStore.SideStore") {
            return appGroupPathUrl.appendingPathComponent("LiveContainer")
        } else {
            return docPath
        }
    }()
    public static let lcGroupBundlePath = lcGroupDocPath.appendingPathComponent("Applications")
    public static let lcGroupDataPath = lcGroupDocPath.appendingPathComponent("Data/Application")
    public static let lcGroupAppGroupPath = lcGroupDocPath.appendingPathComponent("Data/AppGroup")
    public static let lcGroupTweakPath = lcGroupDocPath.appendingPathComponent("Tweaks")
    
    public static func ensureAppGroupPaths() throws {
        let fm = FileManager()
        if !fm.fileExists(atPath: LCPath.lcGroupBundlePath.path) {
            try fm.createDirectory(at: LCPath.lcGroupBundlePath, withIntermediateDirectories: true)
        }
        if !fm.fileExists(atPath: LCPath.lcGroupDataPath.path) {
            try fm.createDirectory(at: LCPath.lcGroupDataPath, withIntermediateDirectories: true)
        }
        if !fm.fileExists(atPath: LCPath.lcGroupTweakPath.path) {
            try fm.createDirectory(at: LCPath.lcGroupTweakPath, withIntermediateDirectories: true)
        }
    }
}

/// The one app currently downloading / installing, shown as a
/// placeholder icon on the home screen. Lives on SharedModel so the
/// sources tab can claim the install slot (and hand over the app's
/// name/icon) before switching to the apps tab, and so every install
/// entry point can check busyness instead of silently dropping the
/// request. Only one install runs at a time: a non-nil value means
/// busy, and it is cleared exactly when the install finishes, fails,
/// or is cancelled.
struct PendingInstall: Equatable {
    enum Phase: Equatable {
        case downloading
        case installing
        /// Blocked on a user choice (replace-existing alert, hidden
        /// app authentication); no progress to report.
        case awaitingChoice
    }

    let id = UUID()
    var name: String
    var iconURL: URL?
    var bundleId: String?
    /// relativeBundlePath of the installed copy chosen for
    /// overwrite, once known. Progress then overlays that app's
    /// home-screen icon instead of a separate placeholder.
    var targetFolder: String?
    var phase: Phase = .downloading
    /// Download request not yet picked up by the app list. The
    /// sources tab writes the pending install (with this set) before
    /// switching tabs; the app list consumes it on appear / on change
    /// and clears the field, so a request is never lost just because
    /// the home screen was not mounted yet, and never runs twice.
    var downloadURL: URL?
}

class SharedModel: ObservableObject {
    @Published var selectedTab: String = "apps" {
        didSet {
            guard selectedTab != oldValue else { return }
            NotificationCenter.default.post(name: .LCUITabSelectionDidChange, object: selectedTab)
        }
    }

    enum AppRequest: Equatable {
        case open(URL)
        case install(URL)
    }

    @Published var appRequest: AppRequest?
    /// Deep link for the app list / sources / settings views (our fork
    /// keeps one shared link instead of upstream's settings-only one).
    @Published var deepLink: URL?
    @Published var pendingInstall: PendingInstall?
    @Published var updatableSourceAppCount = 0
    
    @Published var isHiddenAppUnlocked = false
    @Published var developerMode = false
    // 0 = current liveContainer is the primary one,
    // 2 = current liveContainer is not the primary one
    @Published var multiLCStatus = 0
    @Published var tabLayout = LCTabLayout()
    @Published var tabBadges: [String: String] = [:]
    @Published var isJITModalOpen = false
    
    @Published var enableMultipleWindow = false

    @Published var appDataFolderNames: [String] = []
    @Published var tweakFolderNames: [String] = []
    
    @Published var apps : [LCAppModel] = []
    @Published var arm32EmuApps : [LCAppModel] = []
    @Published var hiddenApps : [LCAppModel] = []
    
    @Published var pidCallback : ((NSNumber, Error?) -> Void)? = nil
    
    static let isPhone: Bool = {
        UIDevice.current.userInterfaceIdiom == .phone
    }()
    
    static let isLiquidGlassEnabled: Bool = {
        if let symbol = dlsym(UnsafeMutableRawPointer(bitPattern:-2), "_UISolariumEnabled") {
            return unsafeBitCast(symbol, to: (@convention(c) () -> Bool).self)()
        }
        return false
    }()
    
    var mainWindowOpened = false
    
    public static let keychainAccessGroupCount = 128

    func updateMultiLCStatus() {
        if LCUtils.appUrlScheme()?.lowercased() != "livecontainer" {
            multiLCStatus = 2
        } else {
            multiLCStatus = 0
        }
    }
    
    init() {
        updateMultiLCStatus()
    }
}

class DataManager {
    static let shared = DataManager()
    let model = SharedModel()
}

/// What a source app's action button should do, based on the
/// installed apps with the same bundle identifier.
enum LCSourceInstallState {
    case install
    case update
    /// Installed and already at (or past) the source's latest
    /// version; carries the copy to launch.
    case open(LCAppModel)
}

/// Per-app ignored update versions, keyed by bundle identifier
/// (or "github:<normalized repository name>" for GitHub
/// repository sources, whose bundle identifier is unknown).
/// Ignoring applies to one version only: a newer release shows
/// as an update again. Stored in the app-group defaults.
enum LCIgnoredUpdateStore {
    private static let defaultsKey = "LCIgnoredUpdateVersions"

    static func key(bundleIdentifier: String) -> String {
        bundleIdentifier.lowercased()
    }

    static func key(githubRepositoryName: String) -> String {
        "github:" + githubRepositoryName.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static var ignored: [String: String] {
        LCUtils.appGroupUserDefault.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
    }

    /// All ignored updates, sorted by key, for the settings list.
    static var allIgnored: [(key: String, version: String)] {
        ignored.sorted { $0.key < $1.key }.map { (key: $0.key, version: $0.value) }
    }

    static func ignoredVersion(key: String) -> String? {
        ignored[key]
    }

    /// Once the installed copy reaches or passes the ignored
    /// version, the record has done its job and is deleted, so
    /// a later downgrade prompts for that version again.
    /// Deferred: install-state checks run during view updates.
    static func clearIfReached(key: String, installedVersions: [String]) {
        guard let ignoredVersion = ignored[key],
              ignoredVersion != ignoreAllVersions else { return }
        let reached = installedVersions.contains { version in
            guard let result = LCVersionCompare.compare(version, ignoredVersion) else {
                return false
            }
            return result == .orderedSame || result == .orderedDescending
        }
        guard reached else { return }
        DispatchQueue.main.async {
            unignore(key: key)
        }
    }

    /// Stored value meaning every version of the app is ignored,
    /// not just one release.
    static let ignoreAllVersions = "*"

    static func isIgnored(key: String, version: String?) -> Bool {
        guard let stored = ignored[key] else { return false }
        if stored == ignoreAllVersions { return true }
        guard let version, !version.isEmpty else { return false }
        return stored == version
    }

    static let didChangeNotification = Notification.Name("LCIgnoredUpdateStoreDidChange")

    static func ignore(key: String, version: String) {
        var dict = ignored
        dict[key] = version
        LCUtils.appGroupUserDefault.set(dict, forKey: defaultsKey)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    static func unignore(key: String) {
        var dict = ignored
        dict.removeValue(forKey: key)
        LCUtils.appGroupUserDefault.set(dict, forKey: defaultsKey)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    /// Store key for a source app, whichever identity it has.
    static func key(bundleIdentifier: String, githubRepositoryName: String?) -> String {
        if let githubRepositoryName {
            return key(githubRepositoryName: githubRepositoryName)
        }
        return key(bundleIdentifier: bundleIdentifier)
    }
}

enum LCVersionCompare {
    /// Compares two version strings by their dotted numeric core
    /// ("1.10" > "1.9", "1.2" == "1.2.0"). The core is extracted
    /// from wherever it sits, so tag spellings like "v3.0.10",
    /// "release-3.0.10" and "3.0.10-release" all match an
    /// installed "3.0.10" — previously the differing suffix made
    /// equal cores uncomparable and the app showed "update"
    /// forever right after installing that very version. Equal
    /// cores only differ when one side is a prerelease
    /// ("2.0-beta" < "2.0"); build/revision suffixes and
    /// parenthetical build numbers are ignored. Returns nil
    /// when either side has no numeric core ("Unknown", "?",
    /// commit hash) — callers treat nil as "show update" rather
    /// than risk hiding it, except a hash latest version, which
    /// hasComparableCore screens out before comparing.
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult? {
        guard let left = parse(lhs), let right = parse(rhs) else {
            return nil
        }
        let count = max(left.core.count, right.core.count)
        for index in 0..<count {
            let leftComponent = index < left.core.count ? left.core[index] : 0
            let rightComponent = index < right.core.count ? right.core[index] : 0
            if leftComponent != rightComponent {
                return leftComponent < rightComponent ? .orderedAscending : .orderedDescending
            }
        }
        if left.suffix == right.suffix {
            return .orderedSame
        }
        switch (left.prereleaseRank, right.prereleaseRank) {
        case (nil, nil):
            // Same core, only build/release suffixes differ.
            return .orderedSame
        case (_?, nil):
            return .orderedAscending
        case (nil, _?):
            return .orderedDescending
        case let (leftRank?, rightRank?):
            if leftRank != rightRank {
                return leftRank < rightRank ? .orderedAscending : .orderedDescending
            }
            let leftNumber = left.suffixNumber
            let rightNumber = right.suffixNumber
            if leftNumber != rightNumber {
                return leftNumber < rightNumber ? .orderedAscending : .orderedDescending
            }
            return .orderedSame
        }
    }

    /// Whether a version string carries a numeric core that can be
    /// ordered against an installed version. Workflow/nightly
    /// builds that have not been released yet often publish the
    /// commit hash as the version ("ce950e1139759b5ce1d0435b311
    /// ab2cc4db2bb64", or a short hash); a hash has no ordering, so
    /// treating it as "uncomparable, show update" made those apps
    /// sit in the updatable list forever even when the installed
    /// copy came from that very build. Callers use this to show
    /// "open" for an installed app instead. A hash that happens
    /// to start with digits would otherwise parse its leading
    /// digits as a core, so long hex strings are rejected up
    /// front. Normal suffixed versions ("2.0-beta") still have a
    /// core and keep the existing compare behavior.
    static func hasComparableCore(_ version: String) -> Bool {
        let text = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count >= 7, text.count <= 64,
           text.allSatisfy({ $0.isHexDigit }),
           text.contains(where: { $0.isLetter }) {
            return false
        }
        return parse(version) != nil
    }

    private struct ParsedVersion {
        let core: [Int]
        let suffix: String
        /// Non-nil for prerelease suffixes, ordered
        /// alpha < beta < rc/preview < other prerelease markers.
        let prereleaseRank: Int?
        /// First number inside the suffix ("beta2" -> 2), for
        /// ordering two prereleases of the same rank.
        let suffixNumber: Int
    }

    private static func parse(_ version: String) -> ParsedVersion? {
        var text = version.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // A bare commit hash has no ordering; without this guard
        // extracting the core would invent one from its digits.
        if text.count >= 7, text.count <= 64,
           text.allSatisfy({ $0.isHexDigit }),
           text.contains(where: { $0.isLetter }) {
            return nil
        }
        // Parenthetical build numbers ("3.0.10 (123)") and build
        // metadata ("3.0.10+123") do not affect precedence.
        while let open = text.firstIndex(of: "("),
              let close = text[open...].firstIndex(of: ")") {
            text.removeSubrange(open...close)
        }
        if let plusIndex = text.firstIndex(of: "+") {
            text = String(text[..<plusIndex])
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // The numeric core may sit behind a tag prefix
        // ("v3.0.10", "release-3.0.10"); start parsing at its
        // first digit. A lone number glued to a word ("app3")
        // is not a version, so a prefixed core must be dotted.
        guard let firstDigit = text.firstIndex(where: { $0.isNumber }) else {
            return nil
        }
        let hasPrefix = firstDigit != text.startIndex
        let body = String(text[firstDigit...])
        var core: [Int] = []
        var suffix = ""
        for component in body.split(separator: ".", omittingEmptySubsequences: false) {
            let digits = component.prefix(while: { $0.isNumber })
            if suffix.isEmpty, !digits.isEmpty, let number = Int(digits) {
                // "1.2beta" / "1.2-rc1": numeric part joins the
                // core, the rest becomes the suffix.
                core.append(number)
                suffix = String(component.dropFirst(digits.count))
            } else {
                suffix += (suffix.isEmpty ? "" : ".") + component
            }
        }
        guard !core.isEmpty, !hasPrefix || core.count > 1 else {
            return nil
        }
        suffix = suffix.trimmingCharacters(in: CharacterSet(charactersIn: "-._ "))
        // A purely numeric suffix is a build/revision number
        // ("3.0.10-1"); the installed copy rarely reports it, so
        // counting it would pin the app in "update" forever.
        if !suffix.isEmpty, suffix.allSatisfy({ $0.isNumber }) {
            suffix = ""
        }
        let rank: Int?
        if suffix.contains("alpha") {
            rank = 0
        } else if suffix.contains("beta") {
            rank = 1
        } else if suffix.contains("rc") || suffix.contains("preview") {
            rank = 2
        } else if ["pre", "dev", "nightly", "snapshot", "canary", "testflight"]
            .contains(where: { suffix.contains($0) }) {
            rank = 1
        } else {
            rank = nil
        }
        let suffixDigits = suffix.drop(while: { !$0.isNumber }).prefix(while: { $0.isNumber })
        return ParsedVersion(
            core: core,
            suffix: suffix,
            prereleaseRank: rank,
            suffixNumber: Int(suffixDigits) ?? 0
        )
    }
}

extension SharedModel {
    /// Install-button state for a source app. Matches installed
    /// apps (including hidden and 32-bit lists) by bundle
    /// identifier, case-insensitively; with several copies the
    /// newest installed version wins. No source version info or
    /// an uncomparable installed version shows "update" instead
    /// of hiding the button; a latest version with no numeric
    /// core (commit hash) shows "open" instead of a permanent
    /// "update" — this already covers AltStore sources, not just
    /// GitHub ones.
    ///
    /// Sources do not always declare the bundle identifier the
    /// IPA actually carries: one source lists two entries under
    /// the same declared identifier, one of them a different
    /// build of the app whose real identifier differs only in
    /// the vendor prefix. Bundle-identifier matching then sees
    /// only the older copy under the declared identifier and
    /// shows "update" forever, even with the new build
    /// installed. A narrow fallback covers that: an installed
    /// app whose bundle identifier's last component matches the
    /// declared one's and whose display name is a prefix of the
    /// source name (or vice versa, "Kazumi" vs "Kazumi for
    /// iOS") also counts, but only ever to show "open" — at or
    /// past the latest version, or when the latest version is a
    /// hash with no ordering. It never produces "update", so a
    /// same-named older copy cannot pin the entry in the
    /// updatable list; with no bundle-identifier match it shows
    /// "install" instead. Exact-name matching was tried first
    /// and did nothing here, because the source name carries a
    /// suffix the installed display name does not.
    func sourceInstallState(bundleIdentifier: String, name: String, latestVersion: String?) -> LCSourceInstallState {
        let target = bundleIdentifier.lowercased()
        let installed = apps + hiddenApps + arm32EmuApps
        let matches = installed.filter {
            $0.bundleIdentifier.lowercased() == target
        }
        let targetLastComponent = Self.normalizedAppName(
            bundleIdentifier.components(separatedBy: ".").last ?? ""
        )
        let targetName = Self.normalizedAppName(name)
        let fallbackMatches = installed.filter { model in
            guard model.bundleIdentifier.lowercased() != target,
                  targetLastComponent.count >= 4,
                  Self.normalizedAppName(
                      model.bundleIdentifier.components(separatedBy: ".").last ?? ""
                  ) == targetLastComponent else {
                return false
            }
            let displayName = Self.normalizedAppName(model.displayName)
            let shorter = min(displayName.count, targetName.count)
            guard shorter >= 4 else { return false }
            return displayName.hasPrefix(targetName) || targetName.hasPrefix(displayName)
        }
        guard !matches.isEmpty || !fallbackMatches.isEmpty else {
            return .install
        }
        LCIgnoredUpdateStore.clearIfReached(
            key: LCIgnoredUpdateStore.key(bundleIdentifier: bundleIdentifier),
            installedVersions: (matches + fallbackMatches).map { $0.version }
        )
        guard let latestVersion, !latestVersion.isEmpty else {
            return matches.isEmpty ? .install : .update
        }
        // Latest "version" is a commit hash or otherwise has no
        // numeric core (unreleased workflow build): it cannot be
        // ordered against the installed copy, and showing
        // "update" would pin it in the updatable list forever.
        // Installed means open; not installed never reaches here.
        // The bundle-identifier match wins the launch when both
        // copies exist, since that is the build this entry's
        // download actually is.
        guard LCVersionCompare.hasComparableCore(latestVersion) else {
            return .open(matches.first ?? fallbackMatches[0])
        }
        for match in matches + fallbackMatches {
            guard let result = LCVersionCompare.compare(match.version, latestVersion) else {
                continue
            }
            if result == .orderedSame || result == .orderedDescending {
                return .open(match)
            }
        }
        if !matches.isEmpty,
           LCIgnoredUpdateStore.isIgnored(
               key: LCIgnoredUpdateStore.key(bundleIdentifier: bundleIdentifier),
               version: latestVersion
           ) {
            return .open(matches[0])
        }
        return matches.isEmpty ? .install : .update
    }

    /// Install-button state for a GitHub repository app, whose real
    /// bundle identifier is unknown until the IPA is installed.
    /// Installed apps are matched by name instead: the repository
    /// name and the installed display name (or the last component
    /// of its bundle identifier) are compared with case, spaces and
    /// punctuation removed, and one being a prefix of the other
    /// also counts ("Kazumi-Swift" vs the installed "Kazumi").
    /// A name match with an older or uncomparable version shows
    /// "update", at or past the release tag (or a hash version
    /// with no numeric core) shows "open", and no
    /// match shows "install" — so the updatable category only
    /// lists GitHub apps that were recognized as installed. The
    /// trade-off is that a same-named unrelated app can be mistaken
    /// for this one; tapping update still installs over it only
    /// after the usual replace prompt.
    func githubSourceInstallState(repositoryName: String, latestVersion: String?) -> LCSourceInstallState {
        let matches = githubSourceMatches(repositoryName: repositoryName, in: apps + hiddenApps + arm32EmuApps)
        guard !matches.isEmpty else {
            return .install
        }
        LCIgnoredUpdateStore.clearIfReached(
            key: LCIgnoredUpdateStore.key(githubRepositoryName: repositoryName),
            installedVersions: matches.map { $0.version }
        )
        guard let latestVersion, !latestVersion.isEmpty else {
            return .update
        }
        // Latest "version" is a commit hash or otherwise has no
        // numeric core (unreleased workflow build): it cannot be
        // ordered against the installed copy, and showing
        // "update" would pin it in the updatable list forever.
        // Installed means open; not installed never reaches here.
        guard LCVersionCompare.hasComparableCore(latestVersion) else {
            return .open(matches[0])
        }
        for match in matches {
            guard let result = LCVersionCompare.compare(match.version, latestVersion) else {
                continue
            }
            if result == .orderedSame || result == .orderedDescending {
                return .open(match)
            }
        }
        if LCIgnoredUpdateStore.isIgnored(
            key: LCIgnoredUpdateStore.key(githubRepositoryName: repositoryName),
            version: latestVersion
        ) {
            return .open(matches[0])
        }
        return .update
    }

    /// Installed apps matching a GitHub repository app by name:
    /// the repository name and the installed display name (or the
    /// last component of its bundle identifier) are compared with
    /// case, spaces and punctuation removed, and one being a prefix
    /// of the other also counts ("Kazumi-Swift" vs the installed
    /// "Kazumi"). Shared by githubSourceInstallState and
    /// githubSourceOverlayTarget so the update judgement and the
    /// home-grid progress overlay follow exactly the same rule.
    private func githubSourceMatches(repositoryName: String, in installed: [LCAppModel]) -> [LCAppModel] {
        let target = Self.normalizedAppName(repositoryName)
        guard !target.isEmpty else {
            return []
        }
        return installed.filter { model in
            let candidates = [
                Self.normalizedAppName(model.displayName),
                Self.normalizedAppName(model.bundleIdentifier.components(separatedBy: ".").last ?? ""),
            ]
            return candidates.contains { candidate in
                guard !candidate.isEmpty else { return false }
                if candidate == target { return true }
                let shorter = min(candidate.count, target.count)
                guard shorter >= 4 else { return false }
                return candidate.hasPrefix(target) || target.hasPrefix(candidate)
            }
        }
    }

    /// The visible, installed app whose home-grid icon should carry
    /// the install/update progress for a GitHub repository app.
    /// Matches with the same rule as githubSourceInstallState, but
    /// only over the visible main grid (`apps`): hidden copies
    /// (locked or unlocked) and 32-bit-only entries are left out so
    /// an install started from the sources tab never reveals where
    /// a hidden app sits. A unique match also returns its bundle
    /// folder so the progress overlays that icon from the start;
    /// with several same-named copies only the bundle identifier is
    /// returned (when they agree) and the install flow's replace
    /// choice moves the progress onto the chosen copy.
    func githubSourceOverlayTarget(repositoryName: String) -> (bundleIdentifier: String, targetFolder: String?)? {
        let matches = githubSourceMatches(repositoryName: repositoryName, in: apps)
        guard let first = matches.first else { return nil }
        if matches.count == 1 {
            return (first.bundleIdentifier, first.appInfo.relativeBundlePath)
        }
        guard Set(matches.map { $0.bundleIdentifier }).count == 1 else { return nil }
        return (first.bundleIdentifier, nil)
    }

    /// Pending install for one version of a source app, shared by the
    /// sources list and detail page. Ordinary AltStore entries carry
    /// their real bundle identifier. GitHub repository apps only
    /// have a placeholder identifier, so the installed visible app
    /// matched by name (githubSourceOverlayTarget) supplies the real
    /// bundle identifier and, for a unique match, its bundle folder
    /// — the progress then overlays the existing home-grid icon
    /// instead of opening a placeholder with the repository avatar.
    /// No match (a fresh install) keeps bundleId nil; the real icon
    /// appears once the IPA is installed.
    func makePendingInstall(for app: AltStoreSourceApp, downloadURL: URL) -> PendingInstall {
        var bundleId: String? = app.bundleIdentifier
        var targetFolder: String?
        if app.githubRepository != nil {
            let target = githubSourceOverlayTarget(repositoryName: app.name)
            bundleId = target?.bundleIdentifier
            targetFolder = target?.targetFolder
        }
        return PendingInstall(
            name: app.name,
            iconURL: app.iconURL,
            bundleId: bundleId,
            targetFolder: targetFolder,
            phase: .downloading,
            downloadURL: downloadURL
        )
    }

    private static func normalizedAppName(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

extension LCAppModel {
    /// The home-screen tap-to-launch path, shared with the sources
    /// "open" button: bring an existing multitask window to the
    /// front when there is one, authenticate locked apps, then
    /// launch with the selected (default/last) container.
    func launchFromHomeScreen(onError: @escaping (String) -> Void) {
        if #available(iOS 16.0, *),
           let currentDataFolder = uiSelectedContainer?.folderName,
           MultitaskManager.isUsing(container: currentDataFolder) {
            var found = false
            if #available(iOS 16.1, *) {
                found = MultitaskWindowManager.openExistingAppWindow(dataUUID: currentDataFolder)
            }
            if !found {
                found = MultitaskDockManager.shared.bringMultitaskViewToFront(uuid: currentDataFolder)
            }
            if found {
                return
            }
        }

        Task {
            if appInfo.isLocked && !DataManager.shared.model.isHiddenAppUnlocked {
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
                try await runApp(multitask: nil)
            } catch {
                onError(error.localizedDescription)
            }
        }
    }
}

extension LCUITweakHelper: LCUITabSelection {
    public static var selectedTab: String {
        DataManager.shared.model.selectedTab
    }

    @discardableResult
    public static func setBadge(_ text: String?, forTab tag: String) -> Bool {
        let model = DataManager.shared.model
        guard model.tabs.contains(where: { $0.id == tag }) else { return false }
        if model.tabBadges[tag] != text {
            model.tabBadges[tag] = text
        }
        return true
    }

    @discardableResult
    public static func selectTab(_ tag: String) -> Bool {
        let model = DataManager.shared.model
        guard model.visibleTabs.contains(where: { $0.id == tag }) else { return false }
        if model.selectedTab != tag {
            model.selectedTab = tag
        }
        return true

    }
}

class AlertHelper<T> : ObservableObject {
    @Published var show = false
    private var result : T?
    private var c : UnsafeContinuation<Void, Never>? = nil
    
    func open() async -> T? {
        await withUnsafeContinuation { c in
            self.c = c
            Task { await MainActor.run {
                self.show = true
            }}
        }
        return self.result
    }
    
    func close(result: T?) {
        if let c {
            self.result = result
            c.resume()
            self.c = nil
        }
        DispatchQueue.main.async {
            self.show = false
        }

    }
}

typealias YesNoHelper = AlertHelper<Bool>

class InputHelper : AlertHelper<String> {
    @Published var initVal = ""
    
    func open(initVal: String) async -> String? {
        self.initVal = initVal
        return await super.open()
    }
    
    override func open() async -> String? {
        self.initVal = ""
        return await super.open()
    }
}

extension String: @retroactive Error {}
extension String: @retroactive LocalizedError {
    public var errorDescription: String? { return self }
        
    private static var enBundle : Bundle? = {
        let language = "en"
        let path = Bundle.main.path(forResource:language, ofType: "lproj")
        let bundle = Bundle(path: path!)
        return bundle
    }()
    
    var loc: String {
        let message = NSLocalizedString(self, comment: "")
        if message != self {
            return message
        }

        if let forcedString = String.enBundle?.localizedString(forKey: self, value: nil, table: nil){
            return forcedString
        }else {
            return self
        }
    }
    
    func localizeWithFormat(_ arguments: CVarArg...) -> String{
        String.localizedStringWithFormat(self.loc, arguments)
    }
    
    func sanitizeNonACSII() -> String  {
        filter { $0.isASCII }
    }
}

extension UTType {
    static let ipa = UTType(filenameExtension: "ipa")!
    static let tipa = UTType(filenameExtension: "tipa")!
    static let dylib = UTType(filenameExtension: "dylib")!
    static let deb = UTType(filenameExtension: "deb")!
    static let lcFramework = UTType(filenameExtension: "framework", conformingTo: .package)!
    static let p12 = UTType(filenameExtension: "p12")!
}

extension UIColor {
    /// Dynamic card/tile background color normalized away from both
    /// the system background and the label color on top of it.
    ///
    /// Icon-derived colors can be near-black (dark icons) or
    /// near-white (light icons); used at 0.16–0.5 alpha over the
    /// system background they collapse into it (pure black card in
    /// dark mode). This clamps the color's relative luminance into
    /// a band that stays clearly distinct from the background after
    /// alpha compositing while keeping label text readable:
    /// dark mode 0.10–0.32 (white label), light mode 0.08–0.38
    /// (black label). Luminance (not HSB brightness) is what is
    /// clamped, so dark blues/purples get lifted more than yellows.
    /// Achromatic colors (black/white/gray icons) become a neutral
    /// mid gray with a hint of the original hue instead of pure
    /// black/white. Applied at the use site, so colors already in
    /// the persisted cache are corrected too.
    func normalizedCardColor(darkMode: Bool) -> UIColor {
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        guard getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha),
              alpha > 0.01 else {
            return self
        }

        if saturation < 0.08 {
            return UIColor(
                hue: hue,
                saturation: min(saturation * 2, 0.10),
                brightness: darkMode ? 0.58 : 0.55,
                alpha: 1
            )
        }

        let clampedSaturation = min(max(saturation, 0.30), 0.85)
        var clampedBrightness = darkMode
            ? min(max(brightness, 0.45), 0.90)
            : min(max(brightness, 0.35), 0.85)
        let luminanceRange: ClosedRange<CGFloat> = darkMode ? 0.10...0.32 : 0.08...0.38

        func luminance(brightness: CGFloat) -> CGFloat {
            let color = UIColor(
                hue: hue,
                saturation: clampedSaturation,
                brightness: brightness,
                alpha: 1
            )
            var red: CGFloat = 0
            var green: CGFloat = 0
            var blue: CGFloat = 0
            var componentAlpha: CGFloat = 0
            color.getRed(&red, green: &green, blue: &blue, alpha: &componentAlpha)
            func linearize(_ component: CGFloat) -> CGFloat {
                component <= 0.03928
                    ? component / 12.92
                    : pow((component + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linearize(red)
                + 0.7152 * linearize(green)
                + 0.0722 * linearize(blue)
        }

        for _ in 0..<32 {
            let current = luminance(brightness: clampedBrightness)
            if luminanceRange.contains(current) {
                break
            }
            clampedBrightness = current < luminanceRange.lowerBound
                ? min(clampedBrightness * 1.08, 1)
                : max(clampedBrightness * 0.92, 0.05)
        }

        return UIColor(
            hue: hue,
            saturation: clampedSaturation,
            brightness: clampedBrightness,
            alpha: 1
        )
    }
}

extension Color {
    func normalizedCardColor(darkMode: Bool) -> Color {
        Color(uiColor: UIColor(self).normalizedCardColor(darkMode: darkMode))
    }

    func readableTextColor() -> Color {
        let color = Color(.systemBackground)
        let percentage = 0.5
        
        // https://stackoverflow.com/a/78649412
        let components1 = UIColor(self).cgColor.components!
        var bgR: CGFloat = 0, bgG: CGFloat = 0, bgB: CGFloat = 0, bgA: CGFloat = 0
        UIColor(color).getRed(&bgR, green: &bgG, blue: &bgB, alpha: &bgA)
        var red = (1.0 - percentage) * components1[0] + percentage * bgR
        var green = (1.0 - percentage) * components1[1] + percentage * bgG
        var blue = (1.0 - percentage) * components1[2] + percentage * bgB
        //var alpha = (1.0 - percentage) * components1[3] + percentage * bgA
        //UIColor(mix(with: Color(.systemBackground), by: 0.5)).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        
        let brightness = (0.2126*red + 0.7152*green + 0.0722*blue);
        let brightnessOffset = brightness < 0.5 ? 0.4 : -0.4
        red = min(Double(red) + brightnessOffset, 1.0)
        green = min(Double(green) + brightnessOffset, 1.0)
        blue = min(Double(blue) + brightnessOffset, 1.0)
        return Color(red: red, green: green, blue: blue)
    }
}

extension UIImage {
    /// Dominant color of an app icon, for dynamic card tinting.
    ///
    /// A 1x1 average (the previous approach) mixes the glyph with
    /// the icon's large white/transparent background and washes
    /// most icons out to a pale tint. Instead sample the icon at
    /// 64x64, drop pixels that carry no brand color — transparent
    /// (alpha < 0.4), near-black (brightness < 0.06), near-white
    /// (brightness > 0.94 with saturation < 0.18) and low-saturation
    /// grays (saturation < 0.12) — then vote by hue: each remaining
    /// pixel weighs alpha * saturation^1.35 (so a saturated glyph
    /// beats a large pastel wash, while a large saturated field
    /// still beats a small accent), mildly penalized when very
    /// bright or very dark. The winning 10-degree hue bin (smoothed
    /// with its neighbors, so gradients vote together) defines a
    /// ±30-degree cluster; the result is that cluster's weighted
    /// RGB average, i.e. close to the icon's own main color rather
    /// than an average of everything in it. Icons with essentially
    /// no chromatic pixels (< 1% of the opaque area: black/white/
    /// gray icons) return a neutral mid gray.
    func lcDominantIconColor() -> UIColor? {
        guard let cgImage else {
            return nil
        }
        let side = 64
        var pixelData = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(
            data: &pixelData,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        struct Sample {
            let red: Double
            let green: Double
            let blue: Double
            let hue: Double
            let weight: Double
        }
        var samples: [Sample] = []
        samples.reserveCapacity(side * side)
        let binCount = 36
        var bins = [Double](repeating: 0, count: binCount)
        var opaqueArea = 0.0
        var chromaticArea = 0.0

        for offset in stride(from: 0, to: pixelData.count, by: 4) {
            let alpha = Double(pixelData[offset + 3]) / 255
            guard alpha >= 0.4 else {
                continue
            }
            opaqueArea += alpha
            // Un-premultiply so semi-transparent edge pixels keep
            // their real color instead of darkening toward black.
            let red = min(Double(pixelData[offset]) / 255 / alpha, 1)
            let green = min(Double(pixelData[offset + 1]) / 255 / alpha, 1)
            let blue = min(Double(pixelData[offset + 2]) / 255 / alpha, 1)
            let maxComponent = max(red, green, blue)
            let minComponent = min(red, green, blue)
            let delta = maxComponent - minComponent
            let brightness = maxComponent
            let saturation = maxComponent == 0 ? 0 : delta / maxComponent
            guard brightness >= 0.06,
                  !(brightness > 0.94 && saturation < 0.18),
                  saturation >= 0.12 else {
                continue
            }
            var hue: Double
            if delta == 0 {
                hue = 0
            } else if maxComponent == red {
                hue = (green - blue) / delta
                if hue < 0 { hue += 6 }
            } else if maxComponent == green {
                hue = (blue - red) / delta + 2
            } else {
                hue = (red - green) / delta + 4
            }
            hue /= 6

            let brightPenalty = brightness > 0.85
                ? max(0.35, 1 - (brightness - 0.85) * 3)
                : 1
            let darkFactor = min(1, 0.45 + brightness)
            let weight = alpha * pow(saturation, 1.35) * brightPenalty * darkFactor
            samples.append(Sample(
                red: red, green: green, blue: blue, hue: hue, weight: weight
            ))
            chromaticArea += alpha
            bins[min(Int(hue * Double(binCount)), binCount - 1)] += weight
        }

        guard opaqueArea > 0 else {
            return nil
        }
        guard !samples.isEmpty, chromaticArea / opaqueArea >= 0.01 else {
            return UIColor(white: 0.52, alpha: 1)
        }

        // Smooth each bin with its neighbors so a gradient spread
        // over adjacent hues still wins as one cluster.
        var winningBin = 0
        var winningWeight = -1.0
        for bin in 0..<binCount {
            let smoothed = bins[bin]
                + 0.5 * bins[(bin + binCount - 1) % binCount]
                + 0.5 * bins[(bin + 1) % binCount]
            if smoothed > winningWeight {
                winningWeight = smoothed
                winningBin = bin
            }
        }
        let centerHue = (Double(winningBin) + 0.5) / Double(binCount)

        var totalWeight = 0.0
        var redSum = 0.0
        var greenSum = 0.0
        var blueSum = 0.0
        for sample in samples {
            let hueDistance = abs(sample.hue - centerHue)
            guard min(hueDistance, 1 - hueDistance) <= 1.0 / 12 else {
                continue
            }
            totalWeight += sample.weight
            redSum += sample.red * sample.weight
            greenSum += sample.green * sample.weight
            blueSum += sample.blue * sample.weight
        }
        guard totalWeight > 0 else {
            return UIColor(white: 0.52, alpha: 1)
        }
        return UIColor(
            red: redSum / totalWeight,
            green: greenSum / totalWeight,
            blue: blueSum / totalWeight,
            alpha: 1
        )
    }
}


/// Two-tier cache for source/app icons (RyukSign gets this from
/// Nuke's LazyImage; we had bare AsyncImage, which re-downloads
/// on every cell rebuild — scrolling, category switches and
/// re-entering the page all refetched). Memory tier is an
/// NSCache bounded by count and cost; disk tier lives in
/// Caches/SourceIcons keyed by the SHA-256 of the URL, pruned
/// oldest-first past the cap. Concurrent loads of one URL
/// share a single download. Icons are treated as immutable
/// per URL (a changed icon at the same URL shows after the
/// entry ages out of the disk cap or the source is removed).
final class LCSourceIconCache: @unchecked Sendable {
    static let shared = LCSourceIconCache()

    private let memory = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private let diskCapBytes = 50 * 1024 * 1024
    private let diskPruneTargetBytes = 40 * 1024 * 1024

    private init() {
        memory.countLimit = 300
        memory.totalCostLimit = 50 * 1024 * 1024
    }

    private var diskDirectory: URL? {
        guard let caches = FileManager.default.urls(
            for: .cachesDirectory, in: .userDomainMask
        ).first else { return nil }
        let dir = caches.appendingPathComponent("SourceIcons", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true
        )
        return dir
    }

    private func diskFile(for url: URL) -> URL? {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return diskDirectory?.appendingPathComponent(name)
    }

    /// Synchronous memory-tier lookup, for seeding a recreated
    /// cell without a placeholder flash.
    func cachedImage(for url: URL?) -> UIImage? {
        guard let url else { return nil }
        return memory.object(forKey: url.absoluteString as NSString)
    }

    func image(for url: URL) async -> UIImage? {
        let key = url.absoluteString
        if let hit = memory.object(forKey: key as NSString) {
            return hit
        }
        lock.lock()
        if let existing = inFlight[key] {
            lock.unlock()
            return await existing.value
        }
        let task = Task<UIImage?, Never> { [weak self] in
            guard let self else { return nil }
            let image = await self.load(url)
            self.lock.lock()
            self.inFlight[key] = nil
            self.lock.unlock()
            return image
        }
        inFlight[key] = task
        lock.unlock()
        return await task.value
    }

    private func load(_ url: URL) async -> UIImage? {
        let key = url.absoluteString as NSString
        if let file = diskFile(for: url),
           let data = try? Data(contentsOf: file),
           let image = UIImage(data: data) {
            store(image, forKey: key)
            // Touch so frequently shown icons survive pruning.
            try? FileManager.default.setAttributes(
                [.modificationDate: Date()], ofItemAtPath: file.path
            )
            return image
        }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let image = UIImage(data: data) else {
            return nil
        }
        store(image, forKey: key)
        if let file = diskFile(for: url) {
            try? data.write(to: file, options: .atomic)
            pruneDiskIfNeeded()
        }
        return image
    }

    private func store(_ image: UIImage, forKey key: NSString) {
        let pixels = image.size.width * image.scale
            * image.size.height * image.scale
        memory.setObject(image, forKey: key, cost: Int(pixels) * 4)
    }

    private func pruneDiskIfNeeded() {
        guard let dir = diskDirectory,
              let files = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
              ) else { return }
        var entries: [(url: URL, size: Int, date: Date)] = []
        var total = 0
        for file in files {
            let values = try? file.resourceValues(
                forKeys: [.fileSizeKey, .contentModificationDateKey]
            )
            let size = values?.fileSize ?? 0
            total += size
            entries.append((file, size, values?.contentModificationDate ?? .distantPast))
        }
        guard total > diskCapBytes else { return }
        for entry in entries.sorted(by: { $0.date < $1.date }) {
            if total <= diskPruneTargetBytes { break }
            try? FileManager.default.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    /// Drop cached icons for the given URLs (source removed).
    func removeImages(for urls: [URL]) {
        for url in urls {
            memory.removeObject(forKey: url.absoluteString as NSString)
            if let file = diskFile(for: url) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}

/// Icon-derived tint for source app cards, the fallback when
/// neither the app nor its source declares a tintColor
/// (GitHub repository sources declare none, which is why the
/// flat/updatable lists — dominated by them — used to show
/// native card colors while grouped mode showed tint colors).
/// Declared tintColor always wins; this dominant-color
/// extraction (see lcDominantIconColor) only fills the gap,
/// with the same priority in every category and on the
/// detail page, so one app is one color everywhere. The card
/// still runs it through normalizedCardColor. Results are
/// cached per icon URL for the process lifetime, with a
/// synchronous lookup so a card recreated by switching
/// categories starts on the cached color instead of flashing
/// native. The cache key carries an algorithm version so
/// colors extracted by an older algorithm are never reused.
enum LCSourceIconColor {
    private static let cache = NSCache<NSString, UIColor>()
    private static let cacheVersion = "dominant-v2"

    private static func cacheKey(for url: URL) -> NSString {
        "\(cacheVersion):\(url.absoluteString)" as NSString
    }

    static func cachedColor(for url: URL?) -> Color? {
        guard let url, let cached = cache.object(forKey: cacheKey(for: url)) else {
            return nil
        }
        return Color(uiColor: cached)
    }

    static func color(for url: URL) async -> Color? {
        if let cached = cache.object(forKey: cacheKey(for: url)) {
            return Color(uiColor: cached)
        }
        guard let image = await LCSourceIconCache.shared.image(for: url),
              let color = image.lcDominantIconColor() else {
            return nil
        }
        cache.setObject(color, forKey: cacheKey(for: url))
        return Color(uiColor: color)
    }
}

struct ImageDocument: FileDocument {
    var data: Data
    
    static var readableContentTypes: [UTType] {
        [UTType.image] // Specify that the document supports image files
    }
    
    // Initialize with data
    init(uiImage: UIImage) {
        self.data = uiImage.pngData()!
    }
    
    // Function to read the data from the file
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }
    
    // Write data to the file
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        return FileWrapper(regularFileWithContents: data)
    }
}


struct SiteAssociationDetailItem : Codable {
    var appID: String?
    var appIDs: [String]?
    
    func getBundleIds() -> [String] {
        var ans : [String] = []
        // get rid of developer id
        if let appID = appID, appID.count > 11 {
            let index = appID.index(appID.startIndex, offsetBy: 11)
            let modifiedString = String(appID[index...])
            ans.append(modifiedString)
        }
        if let appIDs = appIDs {
            for appID in appIDs {
                if appID.count > 11 {
                    let index = appID.index(appID.startIndex, offsetBy: 11)
                    let modifiedString = String(appID[index...])
                    ans.append(modifiedString)
                }
            }
        }
        return ans
    }
}

struct AppLinks : Codable {
    var details : [SiteAssociationDetailItem]?
}

struct SiteAssociation : Codable {
    var applinks: AppLinks?
}


struct JITStreamerEBLaunchAppResponse : Codable {
    let ok: Bool
    let launching: Bool
    let position: Int?
    let error: String?
}

struct JITStreamerEBStatusResponse : Codable {
    let ok: Bool
    let done: Bool
    let position: Int?
    let error: String?
}

struct JITStreamerEBMountResponse : Codable {
    let ok: Bool
    let mounting: Bool
    let error: String?
}



extension NSNotification {
    static let InstallAppNotification = Notification.Name.init("InstallAppNotification")
}

enum BatchMoveError: LocalizedError {
    case emptySource(URL)
    case sourceDoesNotExist(URL)
    case sourceIsNotReachable(URL, underlying: Error)
    case sourceParentIsNotWritable(URL)
    case destinationAlreadyExists(URL)
    case destinationParentDoesNotExist(URL)
    case destinationParentIsNotDirectory(URL)
    case destinationParentIsNotWritable(URL)
    case duplicateSource(URL)
    case duplicateDestination(URL)
    case sourceEqualsDestination(URL)
    case moveWouldPlaceDirectoryInsideItself(source: URL, destination: URL)
    case moveFailed(source: URL, destination: URL, underlying: Error)

    var errorDescription: String? {
        switch self {
        case .emptySource(let url):
            return "Source URL is invalid: \(url)"
        case .sourceDoesNotExist(let url):
            return "Source does not exist: \(url.path)"
        case .sourceIsNotReachable(let url, let error):
            return "Source is not reachable: \(url.path). \(error)"
        case .sourceParentIsNotWritable(let url):
            return "Source parent is not writable: : \(url.path)"
        case .destinationAlreadyExists(let url):
            return "Destination already exists: \(url.path). Delete or rename this file/folder to continue."
        case .destinationParentDoesNotExist(let url):
            return "Destination parent directory does not exist: \(url.path)"
        case .destinationParentIsNotDirectory(let url):
            return "Destination parent is not a directory: \(url.path)"
        case .destinationParentIsNotWritable(let url):
            return "Destination parent is not writable: \(url.path)"
        case .duplicateSource(let url):
            return "Duplicate source URL in move list: \(url.path)"
        case .duplicateDestination(let url):
            return "Duplicate destination URL in move list: \(url.path)"
        case .sourceEqualsDestination(let url):
            return "Source and destination are the same: \(url.path)"
        case .moveWouldPlaceDirectoryInsideItself(let source, let destination):
            return "Cannot move directory \(source.path) inside itself at \(destination.path)"
        case .moveFailed(let source, let destination, let error):
            return "Failed to move \(source.path) to \(destination.path). \(error)"
        }
    }

}
