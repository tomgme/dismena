import XCTest
@testable import DismenaKit

/// Bramka DDC, która liczy, ile razy została w pełni zwolniona (głębokość 0).
final class TracingGate: NSRecursiveLock {
    private(set) var depth = 0
    private(set) var fullReleases = 0
    override func lock() { super.lock(); depth += 1 }
    override func unlock() { depth -= 1; if depth == 0 { fullReleases += 1 }; super.unlock() }
}

/// Monitor, który przy odczycie i zapisie wejścia (VCP 0x60) notuje stan bramki.
final class GateTraceMonitor: DDCTransport {
    let inner = FakeMonitor(values: [0x10: 50, 0x60: 15], maxes: [0x10: 100, 0x60: 255])
    let gate: TracingGate
    var inputReadAt: Int?, inputWriteAt: Int?
    private var lastRequest: UInt8 = 0
    init(gate: TracingGate) { self.gate = gate }
    func write(_ b: [UInt8]) throws {
        if b[0] == 0x84, b[2] == 0x60 { inputWriteAt = gate.fullReleases } else if b[0] != 0x84 { lastRequest = b[2] }
        try inner.write(b)
    }
    func read(count: Int) throws -> [UInt8] {
        if lastRequest == 0x60 { inputReadAt = gate.fullReleases }
        return try inner.read(count: count)
    }
}

final class GatedProvider: DDCProvider {
    let mon: GateTraceMonitor
    init(_ m: GateTraceMonitor) { mon = m }
    func controller(forUUID uuid: String) throws -> DDCController {
        let c = DDCController(transport: mon, sleep: { _ in })
        c.gate = mon.gate
        return c
    }
}

/// Uwagi rundy 2 przeglądu (2026-12-19).
final class ReviewR2Tests: XCTestCase {
    var tmp: URL!
    var api: MockAPI!, modes: MockModes!
    var scheduled: [() -> Void] = []

    override func setUp() {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-r2-\(UUID().uuidString)")
        api = MockAPI([mbp, lg, aoc])
        modes = MockModes()
        modes.table[aoc.id] = aocModes(); modes.current[aoc.id] = 1
        scheduled = []
    }
    override func tearDown() { try? FileManager.default.removeItem(at: tmp) }

    func modeGuard() -> ModeConfirmGuard {
        ModeConfirmGuard(switcher: ModeSwitcher(api: api, modes: modes)) { [unowned self] _, w in self.scheduled.append(w) }
    }

    // MARK: #1 licznik z pierwszej zmiany nie cofa drugiej

    func testOldTimerDoesNotRevertLaterChangeAndAutoRevertGoesToOriginal() throws {
        let g = modeGuard()
        var reverts: [Int32] = []
        g.onAutoRevert = { _, _, r in if case .success(let c) = r { reverts.append(c.requested.modeID) } }
        try g.set(aoc.uuid, name: "AOC", modeID: 7)   // pierwsza próba
        try g.set(aoc.uuid, name: "AOC", modeID: 3)   // druga, bez potwierdzenia
        XCTAssertEqual(scheduled.count, 2)
        scheduled[0]()                                // licznik pierwszej zmiany upływa po drugiej
        XCTAssertEqual(modes.current[aoc.id], 3, "stary licznik nie może cofać nowszej zmiany")
        XCTAssertEqual(reverts, [])
        XCTAssertFalse(g.isIdle)
        scheduled[1]()                                // licznik drugiej zmiany
        XCTAssertEqual(reverts, [1])
        XCTAssertEqual(modes.current[aoc.id], 1, "powrót do trybu sprzed niepotwierdzonych zmian")
        XCTAssertTrue(g.isIdle)
        let calls = modes.setCalls.count
        scheduled.forEach { $0() }                    // żaden licznik nie przywraca już niepotwierdzonego trybu
        XCTAssertEqual(modes.setCalls.count, calls)
        XCTAssertEqual(modes.current[aoc.id], 1)
    }

    func testKeepDisarmsTimer() throws {
        let g = modeGuard()
        try g.set(aoc.uuid, name: "AOC", modeID: 3)
        g.keep(aoc.uuid)
        scheduled.forEach { $0() }
        XCTAssertEqual(modes.current[aoc.id], 3)
        XCTAssertTrue(g.isIdle)
    }

    // MARK: #2 restart zablokowany od początku zmiany trybu

    func testRestartBlockedFromStartOfModeChangeUntilConfirmOrRevert() throws {
        let g = modeGuard()
        var idleDuringCG: Bool?
        modes.onSet = { idleDuringCG = g.isIdle }
        XCTAssertTrue(g.isIdle)
        try g.set(aoc.uuid, name: "AOC", modeID: 3)
        XCTAssertEqual(idleDuringCG, false, "w trakcie wywołania CoreGraphics restart musi być zablokowany")
        XCTAssertFalse(g.isIdle)
        XCTAssertEqual(g.pendingNames, [aoc.uuid.uppercased(): "AOC"])
        g.keep(aoc.uuid)
        XCTAssertTrue(g.isIdle)
        try g.set(aoc.uuid, name: "AOC", modeID: 4)
        XCTAssertFalse(g.isIdle)
        try g.revert(aoc.uuid)
        XCTAssertTrue(g.isIdle)
    }

    func testFailedOrNoOpModeChangeLeavesNothingPending() {
        let g = modeGuard()
        XCTAssertNoThrow(try g.set(aoc.uuid, name: "AOC", modeID: 1))   // ten sam tryb
        XCTAssertTrue(g.isIdle)
        modes.failSet = true
        XCTAssertThrowsError(try g.set(aoc.uuid, name: "AOC", modeID: 3))
        XCTAssertTrue(g.isIdle)
    }

    // MARK: #3 stary windows.json bez siblings

    func testLegacyWindowsFileWithoutSiblingsIsNotRestored() throws {
        let url = tmp.appendingPathComponent("w.json")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        // Zapis starszej wersji: pierwsze z dwóch okien "Dok" (drugie potem zamknięte), bez pola siblings.
        let old = #"{"\#(lg.uuid)":[{"app":"f","title":"Dok","ordinal":0,"x":100,"y":10,"width":300,"height":300}]}"#
        try Data(old.utf8).write(to: url)
        let wins = MockWindows([WindowInfo(app: "f", title: "Dok", x: 3500, y: 10, width: 600, height: 500, handle: 1)])
        let svc = WindowLayoutService(api: wins, store: WindowStore(url: url))
        XCTAssertEqual(svc.restore(displayUUID: lg.uuid), "Okna: pominięto 1 z zapisu starszej wersji")
        XCTAssertTrue(wins.moves.isEmpty)
        XCTAssertEqual(wins.list[0].x, 3500)
        XCTAssertNil(svc.store.load()[lg.uuid])   // zapis zużyty
    }

    // MARK: #4 odczyt i zapis wejścia po wybudzeniu pod jedną bramką

    func testWakeInputReadAndWriteUnderOneGate() throws {
        let mon = GateTraceMonitor(gate: TracingGate())
        let ctl = DisplayControl(api: api, ddc: GatedProvider(mon), gamma: FakeGamma(), builtin: FakeBuiltin(),
                                 store: LevelStore(url: tmp.appendingPathComponent("levels.json")))
        try ctl.setBrightness(aoc.uuid, level: 0.625)
        ctl.rememberInput(aoc.uuid, code: 16)
        try ctl.reapplyDDC(aoc.uuid, macInput: 16, pcInput: 17)
        let r = try XCTUnwrap(mon.inputReadAt), w = try XCTUnwrap(mon.inputWriteAt)
        XCTAssertEqual(r, w, "bramka monitora zwolniona między odczytem a zapisem wejścia - preset mógłby wejść pomiędzy")
        XCTAssertEqual(mon.inner.values[0x60], 16)
        XCTAssertEqual(mon.gate.depth, 0)
    }

    // MARK: #5 wyciszenie tylko po udanym zapisie

    func testFailedUnmuteKeyKeepsMutedAndNextVolumeRetriesUnmute() throws {
        let prov = FakeProvider(); let mon = FakeMonitor(); prov.monitors[aoc.uuid] = mon
        let c = DisplayControl(api: api, ddc: prov, gamma: FakeGamma(), builtin: FakeBuiltin(),
                               store: LevelStore(url: tmp.appendingPathComponent("levels.json")))
        XCTAssertTrue(try c.toggleMute(aoc.uuid).muted)
        mon.failWrites = true
        let r = try c.toggleMute(aoc.uuid)          // klawisz odciszenia, zapis zawodzi
        XCTAssertNotNil(r.note)
        XCTAssertTrue(r.muted)
        XCTAssertTrue(c.snapshot()[aoc.uuid]!.muted)
        mon.failWrites = false
        mon.writes = []
        let v = try c.setVolume(aoc.uuid, level: 0.5)
        XCTAssertTrue(mon.writes.contains { $0.code == 0x8D && $0.value == 2 }, "zmiana głośności ponawia odciszenie")
        XCTAssertFalse(v.muted)
    }

    func testFailedMuteKeyKeepsUnmuted() throws {
        let prov = FakeProvider(); let mon = FakeMonitor(); prov.monitors[aoc.uuid] = mon
        let c = DisplayControl(api: api, ddc: prov, gamma: FakeGamma(), builtin: FakeBuiltin(),
                               store: LevelStore(url: tmp.appendingPathComponent("levels.json")))
        mon.failWrites = true
        XCTAssertFalse(try c.toggleMute(aoc.uuid).muted)
        // Po nieudanym pierwszym zapisie monitor nie ma jeszcze wpisu w poziomach; brak wpisu = nie wyciszony.
        XCTAssertNotEqual(c.snapshot()[aoc.uuid]?.muted, true)
    }

    // MARK: #6 UUID monitora A jako alias monitora B

    func testUUIDShapedAliasRefusedAndUUIDWinsOverAlias() throws {
        var c = DismenaConfig.default
        let before = c
        XCTAssertThrowsError(try c.setAlias(aoc.uuid, forUUID: lg.uuid))
        XCTAssertThrowsError(try c.setAlias(aoc.uuid.lowercased(), forUUID: lg.uuid))
        XCTAssertEqual(c, before)
        // Stary plik z takim aliasem: walidacja go odrzuca, a UUID i tak wskazuje swój monitor.
        c.aliases[aoc.uuid.lowercased()] = lg.uuid
        XCTAssertThrowsError(try c.validate())
        XCTAssertEqual(try c.resolveUUID(aoc.uuid), aoc.uuid.uppercased())
        let p = try XCTUnwrap(c.preset(named: AutoPreset.toggle.name(uuid: aoc.uuid)))
        XCTAssertEqual(try c.resolveUUID(p.actions[0].display), aoc.uuid.uppercased())
    }

    // MARK: #7 stare nazwy presetów, gdy 0.6 zapisała migrację bez presetAliases

    func testOldPresetNamesWorkInConfigSavedBy06WithoutAliases() throws {
        var c = DismenaConfig.fixture.migrated()
        c.presetAliases = [:]                         // plik zapisany przez 0.6 przed poprawką r1
        c = c.migrated()                              // każde wczytanie pliku przechodzi przez migrated() (r3 #4)
        XCTAssertTrue(c.presets.isEmpty)
        let expect: [(String, AutoPreset)] = [
            ("AOC: odłącz/podłącz", .toggle), ("AOC na komputer PC", .toPC), ("AOC z powrotem na Maca", .toMac),
            ("AOC toggle", .toggle), ("AOC -> PC", .toPC), ("AOC -> Mac", .toMac),
        ]
        for (name, kind) in expect {
            let p = try XCTUnwrap(c.preset(named: name), "stara nazwa \(name)")
            XCTAssertEqual(p, kind.preset(uuid: aoc.uuid))
        }
        // Własny preset o tej nazwie ma pierwszeństwo, a bez aliasu "aoc" stara nazwa nic nie znaczy.
        c.presets = [Preset(name: "AOC toggle", actions: [PresetAction(type: "off", display: "lg")])]
        XCTAssertEqual(c.preset(named: "aoc toggle")?.actions.first?.type, "off")
        var noAoc = DismenaConfig.fixture.migrated()
        noAoc.presetAliases = [:]; noAoc.aliases["aoc"] = nil
        XCTAssertNil(noAoc.migrated().preset(named: "AOC na komputer PC"))
    }
}
