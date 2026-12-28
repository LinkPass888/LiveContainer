//
//  LCAltStoreSourcesView.swift
//  LiveContainerSwiftUI
//
//  Created by Stephen B on 2025/2/15.
//

import Foundation
import SwiftUI
import UIKit
import CryptoKit

/// Whether loaded sources refresh automatically; on when unset.
private let altStoreSourcesAutoRefreshDefaultsKey = "LCAltStoreSourcesAutoRefresh"

struct AltStoreSourceAppVersion: Identifiable, Hashable {
    let id = UUID()
    let version: String
    let buildVersion: String?
    let releaseDate: Date?
    let localizedDescription: String?
    let downloadURL: URL
    let size: Int64?
}

struct AltStoreSourceApp: Identifiable, Hashable {
    let id = UUID()
    let name: String
    let bundleIdentifier: String
    let developerName: String?
    let subtitle: String?
    let description: String?
    let iconURL: URL?
    let tintColor: Color?
    /// App-level website when the source provides one. The AltStore
    /// format only defines `website` on the source itself, but some
    /// sources add it per app; nil when absent.
    let website: URL?
    /// App-level size some sources provide alongside the legacy
    /// single-version fields; version entries carry their own size.
    let size: Int64?
    let screenshots: [URL]
    let versions: [AltStoreSourceAppVersion]
    let latestVersion: AltStoreSourceAppVersion?
    let isBeta: Bool
    /// "owner/repo" when this app comes from a GitHub repository
    /// source. The real bundle identifier is unknown until the IPA
    /// is installed, so bundleIdentifier holds a placeholder and
    /// display / install-state code uses this instead. Nil for
    /// AltStore source apps.
    var githubRepository: String? = nil
    /// Default branch of the GitHub repository, for resolving
    /// relative README links and images.
    var githubDefaultBranch: String? = nil
}

struct AltStoreSource: Identifiable, Hashable {
    let id = UUID()
    let name: String
    let identifier: String?
    let subtitle: String?
    let description: String?
    let iconURL: URL?
    let headerURL: URL?
    let tintColor: Color?
    let website: URL?
    let apps: [AltStoreSourceApp]
}

private struct AltStoreSourceResponse: Decodable {
    let name: String?
    let identifier: String?
    let subtitle: String?
    let description: String?
    let iconURL: String?
    let headerURL: String?
    let tintColor: String?
    let website: String?
    let apps: [AltStoreSourceAppResponse]?
}

private struct AltStoreSourceAppResponse: Decodable {
    let beta: Bool?
    let name: String?
    let bundleIdentifier: String?
    let developerName: String?
    let subtitle: String?
    let version: String?
    let versionDate: String?
    let versionDescription: String?
    let downloadURL: String?
    let localizedDescription: String?
    let iconURL: String?
    let tintColor: String?
    let website: String?
    let size: FlexibleInt64?
    let screenshotURLs: FlexibleScreenshotURLs?
    let screenshots: FlexibleScreenshotURLs?
    let versions: [AltStoreSourceAppVersionResponse]?
    /// Only present in the on-disk cache of a GitHub repository
    /// source, which is serialized in AltStore format; real
    /// AltStore sources never send these.
    let githubRepository: String?
    let githubDefaultBranch: String?
    
    enum CodingKeys: String, CodingKey {
        case beta
        case name
        case bundleIdentifier
        case developerName
        case subtitle
        case version
        case versionDate
        case versionDescription
        case downloadURL
        case localizedDescription
        case iconURL
        case tintColor
        case website
        case size
        case screenshotURLs
        case screenshots
        case versions
        case githubRepository
        case githubDefaultBranch
    }
}

/// `size` shows up as a JSON number in most sources but as a quoted
/// string in others (e.g. "25280361" in ESign/全能签 style sources).
/// Accept both, and turn anything unparseable into nil rather than
/// failing the whole source decode.
private struct FlexibleInt64: Decodable {
    let value: Int64?

    private static let maxDoubleExclusive = 9_223_372_036_854_775_808.0 // 2^63

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let int = try? container.decode(Int64.self) {
            value = int
        } else if let double = try? container.decode(Double.self) {
            value = Self.int64(from: double)
        } else if let string = try? container.decode(String.self) {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if let int = Int64(trimmed) {
                value = int
            } else if let double = Double(trimmed) {
                value = Self.int64(from: double)
            } else {
                value = nil
            }
        } else {
            value = nil
        }
    }

    private static func int64(from double: Double) -> Int64? {
        guard double.isFinite,
              double >= Double(Int64.min),
              double < maxDoubleExclusive else {
            return nil
        }
        return Int64(double.rounded(.towardZero))
    }
}

/// `screenshotURLs` shows up in several shapes across sources: an array
/// of URL strings, an array of objects carrying the URL under
/// `imageURL`/`url`, or an object grouping those arrays by device
/// (`iphone`/`ipad`). Anything unrecognized decodes as empty instead of
/// failing the whole source.
private struct FlexibleScreenshotURLs: Decodable {
    let values: [String]

    private struct Entry: Decodable {
        let value: String?

        private enum CodingKeys: String, CodingKey {
            case imageURL
            case url
        }

        init(from decoder: Decoder) throws {
            if let single = try? decoder.singleValueContainer(),
               let string = try? single.decode(String.self) {
                value = string
                return
            }
            let container = try decoder.container(keyedBy: CodingKeys.self)
            value = try container.decodeIfPresent(String.self, forKey: .imageURL)
                ?? container.decodeIfPresent(String.self, forKey: .url)
        }
    }

    init(from decoder: Decoder) throws {
        if let entries = try? [Entry](from: decoder) {
            values = entries.compactMap { $0.value }
            return
        }
        if let grouped = try? [String: [Entry]](from: decoder) {
            var collected: [String] = []
            for key in ["iphone", "ipad"] {
                if let entries = grouped.first(where: { $0.key.lowercased() == key })?.value {
                    collected.append(contentsOf: entries.compactMap { $0.value })
                }
            }
            values = collected
            return
        }
        values = []
    }
}

private struct AltStoreSourceAppVersionResponse: Decodable {
    let version: String?
    let buildVersion: String?
    let date: String?
    let localizedDescription: String?
    let downloadURL: String?
    let size: FlexibleInt64?
    
    enum CodingKeys: String, CodingKey {
        case version
        case buildVersion = "buildNumber"
        case date
        case localizedDescription
        case downloadURL
        case size
    }
}

@MainActor
final class AltStoreSourcesViewModel: ObservableObject {
    struct SourceItem: Identifiable, Hashable {
        let id: URL
        let url: URL
        var source: AltStoreSource?
        var isLoading: Bool
        var error: String?
        
        init(url: URL, isLoading: Bool = false, source: AltStoreSource? = nil, error: String? = nil) {
            self.url = url
            self.id = url
            self.isLoading = isLoading
            self.source = source
            self.error = error
        }
        
        var displayName: String {
            if let source {
                return source.name
            }
            if let ref = GitHubRepositoryRef(url: url) {
                return ref.fullName
            }
            if let host = url.host, !host.isEmpty {
                return host
            }
            return url.absoluteString
        }
        
        var primaryIconURL: URL? {
            if let icon = source?.iconURL {
                return icon
            }
            if let appIcon = source?.apps.first(where: { $0.iconURL != nil })?.iconURL {
                return appIcon
            }
            return nil
        }
    }
    
    @Published private(set) var sources: [SourceItem] = []
    /// Sources hidden from the flat ("all apps" / updates)
    /// categories; they still show in grouped mode. Persisted
    /// by source URL, like the source list itself.
    @Published private(set) var hiddenFromAllURLs: Set<URL> = []
    @Published var isRefreshingAll = false
    private let defaultsKey = "LCAltStoreSourceURLs"
    private let hiddenDefaultsKey = "LCAltStoreHiddenFromAllSourceURLs"

    private let cacheDirectoryName = "AltStoreSourceCache"
    private var hasLoadedSources = false

    /// Auto-refresh is on unless the user turned it off; only an
    /// explicit false stored value disables it.
    var isAutoRefreshEnabled: Bool {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: altStoreSourcesAutoRefreshDefaultsKey) == nil
            || defaults.bool(forKey: altStoreSourcesAutoRefreshDefaultsKey)
    }
    
    func loadSourcesIfNeeded() {
        guard !hasLoadedSources else { return }
        hasLoadedSources = true
        loadStoredSources()
        guard isAutoRefreshEnabled else { return }
        Task {
            await refreshAllSources()
        }
    }
    
    func addSource(from rawValue: String) async -> String? {
        guard let normalizedURL = normalizeSourceURL(from: rawValue) else {
            return "lc.sources.error.invalidUrl".loc
        }
        
        if sources.contains(where: { $0.url == normalizedURL }) {
            return "lc.sources.error.duplicate".loc
        }
        
        sources.append(SourceItem(url: normalizedURL, isLoading: true))
        persistSources()
        await refreshSource(url: normalizedURL)
        return nil
    }
    
    func removeSource(_ item: SourceItem) {
        var iconURLs: [URL] = []
        if let icon = item.source?.iconURL { iconURLs.append(icon) }
        iconURLs.append(contentsOf: item.source?.apps.compactMap(\.iconURL) ?? [])
        LCSourceIconCache.shared.removeImages(for: iconURLs)
        sources.removeAll { $0.id == item.id }
        if hiddenFromAllURLs.remove(item.url) != nil {
            persistHiddenFromAll()
        }
        persistSources()
        removeCache(for: item.url)
    }

    func isHiddenFromAll(_ item: SourceItem) -> Bool {
        hiddenFromAllURLs.contains(item.url)
    }

    func toggleHiddenFromAll(_ item: SourceItem) {
        if hiddenFromAllURLs.contains(item.url) {
            hiddenFromAllURLs.remove(item.url)
        } else {
            hiddenFromAllURLs.insert(item.url)
        }
        persistHiddenFromAll()
    }

    private func persistHiddenFromAll() {
        UserDefaults.standard.set(
            hiddenFromAllURLs.map { $0.absoluteString }.sorted(),
            forKey: hiddenDefaultsKey
        )
    }
    
    func refreshSource(_ item: SourceItem) async {
        await refreshSource(url: item.url)
    }
    
    func refreshAllSources() async {
        guard !isRefreshingAll, !sources.isEmpty else {
            return
        }
        isRefreshingAll = true
        defer { isRefreshingAll = false }

        // Mark every source loading up front and fetch them
        // concurrently, so all rows show their spinner at once
        // instead of waiting behind a slow source ahead of them.
        var updated = sources
        for index in updated.indices {
            updated[index].isLoading = true
            updated[index].error = nil
        }
        sources = updated

        let maxConcurrency = 6
        let urls = updated.map { $0.url }
        await withTaskGroup(of: Void.self) { group in
            var iterator = urls.makeIterator()
            for _ in 0..<min(maxConcurrency, urls.count) {
                if let url = iterator.next() {
                    group.addTask { [weak self] in
                        await self?.refreshSource(url: url)
                    }
                }
            }
            while await group.next() != nil {
                if let url = iterator.next() {
                    group.addTask { [weak self] in
                        await self?.refreshSource(url: url)
                    }
                }
            }
        }
    }
    
    private func refreshSource(url: URL) async {
        guard let index = sources.firstIndex(where: { $0.url == url }) else {
            return
        }
        sources[index].isLoading = true
        sources[index].error = nil
        let previousData = cachedData(for: url)
        do {
            let (source, data): (AltStoreSource, Data)
            if let ref = GitHubRepositoryRef(url: url) {
                (source, data) = try await GitHubSourceLoader.load(ref: ref)
            } else {
                (source, data) = try await AltStoreSourceLoader.load(from: url)
            }
            guard let sourceIndex = sources.firstIndex(where: { $0.url == url }) else {
                return
            }
            if let previousData, previousData == data {
                sources[sourceIndex].isLoading = false
                return
            }
            sources[sourceIndex].source = source
            sources[sourceIndex].isLoading = false
            storeCache(data, for: url)
        } catch {
            if let sourceIndex = sources.firstIndex(where: { $0.url == url }) {
                sources[sourceIndex].error = error.localizedDescription
                sources[sourceIndex].isLoading = false
            }
        }
    }
    
    private func loadStoredSources() {
        let defaults = UserDefaults.standard
        let stored = defaults.array(forKey: defaultsKey) as? [String] ?? []
        let urls = stored.compactMap { URL(string: $0) }
        self.sources = urls.map { SourceItem(url: $0, isLoading: false) }
        let hidden = defaults.array(forKey: hiddenDefaultsKey) as? [String] ?? []
        self.hiddenFromAllURLs = Set(hidden.compactMap { URL(string: $0) })
            .intersection(Set(urls))
        // Decoding every cached source synchronously on the main
        // thread froze the first switch to this tab; decode off
        // main and publish the filled list once.
        let cached: [(URL, Data)] = sources.compactMap { item in
            cachedData(for: item.url).map { (item.url, $0) }
        }
        Task { [weak self] in
            let decoded = await Task.detached(priority: .userInitiated) {
                var result: [URL: AltStoreSource] = [:]
                for (url, data) in cached {
                    if let cachedSource = try? AltStoreSourceLoader.decode(from: data, baseURL: url) {
                        result[url] = cachedSource
                    }
                }
                return result
            }.value
            guard let self, !decoded.isEmpty else { return }
            for index in self.sources.indices {
                if let cachedSource = decoded[self.sources[index].url],
                   self.sources[index].source == nil {
                    self.sources[index].source = cachedSource
                }
            }
        }
    }
    
    private func persistSources() {
        let urls = sources.map { $0.url.absoluteString }
        UserDefaults.standard.set(urls, forKey: defaultsKey)
    }
    
    private func normalizeSourceURL(from rawValue: String) -> URL? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        // A GitHub repository link becomes a repository source,
        // stored as its canonical URL; refresh recognizes the shape.
        if let ref = GitHubRepositoryRef.parse(trimmed) {
            return ref.canonicalURL
        }
        if trimmed.hasPrefix("/") {
            return URL(fileURLWithPath: trimmed)
        }
        if let url = URL(string: trimmed), let scheme = url.scheme, !scheme.isEmpty {
            return url
        }
        if let httpsURL = URL(string: "https://\(trimmed)") {
            return httpsURL
        }
        return nil
    }
}

private extension AltStoreSourcesViewModel {
    func cachedData(for url: URL) -> Data? {
        guard let fileURL = cacheFileURL(for: url) else { return nil }
        return try? Data(contentsOf: fileURL)
    }
    
    func storeCache(_ data: Data, for url: URL) {
        guard let fileURL = cacheFileURL(for: url) else { return }
        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Ignore cache write errors
        }
    }
    
    func cacheFileURL(for url: URL) -> URL? {
        guard let directory = ensureCacheDirectory() else { return nil }
        let fileName = cacheFileName(for: url)
        return directory.appendingPathComponent(fileName)
    }
    
    func ensureCacheDirectory() -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let directory = caches.appendingPathComponent(cacheDirectoryName, isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                return nil
            }
        }
        return directory
    }
    
    func cacheFileName(for url: URL) -> String {
        let data = Data(url.absoluteString.utf8)
        let digest = SHA256.hash(data: data)
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "\(hex).json"
    }
    
    func removeCache(for url: URL) {
        guard let fileURL = cacheFileURL(for: url) else { return }
        do {
            try FileManager.default.removeItem(at: fileURL)
        } catch {
            // Ignore cache removal errors
        }
    }
}

enum AltStoreSourceLoader {
    // Allocating a formatter per date made large sources decode
    // slowly; both are reused for every date in every source.
    private static let isoDateFormatter = ISO8601DateFormatter()
    private static let shortDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func load(from url: URL) async throws -> (AltStoreSource, Data) {
        let (data, response) = try await URLSession.shared.data(from: url)
        if let httpResponse = response as? HTTPURLResponse,
           !(200...299).contains(httpResponse.statusCode) {
            throw NSError(domain: "AltStoreSource", code: httpResponse.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(httpResponse.statusCode)"])
        }
        let source = try await Task.detached(priority: .userInitiated) {
            try decode(from: data, baseURL: url)
        }.value
        return (source, data)
    }
    
    static func decode(from data: Data, baseURL: URL) throws -> AltStoreSource {
        try decodeSource(from: data, baseURL: baseURL)
    }
    
    private static func decodeSource(from data: Data, baseURL: URL) throws -> AltStoreSource {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom({ decoder in
            let container = try decoder.singleValueContainer()
            let rawValue = try container.decode(String.self)
            if let isoDate = Self.isoDateFormatter.date(from: rawValue) {
                return isoDate
            }
            if let shortDate = Self.shortDateFormatter.date(from: rawValue) {
                return shortDate
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date format: \(rawValue)")
        })
        
        let response = try decoder.decode(AltStoreSourceResponse.self, from: data)
        guard let name = response.name else {
            throw NSError(domain: "AltStoreSource", code: 0, userInfo: [NSLocalizedDescriptionKey: "lc.sources.error.malformed".loc])
        }
        let apps = (response.apps ?? []).compactMap { appResponse in
            buildApp(from: appResponse, baseURL: baseURL, fallbackTint: response.tintColor)
        }
        return AltStoreSource(
            name: name,
            identifier: response.identifier,
            subtitle: response.subtitle,
            description: response.description,
            iconURL: url(for: response.iconURL, baseURL: baseURL),
            headerURL: url(for: response.headerURL, baseURL: baseURL),
            tintColor: color(from: response.tintColor),
            website: url(for: response.website, baseURL: baseURL),
            apps: apps
        )
    }
    
    private static func buildApp(from response: AltStoreSourceAppResponse, baseURL: URL, fallbackTint: String?) -> AltStoreSourceApp? {
        guard let name = response.name,
              let bundleIdentifier = response.bundleIdentifier else {
            return nil
        }
        
        let versions = buildVersions(from: response, baseURL: baseURL)
        // GitHub cache entries keep the release notes in the legacy
        // app-level fields and the asset file names in the version
        // entries, so the legacy entry is the latest version there.
        let latest = response.githubRepository != nil
            ? (buildLegacyVersion(from: response, baseURL: baseURL) ?? versions.first)
            : (versions.first ?? buildLegacyVersion(from: response, baseURL: baseURL))
        let screenshotStrings: [String] = (response.screenshotURLs ?? response.screenshots)?.values ?? []
        let screenshots: [URL] = screenshotStrings.compactMap { url(for: $0, baseURL: baseURL) }
        
        return AltStoreSourceApp(
            name: name,
            bundleIdentifier: bundleIdentifier,
            developerName: response.developerName,
            subtitle: response.subtitle,
            description: response.localizedDescription ?? response.versionDescription,
            iconURL: url(for: response.iconURL, baseURL: baseURL),
            tintColor: color(from: response.tintColor ?? fallbackTint),
            website: url(for: response.website, baseURL: baseURL),
            size: response.size?.value,
            screenshots: screenshots,
            versions: versions,
            latestVersion: latest,
            isBeta: response.beta ?? false,
            githubRepository: response.githubRepository,
            githubDefaultBranch: response.githubDefaultBranch
        )
    }
    
    private static func buildVersions(from response: AltStoreSourceAppResponse, baseURL: URL) -> [AltStoreSourceAppVersion] {
        guard let versions = response.versions else { return [] }
        return versions.compactMap { version in
            guard let versionString = version.version,
                  let downloadURLString = version.downloadURL,
                  let downloadURL = url(for: downloadURLString, baseURL: baseURL) else {
                return nil
            }
            return AltStoreSourceAppVersion(
                version: versionString,
                buildVersion: version.buildVersion,
                releaseDate: parseDate(version.date),
                localizedDescription: version.localizedDescription,
                downloadURL: downloadURL,
                size: version.size?.value
            )
        }
    }
    
    private static func buildLegacyVersion(from response: AltStoreSourceAppResponse, baseURL: URL) -> AltStoreSourceAppVersion? {
        guard let versionString = response.version,
              let downloadURLString = response.downloadURL,
              let downloadURL = url(for: downloadURLString, baseURL: baseURL) else {
            return nil
        }
        return AltStoreSourceAppVersion(
            version: versionString,
            buildVersion: nil,
            releaseDate: parseDate(response.versionDate),
            localizedDescription: response.versionDescription ?? response.localizedDescription,
            downloadURL: downloadURL,
            size: nil
        )
    }
    
    private static func parseDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        if let isoDate = ISO8601DateFormatter().date(from: value) {
            return isoDate
        }
        let shortFormatter = DateFormatter()
        shortFormatter.dateFormat = "yyyy-MM-dd"
        return shortFormatter.date(from: value)
    }
    
    private static func url(for string: String?, baseURL: URL) -> URL? {
        guard let string = string, !string.isEmpty else { return nil }
        if let absoluteURL = URL(string: string), absoluteURL.scheme != nil {
            return absoluteURL
        }
        return URL(string: string, relativeTo: baseURL)?.absoluteURL
    }
    
    private static func color(from hex: String?) -> Color? {
        guard let hex = hex else { return nil }
        return Color(hexString: hex)
    }
}

private extension Color {
    init?(hexString: String) {
        var cleaned = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned = cleaned.replacingOccurrences(of: "#", with: "")
        
        if cleaned.count == 3 {
            var expanded = ""
            for character in cleaned {
                expanded.append(character)
                expanded.append(character)
            }
            cleaned = expanded
        }
        
        if cleaned.count == 6 {
            cleaned.append("FF")
        }
        
        guard cleaned.count == 8,
              let value = UInt64(cleaned, radix: 16) else {
            return nil
        }
        
        let red = Double((value & 0xFF00_0000) >> 24) / 255.0
        let green = Double((value & 0x00FF_0000) >> 16) / 255.0
        let blue = Double((value & 0x0000_FF00) >> 8) / 255.0
        let alpha = Double(value & 0x0000_00FF) / 255.0
        
        self = Color(red: red, green: green, blue: blue, opacity: alpha)
    }
}

private enum LCSourcesDisplayMode: String, CaseIterable {
    case grouped
    case allApps

    var displayName: String {
        switch self {
        case .grouped: return "lc.sources.displayMode.grouped".loc
        case .allApps: return "lc.sources.displayMode.allApps".loc
        }
    }

    var systemImage: String {
        switch self {
        case .grouped: return "books.vertical"
        case .allApps: return "list.bullet"
        }
    }
}

/// Reference-type memo for the sources list computations.
private final class LCSourcesListCache: ObservableObject {
    var key = ""
    var flat: [LCSourcesView.FlatSourceApp] = []
    var updatable: [LCSourcesView.FlatSourceApp] = []
    var totalUpdatable = 0
    var states: [UUID: LCSourceInstallState] = [:]
}

struct LCSourcesView: View {
    /// Compact numeric date for the flat ("all apps") card header.
    private static let releaseDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    @AppStorage("lcSourcesDisplayMode") private var displayMode: LCSourcesDisplayMode = .grouped
    @AppStorage(altStoreSourcesAutoRefreshDefaultsKey) private var autoRefreshSources = true
    @ObservedObject var viewModel: AltStoreSourcesViewModel
    @State private var errorMessage: String?
    @State private var sourcePendingRemoval: AltStoreSourcesViewModel.SourceItem?
    @ObservedObject public var searchContext: SearchContext = SearchContext()
    @State private var expandedSources: Set<URL> = []
    @State private var isUpdatableExpanded = false
    @State private var ignoredUpdatesRevision = 0
    @State private var selectedAppDetail: SourceAppDetailSelection?
    @State private var isManagingSources = false
    /// Memoized flat list / updatable list / install states.
    /// Rebuilt only when sources, search, installed apps or the
    /// ignored-updates revision change; scrolling and re-renders
    /// reuse it instead of re-sorting and re-matching every app.
    @StateObject private var listCache = LCSourcesListCache()
    
    @EnvironmentObject private var sharedModel : SharedModel
    
    @State private var isViewAppeared = false
    
    /// The view model is owned by `LCTabView` so sources load and
    /// auto-refresh on cold start, before this tab is opened.
    init(viewModel: AltStoreSourcesViewModel) {
        _viewModel = ObservedObject(wrappedValue: viewModel)
    }
    
    var body: some View {
        NavigationView {
            Group {
                if viewModel.sources.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "link.badge.plus")
                            .font(.system(size: 48))
                            .foregroundColor(.secondary)
                        Text("lc.sources.empty".loc)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else if displayMode != .grouped {
                    flatList
                } else {
                    groupedList
                }
            }
            // Automatic drawer placement inside the navigation view so the
            // search bar hides again when scrolling up (the previous
            // .always placement pinned it open).
            .searchable(
                text: $searchContext.query,
                placement: .navigationBarDrawer(displayMode: .automatic)
            )
            .background(
                NavigationLink(
                    isActive: Binding<Bool>(
                        get: { selectedAppDetail != nil },
                        set: { if !$0 { selectedAppDetail = nil } }
                    )
                ) {
                    if let selectedAppDetail {
                        LCSourceAppDetailView(
                            app: selectedAppDetail.app,
                            source: selectedAppDetail.source,
                            installState: installState(for: selectedAppDetail.app),
                            onInstall: install(pending:)
                        )
                    }
                } label: {
                    EmptyView()
                }
                .hidden()
            )
            .navigationTitle("lc.tabView.sources".loc)
            .onAppear {
                sharedModel.updatableSourceAppCount = totalUpdatableCount
            }
            .onChange(of: viewModel.sources) { _ in
                sharedModel.updatableSourceAppCount = totalUpdatableCount
            }
            .onChange(of: ignoredUpdatesRevision) { _ in
                sharedModel.updatableSourceAppCount = totalUpdatableCount
            }
            // Updating/reinstalling an app swaps the model without changing
            // the array count, so watch the arrays, not their counts.
            .onChange(of: sharedModel.apps) { _ in
                sharedModel.updatableSourceAppCount = totalUpdatableCount
            }
            .onChange(of: sharedModel.hiddenApps) { _ in
                sharedModel.updatableSourceAppCount = totalUpdatableCount
            }
            .onReceive(NotificationCenter.default.publisher(for: LCIgnoredUpdateStore.didChangeNotification)) { _ in
                ignoredUpdatesRevision += 1
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if viewModel.isRefreshingAll {
                        ProgressView()
                    } else {
                        Button("lc.sources.refreshAll".loc, systemImage: "arrow.clockwise") {
                            Task { await viewModel.refreshAllSources() }
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("lc.sources.displayMode".loc, selection: $displayMode) {
                            ForEach(LCSourcesDisplayMode.allCases, id: \.self) { mode in
                                Label(mode.displayName, systemImage: mode.systemImage)
                                    .tag(mode)
                            }
                        }
                        Divider()
                        Toggle("lc.sources.autoRefresh".loc, isOn: $autoRefreshSources)
                    } label: {
                        Label("lc.sources.displayMode".loc, systemImage: displayMode.systemImage)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("lc.sources.addSource".loc, systemImage: "plus") {
                        isManagingSources = true
                    }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .alert("lc.common.error".loc, isPresented: Binding<Bool>(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } })
        ) {
            Button("lc.common.ok".loc, role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .alert("lc.sources.removeConfirmation.title".loc, isPresented: Binding(
            get: { sourcePendingRemoval != nil },
            set: { if !$0 { sourcePendingRemoval = nil } })
        ) {
            Button("lc.common.remove".loc, role: .destructive) {
                if let sourcePendingRemoval {
                    viewModel.removeSource(sourcePendingRemoval)
                }
                sourcePendingRemoval = nil
            }
            Button("lc.common.cancel".loc, role: .cancel) {
                sourcePendingRemoval = nil
            }
        } message: {
            if let name = sourcePendingRemoval?.displayName {
                Text("lc.sources.removeConfirmation.message %@".localizeWithFormat(name))
            } else {
                Text("lc.sources.removeConfirmation.message %@".localizeWithFormat(""))
            }
        }
        .sheet(isPresented: $isManagingSources) {
            if #available(iOS 16.0, *) {
                ManageSourcesSheet(
                    viewModel: viewModel,
                    isPresented: $isManagingSources,
                    onAdd: { rawValue in
                        await handleAddSource(rawValue)
                    }
                )
                .presentationDetents([.large])
            } else {
                ManageSourcesSheet(
                    viewModel: viewModel,
                    isPresented: $isManagingSources,
                    onAdd: { rawValue in
                        await handleAddSource(rawValue)
                    }
                )
            }
        }
        .onAppear {
            if sharedModel.selectedTab == "sources" {
                loadSourcesAfterTabAnimation()
            }
            if !isViewAppeared {
                guard sharedModel.selectedTab == "sources", let link = sharedModel.deepLink else { return }
                sharedModel.deepLink = nil
                handleURL(url: link)
                isViewAppeared = true
            }
        }
        .onChange(of: sharedModel.selectedTab) { tab in
            if tab == "sources" {
                loadSourcesAfterTabAnimation()
            }
        }
        .onChange(of: viewModel.sources) { newSources in
            let newSet = Set(newSources.map { $0.id })
            expandedSources = expandedSources.intersection(newSet)
        }
        .onChange(of: sharedModel.deepLink) { link in
            guard sharedModel.selectedTab == "sources", let link else { return }
            sharedModel.deepLink = nil
            handleURL(url: link)
        }
    }
    
    /// Loading sources on the same runloop turn as the tab
    /// switch froze the tab animation; let it finish first.
    private func loadSourcesAfterTabAnimation() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            if sharedModel.selectedTab == "sources" {
                viewModel.loadSourcesIfNeeded()
            }
        }
    }

    /// Flat ("all apps" / updatable) list. Entries are computed
    /// once here: each access otherwise rebuilds and re-sorts
    /// the flat list and re-judges every app's install state.
    private var flatList: some View {
        let updatable = updatableEntries
        let displayed = displayedFlatEntries(updatable: updatable)
        return     ScrollView {
        LazyVStack(spacing: 12) {
            // In "all apps" mode the updates sit at
            // the top as one expandable banner, like
            // a source row; tapping expands the full
            // update list above the flat list. The
            // updatable mode itself needs no banner.
            if displayMode == .allApps && !updatable.isEmpty {
                // Banner and its expanded entries
                // share one container so the block
                // reads as separate from the flat
                // list below it.
                VStack(spacing: 12) {
                    updatableBanner(count: updatable.count)
                    if isUpdatableExpanded || isFiltering {
                        ForEach(updatable, id: \.pinnedId) { entry in
                            flatEntryRow(entry, horizontalPadding: false)
                        }
                    }
                }
                .padding(12)
                .background {
                    RoundedRectangle(cornerSize: CGSize(width: 28, height: 28))
                        .fill(Color(uiColor: .tertiarySystemFill).opacity(0.5))
                }
                .padding(.horizontal)
            }

            ForEach(displayed) { entry in
                flatEntryRow(entry)
            }

            if displayed.isEmpty && updatable.isEmpty {
                noAppsView
            }
        }
        .padding(.vertical)
    }
    .softTopScrollEdge()
    }

    /// One flat-list row: source name and release date above the
    /// app banner. Shared by the flat list and the expanded
    /// updates banner in "all apps" mode.
    private func flatEntryRow(_ entry: FlatSourceApp, horizontalPadding: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(entry.sourceName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let releaseDate = entry.latestReleaseDate {
                    Text(Self.releaseDateFormatter.string(from: releaseDate))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 4)
            LCSourceAppBanner(
                app: entry.app,
                source: entry.source,
                installState: installState(for: entry.app),
                installAction: install(app:),
                onSelect: {
                    selectedAppDetail = SourceAppDetailSelection(app: entry.app, source: entry.source)
                }
            )
        }
        .padding(.horizontal, horizontalPadding ? 16 : 0)
    }

    /// Expandable updates banner for "all apps" mode: one compact
    /// tappable row, not a source-style header.
    private func updatableBanner(count: Int) -> some View {
        Button {
            withAnimation {
                isUpdatableExpanded.toggle()
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(Color.accentColor)
                Text("lc.sources.displayMode.updatable".loc)
                    .font(.headline)
                    .foregroundColor(.primary)
                Text("\(count)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(
                        Capsule()
                            .fill(Color(uiColor: .tertiarySystemFill))
                    )
                Spacer()
                Image(systemName: isUpdatableExpanded || isFiltering ? "chevron.down" : "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .frame(height: 52)
            .background {
                RoundedRectangle(cornerSize: CGSize(width: 22, height: 22))
                    .fill(Color(uiColor: .secondarySystemBackground))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Grouped mode is a List (the flat modes keep their
    /// ScrollView) so source rows get native swipe actions:
    /// hide from "all" and delete, like RyukSign.
    private var groupedList: some View {
        let updatable = updatableEntries
        return List {
            // Updates pinned at the top, listed directly, so they
            // are visible without opening the display-mode menu.
            // Absent entirely when nothing can update. The same
            // apps still appear under their own source below.
            if !updatable.isEmpty {
                HStack(spacing: 6) {
                    Text("lc.sources.displayMode.updatable".loc)
                        .font(.headline)
                    Text("\(updatable.count)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .frame(minWidth: 20, minHeight: 20)
                        .background(
                            Capsule()
                                .fill(Color(uiColor: .tertiarySystemFill))
                        )
                    Spacer()
                }
                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 2, trailing: 16))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

                ForEach(updatable, id: \.pinnedId) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.sourceName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, 4)
                        LCSourceAppBanner(
                            app: entry.app,
                            source: entry.source,
                            installState: installState(for: entry.app),
                            installAction: install(app:),
                            onSelect: {
                                selectedAppDetail = SourceAppDetailSelection(app: entry.app, source: entry.source)
                            }
                        )
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
            }

            ForEach(viewModel.sources, id: \.id) { item in
                AltStoreSourceSectionView(
                    item: item,
                    filteredApps: filteredApps(for: item),
                    isFiltering: isFiltering,
                    isExpanded: expandedSources.contains(item.id),
                    isHiddenFromAll: viewModel.isHiddenFromAll(item),
                    onRefresh: { Task { await viewModel.refreshSource(item) } },
                    onInstall: install(app:),
                    installState: installState(for:),
                    onSelect: { app, source in
                        selectedAppDetail = SourceAppDetailSelection(app: app, source: source)
                    },
                    onRemove: { sourcePendingRemoval = item },
                    onToggleHiddenFromAll: { viewModel.toggleHiddenFromAll(item) },
                    toggleExpanded: { toggleExpansion(for: item.id) }
                )
            }

            if totalFilteredAppCount == 0 {
                noAppsView
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .softTopScrollEdge()
    }

    private struct SourceAppDetailSelection {
        let app: AltStoreSourceApp
        let source: AltStoreSource
    }

    struct FlatSourceApp: Identifiable {
        let app: AltStoreSourceApp
        let source: AltStoreSource

        var id: UUID { app.id }
        /// Distinct row identity for the pinned updates section,
        /// where the same app also appears under its source.
        var pinnedId: String { "pinned-\(app.id)" }
        var sourceName: String { source.name }

        /// Newest release date across the app's versions, if any.
        /// Stored, not computed: the sort comparator reads it
        /// O(n log n) times and scanning every version each time
        /// made large sources stutter.
        let latestReleaseDate: Date?

        init(app: AltStoreSourceApp, source: AltStoreSource) {
            self.app = app
            self.source = source
            let dates = app.versions.compactMap { $0.releaseDate }
            if let latest = app.latestVersion?.releaseDate {
                self.latestReleaseDate = max(latest, dates.max() ?? latest)
            } else {
                self.latestReleaseDate = dates.max()
            }
        }
    }

    /// Cache key covering everything the flat list, updatable
    /// list and install states depend on.
    private var listCacheKey: String {
        var parts: [String] = []
        for item in viewModel.sources {
            parts.append(item.url.absoluteString)
            parts.append(item.source?.id.uuidString ?? "-")
            parts.append(viewModel.isHiddenFromAll(item) ? "h" : "v")
        }
        parts.append(searchContext.debouncedQuery)
        parts.append(String(ignoredUpdatesRevision))
        for app in sharedModel.apps + sharedModel.hiddenApps + sharedModel.arm32EmuApps {
            parts.append(app.bundleIdentifier)
            parts.append(app.version)
        }
        return parts.joined(separator: "|")
    }

    private func refreshListCacheIfNeeded() {
        let key = listCacheKey
        guard listCache.key != key else { return }
        listCache.key = key
        listCache.states = [:]
        listCache.flat = flatSourceApps(applyingSearch: true)
        listCache.updatable = listCache.flat.filter { entry in
            if case .update = installState(for: entry.app) {
                return true
            }
            return false
        }
        if isFiltering {
            listCache.totalUpdatable = flatSourceApps(applyingSearch: false).filter { entry in
                if case .update = installState(for: entry.app) {
                    return true
                }
                return false
            }.count
        } else {
            listCache.totalUpdatable = listCache.updatable.count
        }
    }

    /// Every app from every source in one list, newest release first;
    /// apps without a release date go last. Search filtering applies the
    /// same way as in grouped mode.
    private var flatFilteredApps: [FlatSourceApp] {
        refreshListCacheIfNeeded()
        return listCache.flat
    }

    private func flatSourceApps(applyingSearch: Bool) -> [FlatSourceApp] {
        var entries: [FlatSourceApp] = []
        for item in viewModel.sources {
            // Sources hidden from "all" stay out of both flat
            // categories (all apps and updates), search included.
            guard let source = item.source,
                  !viewModel.isHiddenFromAll(item) else { continue }
            for app in filteredApps(for: item, applyingSearch: applyingSearch) {
                entries.append(FlatSourceApp(app: app, source: source))
            }
        }
        return entries.sorted { lhs, rhs in
            switch (lhs.latestReleaseDate, rhs.latestReleaseDate) {
            case let (left?, right?):
                if left != right { return left > right }
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                break
            }
            return lhs.app.name.localizedStandardCompare(rhs.app.name) == .orderedAscending
        }
    }

    /// Flat list for "all apps" mode. Search filtering and
    /// release date ordering come from flatFilteredApps.
    private var flatEntries: [FlatSourceApp] {
        flatFilteredApps
    }

    /// Flat entries actually listed below the updates banner.
    /// While the banner is expanded in "all apps" mode, the
    /// updatable apps move into the expanded area instead of
    /// appearing twice; collapsing brings them back. Grouped
    /// mode's pinned section keeps its duplicates.
    private func displayedFlatEntries(updatable: [FlatSourceApp]) -> [FlatSourceApp] {
        guard displayMode == .allApps,
              isUpdatableExpanded || isFiltering else {
            return flatEntries
        }
        let updatableIds = Set(updatable.map { $0.app.id })
        return flatEntries.filter { !updatableIds.contains($0.app.id) }
    }

    /// Installed apps whose source latest version is newer (same
    /// install-state judgement as the row button), search-filtered
    /// for the pinned section and the updatable display mode.
    private var updatableEntries: [FlatSourceApp] {
        refreshListCacheIfNeeded()
        return listCache.updatable
    }

    /// Unfiltered update count for the tab badge.
    private var totalUpdatableCount: Int {
        refreshListCacheIfNeeded()
        return listCache.totalUpdatable
    }

    private var noAppsView: some View {
        VStack(spacing: 8) {
            Text("lc.sources.section.noApps".loc)
                .foregroundStyle(.gray)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 160, alignment: .center)
        .padding(.horizontal)
    }

    private var isFiltering: Bool {
        !searchContext.debouncedQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    
    private var totalFilteredAppCount: Int {
        viewModel.sources.reduce(0) { partialResult, item in
            partialResult + filteredApps(for: item).count
        }
    }
    
    private func filteredApps(for item: AltStoreSourcesViewModel.SourceItem, applyingSearch: Bool = true) -> [AltStoreSourceApp] {
        guard let source = item.source else { return [] }
        let query = applyingSearch
            ? searchContext.debouncedQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            : ""
        guard !query.isEmpty else {
            return source.apps
        }
        return source.apps.filter { app in
            let lower = query.lowercased()
            if app.name.lowercased().contains(lower) {
                return true
            }
            if app.bundleIdentifier.lowercased().contains(lower) {
                return true
            }
            if let repository = app.githubRepository?.lowercased(),
               repository.contains(lower) {
                return true
            }
            if let developer = app.developerName?.lowercased(), developer.contains(lower) {
                return true
            }
            if let subtitle = app.subtitle?.lowercased(), subtitle.contains(lower) {
                return true
            }
            return false
        }
    }
    
    @MainActor
    private func handleAddSource(_ rawValue: String) async -> Bool {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let error = await viewModel.addSource(from: trimmed)
        if let error {
            errorMessage = error
            return false
        }
        return true
    }
    
    private func installState(for app: AltStoreSourceApp) -> LCSourceInstallState {
        // Touch the revision so ignoring/unignoring an update
        // recomputes every row, pinned section and tab badge.
        _ = ignoredUpdatesRevision
        if let cached = listCache.states[app.id] {
            return cached
        }
        let state = computeInstallState(for: app)
        listCache.states[app.id] = state
        return state
    }

    private func computeInstallState(for app: AltStoreSourceApp) -> LCSourceInstallState {
        Self.installState(for: app, sharedModel: sharedModel)
    }

    /// Install-button state for one source app. Shared by the list
    /// rows and by the tab badge count, which is also computed on
    /// cold start before this view has ever appeared.
    static func installState(for app: AltStoreSourceApp, sharedModel: SharedModel) -> LCSourceInstallState {
        if app.githubRepository != nil {
            // Bundle identifier unknown until installed: match by
            // app name against the repository name instead.
            return sharedModel.githubSourceInstallState(
                repositoryName: app.name,
                latestVersion: app.latestVersion?.version
            )
        }
        return sharedModel.sourceInstallState(
            bundleIdentifier: app.bundleIdentifier,
            name: app.name,
            latestVersion: app.latestVersion?.version
        )
    }

    /// Number of apps with a newer version among the loaded sources,
    /// skipping sources hidden from "all". Used for the tab badge on
    /// cold start, when the sources tab has not mounted its cache.
    static func updatableAppCount(
        sources: [AltStoreSourcesViewModel.SourceItem],
        hiddenFromAllURLs: Set<URL>,
        sharedModel: SharedModel
    ) -> Int {
        var count = 0
        for item in sources where !hiddenFromAllURLs.contains(item.url) {
            guard let source = item.source else { continue }
            for app in source.apps {
                if case .update = installState(for: app, sharedModel: sharedModel) {
                    count += 1
                }
            }
        }
        return count
    }

    @MainActor
    private func install(app: AltStoreSourceApp) {
        guard let downloadURL = app.latestVersion?.downloadURL else {
            errorMessage = "lc.sources.error.missingDownload".loc
            return
        }
        install(pending: PendingInstall(
            name: app.name,
            iconURL: app.iconURL,
            bundleId: app.githubRepository == nil ? app.bundleIdentifier : nil,
            phase: .downloading,
            downloadURL: downloadURL
        ))
    }

    /// Shared install entry point: the row button installs the latest
    /// version, the detail page can install any listed version. The
    /// pending install (with name/icon for the home-screen
    /// placeholder) is claimed before switching tabs; the app list
    /// consumes its downloadURL whenever it mounts or observes the
    /// change, so no timed notification can be lost. Only one
    /// install runs at a time — a second tap is told so here instead
    /// of being silently dropped on the other tab.
    @MainActor
    private func install(pending: PendingInstall) {
        guard sharedModel.pendingInstall == nil else {
            errorMessage = "lc.appList.installBusy".loc
            return
        }
        sharedModel.pendingInstall = pending
        withAnimation {
            // If the user hid the Apps tab, stay put; the pending
            // install is still picked up when the tab is shown again.
            if sharedModel.tabLayout.isVisible("apps") {
                DataManager.shared.model.selectedTab = "apps"
            }
        }
    }
    
    private func toggleExpansion(for id: URL) {
        withAnimation(.easeInOut) {
            if expandedSources.contains(id) {
                expandedSources.remove(id)
            } else {
                expandedSources.insert(id)
            }
        }
    }
    
    func handleURL(url : URL) {
        if url.host == "source" {
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                var sourceUrl : String? = nil
                for queryItem in components.queryItems ?? [] {
                    if queryItem.name == "url", let installUrl1 = queryItem.value {
                        sourceUrl = installUrl1
                    }
                }
                if let sourceUrl {
                    DataManager.shared.model.selectedTab = "sources"
                    Task { await handleAddSource(sourceUrl) }
                }
            }
        }
    }
}

private struct ManageSourcesSheet: View {
    @ObservedObject var viewModel: AltStoreSourcesViewModel
    @Binding var isPresented: Bool
    let onAdd: (String) async -> Bool
    
    @State private var manualSourceValue = ""
    @State private var isAddingManual = false
    @State private var sourcePendingRemoval: AltStoreSourcesViewModel.SourceItem?
    @FocusState private var isManualFieldFocused: Bool
    
    var body: some View {
        NavigationView {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        TextField("https://example.com/source.json", text: $manualSourceValue)
                            .textContentType(.URL)
                            .keyboardType(.URL)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                            .focused($isManualFieldFocused)
                        
                        Button {
                            attemptManualAdd()
                        } label: {
                            if isAddingManual {
                                ProgressView()
                                    .frame(maxWidth: .infinity)
                            } else {
                                Text("lc.sources.addSource".loc)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(manualSourceValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isAddingManual)
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("lc.sources.manage.manual".loc)
                } footer: {
                    Text("lc.sources.manage.manual.footer".loc)
                }
                Section {
                    if viewModel.sources.isEmpty {
                        Text("lc.sources.empty".loc)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(viewModel.sources, id: \.id) { item in
                            HStack(alignment: .top, spacing: 12) {
                                SourceIconView(url: resolvedIconURL(for: item))
                                    .frame(width: 36, height: 36)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.displayName)
                                        .bold()
                                    Text(item.url.absoluteString)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    sourcePendingRemoval = item
                                } label: {
                                    Label("lc.sources.removeSource".loc, systemImage: "trash")
                                }
                            }
                        }
                    }
                } header: {
                    Text("lc.sources.manage.current".loc)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("lc.sources.addSource".loc)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("lc.common.close".loc) {
                        isPresented = false
                    }
                }
            }
        }
        .confirmationDialog(
            "lc.sources.removeConfirmation.title".loc,
            isPresented: Binding<Bool>(
                get: { sourcePendingRemoval != nil },
                set: { if !$0 { sourcePendingRemoval = nil } }
            ),
            presenting: sourcePendingRemoval
        ) { item in
            Button("lc.common.remove".loc, role: .destructive) {
                viewModel.removeSource(item)
                sourcePendingRemoval = nil
            }
            Button("lc.common.cancel".loc, role: .cancel) {
                sourcePendingRemoval = nil
            }
        } message: { item in
            Text("lc.sources.removeConfirmation.message %@".localizeWithFormat(item.displayName))
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }
    
    private func resolvedIconURL(for item: AltStoreSourcesViewModel.SourceItem) -> URL? {
        if let icon = item.primaryIconURL {
            return icon
        }
        if let existing = viewModel.sources.first(where: { $0.url == item.url }) {
            if let icon = existing.primaryIconURL {
                return icon
            }
        }
        return nil
    }
    
    private func attemptManualAdd() {
        let trimmed = manualSourceValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isAddingManual else { return }
        isAddingManual = true
        Task {
            let success = await onAdd(trimmed)
            if success {
                manualSourceValue = ""
                isManualFieldFocused = false
            }
            isAddingManual = false
        }
    }
}

private struct AltStoreSourceSectionView: View {
    let item: AltStoreSourcesViewModel.SourceItem
    let filteredApps: [AltStoreSourceApp]
    let isFiltering: Bool
    let isExpanded: Bool
    let isHiddenFromAll: Bool
    let onRefresh: () -> Void
    let onInstall: (AltStoreSourceApp) -> Void
    let installState: (AltStoreSourceApp) -> LCSourceInstallState
    let onSelect: (AltStoreSourceApp, AltStoreSource) -> Void
    let onRemove: () -> Void
    let onToggleHiddenFromAll: () -> Void
    let toggleExpanded: () -> Void

    /// Source introduction shown under the name (where RyukSign
    /// shows the source URL): the declared subtitle first,
    /// then description; GitHub repository sources carry the repo
    /// description in both. Never the address.
    private var introduction: String {
        let candidates = [
            item.source?.subtitle,
            item.source?.description,
            item.source?.apps.first?.subtitle,
            item.source?.apps.first?.description
        ]
        for candidate in candidates {
            if let text = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                return text
            }
        }
        if item.isLoading {
            return "lc.sources.loading".loc
        }
        return "lc.sources.noDescription".loc
    }

    var body: some View {
        Group {
            headerRow
            if let error = item.error {
                errorRow(error)
            } else if let source = item.source, isExpanded || isFiltering {
                ForEach(filteredApps[0..<min(50, filteredApps.count)]) { app in
                    LCSourceAppBanner(
                        app: app,
                        source: source,
                        installState: installState(app),
                        installAction: onInstall,
                        onSelect: { onSelect(app, source) }
                    )
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
                if filteredApps.isEmpty {
                    if source.apps.isEmpty || isFiltering {
                        Text("lc.sources.section.noApps".loc)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                } else if filteredApps.count > 50 {
                    Text("lc.sources.section.tooManyApps".loc)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }
        }
    }

    /// RyukSign-style source row: 56pt icon, headline name with
    /// the app count in a circular badge on its right, and the
    /// source introduction as the subheadline underneath.
    private var headerRow: some View {
        HStack(spacing: 12) {
            Button(action: toggleExpanded) {
                HStack(spacing: 18) {
                    SourceIconView(url: item.primaryIconURL)
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(item.source?.name ?? item.displayName)
                                .font(.headline)
                                .foregroundColor(.primary)
                                .lineLimit(1)
                            if let source = item.source {
                                Text("\(source.apps.count)")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .frame(minWidth: 20, minHeight: 20)
                                    .background(
                                        Capsule()
                                            .fill(Color(uiColor: .tertiarySystemFill))
                                    )
                            }
                            if isHiddenFromAll {
                                Image(systemName: "eye.slash")
                                    .foregroundColor(.secondary)
                                    .font(.caption2)
                            }
                        }
                        Text(introduction)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .padding(.vertical, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if item.isLoading {
                ProgressView()
            }
        }
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button(action: onRefresh) {
                Label("lc.sources.refresh".loc, systemImage: "arrow.clockwise")
            }
            .tint(.blue)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive, action: onRemove) {
                Label("lc.common.remove".loc, systemImage: "trash")
            }
            Button(action: onToggleHiddenFromAll) {
                Label(
                    isHiddenFromAll ? "lc.sources.showInAll".loc : "lc.sources.hideFromAll".loc,
                    systemImage: isHiddenFromAll ? "eye" : "eye.slash"
                )
            }
            .tint(.orange)
            Button {
                UIPasteboard.general.string = item.url.absoluteString
            } label: {
                Label("lc.common.copy".loc, systemImage: "doc.on.doc")
            }
            .tint(.gray)
        }
    }

    private func errorRow(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("lc.sources.section.error".loc)
                .font(.subheadline)
                .bold()
            Text(error)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("lc.sources.refresh".loc, action: onRefresh)
                .font(.footnote)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18)
                .fill(Color(uiColor: UIColor.secondarySystemBackground))
        )
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }
}

private struct LCSourceAppBanner: View {
    let app: AltStoreSourceApp
    let source: AltStoreSource
    let installState: LCSourceInstallState
    let installAction: (AltStoreSourceApp) -> Void
    let onSelect: () -> Void

    private var actionTitle: String {
        switch installState {
        case .install:
            return "lc.common.install".loc
        case .update:
            return "lc.common.update".loc
        case .open:
            return "lc.sources.reinstall".loc
        }
    }
    
    init(
        app: AltStoreSourceApp,
        source: AltStoreSource,
        installState: LCSourceInstallState,
        installAction: @escaping (AltStoreSourceApp) -> Void,
        onSelect: @escaping () -> Void
    ) {
        self.app = app
        self.source = source
        self.installState = installState
        self.installAction = installAction
        self.onSelect = onSelect
        // Seed from the icon-color cache so switching display
        // mode recreates the card already on its color.
        _iconColor = State(initialValue: LCSourceIconColor.cachedColor(for: app.iconURL))
    }

    @AppStorage("dynamicColors", store: LCUtils.appGroupUserDefault) private var dynamicColors = true
    @Environment(\.colorScheme) var colorScheme
    /// Icon-derived tint (see LCSourceIconColor), fallback for
    /// apps/sources that declare no tintColor.
    @State private var iconColor: Color?

    /// Tint while dynamic colors are on: the declared
    /// app/source tintColor first (the original, correct
    /// colors), the icon's dominant color only when neither
    /// declares one — the same priority in every category and
    /// on the detail page, so one app is one color everywhere.
    /// Nil when the setting is off
    /// (native iOS card color, light/dark adaptive). The old
    /// FontColor/AppBannerBG blue fallback stays gone
    /// (FontColor is a fixed #66B1FF with no dark variant,
    /// which made every card blue regardless of the toggle).
    private var primaryColor: Color? {
        guard dynamicColors else { return nil }
        return app.tintColor ?? source.tintColor ?? iconColor
    }

    /// Card background color normalized away from the system
    /// background and label color (source tint colors can be
    /// near-black/near-white). The install capsule keeps the raw
    /// primary color.
    private var cardColor: Color? {
        primaryColor?.normalizedCardColor(darkMode: colorScheme == .dark)
    }

    private var textColor: Color {
        guard let cardColor else { return .secondary }
        return cardColor.readableTextColor()
    }

    private var backgroundColor: Color {
        guard let cardColor else {
            return Color(uiColor: .secondarySystemBackground)
        }
        return cardColor.opacity(0.5)
    }
    
    private var metadataText: String {
        // GitHub apps have no known bundle identifier; show the
        // repository instead of the placeholder.
        let identifier = app.githubRepository ?? app.bundleIdentifier
        guard let latest = app.latestVersion else {
            return identifier
        }
        if let build = latest.buildVersion, !build.isEmpty {
            return "\(latest.version) (\(build)) • \(identifier)"
        }
        return "\(latest.version) • \(identifier)"
    }
    
    private var subtitleText: String {
        if let subtitle = app.subtitle, !subtitle.isEmpty {
            return subtitle
        }
        if let developer = app.developerName, !developer.isEmpty {
            return developer
        }
        return ""
    }
    
    var body: some View {
        HStack {
            HStack(alignment: .center, spacing: 12) {
                SourceIconView(url: app.iconURL)
                    .frame(width: 60, height: 60)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(app.name)
                            .font(.system(size: 16)).bold()
                            .lineLimit(1)
                        if app.isBeta {
                            Text("lc.sources.badge.beta".loc.uppercased())
                                .font(.system(size: 9, weight: .heavy))
                                .foregroundColor(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.orange))
                        }
                    }
                    Text(metadataText)
                        .font(.system(size: 12))
                        .foregroundColor(textColor)
                        .lineLimit(1)
                    if !subtitleText.isEmpty {
                        Text(subtitleText)
                            .font(.system(size: 11))
                            .foregroundColor(textColor)
                            .lineLimit(1)
                    }
                }
            }
            // The leading area opens the detail page; the install button
            // stays outside this tap target so it keeps installing.
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { onSelect() }
            Button {
                installAction(app)
            } label: {
                Text(actionTitle)
                    .bold()
                    // No tint (dynamic colors off, or the source
                    // declares none): native App Store style capsule,
                    // gray fill with accent text, instead of blue.
                    .foregroundColor(primaryColor == nil ? .accentColor : .white)
                    .lineLimit(1)
                    .frame(height: 32)
                    .minimumScaleFactor(0.1)
            }
            .buttonStyle(BasicButtonStyle())
            .padding()
            .frame(idealWidth: 70)
            .frame(height: 32)
            .fixedSize()
            .background(
                Capsule().fill(primaryColor ?? Color(uiColor: .tertiarySystemFill))
            )
            .clipShape(Capsule())
        }
        .padding()
        .frame(height: 88)
        .background {
            RoundedRectangle(cornerSize: CGSize(width: 22, height: 22))
                .fill(backgroundColor)
        }
        .contextMenu {
            if case .update = installState, let latestVersion = app.latestVersion?.version {
                Button {
                    LCIgnoredUpdateStore.ignore(
                        key: LCIgnoredUpdateStore.key(
                            bundleIdentifier: app.bundleIdentifier,
                            githubRepositoryName: app.githubRepository == nil ? nil : app.name
                        ),
                        version: latestVersion
                    )
                } label: {
                    Label("lc.sources.ignoreUpdate".loc, systemImage: "bell.slash")
                }
                Button {
                    LCIgnoredUpdateStore.ignore(
                        key: LCIgnoredUpdateStore.key(
                            bundleIdentifier: app.bundleIdentifier,
                            githubRepositoryName: app.githubRepository == nil ? nil : app.name
                        ),
                        version: LCIgnoredUpdateStore.ignoreAllVersions
                    )
                } label: {
                    Label("lc.sources.ignoreAppUpdates".loc, systemImage: "bell.slash.fill")
                }
            }
        }
        .task(id: "\(app.iconURL?.absoluteString ?? "")-\(dynamicColors)") {
            // Declared tint wins; only fetch the icon color when
            // neither app nor source declares one.
            guard dynamicColors,
                  app.tintColor == nil, source.tintColor == nil,
                  let iconURL = app.iconURL else {
                return
            }
            if let loaded = await LCSourceIconColor.color(for: iconURL) {
                iconColor = loaded
            }
        }
    }
}

struct SourceIconView: View {
    let url: URL?

    @State private var image: UIImage?

    init(url: URL?) {
        self.url = url
        // Seed from the memory tier so a recreated cell shows
        // the icon immediately instead of flashing placeholder.
        _image = State(initialValue: LCSourceIconCache.shared.cachedImage(for: url))
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder
            }
        }
        .task(id: url?.absoluteString ?? "") {
            guard let url else {
                image = nil
                return
            }
            // Switch to this URL's cached icon (or clear it) before
            // awaiting the new one, so a reused view never keeps
            // showing the previous app's icon while loading.
            image = LCSourceIconCache.shared.cachedImage(for: url)
            if image != nil {
                return
            }
            image = await LCSourceIconCache.shared.image(for: url)
        }
    }

    private var placeholder: some View {
        Image("DefaultIcon")
            .resizable()
            .scaledToFill()
    }
}
