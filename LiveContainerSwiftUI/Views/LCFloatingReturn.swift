//
//  LCFloatingReturn.swift
//  Built-in floating return button: preferences, settings page and the
//  optional host-UI overlay. The guest-side button lives in
//  LiveContainer/LCFloatingReturn.m (LiveContainerShared, installed from
//  invokeAppMain — no TweakLoader injection) and reads the same keys.
//

import SwiftUI

enum LCFloatingReturnPrefs {
    static let enabledKey = "LCFloatingReturnEnabled"
    static let showInHostKey = "LCFloatingReturnShowInHost"
    static let styleKey = "LCFloatingReturnStyle"
    static let appearanceKey = "LCFloatingReturnAppearance"
    static let scaleKey = "LCFloatingReturnScale"
    static let opacityKey = "LCFloatingReturnOpacity"
    static let edgeMarginKey = "LCFloatingReturnEdgeMargin"
    static let capsuleWidthKey = "LCFloatingReturnCapsuleWidth"
    static let capsuleHeightKey = "LCFloatingReturnCapsuleHeight"
    static let idleOpacityKey = "LCFloatingReturnIdleOpacity"
    static let rightSideKey = "LCFloatingReturnRightSide"
    static let yRatioKey = "LCFloatingReturnYRatio"
    static let hiddenAppsKey = "LCFloatingReturnHiddenApps"
    static let hideInMultitaskKey = "LCFloatingReturnHideInMultitask"

    static func resetToDefaults() {
        let defaults = LCUtils.appGroupUserDefault
        for key in [enabledKey, showInHostKey, hideInMultitaskKey, styleKey, appearanceKey,
                    scaleKey, opacityKey, edgeMarginKey, capsuleWidthKey, capsuleHeightKey, idleOpacityKey,
                    rightSideKey, yRatioKey, hiddenAppsKey] {
            defaults.removeObject(forKey: key)
        }
    }
}

enum LCFloatingReturnStyle: Int, CaseIterable, Identifiable {
    case capsule = 0
    // Raw value 1 was the droplet style, removed; stored values
    // migrate to capsule (see `fromStoredRawValue`).
    case circle = 2
    var id: Int { rawValue }
    var displayName: String {
        switch self {
        case .capsule: return "lc.floatingReturn.style.capsule".loc
        case .circle: return "lc.floatingReturn.style.circle".loc
        }
    }
    static func fromStoredRawValue(_ raw: Int) -> LCFloatingReturnStyle {
        raw == circle.rawValue ? .circle : .capsule
    }
    func size(scale: Double, capsuleWidth: Double = 22, capsuleHeight: Double = 66) -> CGSize {
        switch self {
        case .capsule:
            return CGSize(width: min(40, max(14, capsuleWidth)).rounded(),
                          height: min(110, max(36, capsuleHeight)).rounded())
        case .circle: return CGSize(width: (46 * scale).rounded(), height: (46 * scale).rounded())
        }
    }
    var edgeMargin: CGFloat {
        switch self {
        case .capsule: return 5
        case .circle: return 10
        }
    }
    /// User-adjusted edge margin (0...20, twice the circle's
    /// default). Unset keeps each style's default.
    func effectiveEdgeMargin(stored: Double) -> CGFloat {
        guard stored >= 0 else { return edgeMargin }
        return CGFloat(min(20, max(0, stored)))
    }
}

enum LCFloatingReturnAppearance: Int, CaseIterable, Identifiable {
    case system = 0
    case light = 1
    case dark = 2
    var id: Int { rawValue }
    var displayName: String {
        switch self {
        case .system: return "lc.floatingReturn.appearance.system".loc
        case .light: return "lc.floatingReturn.appearance.light".loc
        case .dark: return "lc.floatingReturn.appearance.dark".loc
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// The button's visual, shared by the settings preview and the host overlay
/// and matched by the guest-side UIKit implementation: chrome material,
/// continuous corners, hairline border, soft shadow.
struct LCFloatingReturnButtonView: View {
    let style: LCFloatingReturnStyle
    let scale: Double
    let rightSide: Bool
    var capsuleWidth: Double = 22
    var capsuleHeight: Double = 66
    /// Optional SF Symbol override (e.g. the multitask restore button).
    /// Nil keeps the floating return button's original icon.
    var iconSystemName: String? = nil

    var body: some View {
        let size = style.size(scale: scale, capsuleWidth: capsuleWidth,
                              capsuleHeight: capsuleHeight)
        let cornerRadius = size.width * 0.5
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let iconName = iconSystemName ?? (style == .circle ? "house.fill"
                                        : (rightSide ? "chevron.left" : "chevron.right"))
        let icon = Image(systemName: iconName)
            .font(.system(size: min(27, max(10, (style == .circle ? 19 : 13) * scale)),
                          weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: size.width, height: size.height)
        Group {
            if #available(iOS 26.0, *), SharedModel.isLiquidGlassEnabled {
                icon.glassEffect(.regular.interactive(), in: shape)
            } else {
                icon
                    .background(.ultraThinMaterial, in: shape)
                    .overlay(shape.stroke(Color(uiColor: .separator).opacity(0.6),
                                          lineWidth: 0.5))
            }
        }
        .contentShape(shape)
        .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
    }
}

// MARK: - Host UI overlay

/// Optional button over LiveContainer's own UI (off by default). Tap goes
/// to the apps tab; drag repositions and snaps to an edge, sharing the
/// position with the guest-side button.
struct LCFloatingReturnHostOverlay: View {
    @EnvironmentObject private var sharedModel: SharedModel
    @AppStorage(LCFloatingReturnPrefs.enabledKey, store: LCUtils.appGroupUserDefault)
    private var enabled = true
    @AppStorage(LCFloatingReturnPrefs.showInHostKey, store: LCUtils.appGroupUserDefault)
    private var showInHost = false
    @AppStorage(LCFloatingReturnPrefs.styleKey, store: LCUtils.appGroupUserDefault)
    private var styleRaw = 0
    @AppStorage(LCFloatingReturnPrefs.appearanceKey, store: LCUtils.appGroupUserDefault)
    private var appearanceRaw = 0
    @AppStorage(LCFloatingReturnPrefs.scaleKey, store: LCUtils.appGroupUserDefault)
    private var scale = 1.0
    @AppStorage(LCFloatingReturnPrefs.opacityKey, store: LCUtils.appGroupUserDefault)
    private var opacity = 0.78
    @AppStorage(LCFloatingReturnPrefs.rightSideKey, store: LCUtils.appGroupUserDefault)
    private var rightSide = true
    @AppStorage(LCFloatingReturnPrefs.yRatioKey, store: LCUtils.appGroupUserDefault)
    private var yRatio = 0.48
    @AppStorage(LCFloatingReturnPrefs.edgeMarginKey, store: LCUtils.appGroupUserDefault)
    private var edgeMargin = -1.0
    @AppStorage(LCFloatingReturnPrefs.capsuleWidthKey, store: LCUtils.appGroupUserDefault)
    private var capsuleWidth = 22.0
    @AppStorage(LCFloatingReturnPrefs.capsuleHeightKey, store: LCUtils.appGroupUserDefault)
    private var capsuleHeight = 66.0
    @AppStorage(LCFloatingReturnPrefs.idleOpacityKey, store: LCUtils.appGroupUserDefault)
    private var idleOpacity = 0.35
    @State private var isIdle = false
    @State private var idleTask: Task<Void, Never>?

    @State private var dragOffset: CGSize = .zero
    @State private var dragging = false

    var body: some View {
        if enabled && showInHost {
            GeometryReader { geometry in
                let style = LCFloatingReturnStyle.fromStoredRawValue(styleRaw)
                let size = style.size(scale: scale, capsuleWidth: capsuleWidth,
                                      capsuleHeight: capsuleHeight)
                let margin = style.effectiveEdgeMargin(stored: edgeMargin)
                let x = rightSide
                    ? geometry.size.width - size.width / 2 - margin
                    : size.width / 2 + margin
                let minY = geometry.safeAreaInsets.top + size.height / 2 + 12
                let maxY = max(minY, geometry.size.height
                               - geometry.safeAreaInsets.bottom - size.height / 2 - 12)
                let y = min(max(geometry.size.height * yRatio, minY), maxY)
                LCFloatingReturnButtonView(style: style, scale: scale, rightSide: rightSide,
                                           capsuleWidth: capsuleWidth,
                                           capsuleHeight: capsuleHeight)
                    .opacity(isIdle ? min(opacity, idleOpacity) : opacity)
                    .environment(\.colorScheme,
                                 (LCFloatingReturnAppearance(rawValue: appearanceRaw) ?? .system)
                                    .colorScheme ?? colorScheme)
                    .position(x: x + dragOffset.width, y: y + dragOffset.height)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                wakeFromIdle()
                                if hypot(value.translation.width, value.translation.height) > 8 {
                                    dragging = true
                                }
                                if dragging {
                                    dragOffset = value.translation
                                }
                            }
                            .onEnded { value in
                                if dragging {
                                    let centerX = x + value.translation.width
                                    rightSide = centerX >= geometry.size.width / 2
                                    yRatio = min(0.92, max(0.08,
                                        (y + value.translation.height) / geometry.size.height))
                                    withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                                        dragOffset = .zero
                                    }
                                } else {
                                    sharedModel.selectedTab = .apps
                                }
                                dragging = false
                                scheduleIdle()
                            }
                    )
                    .onAppear { scheduleIdle() }
                    .onDisappear { idleTask?.cancel() }
            }
            .ignoresSafeArea()
        }
    }

    @Environment(\.colorScheme) private var colorScheme

    private func wakeFromIdle() {
        idleTask?.cancel()
        if isIdle {
            withAnimation(.easeOut(duration: 0.2)) { isIdle = false }
        }
    }

    private func scheduleIdle() {
        idleTask?.cancel()
        idleTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.4)) { isIdle = true }
            }
        }
    }
}

// MARK: - Settings page

struct LCFloatingReturnSettingsView: View {
    @EnvironmentObject private var sharedModel: SharedModel
    @AppStorage(LCFloatingReturnPrefs.enabledKey, store: LCUtils.appGroupUserDefault)
    private var enabled = true
    @AppStorage(LCFloatingReturnPrefs.showInHostKey, store: LCUtils.appGroupUserDefault)
    private var showInHost = false
    @AppStorage(LCFloatingReturnPrefs.hideInMultitaskKey, store: LCUtils.appGroupUserDefault)
    private var hideInMultitask = true
    @AppStorage(LCFloatingReturnPrefs.styleKey, store: LCUtils.appGroupUserDefault)
    private var styleRaw = 0
    @AppStorage(LCFloatingReturnPrefs.appearanceKey, store: LCUtils.appGroupUserDefault)
    private var appearanceRaw = 0
    @AppStorage(LCFloatingReturnPrefs.scaleKey, store: LCUtils.appGroupUserDefault)
    private var scale = 1.0
    @AppStorage(LCFloatingReturnPrefs.opacityKey, store: LCUtils.appGroupUserDefault)
    private var opacity = 0.78
    @AppStorage(LCFloatingReturnPrefs.rightSideKey, store: LCUtils.appGroupUserDefault)
    private var rightSide = true
    @AppStorage(LCFloatingReturnPrefs.edgeMarginKey, store: LCUtils.appGroupUserDefault)
    private var edgeMargin = -1.0
    @AppStorage(LCFloatingReturnPrefs.capsuleWidthKey, store: LCUtils.appGroupUserDefault)
    private var capsuleWidth = 22.0
    @AppStorage(LCFloatingReturnPrefs.capsuleHeightKey, store: LCUtils.appGroupUserDefault)
    private var capsuleHeight = 66.0
    @AppStorage(LCFloatingReturnPrefs.idleOpacityKey, store: LCUtils.appGroupUserDefault)
    private var idleOpacity = 0.35
    @State private var hiddenApps: Set<String> = []
    @State private var showResetConfirmation = false

    private var style: LCFloatingReturnStyle {
        LCFloatingReturnStyle.fromStoredRawValue(styleRaw)
    }
    private var appearance: LCFloatingReturnAppearance {
        LCFloatingReturnAppearance(rawValue: appearanceRaw) ?? .system
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $enabled) {
                    Text("lc.floatingReturn.enabled".loc)
                }
                Toggle(isOn: $showInHost) {
                    Text("lc.floatingReturn.showInHost".loc)
                }
                .disabled(!enabled)
                Toggle(isOn: $hideInMultitask) {
                    Text("lc.floatingReturn.hideInMultitask".loc)
                }
                .disabled(!enabled)
            } footer: {
                Text("lc.floatingReturn.desc".loc)
            }

            Section {
                preview
                Picker(selection: Binding(
                    get: { style.rawValue },
                    set: { styleRaw = $0 }
                )) {
                    ForEach(LCFloatingReturnStyle.allCases) { style in
                        Text(style.displayName).tag(style.rawValue)
                    }
                } label: {
                    Text("lc.floatingReturn.style".loc)
                }
                .pickerStyle(.segmented)
                Picker(selection: $appearanceRaw) {
                    ForEach(LCFloatingReturnAppearance.allCases) { appearance in
                        Text(appearance.displayName).tag(appearance.rawValue)
                    }
                } label: {
                    Text("lc.floatingReturn.appearance".loc)
                }
                .pickerStyle(.segmented)
                if style == .capsule {
                    HStack {
                        Text("lc.floatingReturn.capsuleWidth".loc)
                        Slider(value: $capsuleWidth, in: 14...40, step: 1)
                        Text("\(Int(capsuleWidth))")
                            .font(.system(size: 13, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 48, alignment: .trailing)
                    }
                    HStack {
                        Text("lc.floatingReturn.capsuleHeight".loc)
                        Slider(value: $capsuleHeight, in: 36...110, step: 1)
                        Text("\(Int(capsuleHeight))")
                            .font(.system(size: 13, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 48, alignment: .trailing)
                    }
                } else {
                    HStack {
                        Text("lc.floatingReturn.size".loc)
                        Slider(value: $scale, in: 0.6...1.8)
                        Text(String(format: "%.2fx", scale))
                            .font(.system(size: 13, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 48, alignment: .trailing)
                    }
                }
                HStack {
                    Text("lc.floatingReturn.edgeMargin".loc)
                    Slider(value: Binding(
                        get: { Double(style.effectiveEdgeMargin(stored: edgeMargin)) },
                        set: { edgeMargin = $0 }
                    ), in: 0...20, step: 1)
                    Text("\(Int(style.effectiveEdgeMargin(stored: edgeMargin)))")
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 48, alignment: .trailing)
                }
                HStack {
                    Text("lc.floatingReturn.opacity".loc)
                    Slider(value: $opacity, in: 0.25...1.0)
                    Text("\(Int((opacity * 100).rounded()))%")
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 48, alignment: .trailing)
                }
                HStack {
                    Text("lc.floatingReturn.idleOpacity".loc)
                    Slider(value: $idleOpacity, in: 0.1...1.0)
                    Text("\(Int((idleOpacity * 100).rounded()))%")
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 48, alignment: .trailing)
                }
            } header: {
                Text("lc.floatingReturn.appearanceSection".loc)
            }
            .disabled(!enabled)

            Section {
                ForEach(visibleApps, id: \.appInfo.relativeBundlePath) { model in
                    Toggle(isOn: visibilityBinding(for: model)) {
                        Text(model.displayName)
                    }
                }
            } header: {
                Text("lc.floatingReturn.perApp".loc)
            } footer: {
                Text("lc.floatingReturn.perAppDesc".loc)
            }
            .disabled(!enabled)

            Section {
                Button(role: .destructive) {
                    showResetConfirmation = true
                } label: {
                    Text("lc.floatingReturn.reset".loc)
                }
            }
        }
        .navigationTitle("lc.floatingReturn.title".loc)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            loadHiddenApps()
            // Droplet (raw 1) was removed; persist the migration.
            if styleRaw != style.rawValue { styleRaw = style.rawValue }
        }
        .confirmationDialog("lc.floatingReturn.resetConfirm".loc,
                            isPresented: $showResetConfirmation,
                            titleVisibility: .visible) {
            Button("lc.floatingReturn.reset".loc, role: .destructive) {
                LCFloatingReturnPrefs.resetToDefaults()
                // Removing keys does not refresh @AppStorage in place, so
                // mirror the defaults into the bound values as well.
                enabled = true
                showInHost = false
                hideInMultitask = true
                styleRaw = 0
                appearanceRaw = 0
                scale = 1.0
                opacity = 0.78
                edgeMargin = -1.0
                capsuleWidth = 22.0
                capsuleHeight = 66.0
                idleOpacity = 0.35
                rightSide = true
                hiddenApps = []
            }
            Button("lc.common.cancel".loc, role: .cancel) {}
        }
    }

    @Environment(\.colorScheme) private var colorScheme

    /// Preview with a screen-edge guide line on the button's side; the line
    /// stays put while the button slides away by the edge margin.
    private var preview: some View {
        let margin = style.effectiveEdgeMargin(stored: edgeMargin)
        let buttonHeight = style.size(scale: scale, capsuleWidth: capsuleWidth,
                                     capsuleHeight: capsuleHeight).height
        let previewHeight = max(buttonHeight + 32, 96)
        return HStack {
            Spacer()
            ZStack(alignment: rightSide ? .trailing : .leading) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.secondary.opacity(0.5))
                    .frame(width: 2, height: previewHeight)
                LCFloatingReturnButtonView(style: style, scale: scale, rightSide: rightSide,
                                           capsuleWidth: capsuleWidth,
                                           capsuleHeight: capsuleHeight)
                    .opacity(opacity)
                    .environment(\.colorScheme, appearance.colorScheme ?? colorScheme)
                    .padding(rightSide ? Edge.Set.trailing : Edge.Set.leading, margin + 2)
            }
            .frame(width: 140, height: previewHeight,
                   alignment: rightSide ? .trailing : .leading)
            Spacer()
        }
        .listRowBackground(Color.clear)
    }

    private var visibleApps: [LCAppModel] {
        (sharedModel.apps + sharedModel.hiddenApps + sharedModel.arm32EmuApps)
            .filter { $0.appInfo.relativeBundlePath != nil }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    private func loadHiddenApps() {
        let stored = LCUtils.appGroupUserDefault
            .array(forKey: LCFloatingReturnPrefs.hiddenAppsKey) as? [String] ?? []
        hiddenApps = Set(stored)
    }

    private func visibilityBinding(for model: LCAppModel) -> Binding<Bool> {
        Binding(
            get: {
                guard let folder = model.appInfo.relativeBundlePath else { return true }
                return !hiddenApps.contains(folder)
            },
            set: { isVisible in
                guard let folder = model.appInfo.relativeBundlePath else { return }
                if isVisible {
                    hiddenApps.remove(folder)
                } else {
                    hiddenApps.insert(folder)
                }
                LCUtils.appGroupUserDefault.set(
                    hiddenApps.sorted(), forKey: LCFloatingReturnPrefs.hiddenAppsKey)
            }
        )
    }
}
