import Foundation
import BetterSonosCore
var fails = 0
func check(_ c: Bool, _ m: String) { print(c ? "PASS" : "FAIL", m); if !c { fails += 1 } }
let serverPort = CommandLine.arguments[1], speakerPort = CommandLine.arguments[2]
let defaults = UserDefaults(suiteName: "layout-cache-test-\(UUID().uuidString)")!

func summary(_ zones: [Zone]) -> [String] {
    zones.flatMap { zone in
        ([zone.coordinator] + zone.members).map { m in
            "\(zone.coordinator.roomName)>\(m.roomName) v\(m.state.volume) m\(m.state.mute) \(m.state.playbackState) fixed:\(m.state.isOutputFixed.map { "\($0)" } ?? "-") track:\(m.state.currentTrack?.title ?? "-")/\(m.state.currentTrack?.uri ?? "-")/\(m.state.currentTrack?.stationName ?? "-")"
        }
    }
}

Task {
    let fromServer = try! await ServerBackend(baseURL: "http://127.0.0.1:\(serverPort)").zones()
    let fromSpeakers = try! await DirectBackend(speakers: ["RINCON_K01400": "127.0.0.1:\(speakerPort)"]).zones()
    for (name, zones) in [("server", fromServer), ("speakers", fromSpeakers)] {
        let id = UUID()
        check(LayoutCache.load(for: id, defaults: defaults) == nil, "\(name): nothing saved yet")
        let data = LayoutCache.save(zones, for: id, defaults: defaults)
        let loaded = LayoutCache.load(for: id, defaults: defaults)
        check(loaded.map(summary) == summary(zones) && !zones.isEmpty, "\(name): the saved layout comes back the same (\(zones.count) groups)")
        check(LayoutCache.save(zones, for: id, unlessEqualTo: data, defaults: defaults) == data, "\(name): saving an unchanged layout is a no-op")
    }
    print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
    exit(0)
}
RunLoop.main.run()
