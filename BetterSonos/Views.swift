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
//  Views.swift
//

import SwiftUI
import BetterSonosCore
import os.log

// MARK: - Network Subviews

struct GroupedRoomsListView: View {
    @ObservedObject var viewModel: SonosViewModel
    var filteredStations: [Station]
    let config: NetworkConfig
    @State private var showingJoinDialog = false
    @State private var joinSourceRoom = ""
    @State private var loggedListHeight: CGFloat = -1

    var body: some View {
        // No scroll view of its own: the main screen's scroll view scrolls the rooms. A vertical scroll view
        // nested in another, each with a lazy stack, is the suspected source of the layout loop that froze
        // the app when a presets panel re-opened. A plain stack lays its few rows out exactly.
        VStack(spacing: 16) {
                ForEach(viewModel.groups) { group in
                    SonosGroupView(
                        group: group,
                        viewModel: viewModel,
                        config: config,
                        stations: filteredStations,
                        onInitiateJoinForSpeaker: { specificSpeakerName in // This closure receives the actual speaker
                            self.joinSourceRoom = specificSpeakerName // Set the specific speaker as the source
                            self.showingJoinDialog = true
                        }
                    )
                }
            }
            .padding(.vertical, 8)
            // For the trace: the list's height whenever it changes. Steady after an expand means the list
            // settled; repeated changes mean it's oscillating.
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height.rounded()
            } action: { height in
                if height != loggedListHeight {
                    trace.notice("rooms: list height \(Int(height)) \(config.displayName, privacy: .public)")
                    loggedListHeight = height
                }
            }
            .confirmationDialog(
                "Join “\(joinSourceRoom)” to…",
                isPresented: $showingJoinDialog,
                titleVisibility: .visible
            ) {
                ForEach(viewModel.groups.map(\.coordinator)
                    .filter { $0 != joinSourceRoom }, id: \.self) { target in
                    Button(target) {
                        viewModel.joinGroup(room: joinSourceRoom, target: target)
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
    }
}

struct SonosGroupView: View {
    let group: SonosGroup
    let config: NetworkConfig
    let stations: [Station]
    @ObservedObject var viewModel: SonosViewModel
    let onInitiateJoinForSpeaker: (String) -> Void // Closure that takes the specific speaker's name
    @State private var isExpanded: Bool

    init(group: SonosGroup, viewModel: SonosViewModel, config: NetworkConfig, stations: [Station], onInitiateJoinForSpeaker: @escaping (String) -> Void) {
        self.group = group
        self.config = config
        self.stations = stations
        self._viewModel = ObservedObject(wrappedValue: viewModel)
        self.onInitiateJoinForSpeaker = onInitiateJoinForSpeaker
        self._isExpanded = State(initialValue: viewModel.isAccordionExpanded(for: group.coordinator))
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // RoomRowView for the COORDINATOR
            RoomRowView(
                viewModel: viewModel,
                config: config,
                roomName: group.coordinator,
                volume: viewModel.volume[group.coordinator] ?? 0,
                isMuted: viewModel.isMuted[group.coordinator] ?? false,
                isCoordinator: true,
                isPlaying: viewModel.isPlaying(group: group),
                stationName: viewModel.stationDisplay(for: group.coordinator),
                isVolumeDisabled: viewModel.volumeDisabled[group.coordinator] ?? false,
                stations: stations,
                onAdjust: { d in viewModel.adjustVolume(room: group.coordinator, delta: d) },
                onToggleMute: { viewModel.toggleMute(room: group.coordinator) },
                onTogglePlay: { viewModel.togglePlayback(group: group) },
                onStartJoinProcessForRow: {
                    onInitiateJoinForSpeaker(group.coordinator)
                },
                onLeaveRequest: group.joiners.isEmpty
                    ? nil
                    : { viewModel.leaveGroup(room: group.coordinator) },
                isExpanded: $isExpanded
            )
            
            // RoomRowViews for the MEMBERS
            ForEach(group.joiners, id: \.self) { room in // 'room' is the member's name
                RoomRowView(
                    viewModel: viewModel,
                    config: config,
                    roomName: room,
                    volume: viewModel.volume[room] ?? 0,
                    isMuted: viewModel.isMuted[room] ?? false,
                    isCoordinator: false,
                    isPlaying: false,
                    stationName: nil,
                    isVolumeDisabled: viewModel.volumeDisabled[room] ?? false,
                    stations: [], // Joiners show no presets
                    onAdjust: { d in viewModel.adjustVolume(room: room, delta: d) },
                    onToggleMute: { viewModel.toggleMute(room: room) },
                    onTogglePlay: nil,
                    onStartJoinProcessForRow: {
                        onInitiateJoinForSpeaker(room)
                    },
                    onLeaveRequest: { viewModel.leaveGroup(room: room) },
                    isExpanded: $isExpanded
                )
            }
        }
        .padding()
        .background(.thinMaterial)
        .cornerRadius(8)
    }
}

struct StationPresetAccordion: View {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier!, category: "StationPresetAccordion")
    let selectedStation: Station?
    let onSelect: (Station) -> Void
    @Binding var isExpanded: Bool
    let stationDisplay: String
    let onExpansionChanged: ((Bool) -> Void)?

    /// The page scrolled to. Optional because that's what scrollPosition(id:) binds to; it's briefly nil
    /// during some scroll and layout transitions.
    @State private var currentPage: Int?
    /// The page the dots show: the last known page, so a momentary nil doesn't flick them to the first dot.
    @State private var displayedPage: Int
    /// For the trace: the panel's last laid-out height, so only real changes are logged.
    @State private var loggedPanelHeight: CGFloat = -1
    private let pages: [[[Station]]]

    init(
        stations: [Station],
        selectedStation: Station?,
        onSelect: @escaping (Station) -> Void,
        isExpanded: Binding<Bool>,
        onExpansionChanged: ((Bool) -> Void)? = nil,
        stationDisplay: String
    ) {
        self.selectedStation = selectedStation
        self.onSelect = onSelect
        self._isExpanded = isExpanded
        self.stationDisplay = stationDisplay
        self.onExpansionChanged = onExpansionChanged

        let pages = Self.paginate(stations)
        self.pages = pages
        // Only the first seed is used for the view's lifetime; later selection changes are handled by onChange below.
        let initialPage = Self.pageIndex(of: selectedStation, in: pages) ?? 0
        _currentPage = State(initialValue: initialPage)
        _displayedPage = State(initialValue: initialPage)
    }

    /// Pages of 2 rows by 3 buttons.
    private static func paginate(_ list: [Station]) -> [[[Station]]] {
        stride(from: 0, to: list.count, by: Constants.stationsPerPage).map { start in
            let slice = Array(list[start..<min(start + Constants.stationsPerPage, list.count)])
            return stride(from: 0, to: slice.count, by: Constants.stationsPerRow).map { rowStart in
                Array(slice[rowStart..<min(rowStart + Constants.stationsPerRow, slice.count)])
            }
        }
    }

    private static let tileHeight: CGFloat = 48

    /// 85% of Footnote's 13 pt, still scaling with the user's text size.
    @ScaledMetric(relativeTo: .footnote) private var tileFontSize: CGFloat = 11
    private static let tileSpacing: CGFloat = 8

    /// A preset: a rounded tile a third of the page wide (three flexible columns, so nothing measures its
    /// container), with up to two lines of name. Every tile is semibold; color alone marks the playing station.
    private func tile(for station: Station) -> some View {
        let selected = station == selectedStation
        return Button {
            Self.logger.debug("Selected station: \(station.name) | type: \(station.type.rawValue)")
            onSelect(station)
        } label: {
            Text(station.name)
                .font(.system(size: tileFontSize, weight: .semibold))
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(selected ? Color.accentColor.opacity(0.18) : Color(.secondarySystemFill))
                )
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .frame(height: Self.tileHeight)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private static func pageIndex(of station: Station?, in pages: [[[Station]]]) -> Int? {
        guard let station else { return nil }
        return pages.firstIndex { $0.joined().contains(station) }
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Station line with toggle chevron
            HStack(spacing: 8) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .foregroundColor(.secondary)

                Text(stationDisplay)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer()
            }
            .contentShape(Rectangle())
            .onTapGesture {
                trace.notice("presets: tap \(isExpanded ? "collapse" : "expand", privacy: .public), \(pages.joined().joined().count) stations on \(pages.count) pages")
                withAnimation {
                    isExpanded.toggle()
                    onExpansionChanged?(isExpanded)
                }
            }
            if isExpanded {
                VStack(spacing: 8) {
                    // A paging scroll view, laid out entirely by SwiftUI (a page-style TabView hands its pages
                    // to UIKit), snapping one page-width at a time.
                    ScrollView(.horizontal) {
                        HStack(spacing: 0) {
                            ForEach(pages.indices, id: \.self) { index in
                                VStack(spacing: Self.tileSpacing) {
                                    ForEach(Array(pages[index].enumerated()), id: \.offset) { _, row in
                                        HStack(spacing: Self.tileSpacing) {
                                            ForEach(row, id: \.self) { station in
                                                tile(for: station)
                                            }
                                            // A short last row keeps three columns, so its tiles stay a third wide.
                                            ForEach(0..<(Constants.stationsPerRow - row.count), id: \.self) { _ in
                                                Color.clear.frame(maxWidth: .infinity, maxHeight: Self.tileHeight)
                                            }
                                        }
                                    }
                                }
                                // Every page is the same height, top-aligned, so a one-row page doesn't re-center.
                                .frame(maxHeight: .infinity, alignment: .top)
                                // Each page is exactly the scroll view's width, so paging snaps a page at a time.
                                .containerRelativeFrame(.horizontal)
                                .id(index)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.paging)
                    .scrollIndicators(.hidden)
                    .scrollPosition(id: $currentPage)
                    .frame(height: Self.tileHeight * 2 + Self.tileSpacing)

                    if pages.count > 1 {
                        HStack(spacing: 5) {
                            ForEach(pages.indices, id: \.self) { i in
                                Circle()
                                    .fill(i == displayedPage ? Color.accentColor : Color.secondary.opacity(0.3))
                                    .frame(width: 5, height: 5)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .onChange(of: selectedStation) { _, newValue in
            if let index = Self.pageIndex(of: newValue, in: pages) {
                currentPage = index
            }
        }
        .onChange(of: currentPage) { old, new in
            trace.notice("presets: page \(old.map(String.init) ?? "-", privacy: .public) -> \(new.map(String.init) ?? "-", privacy: .public)")
            if let new { displayedPage = new }
        }
        .onChange(of: isExpanded) { old, new in
            trace.notice("presets: expanded state \(old) -> \(new)")
        }
        // For the trace: the station line plus panel height whenever it changes. A height that keeps
        // changing after an expand or collapse means layout isn't settling.
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height.rounded()
        } action: { height in
            if height != loggedPanelHeight {
                trace.notice("presets: block height \(Int(height)) (expanded \(isExpanded))")
                loggedPanelHeight = height
            }
        }
        .onChange(of: pages.count) { _, count in
            // Keep the scroll position pointing at a page that exists.
            if (currentPage ?? 0) >= count {
                currentPage = max(0, count - 1)
            }
            if displayedPage >= count { displayedPage = max(0, count - 1) }
        }
    }
}

struct RoomRowView: View {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier!, category: "RoomRowView")
    @ObservedObject var viewModel: SonosViewModel
    let config: NetworkConfig
    let roomName: String
    let volume: Int
    let isMuted: Bool
    let isCoordinator: Bool
    let isPlaying: Bool
    let stationName: String?
    let isVolumeDisabled: Bool
    let stations: [Station]

    let onAdjust: (Int) -> Void
    let onToggleMute: () -> Void
    let onTogglePlay: (() -> Void)?
    let onStartJoinProcessForRow: (() -> Void)?
    let onLeaveRequest: (() -> Void)?

    @Binding var isExpanded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(roomName)
                    .font(isCoordinator ? .headline : .body)
                Spacer()
                controlCluster
            }

            if isCoordinator {
                StationPresetAccordion(
                    stations: stations,
                    selectedStation: viewModel.selectedStationByRoom[roomName],
                    onSelect: { s in
                        Self.logger.debug("selectStation for room: \(roomName), station: \(s.name)")
                        viewModel.selectStation(s, for: roomName)
                        Self.logger.debug("playStation for room: \(roomName), station: \(s.name)")
                        viewModel.playStation(s, in: roomName)
                    },
                    isExpanded: $isExpanded,
                    onExpansionChanged: { expanded in
                        viewModel.setAccordionState(for: roomName, expanded: expanded)
                    },
                    stationDisplay: stationName ?? "Nothing queued"
                )
            }
        }
    }

    @ViewBuilder
    private var controlCluster: some View {
        HStack(spacing: 16) {
            if let play = onTogglePlay {
                Button(action: play) {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 30, height: 30)
                        .styledControlButton(disabled: false)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 0) {
                Button { if !isVolumeDisabled { onAdjust(-5) } } label: {
                    Image(systemName: "speaker.minus.fill")
                        .font(.system(size: 14))
                        .frame(width: 30, height: 30)
                        .styledControlButton(disabled: isVolumeDisabled)
                }
                .buttonStyle(.plain)

                Text(isVolumeDisabled ? "--" : "\(volume)")
                    .monospacedDigit()
                    .frame(width: 40)

                Button { if !isVolumeDisabled { onAdjust(5) } } label: {
                    Image(systemName: "speaker.plus.fill")
                        .font(.system(size: 14))
                        .frame(width: 30, height: 30)
                        .styledControlButton(disabled: isVolumeDisabled)
                }
                .buttonStyle(.plain)
            }

            Button(action: onToggleMute) {
                Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.slash")
                    .font(.system(size: 14))
                    .frame(width: 30, height: 30)
                    .styledControlButton(disabled: false)
            }
            .buttonStyle(.plain)

            GroupControlButton(
                isJoinable: onStartJoinProcessForRow != nil,
                isLeavable: onLeaveRequest != nil,
                onJoin: { onStartJoinProcessForRow?() },
                onLeave: { onLeaveRequest?() }
            )
        }
    }
}

struct GroupControlButton: View {
    let isJoinable: Bool
    let isLeavable: Bool
    let onJoin: () -> Void
    let onLeave: () -> Void

    var body: some View {
        Menu {
            if isJoinable {
                Button("Join Group", action: onJoin)
            }
            if isLeavable {
                Button("Leave Group", action: onLeave)
            }
        } label: {
            Image(systemName: "airplayaudio")
                .frame(width: 30, height: 30)
                .styledControlButton(disabled: false)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Button Style Helper

extension View {
    func styledControlButton(disabled: Bool) -> some View {
        self
            // Use adaptive colors that produce an inverted effect.
            // Icon color: white in light mode, black in dark mode.
            // Background color: black in light mode, white in dark mode.
            .foregroundColor(disabled ? .gray : Color(uiColor: .systemBackground))
            .background(Circle().fill(disabled ? Color(uiColor: .systemGray3) : Color(uiColor: .label)))
    }
}
