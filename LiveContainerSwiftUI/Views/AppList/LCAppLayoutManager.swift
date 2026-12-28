//
//  LCAppLayoutManager.swift
//  LiveContainer
//
//  Persists the home screen layout: app identifiers in display order,
//  with empty-string entries marking blank slots left by free placement.
//

import Foundation
import SwiftUI
import Combine

final class LCAppLayoutManager: ObservableObject {

    static let shared = LCAppLayoutManager()
    static let orderKey = "LCCustomSortOrder"

    /// Saved layout order. Empty string means an intentionally empty slot.
    @Published var layoutOrder: [String] {
        didSet {
            guard oldValue != layoutOrder else { return }
            LCUtils.appGroupUserDefault.set(layoutOrder, forKey: Self.orderKey)
            refresh()
        }
    }

    @Published private(set) var apps: [LCAppModel] = []
    @Published private(set) var hiddenApps: [LCAppModel] = []

    private var cancellables = Set<AnyCancellable>()

    init() {
        layoutOrder = LCUtils.appGroupUserDefault.array(forKey: Self.orderKey) as? [String] ?? []

        let model = DataManager.shared.model
        // @Published sends the new value from willSet, before the stored
        // property actually changes. Reading model.apps inside this sink
        // would see the pre-mutation array: on update/reinstall
        // (removeAll + append are two publishes) the last refresh saw the
        // app removed but not yet re-added, dropped it from `apps`, and
        // nothing refreshed it again — the icon vanished from the app page
        // until a relaunch. Use the emitted value directly instead.
        model.$apps
            .sink { [weak self] newApps in self?.apply(apps: newApps) }
            .store(in: &cancellables)
        model.$hiddenApps
            .sink { [weak self] newHiddenApps in self?.apply(hiddenApps: newHiddenApps) }
            .store(in: &cancellables)
    }

    func refresh() {
        let model = DataManager.shared.model
        apply(apps: model.apps)
        apply(hiddenApps: model.hiddenApps)
    }

    private func apply(apps newApps: [LCAppModel]) {
        let arranged = arrange(newApps)
        guard arranged != self.apps else { return }
        self.apps = arranged
    }

    private func apply(hiddenApps newHiddenApps: [LCAppModel]) {
        let arranged = arrange(newHiddenApps)
        guard arranged != self.hiddenApps else { return }
        self.hiddenApps = arranged
    }

    func identifier(for app: LCAppModel) -> String? {
        guard let bundleId = app.appInfo.bundleIdentifier(),
              let relativePath = app.appInfo.relativeBundlePath else {
            return nil
        }
        return "\(bundleId):\(relativePath)"
    }

    private func arrange(_ appList: [LCAppModel]) -> [LCAppModel] {
        guard !layoutOrder.isEmpty else {
            return appList
        }
        var arranged: [LCAppModel] = []
        var remaining = appList
        for uniqueId in layoutOrder where !uniqueId.isEmpty {
            if let index = remaining.firstIndex(where: { identifier(for: $0) == uniqueId }) {
                arranged.append(remaining.remove(at: index))
            }
        }
        // Apps missing from the saved layout (new installs) keep their
        // natural order after the placed ones.
        arranged.append(contentsOf: remaining)
        return arranged
    }
}
