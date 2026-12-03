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
//  LayoutCache.swift
//
//  Each network's last reported layout (groups, rooms, volumes), kept on this device only, so a network
//  can be shown at launch while its first reading is still on the way.

import Foundation

public enum LayoutCache {
    private static func key(_ networkID: UUID) -> String { "lastLayout.\(networkID.uuidString)" }

    /// The layout last saved for a network, if any.
    public static func load(for networkID: UUID, defaults: UserDefaults = .standard) -> [Zone]? {
        guard let data = defaults.data(forKey: key(networkID)) else { return nil }
        return try? JSONDecoder().decode([Zone].self, from: data)
    }

    /// Saves a network's layout. Returns the encoded data, so callers can skip saving an unchanged one.
    @discardableResult
    public static func save(_ zones: [Zone], for networkID: UUID, unlessEqualTo previous: Data? = nil,
                            defaults: UserDefaults = .standard) -> Data? {
        guard let data = try? JSONEncoder().encode(zones) else { return previous }
        if data != previous { defaults.set(data, forKey: key(networkID)) }
        return data
    }
}
