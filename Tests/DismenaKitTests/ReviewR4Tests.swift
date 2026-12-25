import XCTest
@testable import DismenaKit

/// Uwagi wysokie rundy 4 przeglądu (2026-12-20).
final class ReviewR4Tests: XCTestCase {
    let dell = DisplayRow(uuid: "AAAAAAAA-0000-0000-0000-000000000001", id: 7, name: "DELL U2723QE", active: true,
                          width: 2560, height: 1440, x: 0, y: 0, systemName: "DELL U2723QE")
    var api: MockAPI!, modes: MockModes!
    var scheduled: [(after: TimeInterval, work: () -> Void)] = []

    override func setUp() {
        api = MockAPI([mbp, lg, aoc])
        modes = MockModes()
        modes.table[aoc.id] = aocModes(); modes.current[aoc.id] = 1
        scheduled = []
    }

    func modeGuard() -> ModeConfirmGuard {
        ModeConfirmGuard(switcher: ModeSwitcher(api: api, modes: modes), timeout: 15, retryInterval: 5) { [unowned self] a, w in
            self.scheduled.append((a, w))
        }
    }

    /// Odpala zaplanowane do tej pory liczniki (nowe zaplanowane w trakcie czekają na kolejne wywołanie).
    func fireScheduled() {
        let now = scheduled; scheduled = []
        now.forEach { $0.work() }
    }

    // MARK: #1 automatyczne cofnięcie odrzucone przez CoreGraphics

    func testFailedAutoRevertKeepsPendingAndRetries() throws {
        let g = modeGuard()
        var results: [Bool] = []
        g.onAutoRevert = { _, _, r in if case .success = r { results.append(true) } else { results.append(false) } }
        try g.set(aoc.uuid, name: "AOC", modeID: 3)   // np. czarny ekran
        modes.failSet = true                          // CoreGraphics odrzuca cofnięcie
        fireScheduled()
        XCTAssertEqual(results, [false])
        XCTAssertFalse(g.isIdle, "aktualizator nie może zamknąć aplikacji przed udanym cofnięciem")
        XCTAssertEqual(g.pendingNames[aoc.uuid], "AOC")
        XCTAssertEqual(scheduled.map(\.after), [5], "kolejna próba musi być zaplanowana")
        fireScheduled()                               // druga próba też pada
        XCTAssertFalse(g.isIdle)
        XCTAssertEqual(scheduled.count, 1)
        modes.failSet = false
        fireScheduled()                               // trzecia się udaje
        XCTAssertEqual(results, [false, false, true])
        XCTAssertEqual(modes.current[aoc.id], 1)
        XCTAssertTrue(g.isIdle)
        XCTAssertTrue(scheduled.isEmpty, "po udanym cofnięciu nie ma kolejnych prób")
        // Odrzucony tryb nie jest "poprzednim".
        XCTAssertThrowsError(try g.revert(aoc.uuid))
        XCTAssertEqual(modes.current[aoc.id], 1)
    }

    func testManualRetryAfterFailedAutoRevertDoesNotRememberRejectedMode() throws {
        let g = modeGuard()
        try g.set(aoc.uuid, name: "AOC", modeID: 3)
        modes.failSet = true
        fireScheduled()                               // automatyczne cofnięcie pada
        modes.failSet = false
        try g.revert(aoc.uuid)                        // użytkownik ponawia z menu na drugim monitorze
        XCTAssertEqual(modes.current[aoc.id], 1)
        XCTAssertTrue(g.isIdle)
        let calls = modes.setCalls.count
        XCTAssertThrowsError(try g.revert(aoc.uuid), "odrzucony tryb nie może wrócić bez licznika")
        XCTAssertEqual(modes.setCalls.count, calls)
        XCTAssertEqual(modes.current[aoc.id], 1)
        fireScheduled()                               // zaplanowana próba po udanym ręcznym cofnięciu nic nie robi
        XCTAssertEqual(modes.setCalls.count, calls)
    }

    func testFailedManualRevertDuringCountdownKeepsCountdown() throws {
        let g = modeGuard()
        try g.set(aoc.uuid, name: "AOC", modeID: 3)
        modes.failSet = true
        XCTAssertThrowsError(try g.revert(aoc.uuid))  // "Wróć" w trakcie odliczania pada
        XCTAssertFalse(g.isIdle, "licznik nadal obowiązuje")
        modes.failSet = false
        fireScheduled()                               // licznik cofa
        XCTAssertEqual(modes.current[aoc.id], 1)
        XCTAssertTrue(g.isIdle)
        XCTAssertThrowsError(try g.revert(aoc.uuid))  // bez drogi "w przód" do odrzuconego trybu
        XCTAssertEqual(modes.current[aoc.id], 1)
    }

    func testKeepDuringRetriesStopsThem() throws {
        let g = modeGuard()
        try g.set(aoc.uuid, name: "AOC", modeID: 3)
        modes.failSet = true
        fireScheduled()
        g.keep(aoc.uuid)                              // użytkownik widzi obraz i zachowuje tryb
        XCTAssertTrue(g.isIdle)
        let calls = modes.setCalls.count
        fireScheduled()
        XCTAssertEqual(modes.setCalls.count, calls)
    }

    // MARK: #2 wejście Maca tylko po potwierdzeniu

    func testFirstConnectReadIsNotMacInputWithoutConfirmation() throws {
        var c = DismenaConfig.default
        c.monitorInputs[dell.uuid] = MonitorInputs(pc: 18)   // drugi komputer na HDMI2
        // Monitor pokazuje w chwili podłączenia HDMI1 (nie Maca na DP1), a macOS i tak go widzi.
        XCTAssertTrue(c.learnMacInputs([dell.uuid: 17]))
        XCTAssertNil(c.inputs(for: dell.uuid).mac)
        XCTAssertEqual(c.monitorInputs[dell.uuid]?.macDetected, 17)
        XCTAssertNil(try c.inputCode("mac", display: dell.uuid), "bez potwierdzenia wejście Maca jest nieznane")
        XCTAssertEqual(c.needsMacInput(rows: [dell]), [dell.uuid])
        XCTAssertFalse(c.learnMacInputs([dell.uuid: 17]), "ten sam odczyt nic nie zmienia")
        XCTAssertTrue(c.learnMacInputs([dell.uuid: 15]), "nowszy odczyt zastępuje wykryte")
        XCTAssertEqual(c.monitorInputs[dell.uuid]?.macDetected, 15)
        XCTAssertNoThrow(try c.validate())
    }

    func testBackToMacRefusedUntilUserConfirms() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-r4-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        var c = DismenaConfig.fixture.migrated()
        c.monitorInputs[aoc.uuid]?.mac = nil
        XCTAssertTrue(c.learnMacInputs([aoc.uuid: 18]))   // fixture: drugi komputer na 17
        let prov = PresetTests.MockProvider()
        func runner(_ cfg: DismenaConfig) -> PresetRunner {
            PresetRunner(manager: DisplayManager(api: MockAPI([lg, aoc]), store: StateStore(url: tmp.appendingPathComponent("s.json")),
                                                 config: cfg, sleep: { _ in }), ddc: prov)
        }
        _ = try? runner(c).run(preset: AutoPreset.toMac.name(uuid: aoc.uuid))   // wynik bez wejścia: znane ograniczenie (PresetRunner)
        XCTAssertTrue(prov.transport.written.isEmpty, "niepotwierdzone wejście nie może zostać ustawione")
        XCTAssertTrue(c.confirmMacInput(aoc.uuid))
        XCTAssertNil(c.monitorInputs[aoc.uuid]?.macDetected)
        try runner(c).run(preset: AutoPreset.toMac.name(uuid: aoc.uuid))
        XCTAssertEqual(prov.transport.written.last?[4], 18)
    }

    func testConfirmRefusesSecondComputerInputAndMissingDetection() {
        var c = DismenaConfig.default
        XCTAssertFalse(c.confirmMacInput(dell.uuid))
        c.monitorInputs[dell.uuid] = MonitorInputs(pc: 17, macDetected: 17)
        XCTAssertFalse(c.confirmMacInput(dell.uuid))
        XCTAssertNil(c.inputs(for: dell.uuid).mac)
    }

    func testOldConfigWithoutDetectedFieldStillDecodes() throws {
        let json = #"{"aliases": {}, "inputs": {}, "presets": [], "hotkeys": [], "monitorInputs": {"\#(dell.uuid)": {"mac": 15, "pc": 17}}}"#
        let c = try JSONDecoder().decode(DismenaConfig.self, from: Data(json.utf8))
        XCTAssertEqual(c.inputs(for: dell.uuid), MonitorInputs(mac: 15, pc: 17))
    }
}
