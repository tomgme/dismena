import XCTest
@testable import DismenaKit

/// Blokada międzyprocesowa w pamięci: to, co "inny proces" chciał zrobić w czasie blokady, dzieje się po jej zwolnieniu.
final class FakeInterProcessLock: InterProcessLock {
    private(set) var held = false
    var afterRelease: [() -> Void] = []
    func withLock<T>(_ body: () throws -> T) throws -> T {
        held = true
        defer {
            held = false
            let later = afterRelease; afterRelease = []
            later.forEach { $0() }
        }
        return try body()
    }
}

/// Monitor, który zaraz po pierwszym odczycie wejścia przełączany jest na PC przez osobny proces (`dismena input ... tgpc`).
/// Ten proces czeka, jeśli blokada międzyprocesowa jest zajęta.
final class RacingInputMonitor: DDCTransport {
    let inner = FakeMonitor(values: [0x10: 50, 0x60: 15], maxes: [0x10: 100, 0x60: 255])
    let lock: FakeInterProcessLock
    let pcInput: UInt16
    var inputReadLocked: Bool?, inputWriteLocked: Bool?
    private var raced = false
    private var lastRequest: UInt8 = 0
    init(lock: FakeInterProcessLock, pcInput: UInt16) { self.lock = lock; self.pcInput = pcInput }
    func write(_ b: [UInt8]) throws {
        if b[0] == 0x84, b[2] == 0x60 { inputWriteLocked = lock.held } else if b[0] != 0x84 { lastRequest = b[2] }
        try inner.write(b)
    }
    func read(count: Int) throws -> [UInt8] {
        let r = try inner.read(count: count)
        if lastRequest == 0x60 && !raced {
            raced = true
            inputReadLocked = lock.held
            let other = { [inner, pcInput] in inner.values[0x60] = pcInput }
            if lock.held { lock.afterRelease.append(other) } else { other() }
        }
        return r
    }
}

final class RacingProvider: DDCProvider {
    let mon: RacingInputMonitor
    init(_ m: RacingInputMonitor) { mon = m }
    func controller(forUUID uuid: String) throws -> DDCController { DDCController(transport: mon, sleep: { _ in }) }
}

/// Uwagi rundy 3 przeglądu (2026-12-20).
final class ReviewR3Tests: XCTestCase {
    var tmp: URL!
    var api: MockAPI!, modes: MockModes!
    var scheduled: [() -> Void] = []

    override func setUp() {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-r3-\(UUID().uuidString)")
        api = MockAPI([mbp, lg, aoc])
        modes = MockModes()
        modes.table[aoc.id] = aocModes(); modes.current[aoc.id] = 1
        scheduled = []
    }
    override func tearDown() { try? FileManager.default.removeItem(at: tmp) }

    func modeGuard() -> ModeConfirmGuard {
        ModeConfirmGuard(switcher: ModeSwitcher(api: api, modes: modes)) { [unowned self] _, w in self.scheduled.append(w) }
    }

    // MARK: #1 tryb odrzucony przez licznik nie wraca przez "Wróć do poprzedniego trybu"

    func testAutoRevertedModeCannotBeReenabledByRevert() throws {
        let g = modeGuard()
        try g.set(aoc.uuid, name: "AOC", modeID: 3)   // np. czarny ekran
        scheduled.forEach { $0() }                    // licznik upływa bez "Zachowaj"
        XCTAssertEqual(modes.current[aoc.id], 1)
        XCTAssertTrue(g.isIdle)
        let calls = modes.setCalls.count
        XCTAssertThrowsError(try g.revert(aoc.uuid)) { XCTAssertTrue("\($0)".contains("poprzedni")) }
        XCTAssertEqual(modes.setCalls.count, calls, "odrzucony tryb nie może zostać włączony bez licznika")
        XCTAssertEqual(modes.current[aoc.id], 1)
    }

    func testMenuRevertDuringCountdownAlsoDropsRejectedMode() throws {
        let g = modeGuard()
        try g.set(aoc.uuid, name: "AOC", modeID: 3)
        try g.revert(aoc.uuid)                        // "Wróć" w trakcie odliczania = odrzucenie
        XCTAssertEqual(modes.current[aoc.id], 1)
        XCTAssertThrowsError(try g.revert(aoc.uuid))
        XCTAssertEqual(modes.current[aoc.id], 1)
    }

    func testConfirmedModeStillTogglesWithRevert() throws {
        let g = modeGuard()
        try g.set(aoc.uuid, name: "AOC", modeID: 3)
        g.keep(aoc.uuid)                              // tryb potwierdzony: wolno do niego wrócić
        try g.revert(aoc.uuid)
        XCTAssertEqual(modes.current[aoc.id], 1)
        try g.revert(aoc.uuid)
        XCTAssertEqual(modes.current[aoc.id], 3)
    }

    // MARK: #2 "z powrotem na Maca", gdy macOS dalej widzi monitor przełączony na PC przyciskiem

    func makeRunner(_ api: MockAPI) -> (PresetRunner, PresetTests.MockProvider) {
        let prov = PresetTests.MockProvider()
        let m = DisplayManager(api: api, store: StateStore(url: tmp.appendingPathComponent("s.json")),
                               config: DismenaConfig.fixture.migrated(), sleep: { _ in })
        return (PresetRunner(manager: m, ddc: prov), prov)
    }

    func testBackToMacSwitchesInputWhenMonitorStillConnected() throws {
        let api = MockAPI([lg, aoc])                  // AOC na PC przyciskiem, ale nadal podłączony dla macOS
        let (r, prov) = makeRunner(api)
        try r.run(preset: AutoPreset.toMac.name(uuid: aoc.uuid))
        XCTAssertEqual(prov.transport.written.count, 1, "wejście musi zostać przełączone")
        XCTAssertEqual(prov.transport.written.first?[4], 16)   // wejście Maca z fixture
        XCTAssertTrue(api.calls.isEmpty, "podłączonego monitora nie włączamy")
        // Stara nazwa z 0.5 prowadzi do tej samej akcji.
        try r.run(preset: DismenaConfig.toMacName)
        XCTAssertEqual(prov.transport.written.count, 2)
    }

    func testBackToMacStillTurnsOnDisabledMonitor() throws {
        let api = MockAPI([lg, aoc])
        let (r, prov) = makeRunner(api)
        try r.manager.off("aoc")
        try r.run(preset: AutoPreset.toMac.name(uuid: aoc.uuid))
        XCTAssertEqual(api.displays.count, 2)
        XCTAssertEqual(prov.transport.written.last?[4], 16)
    }

    func testEnsureOnPassesFuseForConnectedMonitorButOnDoesNot() throws {
        let (r, _) = makeRunner(MockAPI([lg, aoc]))
        XCTAssertNoThrow(try r.manager.simulateFuse([(display: aoc.uuid, kind: "ensure-on"), (display: aoc.uuid, kind: "input")]))
        XCTAssertThrowsError(try r.manager.simulateFuse([(display: aoc.uuid, kind: "on")]))
    }

    // MARK: #3 osobny proces `dismena input ... tgpc` po wybudzeniu

    func testWakeInputReadAndWriteUnderInterProcessLock() throws {
        let lock = FakeInterProcessLock()
        let mon = RacingInputMonitor(lock: lock, pcInput: 17)
        let ctl = DisplayControl(api: api, ddc: RacingProvider(mon), gamma: FakeGamma(), builtin: FakeBuiltin(),
                                 store: LevelStore(url: tmp.appendingPathComponent("levels.json")))
        ctl.inputLock = lock
        try ctl.setBrightness(aoc.uuid, level: 0.625)
        ctl.rememberInput(aoc.uuid, code: 16)
        try ctl.reapplyDDC(aoc.uuid, macInput: 16, pcInput: 17)   // monitor na wejściu 15: ani Mac, ani PC
        XCTAssertEqual(mon.inputReadLocked, true)
        XCTAssertEqual(mon.inputWriteLocked, true)
        XCTAssertEqual(mon.inner.values[0x60], 17, "wybór PC z osobnego procesu nie może zostać nadpisany wejściem Maca")
        XCTAssertFalse(lock.held)
    }

    func testWithoutInterProcessLockTheRaceIsReal() throws {
        // Kontrola testu: bez blokady ten sam przebieg kończy się wejściem Maca (to był błąd z przeglądu).
        let lock = FakeInterProcessLock()
        let mon = RacingInputMonitor(lock: lock, pcInput: 17)
        let ctl = DisplayControl(api: api, ddc: RacingProvider(mon), gamma: FakeGamma(), builtin: FakeBuiltin(),
                                 store: LevelStore(url: tmp.appendingPathComponent("levels.json")))
        try ctl.setBrightness(aoc.uuid, level: 0.625)
        ctl.rememberInput(aoc.uuid, code: 16)
        try ctl.reapplyDDC(aoc.uuid, macInput: 16, pcInput: 17)
        XCTAssertEqual(mon.inner.values[0x60], 16)
    }

    func testStateStoreIsTheInterProcessLock() throws {
        let store = StateStore(url: tmp.appendingPathComponent("state.json"))
        let lock: InterProcessLock = store
        XCTAssertEqual(try lock.withLock { 7 }, 7)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tmp.appendingPathComponent("state.json.lock").path))
    }

    // MARK: #4 stara nazwa presetu nie podąża za aliasem przeniesionym na inny monitor

    func testOldPresetNameStaysOnOriginalMonitorAfterAliasMoves() throws {
        var c = DismenaConfig.fixture.migrated()
        c.presetAliases = [:]                         // plik zapisany przez 0.6 bez presetAliases
        c = c.migrated()                              // wczytanie
        try c.setAlias("stary", forUUID: aoc.uuid)    // zmiana aliasu A
        try c.setAlias("aoc", forUUID: lg.uuid)       // "aoc" teraz na B
        XCTAssertNoThrow(try c.validate())
        let loaded = try JSONDecoder().decode(DismenaConfig.self, from: JSONEncoder().encode(c)).migrated()   // zapis + odczyt
        for name in ["AOC toggle", "AOC: odłącz/podłącz", "AOC -> PC", "AOC z powrotem na Maca"] {
            let p = try XCTUnwrap(loaded.preset(named: name), name)
            XCTAssertEqual(p.actions.first?.display, aoc.uuid.uppercased(), "\(name) nie może dotyczyć monitora B")
        }
    }

    func testPinningKeepsExistingPresetAliases() throws {
        var c = DismenaConfig.fixture.migrated()
        c.presetAliases["aoc toggle"] = AutoPreset.toPC.name(uuid: lg.uuid)   // wpis użytkownika
        let again = c.migrated()
        XCTAssertEqual(again.presetAliases["aoc toggle"], AutoPreset.toPC.name(uuid: lg.uuid))
        XCTAssertEqual(again, again.migrated())
    }

    // MARK: #5 okno o tym samym tytule otwarte po zamknięciu zapisanego

    func testReopenedWindowWithSameTitleIsNotMoved() throws {
        let wins = MockWindows([WindowInfo(app: "f", title: "Dok", x: 100, y: 10, width: 300, height: 300, handle: 1)])
        let svc = WindowLayoutService(api: wins, store: WindowStore(url: tmp.appendingPathComponent("w.json")))
        XCTAssertNil(svc.capture(display: lg))
        XCTAssertEqual(svc.store.load()[lg.uuid]?.map(\.windowID), [1])
        // Zapisane okno zamknięte, nowe okno tej aplikacji ma ten sam tytuł (inny numer systemowy).
        wins.list = [WindowInfo(app: "f", title: "Dok", x: 3500, y: 10, width: 600, height: 500, handle: 2)]
        XCTAssertEqual(svc.restore(displayUUID: lg.uuid), "Okna: pominięto 1, bo nie ma pewności, że to te same okna")
        XCTAssertTrue(wins.moves.isEmpty)
        XCTAssertEqual(wins.list[0].x, 3500)
    }

    func testWindowWithoutSystemNumberIsNotMoved() throws {
        let wins = MockWindows([WindowInfo(app: "f", title: "Dok", x: 100, y: 10, width: 300, height: 300, handle: 1)])
        wins.noWindowIDs = true
        let svc = WindowLayoutService(api: wins, store: WindowStore(url: tmp.appendingPathComponent("w.json")))
        XCTAssertNil(svc.capture(display: lg))
        wins.list[0].x = 3500
        XCTAssertEqual(svc.restore(displayUUID: lg.uuid), "Okna: pominięto 1, bo nie ma pewności, że to te same okna")
        XCTAssertTrue(wins.moves.isEmpty)
    }

    // MARK: #6 zapis Ustawień nie cofa blokady uśpienia włączonej w panelu

    func testSettingsSaveKeepsSleepBlockEnabledInPanel() throws {
        let base = DismenaConfig.fixture.migrated()   // Ustawienia otwarte
        var draft = base
        draft.names[aoc.uuid.uppercased()] = "Biurko" // zmiana nazwy w Ustawieniach
        var current = base
        current.preventSleep = true                   // panel: blokada uśpienia włączona
        let merged = try DismenaConfig.merge(draft: draft, base: base, current: current)
        XCTAssertTrue(merged.preventSleep)
        XCTAssertEqual(merged.names[aoc.uuid.uppercased()], "Biurko")
    }

    func testSettingsSaveAppliesFieldsChangedInDraft() throws {
        var base = DismenaConfig.fixture.migrated()
        base.names[aoc.uuid.uppercased()] = "Stara"
        var draft = base
        draft.preventSleep = true
        draft.names = [:]                             // usunięcie nazwy też jest zmianą
        var current = base
        current.syncBrightness = true
        let merged = try DismenaConfig.merge(draft: draft, base: base, current: current)
        XCTAssertTrue(merged.preventSleep)
        XCTAssertTrue(merged.syncBrightness)
        XCTAssertTrue(merged.names.isEmpty)
        XCTAssertEqual(try DismenaConfig.merge(draft: base, base: base, current: current), current)
    }
}
