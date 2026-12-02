import Foundation
import BetterSonosCore
// grouped.py: Kitchen starts at volume 20, unmuted; volume requests take 1 s; every request is logged.
let port = CommandLine.arguments[1], logPath = CommandLine.arguments[2]
var fails = 0
func check(_ c: Bool, _ m: String) { print(c ? "PASS" : "FAIL", m); if !c { fails += 1 } }
func requests(_ action: String) -> [String] {
    ((try? String(contentsOfFile: logPath, encoding: .utf8)) ?? "").split(separator: "\n")
        .compactMap { $0.split(separator: " ").last.map(String.init) }
        .filter { $0.hasPrefix("/Kitchen/\(action)") }
}

@MainActor func run() async {
    let store = NetworkConfigStore()
    let cfg = NetworkConfig(id: UUID(), displayName: "T", baseURL: "http://127.0.0.1:\(port)/", enabled: true, showDefaultPresetsForThisNetwork: false)
    store.configs = [cfg]
    let vm = SonosViewModel(configID: cfg.id, baseURL: cfg.baseURL, networkStore: store, settingsStore: AppSettingsStore.shared)
    try? await Task.sleep(for: .seconds(2))
    check(vm.volume["Kitchen"] == 20, "loads Kitchen at 20")

    // A run of taps: shown at once, and a read-back during the debounce can't undo them.
    for _ in 0..<5 {
        vm.adjustVolume(room: "Kitchen", delta: 1)
        try? await Task.sleep(for: .milliseconds(50))
    }
    check(vm.volume["Kitchen"] == 25, "five taps show 25 at once (\(vm.volume["Kitchen"] ?? -1))")
    await vm.refresh(kind: .scheduled) // the server still says 20
    check(vm.volume["Kitchen"] == 25, "a read-back during the debounce leaves 25 (\(vm.volume["Kitchen"] ?? -1))")

    // The request is now in flight (1 s): more taps queue a second send rather than cancelling it, and a
    // read-back while it's in flight still can't undo them.
    try? await Task.sleep(for: .milliseconds(450))
    check(requests("volume") == ["/Kitchen/volume/25"], "one request for the run of five taps: \(requests("volume"))")
    vm.adjustVolume(room: "Kitchen", delta: 1)
    vm.adjustVolume(room: "Kitchen", delta: 1)
    await vm.refresh(kind: .scheduled)
    check(vm.volume["Kitchen"] == 27, "taps during the request show 27, despite a read-back (\(vm.volume["Kitchen"] ?? -1))")

    try? await Task.sleep(for: .seconds(3))
    check(requests("volume") == ["/Kitchen/volume/25", "/Kitchen/volume/27"], "two requests in all, in order: \(requests("volume"))")
    check(vm.volume["Kitchen"] == 27, "settles at 27 once confirmed (\(vm.volume["Kitchen"] ?? -1))")
    await vm.refresh(kind: .scheduled)
    check(vm.volume["Kitchen"] == 27, "and later refreshes agree")

    // Mute: each tap is sent at once, and protected from a read-back that started before it.
    let staleRead = Task { await vm.refresh(kind: .scheduled) }
    vm.toggleMute(room: "Kitchen")
    check(vm.isMuted["Kitchen"] == true, "mute shows at once")
    await staleRead.value
    check(vm.isMuted["Kitchen"] == true, "a refresh already in flight doesn't undo it")
    vm.toggleMute(room: "Kitchen")
    try? await Task.sleep(for: .seconds(1))
    check(requests("mute") + requests("unmute") == ["/Kitchen/mute", "/Kitchen/unmute"], "two mute taps send mute then unmute: \(requests("mute") + requests("unmute"))")
    await vm.refresh(kind: .scheduled)
    check(vm.isMuted["Kitchen"] == false, "settles unmuted")
}
Task { await run(); print(fails == 0 ? "ALL PASS" : "\(fails) FAILED"); exit(0) }
RunLoop.main.run()
