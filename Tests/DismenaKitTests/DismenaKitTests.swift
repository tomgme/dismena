import XCTest
@testable import DismenaKit

final class MockAPI: DisplayAPI {
    var displays: [DisplayInfo]
    var calls: [(String, UInt32, Bool, ConfigOption)] = []
    var originCalls: [(UInt32, Int, Int, ConfigOption)] = []
    var failEnable = false
    /// Ekrany fizycznie odłączone: setEnabled(true) przechodzi, ale ekran nie wraca na listę.
    var unplugged: Set<UInt32> = []
    var failOrigin = false
    /// Po włączeniu ekran wraca pod innym origin (symulacja zgubionego układu).
    var returnOrigin: (Int, Int)?
    private var offScreen: [UInt32: DisplayInfo] = [:]

    init(_ d: [DisplayInfo]) { displays = d }

    var asleepIDs: Set<UInt32> = []
    func activeDisplays() -> [DisplayInfo] { displays.filter { !asleepIDs.contains($0.id) } }
    func onlineDisplays() -> [DisplayInfo] { displays }

    func setEnabled(id: UInt32, enabled: Bool, option: ConfigOption) throws {
        calls.append(("enabled", id, enabled, option))
        if failEnable { throw DismenaError.cgError("mock", 1) }
        if !enabled, let i = displays.firstIndex(where: { $0.id == id }) {
            offScreen[id] = displays.remove(at: i)
        } else if enabled, unplugged.contains(id) {
            return
        } else if enabled, var d = offScreen.removeValue(forKey: id) {
            if let o = returnOrigin { d.x = o.0; d.y = o.1 }
            displays.append(d)
        }
    }

    func setOrigin(id: UInt32, x: Int, y: Int, option: ConfigOption) throws {
        originCalls.append((id, x, y, option))
        if failOrigin { throw DismenaError.cgError("mock-origin", 1) }
        if let i = displays.firstIndex(where: { $0.id == id }) { displays[i].x = x; displays[i].y = y }
    }
}

let lg = DisplayInfo(id: 4, uuid: DismenaConfig.lgUUID, name: "LG UltraFine", x: 0, y: 0, width: 3360, height: 1890)
let aoc = DisplayInfo(id: 2, uuid: DismenaConfig.aocUUID, name: "U27G3X", x: 3360, y: 0, width: 3360, height: 1890)

final class StateAndFuseTests: XCTestCase {
    var tmp: URL!
    override func setUp() {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-test-\(UUID().uuidString)")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: tmp) }

    func make(_ api: MockAPI) -> (DisplayManager, StateStore) {
        let store = StateStore(url: tmp.appendingPathComponent("state.json"))
        return (DisplayManager(api: api, store: store, config: .fixture, sleep: { _ in }, reappearTimeout: 2), store)
    }

    func testOffSavesIDAndLayoutAndUsesForSession() throws {
        let api = MockAPI([lg, aoc]); let (m, store) = make(api)
        try m.off("aoc")
        XCTAssertEqual(api.displays.map(\.id), [4])
        XCTAssertEqual(api.calls.count, 1)
        XCTAssertEqual(api.calls[0].3, .forSession)
        XCTAssertFalse(api.calls[0].2)
        let s = store.load()
        XCTAssertEqual(s.disabled.first?.displayID, 2)
        XCTAssertEqual(s.disabled.first?.x, 3360)
        XCTAssertEqual(s.layoutBeforeOff.count, 2)
    }

    func testListShowsDisabledFromState() throws {
        let api = MockAPI([lg, aoc]); let (m, _) = make(api)
        try m.off("aoc")
        let rows = m.list()
        XCTAssertEqual(rows.map(\.active), [true, false])
        XCTAssertEqual(rows[1].alias, "aoc")
        XCTAssertEqual(rows[1].id, 2)
    }

    func testSleepingDisplayIsListedAsAsleepNotDisabled() throws {
        let api = MockAPI([lg]); api.asleepIDs = [4]; let (m, _) = make(api)
        let rows = m.list()
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows[0].active); XCTAssertTrue(rows[0].asleep)
        // uśpiony jedyny ekran: nie wolno go wyłączyć ani uznać za "do włączenia"
        XCTAssertThrowsError(try m.off("lg"))
        XCTAssertTrue(try m.isActive("lg"))
    }

    func testConcurrentOffsCannotBypassFuse() throws {
        let api = MockAPI([lg, aoc]); let (m, _) = make(api)
        var results: [Bool] = [false, false]
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 2) { i in
            let ok = (try? m.off(i == 0 ? "aoc" : "lg")) != nil
            lock.lock(); results[i] = ok; lock.unlock()
        }
        XCTAssertEqual(results.filter { $0 }.count, 1)
        XCTAssertEqual(api.displays.count, 1)
    }

    func testCorruptStateBlocksOffAndIsNotOverwritten() throws {
        let api = MockAPI([lg, aoc]); let (m, store) = make(api)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try Data("{nie json".utf8).write(to: store.url)
        XCTAssertThrowsError(try m.off("aoc"))
        XCTAssertTrue(api.calls.isEmpty)
        XCTAssertEqual(try String(contentsOf: store.url, encoding: .utf8), "{nie json")
    }

    func testOriginFailureAfterOnStillClearsState() throws {
        let api = MockAPI([lg, aoc]); let (m, store) = make(api)
        try m.off("aoc")
        api.returnOrigin = (0, 1000); api.failOrigin = true
        try m.on("aoc")
        XCTAssertTrue(store.load().disabled.isEmpty)
        XCTAssertEqual(api.displays.count, 2)
    }

    func testRealAPIRejectsOutOfRangeOrigin() {
        XCTAssertThrowsError(try CGDisplayAPI().setOrigin(id: 1, x: Int(Int32.max) + 1, y: 0, option: .forSession))
    }

    func testOnUsesSavedIDAndRestoresOrigin() throws {
        let api = MockAPI([lg, aoc]); let (m, store) = make(api)
        try m.off("aoc")
        api.returnOrigin = (0, 1000)
        try m.on("aoc")
        XCTAssertEqual(api.calls.last?.1, 2)
        XCTAssertEqual(api.calls.last?.2, true)
        XCTAssertEqual(api.calls.last?.3, .forSession)
        XCTAssertEqual(api.originCalls.count, 1)
        XCTAssertEqual(api.originCalls[0].1, 3360)
        XCTAssertEqual(api.originCalls[0].3, .forSession)
        XCTAssertTrue(store.load().disabled.isEmpty)
        XCTAssertEqual(Set(api.displays.map(\.id)), [2, 4])
    }

    func testFuseRefusesLastDisplay() throws {
        let api = MockAPI([aoc]); let (m, store) = make(api)
        XCTAssertThrowsError(try m.off("aoc")) { XCTAssertEqual($0 as? DismenaError, .wouldLeaveNoDisplay) }
        XCTAssertTrue(api.calls.isEmpty)
        XCTAssertTrue(store.load().disabled.isEmpty)
    }

    func testFuseSecondOffAfterFirstRefused() throws {
        let api = MockAPI([lg, aoc]); let (m, _) = make(api)
        try m.off("aoc")
        XCTAssertThrowsError(try m.off("lg")) { XCTAssertEqual($0 as? DismenaError, .wouldLeaveNoDisplay) }
        XCTAssertEqual(api.displays.map(\.id), [4])
    }

    func testFailedOffLeavesNoState() throws {
        let api = MockAPI([lg, aoc]); api.failEnable = true; let (m, store) = make(api)
        XCTAssertThrowsError(try m.off("aoc"))
        XCTAssertTrue(store.load().disabled.isEmpty)
    }

    func testOnWithoutStateFails() throws {
        let api = MockAPI([lg]); let (m, _) = make(api)
        XCTAssertThrowsError(try m.on("aoc")) { XCTAssertEqual($0 as? DismenaError, .noSavedState("aoc")) }
    }

    func testOnAlreadyActiveRefused() throws {
        let api = MockAPI([lg, aoc]); let (m, _) = make(api)
        XCTAssertThrowsError(try m.on("aoc")) { XCTAssertEqual($0 as? DismenaError, .notDisabled("aoc")) }
        XCTAssertTrue(api.calls.isEmpty)
    }

    func testToggleRoundTrip() throws {
        let api = MockAPI([lg, aoc]); let (m, _) = make(api)
        try m.toggle("aoc"); XCTAssertEqual(api.displays.count, 1)
        try m.toggle("aoc"); XCTAssertEqual(api.displays.count, 2)
    }

    func testUnknownAliasAndUUIDResolution() throws {
        let api = MockAPI([lg, aoc]); let (m, _) = make(api)
        XCTAssertThrowsError(try m.off("nic"))
        try m.off(DismenaConfig.aocUUID.lowercased())
        XCTAssertEqual(api.displays.map(\.id), [4])
    }

    func testNeverRequestsPermanentOption() throws {
        let api = MockAPI([lg, aoc]); let (m, _) = make(api)
        try m.off("aoc"); try m.on("aoc")
        XCTAssertFalse(api.calls.contains { $0.3 == .permanently })
        XCTAssertFalse(api.originCalls.contains { $0.3 == .permanently })
    }

    func testRealAPIRefusesPermanent() {
        XCTAssertThrowsError(try CGDisplayAPI().setEnabled(id: 1, enabled: false, option: .permanently)) {
            XCTAssertEqual($0 as? DismenaError, .permanentRefused)
        }
    }
}

final class DDCTests: XCTestCase {
    func testSetInputPacketAndChecksum() throws {
        // body 84 03 60 00 10; suma = 6E ^ 51 ^ body
        let p = try DDCPacket.setVCP(0x60, value: 16)
        XCTAssertEqual(Array(p.prefix(5)), [0x84, 0x03, 0x60, 0x00, 0x10])
        XCTAssertEqual(p[5], 0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x60 ^ 0x00 ^ 0x10)
    }

    func testStandbyPowerCodesForbidden() {
        XCTAssertThrowsError(try DDCPacket.setVCP(0xD6, value: 5)) { XCTAssertEqual($0 as? DismenaError, .forbiddenVCP(0xD6)) }
        XCTAssertThrowsError(try DDCPacket.getVCP(0xD6))
        XCTAssertThrowsError(try DDCPacket.setVCP(0x12, value: 50))   // kontrast: nadal poza allowlistą (jasność 0x10 weszła w B3)
    }

    func testParseReply() throws {
        let r = DDCPacket.makeReply(code: 0x60, max: 18, current: 16)
        // suma: 0x50 ^ 6E ^ 88 ^ 02 ^ 00 ^ 60 ^ 00 ^ 00 ^ 12 ^ 00 ^ 10
        XCTAssertEqual(r, [0x6E, 0x88, 0x02, 0x00, 0x60, 0x00, 0x00, 0x12, 0x00, 0x10, 0x6E ^ 0x50 ^ 0x88 ^ 0x02 ^ 0x60 ^ 0x12 ^ 0x10])
        XCTAssertEqual(try DDCPacket.parseReply(r, expecting: 0x60), DDCPacket.Reply(current: 16, max: 18))
        XCTAssertThrowsError(try DDCPacket.parseReply(r, expecting: 0x10))
        // każda zmiana ramki = odrzucenie, a komunikat niesie surowe bajty
        for (i, v) in [(0, UInt8(0x6F)), (1, 0x87), (2, 0x03), (3, 0x01), (4, 0x61), (9, 0x11), (10, 0x00)] {
            var bad = r; bad[i] = v
            XCTAssertThrowsError(try DDCPacket.parseReply(bad, expecting: 0x60), "bajt \(i)") {
                XCTAssertTrue(($0 as? DismenaError).map { "\($0)".contains("bajty:") || $0.description.contains("bajty:") } ?? false)
            }
        }
        XCTAssertThrowsError(try DDCPacket.parseReply(Array(r.prefix(10)), expecting: 0x60))
        XCTAssertThrowsError(try DDCPacket.parseReply([], expecting: 0x60)) {
            XCTAssertTrue(($0 as? DismenaError)?.description.contains("(pusta)") ?? false)
        }
    }

    func testEDIDMatcher() {
        XCTAssertTrue(EDIDMatcher.matches(edidUUID: "05E3-2D4C-0000", vendor: 0x05E3, model: 0x4C2D))
        XCTAssertFalse(EDIDMatcher.matches(edidUUID: "05E3-4C2D-0000", vendor: 0x05E3, model: 0x4C2D))
        // modele 0x2711 i 0x1127 tego samego producenta nie mogą się mylić
        XCTAssertTrue(EDIDMatcher.matches(edidUUID: "05E3-1127-0000", vendor: 0x05E3, model: 0x2711))
        XCTAssertFalse(EDIDMatcher.matches(edidUUID: "05E3-1127-0000", vendor: 0x05E3, model: 0x1127))
        XCTAssertFalse(EDIDMatcher.matches(edidUUID: "05E4-4C2D-0000", vendor: 0x05E3, model: 0x4C2D))
        XCTAssertFalse(EDIDMatcher.matches(edidUUID: "", vendor: 1, model: 1))
        XCTAssertFalse(EDIDMatcher.matches(edidUUID: "05E3-2D4C-0000", vendor: 0x1_05E3, model: 0x4C2D))
        XCTAssertFalse(EDIDMatcher.matches(edidUUID: "05E3-2D4C-0000", vendor: 0x05E3, model: 0x1_4C2D))
    }


    final class MockTransport: DDCTransport {
        var written: [[UInt8]] = []
        var failures = 0
        func write(_ bytes: [UInt8]) throws {
            if failures > 0 { failures -= 1; throw DismenaError.ddcFailure("x") }
            written.append(bytes)
        }
        func read(count: Int) throws -> [UInt8] {
            DDCPacket.makeReply(code: 0x60, max: 18, current: 15)
        }
    }

    /// Odpowiedzi z kolejki; po wyczerpaniu zwraca ostatnią. Zapisuje czasy snu.
    final class ScriptedTransport: DDCTransport {
        var replies: [[UInt8]]
        var writes = 0, reads = 0
        init(_ replies: [[UInt8]]) { self.replies = replies }
        func write(_ bytes: [UInt8]) throws { writes += 1 }
        func read(count: Int) throws -> [UInt8] {
            reads += 1
            return replies.count > 1 ? replies.removeFirst() : (replies.first ?? [])
        }
    }

    func testGetInputRetriesAfterGarbageThenSucceeds() throws {
        let good = DDCPacket.makeReply(code: 0x60, max: 18, current: 15)
        let t = ScriptedTransport([[], [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0], good])
        var sleeps: [TimeInterval] = []
        let c = DDCController(transport: t, sleep: { sleeps.append($0) })
        XCTAssertEqual(try c.getInput(), 15)
        XCTAssertEqual(t.writes, 3)                       // zapytanie ponawiane przy każdej próbie
        XCTAssertTrue(sleeps.allSatisfy { $0 == 0.05 })   // domyślnie 50 ms jak w m1ddc
        XCTAssertGreaterThanOrEqual(sleeps.count, 3)
    }

    /// Magistrala jednego monitora: odpowiedź dotyczy ostatniego zapytania, jak w prawdziwym DDC.
    final class BusTransport: DDCTransport {
        private var last: UInt8 = 0
        func write(_ b: [UInt8]) throws {
            if b[0] != 0x84 { last = b[2] }
            Thread.sleep(forTimeInterval: 0.001)
        }
        func read(count: Int) throws -> [UInt8] {
            Thread.sleep(forTimeInterval: 0.001)
            return DDCPacket.makeReply(code: last, max: 100, current: UInt16(last))
        }
    }

    /// równoległe odczyty różnych kodów VCP z różnych wątków (kolejki) do tego samego monitora
    /// nie mogą się przeplatać - każdy dostaje odpowiedź na własne zapytanie.
    func testConcurrentReadsToSameMonitorAreSerialized() {
        let bus = BusTransport()
        let uuid = "GATE-TEST-\(UUID().uuidString)"
        func make() -> DDCController {
            let c = DDCController(transport: bus, readWait: 0.002, readAttempts: 1, sleep: { Thread.sleep(forTimeInterval: $0) })
            c.gate = DDCGates.gate(for: uuid)   // tak robi SystemDDCProvider
            return c
        }
        let a = make(), b = make()
        let failures = NSLock(); var bad = 0
        DispatchQueue.concurrentPerform(iterations: 200) { i in
            let code: UInt8 = i % 2 == 0 ? 0x60 : 0x10
            do {
                let r = try (i % 4 < 2 ? a : b).read(code)
                if r.current != UInt16(code) { failures.lock(); bad += 1; failures.unlock() }
            } catch { failures.lock(); bad += 1; failures.unlock() }
        }
        XCTAssertEqual(bad, 0)
    }

    func testGateIsSharedPerUUIDCaseInsensitive() {
        XCTAssertTrue(DDCGates.gate(for: "abc") === DDCGates.gate(for: "ABC"))
        XCTAssertFalse(DDCGates.gate(for: "abc") === DDCGates.gate(for: "abd"))
    }

    func testGetInputGivesRawBytesAfterAllAttempts() {
        let junk: [UInt8] = [0x01, 0x02, 0x03]
        let t = ScriptedTransport([junk])
        XCTAssertThrowsError(try DDCController(transport: t, sleep: { _ in }).getInput()) {
            let m = ($0 as? DismenaError)?.description ?? ""
            XCTAssertTrue(m.contains("01 02 03"), m)
            XCTAssertTrue(m.contains("po 4 próbach"), m)
        }
        XCTAssertEqual(t.writes, 4)
    }

    func testGetInputRejectsBadChecksum() {
        var r = DDCPacket.makeReply(code: 0x60, max: 18, current: 15); r[10] ^= 0xFF
        XCTAssertThrowsError(try DDCController(transport: ScriptedTransport([r]), readAttempts: 2, sleep: { _ in }).getInput())
    }

    func testControllerSetAndRetry() throws {
        let t = MockTransport(); t.failures = 1
        try DDCController(transport: t, sleep: { _ in }).setInput(16)
        XCTAssertEqual(t.written.count, 1)
        t.failures = 2
        XCTAssertThrowsError(try DDCController(transport: t, sleep: { _ in }).setInput(16))
    }

    func testControllerGet() throws {
        XCTAssertEqual(try DDCController(transport: MockTransport(), sleep: { _ in }).getInput(), 15)
    }
}

final class PresetTests: XCTestCase {
    final class MockProvider: DDCProvider {
        var transport = DDCTests.MockTransport()
        var asked: [String] = []
        func controller(forUUID uuid: String) throws -> DDCController {
            asked.append(uuid); return DDCController(transport: transport, sleep: { _ in })
        }
    }

    func testPresetPcSkipsDDCWhenTgpcUnsetButStillTurnsOff() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-t-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        var cfg = DismenaConfig.fixture; cfg.inputs["tgpc"] = .some(nil)
        let api = MockAPI([lg, aoc]); let prov = MockProvider()
        let m = DisplayManager(api: api, store: StateStore(url: tmp.appendingPathComponent("s.json")),
                               config: cfg, sleep: { _ in })
        let r = PresetRunner(manager: m, ddc: prov)
        try r.run(preset: DismenaConfig.toPCName)
        XCTAssertTrue(prov.asked.isEmpty)          // tgpc domyślnie puste
        XCTAssertEqual(api.displays.count, 1)
        try r.run(preset: DismenaConfig.toMacName)
        XCTAssertEqual(prov.transport.written.count, 1)   // mac = 16
        XCTAssertEqual(prov.transport.written[0][4], 16)
        XCTAssertEqual(api.displays.count, 2)
    }

    func testSmartToggleSwitchesInputBeforeOff() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-t-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        var cfg = DismenaConfig.fixture; cfg.inputs["tgpc"] = .some(17)
        let api = MockAPI([lg, aoc]); let prov = MockProvider()
        let m = DisplayManager(api: api, store: StateStore(url: tmp.appendingPathComponent("s.json")), config: cfg, sleep: { _ in })
        try PresetRunner(manager: m, ddc: prov).run(preset: DismenaConfig.toggleName)
        XCTAssertEqual(prov.transport.written.first?[4], 17)
        XCTAssertEqual(api.displays.count, 1)
    }

    func testFuseCheckedBeforeInputSwitch() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-t-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        var cfg = DismenaConfig.fixture; cfg.inputs["tgpc"] = .some(17)
        let api = MockAPI([aoc]); let prov = MockProvider()   // ostatni ekran
        let m = DisplayManager(api: api, store: StateStore(url: tmp.appendingPathComponent("s.json")), config: cfg, sleep: { _ in })
        let r = PresetRunner(manager: m, ddc: prov)
        XCTAssertThrowsError(try r.run(preset: DismenaConfig.toggleName))
        XCTAssertThrowsError(try r.run(preset: DismenaConfig.toPCName))
        XCTAssertTrue(prov.asked.isEmpty)
        XCTAssertTrue(prov.transport.written.isEmpty)
    }

    func testSequenceOffAThenOffBRefusedBeforeAnyDDC() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-t-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        var cfg = DismenaConfig.fixture; cfg.inputs["tgpc"] = .some(17)
        cfg.presets.append(Preset(name: "oba", actions: [
            PresetAction(type: "off", display: "aoc"),
            PresetAction(type: "input", display: "lg", input: "tgpc"),
            PresetAction(type: "off", display: "lg")]))
        let api = MockAPI([lg, aoc]); let prov = MockProvider()
        let m = DisplayManager(api: api, store: StateStore(url: tmp.appendingPathComponent("s.json")), config: cfg, sleep: { _ in })
        XCTAssertThrowsError(try PresetRunner(manager: m, ddc: prov).run(preset: "oba")) {
            XCTAssertEqual($0 as? DismenaError, .wouldLeaveNoDisplay)
        }
        XCTAssertTrue(prov.transport.written.isEmpty)
        XCTAssertEqual(api.displays.count, 2)   // nic nie wykonano
    }

    func testOnWithoutSavedStateRefusedBeforeInputSwitch() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-t-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        var cfg = DismenaConfig.fixture; cfg.inputs["tgpc"] = .some(17)
        cfg.presets.append(Preset(name: "zly", actions: [
            PresetAction(type: "input", display: "aoc", input: "tgpc"),
            PresetAction(type: "on", display: "lg"),
            PresetAction(type: "off", display: "aoc")]))
        let api = MockAPI([aoc]); let prov = MockProvider()   // lg nie ma zapisanego stanu
        let m = DisplayManager(api: api, store: StateStore(url: tmp.appendingPathComponent("s.json")), config: cfg, sleep: { _ in })
        XCTAssertThrowsError(try PresetRunner(manager: m, ddc: prov).run(preset: "zly")) {
            XCTAssertEqual($0 as? DismenaError, .noSavedState("lg"))
        }
        XCTAssertTrue(prov.transport.written.isEmpty)
    }

    func testOnFailureRollsBackInputAndKeepsMacVisible() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-t-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        var cfg = DismenaConfig.fixture; cfg.inputs["tgpc"] = .some(17)
        cfg.presets.append(Preset(name: "odlaczony", actions: [
            PresetAction(type: "input", display: "aoc", input: "tgpc"),
            PresetAction(type: "on", display: "lg"),
            PresetAction(type: "off", display: "aoc")]))
        let api = MockAPI([lg, aoc]); let prov = MockProvider()
        let m = DisplayManager(api: api, store: StateStore(url: tmp.appendingPathComponent("s.json")), config: cfg, sleep: { _ in })
        try m.off("lg")            // lg ma zapisany stan, potem zostaje fizycznie odłączony
        api.unplugged = [lg.id]
        XCTAssertThrowsError(try PresetRunner(manager: m, ddc: prov).run(preset: "odlaczony")) {
            XCTAssertEqual($0 as? DismenaError, .didNotReappear("lg"))
        }
        // wejście aoc: najpierw tgpc (17), po błędzie cofnięte na Maca (16); aoc nie wyłączony
        XCTAssertEqual(prov.transport.written.map { $0[4] }, [17, 16])
        XCTAssertEqual(api.displays.map(\.uuid), [aoc.uuid])
        XCTAssertFalse(api.calls.contains { $0.1 == aoc.id && !$0.2 })
    }

    final class FlakyTransport: DDCTransport {
        var written: [[UInt8]] = []
        /// Pierwszy zapis przechodzi, kolejne zawodzą (powrót wejścia nie działa).
        func write(_ bytes: [UInt8]) throws {
            if !written.isEmpty { throw DismenaError.ddcFailure("x") }
            written.append(bytes)
        }
        func read(count: Int) throws -> [UInt8] { [] }
    }

    final class FixedProvider: DDCProvider {
        let t: DDCTransport
        init(_ t: DDCTransport) { self.t = t }
        func controller(forUUID uuid: String) throws -> DDCController { DDCController(transport: t, sleep: { _ in }) }
    }

    func testFailedRollbackIsReportedNotSwallowed() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-t-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        var cfg = DismenaConfig.fixture; cfg.inputs["tgpc"] = .some(17)
        cfg.presets.append(Preset(name: "odlaczony", actions: [
            PresetAction(type: "input", display: "aoc", input: "tgpc"),
            PresetAction(type: "on", display: "lg"),
            PresetAction(type: "off", display: "aoc")]))
        let api = MockAPI([lg, aoc])
        let m = DisplayManager(api: api, store: StateStore(url: tmp.appendingPathComponent("s.json")), config: cfg, sleep: { _ in })
        try m.off("lg"); api.unplugged = [lg.id]
        XCTAssertThrowsError(try PresetRunner(manager: m, ddc: FixedProvider(FlakyTransport())).run(preset: "odlaczony")) {
            guard case .rollbackFailed(let cause, let failures)? = $0 as? DismenaError else {
                return XCTFail("oczekiwano rollbackFailed, jest \($0)")
            }
            XCTAssertTrue(cause.contains("nie wrócił"))
            XCTAssertEqual(failures.count, 1)
            XCTAssertTrue("\($0)".contains("przyciskiem"))
        }
    }

    func testInputToTgpcRefusedWhenMacInputUnset() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-t-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        var cfg = DismenaConfig.fixture; cfg.inputs["tgpc"] = .some(17); cfg.inputs["mac"] = .some(nil)
        let api = MockAPI([lg, aoc]); let prov = MockProvider()
        let m = DisplayManager(api: api, store: StateStore(url: tmp.appendingPathComponent("s.json")), config: cfg, sleep: { _ in })
        let r = PresetRunner(manager: m, ddc: prov)
        XCTAssertThrowsError(try r.run(preset: DismenaConfig.toggleName))
        XCTAssertThrowsError(try r.run(preset: DismenaConfig.toPCName))
        XCTAssertTrue(prov.transport.written.isEmpty)
        XCTAssertEqual(api.displays.count, 2)
    }

    func testInputToTgpcRefusedWhenMacInputOutOfRange() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-t-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        var cfg = DismenaConfig.fixture; cfg.inputs["tgpc"] = .some(17); cfg.inputs["mac"] = .some(256)
        let api = MockAPI([lg, aoc]); let prov = MockProvider()
        let m = DisplayManager(api: api, store: StateStore(url: tmp.appendingPathComponent("s.json")), config: cfg, sleep: { _ in })
        let r = PresetRunner(manager: m, ddc: prov)
        XCTAssertThrowsError(try r.run(preset: DismenaConfig.toggleName))
        XCTAssertTrue(prov.transport.written.isEmpty)
    }

    func testNoUndoRegisteredWhenTgpcUnset() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-t-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        var cfg = DismenaConfig.fixture; cfg.inputs["tgpc"] = .some(nil)   // tgpc nieustawione
        let api = MockAPI([lg, aoc]); let prov = MockProvider()
        let m = DisplayManager(api: api, store: StateStore(url: tmp.appendingPathComponent("s.json")), config: cfg, sleep: { _ in })
        let r = PresetRunner(manager: m, ddc: prov)
        var undo: [PresetRunner.Undo] = []
        try r.execute(PresetAction(type: "input", display: "aoc", input: "tgpc"), undo: &undo)
        XCTAssertTrue(undo.isEmpty)
        XCTAssertTrue(prov.transport.written.isEmpty)
    }

    func testRollbackReEnablesDisplayWhenLaterStepFails() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-t-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        var cfg = DismenaConfig.fixture; cfg.inputs["tgpc"] = .some(17)
        cfg.presets.append(Preset(name: "zly input", actions: [
            PresetAction(type: "off", display: "aoc"),
            PresetAction(type: "input", display: "lg", input: "nieistniejace")]))
        let api = MockAPI([lg, aoc]); let prov = MockProvider()
        let m = DisplayManager(api: api, store: StateStore(url: tmp.appendingPathComponent("s.json")), config: cfg, sleep: { _ in })
        XCTAssertThrowsError(try PresetRunner(manager: m, ddc: prov).run(preset: "zly input"))
        XCTAssertEqual(Set(api.displays.map(\.uuid)), [lg.uuid, aoc.uuid])   // aoc włączony z powrotem
        XCTAssertTrue(m.store.load().disabled.isEmpty)
    }

    func testInputCommandRefusesCorruptState() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-t-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try Data("xx".utf8).write(to: tmp.appendingPathComponent("s.json"))
        let api = MockAPI([lg, aoc]); let prov = MockProvider()
        let m = DisplayManager(api: api, store: StateStore(url: tmp.appendingPathComponent("s.json")),
                               config: .fixture, sleep: { _ in })
        XCTAssertThrowsError(try PresetRunner(manager: m, ddc: prov).setInput(display: "aoc", input: "mac"))
        XCTAssertTrue(prov.transport.written.isEmpty)
    }

    func testCorruptStateBlocksPresetBeforeDDC() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-t-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try Data("xx".utf8).write(to: tmp.appendingPathComponent("s.json"))
        var cfg = DismenaConfig.fixture; cfg.inputs["tgpc"] = .some(17)
        let api = MockAPI([lg, aoc]); let prov = MockProvider()
        let m = DisplayManager(api: api, store: StateStore(url: tmp.appendingPathComponent("s.json")), config: cfg, sleep: { _ in })
        XCTAssertThrowsError(try PresetRunner(manager: m, ddc: prov).run(preset: DismenaConfig.toggleName))
        XCTAssertTrue(prov.transport.written.isEmpty)
    }

    func testConcurrentSmartTogglesKeepOneDisplay() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-t-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        var cfg = DismenaConfig.fixture; cfg.inputs["tgpc"] = .some(17)
        cfg.presets.append(Preset(name: "lg toggle", actions: [PresetAction(type: "smart-toggle", display: "lg")]))
        let api = MockAPI([lg, aoc]); let prov = MockProvider()
        let m = DisplayManager(api: api, store: StateStore(url: tmp.appendingPathComponent("s.json")), config: cfg, sleep: { _ in })
        let r = PresetRunner(manager: m, ddc: prov)
        DispatchQueue.concurrentPerform(iterations: 2) { i in
            _ = try? r.run(preset: i == 0 ? DismenaConfig.toggleName : "lg toggle")
        }
        XCTAssertEqual(api.displays.count, 1)
        XCTAssertEqual(prov.transport.written.count, 1)   // tylko jedno przełączenie wejścia
    }

    func testConfigRoundTripAndKeys() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-c-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try DismenaConfig.fixture.save(to: tmp)
        XCTAssertEqual(try DismenaConfig.load(from: tmp), DismenaConfig.fixture.migrated())
        XCTAssertNotNil(KeyCodes.keyCode("a"))
        XCTAssertNotNil(KeyCodes.carbonModifiers(["control", "option", "command"]))
        XCTAssertNil(KeyCodes.carbonModifiers(["hyper"]))
    }
}
