//
//  LCSourceAppDetailView.swift
//  LiveContainerSwiftUI
//
//  Detail page for one app from an AltStore-style source, pushed from
//  both the grouped and the flat sources list.
//

import SwiftUI
import UIKit

struct LCSourceAppDetailView: View {
    let app: AltStoreSourceApp
    let source: AltStoreSource
    /// Installs through the same flow the sources list row button
    /// uses, carrying the app's name/icon/bundle id so the
    /// home-screen placeholder can show them while downloading.
    let installState: LCSourceInstallState
    let onInstall: (PendingInstall) -> Void
    let onOpen: (LCAppModel) -> Void

    private func install(version: AltStoreSourceAppVersion) {
        onInstall(PendingInstall(
            name: app.name,
            iconURL: app.iconURL,
            bundleId: app.githubRepository == nil ? app.bundleIdentifier : nil,
            phase: .downloading,
            downloadURL: version.downloadURL
        ))
    }

    @Environment(\.openURL) private var openURL
    @AppStorage("dynamicColors", store: LCUtils.appGroupUserDefault) private var dynamicColors = true
    @State private var selectedScreenshotIndex = 0
    @State private var isUpdateIgnored = false
    @State private var barTitleOpacity: Double = 0
    @State private var isScreenshotPreviewPresented = false

    /// Icon-derived tint (see LCSourceIconColor), fallback
    /// matching the list card in every display mode.
    @State private var iconColor: Color?

    /// Tint only while dynamic colors are on: declared
    /// app/source tintColor first, icon dominant color only
    /// as fallback — same priority as the list card, so the
    /// detail page matches the card it was opened from. Nil
    /// when off: buttons then use native iOS colors instead
    /// of the old fixed-blue FontColor fallback.
    private var primaryColor: Color? {
        guard dynamicColors else { return nil }
        return app.tintColor ?? source.tintColor ?? iconColor
    }

    private var latestVersion: AltStoreSourceAppVersion? {
        app.latestVersion
    }

    /// The app's GitHub repository, when it can be determined without
    /// guessing: an app-level `website` pointing at a GitHub repo wins,
    /// otherwise the repo is derived from a GitHub download URL
    /// (latest version first, then older versions). Nil hides the
    /// button rather than risk linking somewhere wrong. The source's
    /// own `website` is deliberately not used: it describes the
    /// source, which may host many unrelated apps.
    private var githubURL: URL? {
        if let website = app.website,
           let repoURL = Self.githubRepositoryURL(from: website) {
            return repoURL
        }
        let downloadURLs = [latestVersion?.downloadURL].compactMap { $0 }
            + app.versions.map { $0.downloadURL }
        for downloadURL in downloadURLs {
            if let repoURL = Self.githubRepositoryURL(from: downloadURL) {
                return repoURL
            }
        }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                    .background {
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: LCDetailHeaderMinYKey.self,
                                value: proxy.frame(in: .named("lcSourceDetailScroll")).minY
                            )
                        }
                    }
                Divider()
                informationSection
                if !app.screenshots.isEmpty {
                    Divider()
                    screenshotsSection
                }
                if let whatsNew = whatsNewText {
                    Divider()
                    textSection(title: "lc.sources.detail.whatsNew".loc, text: whatsNew)
                }
                if let description = app.description,
                   !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Divider()
                    textSection(title: "lc.sources.detail.description".loc, text: description)
                }
                if !app.versions.isEmpty {
                    Divider()
                    versionHistorySection
                }
                if let repository = app.githubRepository {
                    Divider()
                    LCGitHubREADMEView(
                        repository: repository,
                        defaultBranch: app.githubDefaultBranch
                    )
                }
            }
            .padding()
        }
        .coordinateSpace(name: "lcSourceDetailScroll")
        .onPreferenceChange(LCDetailHeaderMinYKey.self) { minY in
            // Header name starts at the content top; fade the
            // toolbar title in as it scrolls under the bar,
            // like the Kazumi info page, instead of showing
            // the name twice.
            let progress = min(max((-40 - minY) / 30, 0), 1)
            if abs(progress - barTitleOpacity) > 0.01 {
                barTitleOpacity = progress
            }
        }
        .softTopScrollEdge()
        .task(id: "\(app.iconURL?.absoluteString ?? "")-\(dynamicColors)") {
            guard dynamicColors,
                  app.tintColor == nil, source.tintColor == nil,
                  let iconURL = app.iconURL else {
                return
            }
            iconColor = LCSourceIconColor.cachedColor(for: iconURL)
            if let loaded = await LCSourceIconColor.color(for: iconURL) {
                iconColor = loaded
            }
        }
        .onAppear {
            isUpdateIgnored = LCIgnoredUpdateStore.isIgnored(
                key: ignoredUpdateKey,
                version: latestVersion?.version
            )
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(app.name)
                    .font(.headline)
                    .lineLimit(1)
                    .opacity(barTitleOpacity)
            }
            if hasIgnoreActions {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ignoreMenuItems
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .fullScreenCover(isPresented: $isScreenshotPreviewPresented) {
            screenshotPreview
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            SourceIconView(url: app.iconURL)
                .frame(width: 100, height: 100)
                .clipShape(RoundedRectangle(cornerRadius: 22))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(app.name)
                        .font(.title2).bold()
                        .lineLimit(2)
                    if app.isBeta {
                        Text("lc.sources.badge.beta".loc.uppercased())
                            .font(.system(size: 9, weight: .heavy))
                            .foregroundColor(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.orange))
                    }
                }
                if let developer = app.developerName, !developer.isEmpty {
                    Text(developer)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let subtitle = app.subtitle, !subtitle.isEmpty,
                   subtitle != app.developerName {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    installButton
                    if let githubURL {
                        githubButton(url: githubURL)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minHeight: 100)
    }

    private var ignoredUpdateKey: String {
        LCIgnoredUpdateStore.key(
            bundleIdentifier: app.bundleIdentifier,
            githubRepositoryName: app.githubRepository == nil ? nil : app.name
        )
    }

    private var hasIgnoreActions: Bool {
        guard latestVersion != nil else { return false }
        if isUpdateIgnored { return true }
        if case .update = installState { return true }
        return false
    }

    /// Ignore this version's update (a newer release still
    /// shows), ignore every update for the app, or undo a
    /// previous ignore. Lives in the toolbar more-menu.
    @ViewBuilder
    private var ignoreMenuItems: some View {
        if let latestVersion {
            if isUpdateIgnored {
                Button {
                    LCIgnoredUpdateStore.unignore(key: ignoredUpdateKey)
                    isUpdateIgnored = false
                } label: {
                    Label("lc.sources.unignoreUpdate".loc, systemImage: "bell")
                }
            } else {
                Button {
                    LCIgnoredUpdateStore.ignore(
                        key: ignoredUpdateKey,
                        version: latestVersion.version
                    )
                    isUpdateIgnored = true
                } label: {
                    Label("lc.sources.ignoreUpdate".loc, systemImage: "bell.slash")
                }
                Button {
                    LCIgnoredUpdateStore.ignore(
                        key: ignoredUpdateKey,
                        version: LCIgnoredUpdateStore.ignoreAllVersions
                    )
                    isUpdateIgnored = true
                } label: {
                    Label("lc.sources.ignoreAppUpdates".loc, systemImage: "bell.slash.fill")
                }
            }
        }
    }

    private var actionTitle: String {
        switch installState {
        case .install:
            return "lc.common.install".loc
        case .update:
            return "lc.common.update".loc
        case .open:
            return "lc.common.open".loc
        }
    }

    @ViewBuilder
    private var installButton: some View {
        if let latestVersion {
            Button {
                if case .open(let model) = installState {
                    onOpen(model)
                } else {
                    install(version: latestVersion)
                }
            } label: {
                Text(actionTitle)
                    .font(.headline).bold()
                    .foregroundColor(primaryColor == nil ? .accentColor : .white)
                    .lineLimit(1)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(primaryColor ?? Color(uiColor: .tertiarySystemFill)))
            }
            .buttonStyle(BasicButtonStyle())
        } else {
            Text("lc.common.install".loc)
                .font(.headline).bold()
                .foregroundColor(.white)
                .lineLimit(1)
                .padding(.horizontal, 20)
                .padding(.vertical, 7)
                .background(Capsule().fill(Color.gray))
        }
    }

    private func githubButton(url: URL) -> some View {
        Button {
            openURL(url)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                Text(verbatim: "GitHub")
                    .lineLimit(1)
            }
            .font(.headline.bold())
            .foregroundStyle(primaryColor ?? .accentColor)
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(Capsule().fill(Color(uiColor: .quaternarySystemFill)))
        }
        .buttonStyle(BasicButtonStyle())
        .fixedSize()
    }

    // MARK: - Information

    private var informationRows: [(title: String, value: String)] {
        var rows: [(title: String, value: String)] = []
        if let developer = app.developerName, !developer.isEmpty {
            rows.append(("lc.sources.detail.developer".loc, developer))
        }
        if let latestVersion {
            var versionText = latestVersion.version
            if let build = latestVersion.buildVersion, !build.isEmpty {
                versionText += " (\(build))"
            }
            rows.append(("lc.sources.detail.version".loc, versionText))
        }
        if let size = latestVersion?.size ?? app.size {
            rows.append((
                "lc.sources.detail.size".loc,
                ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
            ))
        }
        if let releaseDate = latestVersion?.releaseDate {
            rows.append((
                "lc.sources.detail.updated".loc,
                DateFormatter.localizedString(from: releaseDate, dateStyle: .medium, timeStyle: .none)
            ))
        }
        rows.append(("lc.sources.detail.source".loc, source.name))
        if let repository = app.githubRepository {
            rows.append(("lc.sources.detail.repository".loc, repository))
        } else {
            rows.append(("lc.sources.detail.bundleIdentifier".loc, app.bundleIdentifier))
        }
        return rows
    }

    private var informationSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("lc.sources.detail.information".loc)
            ForEach(informationRows.indices, id: \.self) { index in
                let row = informationRows[index]
                HStack(alignment: .top, spacing: 12) {
                    Text(row.title)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(row.value)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                .font(.subheadline)
                .contextMenu {
                    Button {
                        UIPasteboard.general.string = row.value
                    } label: {
                        Label("lc.common.copy".loc, systemImage: "doc.on.doc")
                    }
                }
                if index < informationRows.count - 1 {
                    Divider()
                }
            }
        }
    }

    // MARK: - Screenshots

    private var screenshotsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("lc.sources.detail.screenshots".loc)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(app.screenshots.indices, id: \.self) { index in
                        screenshotThumbnail(url: app.screenshots[index])
                            .onTapGesture {
                                selectedScreenshotIndex = index
                                isScreenshotPreviewPresented = true
                            }
                    }
                }
                .padding(.horizontal)
            }
            .padding(.horizontal, -16)
        }
    }

    private func screenshotThumbnail(url: URL) -> some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                image
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: UIScreen.main.bounds.width - 64, maxHeight: 380)
            case .empty:
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color(uiColor: .secondarySystemBackground))
                    .frame(width: 214, height: 380)
                    .overlay(ProgressView())
            case .failure:
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color(uiColor: .secondarySystemBackground))
                    .frame(width: 214, height: 380)
                    .overlay(
                        Image(systemName: "photo")
                            .foregroundStyle(.secondary)
                    )
            @unknown default:
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color(uiColor: .secondarySystemBackground))
                    .frame(width: 214, height: 380)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color.gray.opacity(0.3), lineWidth: 1)
        )
    }

    private var screenshotPreview: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            TabView(selection: $selectedScreenshotIndex) {
                ForEach(app.screenshots.indices, id: \.self) { index in
                    AsyncImage(url: app.screenshots[index]) { phase in
                        switch phase {
                        case .success(let image):
                            image
                                .resizable()
                                .scaledToFit()
                        case .empty:
                            ProgressView()
                        default:
                            Image(systemName: "photo")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding()
                    .tag(index)
                }
            }
            .tabViewStyle(.page)
            Button {
                isScreenshotPreviewPresented = false
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title)
                    .foregroundStyle(.secondary)
                    .padding()
            }
            .accessibilityLabel(Text("lc.common.close".loc))
        }
    }

    // MARK: - Text sections

    /// Latest version notes, unless they just repeat the description
    /// (the loader falls back to the version description when a source
    /// has no separate app description).
    private var whatsNewText: String? {
        guard let notes = latestVersion?.localizedDescription,
              !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              notes != app.description else {
            return nil
        }
        return notes
    }

    private func textSection(title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle(title)
            Text(text)
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
    }

    // MARK: - Version history

    private var versionHistorySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("lc.sources.detail.versionHistory".loc)
            ForEach(app.versions.indices, id: \.self) { index in
                let version = app.versions[index]
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(versionTitle(version))
                            .font(.subheadline).bold()
                        if let metadata = versionMetadata(version) {
                            Text(metadata)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let notes = version.localizedDescription,
                           !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(notes)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        install(version: version)
                    } label: {
                        Text("lc.common.install".loc)
                            .font(.subheadline).bold()
                            .foregroundColor(primaryColor == nil ? .accentColor : .white)
                            .lineLimit(1)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(primaryColor ?? Color(uiColor: .tertiarySystemFill)))
                    }
                    .buttonStyle(BasicButtonStyle())
                    .fixedSize()
                }
                if index < app.versions.count - 1 {
                    Divider()
                }
            }
        }
    }

    private func versionTitle(_ version: AltStoreSourceAppVersion) -> String {
        if let build = version.buildVersion, !build.isEmpty {
            return "\(version.version) (\(build))"
        }
        return version.version
    }

    private func versionMetadata(_ version: AltStoreSourceAppVersion) -> String? {
        var parts: [String] = []
        if let releaseDate = version.releaseDate {
            parts.append(DateFormatter.localizedString(from: releaseDate, dateStyle: .medium, timeStyle: .none))
        }
        if let size = version.size {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.headline)
    }

    // MARK: - GitHub repository derivation

    /// `github.com/owner/repo/...` (release downloads, archives, the
    /// repo page itself) and `raw.githubusercontent.com/owner/repo/...`
    /// map to `https://github.com/owner/repo`. Anything else — other
    /// hosts, signed asset URLs, GitHub's own top-level pages — returns
    /// nil so no button is shown.
    static func githubRepositoryURL(from url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(),
              host == "github.com" || host == "www.github.com"
                || host == "raw.githubusercontent.com" else {
            return nil
        }
        let components = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard components.count >= 2 else { return nil }
        let owner = components[0]
        var repo = components[1]
        if repo.hasSuffix(".git") {
            repo = String(repo.dropLast(4))
        }
        let reservedOwners: Set<String> = [
            "features", "topics", "marketplace", "sponsors", "settings",
            "login", "join", "explore", "notifications", "search",
            "orgs", "users", "apps", "collections", "events",
        ]
        guard !owner.isEmpty, !repo.isEmpty,
              !reservedOwners.contains(owner.lowercased()),
              !repo.lowercased().hasSuffix(".ipa"),
              !repo.lowercased().hasSuffix(".tipa") else {
            return nil
        }
        var repoComponents = URLComponents()
        repoComponents.scheme = "https"
        repoComponents.host = "github.com"
        repoComponents.path = "/\(owner)/\(repo)"
        return repoComponents.url
    }
}

private struct LCDetailHeaderMinYKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
