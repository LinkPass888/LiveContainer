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
        model.$apps
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        model.$hiddenApps
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
    }

    func refresh() {
        let model = DataManager.shared.model
        apps = arrange(model.apps)
        hiddenApps = arrange(model.hiddenApps)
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
