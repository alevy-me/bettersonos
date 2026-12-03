// BetterSonos: A native SwiftUI client for the node-sonos-http-api.
// Copyright (C) 2025 Andrew Levy
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.
//
//  BetterSonosWatchApp.swift
//

import SwiftUI
import Combine
import BetterSonosCore

@main
struct BetterSonosWatchApp: App {
    @StateObject private var model = WatchModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
        }
        .onChange(of: scenePhase) { _, phase in
            model.setActive(phase == .active)
        }
    }
}

/// Owns the synced configs and one controller per network, shared by every screen.
@MainActor
final class WatchModel: ObservableObject {
    /// Reads the iOS app's configs from iCloud and never writes back.
    let store = NetworkConfigStore(cloudReadOnly: true)
    /// Manual stations and the custom CSV URL, for presets. Read-only, like the configs.
    let settings = AppSettingsStore(cloudReadOnly: true)

    private var controllers: [UUID: WatchNetworkController] = [:]
    private var isActive = true
    private var cancellables = Set<AnyCancellable>()

    init() {
        store.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // Push synced config changes (such as Disable Volume Control) into live controllers.
        knownConfigs = store.configs
        WatchDiagnostics.record("networks at launch (\(store.lastChangeSource)): \(Self.describe(store.configs))")
        store.$configs
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] configs in
                guard let self else { return }
                self.networksChanged(to: configs)
            }
            .store(in: &cancellables)
    }

    /// The configs as of the last change, to tell what was removed and what replaced it.
    private var knownConfigs: [NetworkConfig] = []
    /// A removed network whose household another network now holds (merged on the phone): screens and
    /// the saved last room follow it to that network.
    private(set) var replacements: [UUID: UUID] = [:]
    /// Bumped after every network-list change has been applied (replacements included), so screens
    /// repair themselves from settled state.
    @Published private(set) var networkRevision = 0

    private func networksChanged(to configs: [NetworkConfig]) {
        let ids = Set(configs.map(\.id))
        let removed = knownConfigs.filter { !ids.contains($0.id) }
        for gone in removed {
            if let household = gone.householdID,
               let heir = configs.first(where: { $0.householdID == household }) {
                replacements[gone.id] = heir.id
            }
        }
        WatchDiagnostics.record("networks changed (\(store.lastChangeSource)): \(Self.describe(configs))"
            + (removed.isEmpty ? "" : "; removed \(removed.map { Self.short($0.id) + (replacements[$0.id].map { " -> " + Self.short($0) } ?? "") }.joined(separator: ", "))"))
        knownConfigs = configs

        for config in configs {
            controllers[config.id]?.update(config: config)
        }
        // A network that was removed or disabled stops polling (it used to poll until the app quit).
        let enabled = Set(configs.filter(\.enabled).map(\.id))
        for (id, controller) in controllers where !enabled.contains(id) {
            controller.stop()
            controllers[id] = nil
            directNetworkIDs.remove(id)
        }
        networkRevision += 1
    }

    /// A screen's route with its network resolved: kept if the network exists, moved to the network that
    /// took over its household, or nil when it has neither.
    func resolve(_ route: Route) -> Route? {
        func target(_ id: UUID) -> UUID? {
            config(id: id) != nil ? id : replacement(for: id)
        }
        switch route {
        case .network(let id): return target(id).map { .network($0) }
        case .room(let id, let name): return target(id).map { .room(network: $0, name: name) }
        case .presets(let id, let room): return target(id).map { .presets(network: $0, room: room) }
        }
    }

    /// The network that now holds a removed network's household, if any, following chains of merges.
    func replacement(for id: UUID) -> UUID? {
        var current = id
        var seen: Set<UUID> = []
        while let next = replacements[current], seen.insert(current).inserted { current = next }
        return current == id ? nil : current
    }

    nonisolated static func short(_ id: UUID) -> String { String(id.uuidString.prefix(8)) }

    private static func describe(_ configs: [NetworkConfig]) -> String {
        configs.isEmpty ? "none" : configs.map { config in
            let kind = config.isLocal ? "local" : config.isHybrid ? "hybrid" : "server"
            return "\(short(config.id)) \(config.displayName) (\(kind)\(config.enabled ? "" : ", disabled"))"
        }.joined(separator: ", ")
    }

    /// Every enabled network, with any reaching its speakers directly first (the speakers are here); the
    /// rest keep their saved order. Sorted for display only. Local (direct) networks use the speaker
    /// addresses the phone found, synced through iCloud; the watch doesn't browse for speakers itself.
    var enabledConfigs: [NetworkConfig] {
        let enabled = store.configs.filter(\.enabled)
        let isHere = { (config: NetworkConfig) in self.directNetworkIDs.contains(config.id) }
        return enabled.filter(isHere) + enabled.filter { !isHere($0) }
    }

    /// Networks whose last read went directly to the speakers, kept from each controller's isDirect.
    @Published private(set) var directNetworkIDs: Set<UUID> = []

    func config(id: UUID) -> NetworkConfig? {
        store.configs.first { $0.id == id }
    }

    /// Returns the controller for a network, replacing it if the server address changed.
    func controller(for config: NetworkConfig) -> WatchNetworkController {
        let baseURL = URLInput.normalizedBaseURL(config.baseURL)
        if let existing = controllers[config.id], existing.baseURL == baseURL {
            return existing
        }
        controllers[config.id]?.stop()
        let controller = WatchNetworkController(config: config)
        let id = config.id
        controller.$isDirect
            .removeDuplicates()
            .sink { [weak self] direct in
                guard let self else { return }
                if direct { self.directNetworkIDs.insert(id) } else { self.directNetworkIDs.remove(id) }
            }
            .store(in: &cancellables)
        controllers[config.id] = controller
        if isActive { controller.start() }
        // Presets are needed to restart a stopped stream, so make sure a list exists before play is tapped.
        if controller.presets.isEmpty {
            let settings = self.settings
            Task { [weak controller] in
                // Let the first refresh land, so line-in names resolve.
                try? await Task.sleep(for: .seconds(1))
                await controller?.loadPresets(settings: settings)
            }
        }
        return controller
    }

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        // The watch gets no network-change events, so returning to the app is the moment to let hybrid
        // networks choose their path afresh (you may have left home or come back).
        if active { HybridPathCache.shared.invalidateAll() }
        for controller in controllers.values {
            if active { controller.start() } else { controller.stop() }
        }
    }
}
