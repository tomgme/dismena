import XCTest
@testable import DismenaKit

final class MockModes: ModeAPI {
    var table: [UInt32: [DisplayModeInfo]] = [:]
    var current: [UInt32: Int32] = [:]
    var setCalls: [(id: UInt32, mode: Int32, option: ConfigOption)] = []
    /// true = setMode przechodzi, ale tryb się nie zmienia (odczyt nie potwierdza).
    var ignoreSet = false
    var failSet = false
    /// Wołane w trakcie setMode (przed zmianą), np. do sprawdzenia blokady restartu.
    var onSet: (() -> Void)?

    func modes(displayID: UInt32) -> [DisplayModeInfo] { table[displayID] ?? [] }
    func currentMode(displayID: UInt32) -> DisplayModeInfo? {
        guard let c = current[displayID] else { return nil }
        return table[displayID]?.first { $0.modeID == c }
    }
    func setMode(displayID: UInt32, modeID: Int32, option: ConfigOption) throws {
        setCalls.append((displayID, modeID, option))
        onSet?()
        if failSet { throw DismenaError.cgError("mock-mode", 1) }
        if !ignoreSet { current[displayID] = modeID }
    }
}

final class FakeProbe: DisplayProbe {
    var identities: [UInt32: DisplayIdentity] = [:]
    var edids: [UInt32: EDIDInfo] = [:]
    func identity(displayID: UInt32) -> DisplayIdentity {
        identities[displayID] ?? DisplayIdentity(uuid: "?", vendor: 0, model: 0, serial: 0)
    }
    func edid(displayID: UInt32) -> EDIDInfo? { edids[displayID] }
}

/// Tryby w stylu AOC U27G3X: 4K z HiDPI 60 Hz, 1440p do 160 Hz, duplikat i tryb nieużyteczny.
func aocModes() -> [DisplayModeInfo] {
    [
        DisplayModeInfo(modeID: 1, width: 3840, height: 2160, refreshRate: 60),
        DisplayModeInfo(modeID: 2, width: 1920, height: 1080, pixelWidth: 3840, pixelHeight: 2160, refreshRate: 60),
        DisplayModeInfo(modeID: 3, width: 2560, height: 1440, refreshRate: 160),
        DisplayModeInfo(modeID: 4, width: 2560, height: 1440, refreshRate: 144),
        DisplayModeInfo(modeID: 5, width: 2560, height: 1440, refreshRate: 160),                 // duplikat 3
        DisplayModeInfo(modeID: 6, width: 3360, height: 1890, pixelWidth: 6720, pixelHeight: 3780, refreshRate: 60),
        DisplayModeInfo(modeID: 7, width: 3360, height: 1890, pixelWidth: 6720, pixelHeight: 3780, refreshRate: 160),
        DisplayModeInfo(modeID: 8, width: 640, height: 480, refreshRate: 60, usable: false),   // nieużyteczny
    ]
}

final class B4Tests: XCTestCase {
    var tmp: URL!
    var api: MockAPI!, modes: MockModes!

    override func setUp() {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-b4-\(UUID().uuidString)")
        api = MockAPI([mbp, lg, aoc])
        modes = MockModes()
        modes.table[aoc.id] = aocModes(); modes.current[aoc.id] = 1
        modes.table[lg.id] = [DisplayModeInfo(modeID: 20, width: 3360, height: 1890, pixelWidth: 6720, pixelHeight: 3780, refreshRate: 60)]
        modes.current[lg.id] = 20
    }
    override func tearDown() { try? FileManager.default.removeItem(at: tmp) }

    // MARK: katalog trybów

    func testPresentableDropsUnusableAndDuplicatesAndSorts() {
        let p = ModeCatalog.presentable(aocModes())
        XCTAssertEqual(p.map(\.modeID), [1, 7, 6, 3, 4, 2])
        XCTAssertFalse(p.contains { $0.modeID == 8 })   // nieużyteczny
        XCTAssertFalse(p.contains { $0.modeID == 5 })   // duplikat 160 Hz
    }

    func testGroupsSeparateHiDPIAndShow160Hz() {
        let g = ModeCatalog.groups(aocModes())
        XCTAssertEqual(g.map(\.title), ["Skalowane (HiDPI)", "Pozostałe"])
        XCTAssertEqual(g[0].modes.map(\.label), ["3360 x 1890, 160 Hz", "3360 x 1890, 60 Hz", "1920 x 1080, 60 Hz"])
        XCTAssertTrue(g[1].modes.contains { $0.label == "2560 x 1440, 160 Hz" })
        XCTAssertTrue(g[0].modes.allSatisfy(\.isHiDPI)); XCTAssertTrue(g[1].modes.allSatisfy { !$0.isHiDPI })
    }

    func testGroupsDropEmptyGroupAndLabelWithoutHz() {
        let only = [DisplayModeInfo(modeID: 1, width: 1512, height: 982, pixelWidth: 3024, pixelHeight: 1964, refreshRate: 0)]
        let g = ModeCatalog.groups(only)
        XCTAssertEqual(g.count, 1)
        XCTAssertEqual(g[0].modes[0].label, "1512 x 982")
        XCTAssertEqual(g[0].modes[0].detail, "1512 x 982 (HiDPI, 3024 x 1964 px)")
        XCTAssertEqual(ModeCatalog.groups([]), [])
    }

    func testDetailShowsPixelsAndHz() {
        let m = DisplayModeInfo(modeID: 7, width: 3360, height: 1890, pixelWidth: 6720, pixelHeight: 3780, refreshRate: 159.96)
        XCTAssertEqual(m.detail, "3360 x 1890 (HiDPI, 6720 x 3780 px), 160 Hz")
    }

    // MARK: przełączanie

    func testSetModeUsesForSessionAndRemembersPrevious() throws {
        let sw = ModeSwitcher(api: api, modes: modes)
        let c = try sw.set(aoc.uuid, modeID: 3)
        XCTAssertTrue(c.changed); XCTAssertTrue(c.confirmed)
        XCTAssertEqual(c.requested.label, "2560 x 1440, 160 Hz")
        XCTAssertEqual(c.previous?.modeID, 1)
        XCTAssertEqual(modes.setCalls.count, 1)
        XCTAssertEqual(modes.setCalls[0].id, aoc.id); XCTAssertEqual(modes.setCalls[0].mode, 3)
        XCTAssertEqual(modes.setCalls[0].option, .forSession)
        XCTAssertEqual(try sw.current(aoc.uuid)?.modeID, 3)
        XCTAssertEqual(sw.previousMode(aoc.uuid)?.modeID, 1)
    }

    func testRevertGoesBackToPreviousMode() throws {
        let sw = ModeSwitcher(api: api, modes: modes)
        try sw.set(aoc.uuid, modeID: 7)
        let r = try sw.revert(aoc.uuid)
        XCTAssertEqual(r.requested.modeID, 1)
        XCTAssertEqual(modes.current[aoc.id], 1)
        XCTAssertTrue(modes.setCalls.allSatisfy { $0.option == .forSession })
    }

    /// dwa tryby z rzędu bez potwierdzenia - powrót prowadzi do pierwotnego, nie do pierwszej próby.
    func testTwoUnconfirmedChangesRevertToOriginalMode() throws {
        let sw = ModeSwitcher(api: api, modes: modes)
        try sw.set(aoc.uuid, modeID: 7)   // pierwsza próba (może dać czarny ekran)
        try sw.set(aoc.uuid, modeID: 3)   // druga, nadal bez potwierdzenia
        XCTAssertEqual(sw.previousMode(aoc.uuid)?.modeID, 1)
        let r = try sw.revert(aoc.uuid)
        XCTAssertEqual(r.requested.modeID, 1)
        XCTAssertEqual(modes.current[aoc.id], 1)
    }

    func testConfirmResetsRevertBase() throws {
        let sw = ModeSwitcher(api: api, modes: modes)
        try sw.set(aoc.uuid, modeID: 7)
        sw.confirm(aoc.uuid)
        try sw.set(aoc.uuid, modeID: 3)
        XCTAssertEqual(sw.previousMode(aoc.uuid)?.modeID, 7)
        XCTAssertEqual(try sw.revert(aoc.uuid).requested.modeID, 7)
    }

    func testRevertWithoutHistoryThrows() {
        let sw = ModeSwitcher(api: api, modes: modes)
        XCTAssertThrowsError(try sw.revert(aoc.uuid)) { XCTAssertTrue("\($0)".contains("poprzedni")) }
        XCTAssertTrue(modes.setCalls.isEmpty)
    }

    func testSameModeIsNoOp() throws {
        let sw = ModeSwitcher(api: api, modes: modes)
        let c = try sw.set(aoc.uuid, modeID: 1)
        XCTAssertFalse(c.changed)
        XCTAssertTrue(modes.setCalls.isEmpty)
        XCTAssertNil(sw.previousMode(aoc.uuid))
    }

    func testUnknownAndUnusableModeRefusedWithoutCall() {
        let sw = ModeSwitcher(api: api, modes: modes)
        XCTAssertThrowsError(try sw.set(aoc.uuid, modeID: 999)) { XCTAssertEqual(($0 as? DismenaError).map { if case .unknownMode = $0 { return true }; return false }, true) }
        XCTAssertThrowsError(try sw.set(aoc.uuid, modeID: 8))   // nieużyteczny 640x480
        XCTAssertThrowsError(try sw.set(aoc.uuid, modeID: 20))  // tryb innego ekranu
        XCTAssertTrue(modes.setCalls.isEmpty)
    }

    func testInactiveDisplayRefused() {
        api.asleepIDs = [aoc.id]
        let sw = ModeSwitcher(api: api, modes: modes)
        XCTAssertThrowsError(try sw.set(aoc.uuid, modeID: 3)) { XCTAssertEqual($0 as? DismenaError, .notActive(aoc.uuid)) }
        XCTAssertThrowsError(try sw.groups("nie-ma"))
        XCTAssertTrue(modes.setCalls.isEmpty)
    }

    func testUnconfirmedChangeIsReported() throws {
        modes.ignoreSet = true
        let sw = ModeSwitcher(api: api, modes: modes)
        let c = try sw.set(aoc.uuid, modeID: 3)
        XCTAssertTrue(c.changed); XCTAssertFalse(c.confirmed)
    }

    func testFailedSetKeepsNoHistory() {
        modes.failSet = true
        let sw = ModeSwitcher(api: api, modes: modes)
        XCTAssertThrowsError(try sw.set(aoc.uuid, modeID: 3))
        XCTAssertNil(sw.previousMode(aoc.uuid))
    }

    func testModesPerMonitorAreIndependent() throws {
        let sw = ModeSwitcher(api: api, modes: modes)
        try sw.set(aoc.uuid, modeID: 3)
        XCTAssertEqual(try sw.current(lg.uuid)?.modeID, 20)
        XCTAssertNil(sw.previousMode(lg.uuid))
    }

    func testRealAPIRefusesPermanent() {
        XCTAssertThrowsError(try CGModeAPI().setMode(displayID: 0, modeID: 0, option: .permanently)) {
            XCTAssertEqual($0 as? DismenaError, .permanentRefused)
        }
    }

    // MARK: nazwy własne

    func testNamesRoundTripAndOldConfigStillLoads() throws {
        var c = DismenaConfig.fixture
        c.names = [aoc.uuid: "Biurko prawy"]; c.reapplyOnWake = true
        let url = tmp.appendingPathComponent("config.json")
        try c.save(to: url)
        let back = try DismenaConfig.load(from: url)
        XCTAssertEqual(back.names, c.names); XCTAssertTrue(back.reapplyOnWake)
        // plik sprzed B4 (bez names i reapplyOnWake)
        let old = #"{"aliases":{},"inputs":{"mac":16},"presets":[],"hotkeys":[]}"#
        let oldCfg = try JSONDecoder().decode(DismenaConfig.self, from: Data(old.utf8))
        XCTAssertEqual(oldCfg.names, [:]); XCTAssertFalse(oldCfg.reapplyOnWake)
    }

    func testDisplayNamePrefersCustom() {
        var c = DismenaConfig.fixture
        XCTAssertEqual(c.displayName(uuid: aoc.uuid, system: "U27G3X"), "U27G3X")
        c.names[aoc.uuid] = "  Biurko prawy "
        XCTAssertEqual(c.displayName(uuid: aoc.uuid.lowercased(), system: "U27G3X"), "Biurko prawy")
        c.names[aoc.uuid] = "   "
        XCTAssertEqual(c.displayName(uuid: aoc.uuid, system: "U27G3X"), "U27G3X")
    }

    func testValidateRejectsBadNames() {
        func bad(_ f: (inout DismenaConfig) -> Void) {
            var c = DismenaConfig.fixture; f(&c)
            XCTAssertThrowsError(try c.validate())
        }
        bad { $0.names["nie-uuid"] = "X" }
        bad { $0.names[aoc.uuid] = "   " }
        bad { $0.names[aoc.uuid] = String(repeating: "a", count: 41) }
        bad { $0.names[aoc.uuid] = "a\nb" }
        bad { $0.names[aoc.uuid] = "Biurko"; $0.names[lg.uuid] = "biurko" }
        var ok = DismenaConfig.fixture
        ok.names[aoc.uuid] = "Biurko prawy"; ok.names[lg.uuid] = "Biurko lewy"
        XCTAssertNoThrow(try ok.validate())
    }

    func testListShowsCustomNameAndKeepsSystemName() {
        var c = DismenaConfig.fixture
        c.names[aoc.uuid] = "Biurko prawy"
        let m = DisplayManager(api: api, store: StateStore(url: tmp.appendingPathComponent("s.json")), config: c, sleep: { _ in })
        let rows = m.list()
        let r = rows.first { $0.uuid == aoc.uuid }
        XCTAssertEqual(r?.name, "Biurko prawy"); XCTAssertEqual(r?.systemName, "U27G3X")
        XCTAssertEqual(rows.first { $0.uuid == lg.uuid }?.name, "LG UltraFine")
    }

    func testOSDUsesCustomName() throws {
        let tmpLevels = LevelStore(url: tmp.appendingPathComponent("levels.json"))
        let c = DisplayControl(api: api, ddc: FakeProvider(), gamma: FakeGamma(), builtin: FakeBuiltin(), store: tmpLevels)
        c.names = [lg.uuid: "Biurko lewy"]
        XCTAssertEqual(try c.setBrightness(lg.uuid, level: 0.5).name, "Biurko lewy")
        XCTAssertEqual(try c.setBrightness(aoc.uuid, level: 0.5).name, "U27G3X")
    }

    // MARK: informacje

    func infoService(edid: Bool = true, config: DismenaConfig = .fixture) -> (MonitorInfoService, FakeProvider, FakeMonitor) {
        let probe = FakeProbe()
        probe.identities[aoc.id] = DisplayIdentity(uuid: aoc.uuid, vendor: 0x05E3, model: 0x2711, serial: 123456)
        probe.identities[mbp.id] = DisplayIdentity(uuid: mbp.uuid, vendor: 0x0610, model: 0xA050, serial: 0)
        if edid { probe.edids[aoc.id] = EDIDInfo(vendor: 0x05E3, product: 0x2711, serial: 123456, serialString: "ABC123", name: "U27G3X") }
        let prov = FakeProvider(); let mon = FakeMonitor(values: [0x60: 16])
        prov.monitors[aoc.uuid] = mon
        return (MonitorInfoService(api: api, modes: modes, probe: probe, ddc: prov, config: config), prov, mon)
    }

    func testInfoExternalShowsEDIDModeHzAndInput() {
        let (svc, _, _) = infoService()
        let d = svc.all().first { $0.uuid == aoc.uuid }!
        XCTAssertEqual(d.value("Producent (EDID)"), "AOC (0x5E3)")
        XCTAssertEqual(d.value("Model (EDID)"), "0x2711, U27G3X")
        XCTAssertEqual(d.value("Numer seryjny"), "123456, ABC123")
        XCTAssertEqual(d.value("Połączenie"), "zewnętrzny")
        XCTAssertEqual(d.value("Tryb"), "3840 x 2160, 60 Hz")
        XCTAssertEqual(d.value("Częstotliwość"), "60 Hz")
        XCTAssertEqual(d.value("Wejście (DDC)"), "DP2 (16), Mac")
        XCTAssertEqual(d.value("Stan"), "aktywny")
    }

    func testInfoShowsHiDPIModeAndCustomName() {
        modes.current[aoc.id] = 7
        var c = DismenaConfig.fixture; c.names[aoc.uuid] = "Biurko prawy"
        let (svc, _, _) = infoService(config: c)
        let d = svc.all().first { $0.uuid == aoc.uuid }!
        XCTAssertEqual(d.title, "Biurko prawy")
        XCTAssertEqual(d.value("Nazwa systemowa"), "U27G3X")
        XCTAssertEqual(d.value("Alias"), "aoc")
        XCTAssertEqual(d.value("Tryb"), "3360 x 1890 (HiDPI, 6720 x 3780 px), 160 Hz")
        XCTAssertEqual(d.value("Częstotliwość"), "160 Hz")
    }

    func testInfoBuiltinHasNoDDCAndNoEDIDWarning() {
        let (svc, _, _) = infoService()
        let d = svc.all().first { $0.uuid == mbp.uuid }!
        XCTAssertEqual(d.value("Połączenie"), "wbudowany")
        XCTAssertEqual(d.value("Wejście (DDC)"), "nie dotyczy")
        XCTAssertNil(d.value("EDID"))
    }

    func testInfoMissingEDIDAndDDCFailureAreReportedNotHidden() {
        let (svc, _, mon) = infoService(edid: false)
        mon.unsupported = [0x60]
        let d = svc.all().first { $0.uuid == aoc.uuid }!
        XCTAssertNotNil(d.value("EDID"))
        XCTAssertTrue(d.value("Wejście (DDC)")?.hasPrefix("brak odczytu") ?? false)
    }

    func testInfoAsleepDisplaySkipsDDC() {
        api.asleepIDs = [aoc.id]
        let (svc, _, mon) = infoService()
        let d = svc.all().first { $0.uuid == aoc.uuid }!
        XCTAssertEqual(d.value("Stan"), "uśpiony")
        XCTAssertEqual(d.value("Wejście (DDC)"), "ekran uśpiony")
        XCTAssertEqual(mon.reads, 0)
    }

    func testInputNames() {
        XCTAssertEqual(InputNames.describe(16, config: .fixture, uuid: aoc.uuid), "DP2 (16), Mac")
        XCTAssertEqual(InputNames.describe(17, config: .fixture, uuid: aoc.uuid), "HDMI1 (17), drugi komputer")
        XCTAssertEqual(InputNames.describe(99, config: .fixture, uuid: aoc.uuid), "kod 99")
    }

    // MARK: zapamiętane wejście

    func testPresetRunnerReportsInputSet() throws {
        let prov = FakeProvider(); prov.monitors[aoc.uuid] = FakeMonitor()
        let store = StateStore(url: tmp.appendingPathComponent("s.json"))
        let m = DisplayManager(api: api, store: store, config: .fixture, sleep: { _ in })
        let r = PresetRunner(manager: m, ddc: prov)
        var got: [(String, Int)] = []
        r.onInputSet = { got.append(($0, $1)) }
        try r.setInput(display: "aoc", input: "mac")
        XCTAssertEqual(got.count, 1); XCTAssertEqual(got[0].0, aoc.uuid); XCTAssertEqual(got[0].1, 16)
    }

    func testPresetRunnerDoesNotReportWhenWriteFails() {
        let prov = FakeProvider()   // brak monitora = błąd
        let m = DisplayManager(api: api, store: StateStore(url: tmp.appendingPathComponent("s.json")), config: .fixture, sleep: { _ in })
        let r = PresetRunner(manager: m, ddc: prov)
        var n = 0
        r.onInputSet = { _, _ in n += 1 }
        XCTAssertThrowsError(try r.setInput(display: "aoc", input: "mac"))
        XCTAssertEqual(n, 0)
    }

    func testLevelsWithoutInputStillDecode() throws {
        let old = #"{"brightness":0.5,"volume":0.3,"muted":false,"blue":0.12}"#
        let l = try JSONDecoder().decode(DisplayLevels.self, from: Data(old.utf8))
        XCTAssertNil(l.input); XCTAssertEqual(l.brightness, 0.5)
    }

    // MARK: uśpienie i wybudzenie

    struct Rig {
        var control: DisplayControl, layout: LayoutGuard, prov: FakeProvider, aocMon: FakeMonitor, lgMon: FakeMonitor
    }

    func rig() -> Rig {
        let prov = FakeProvider(); let a = FakeMonitor(), l = FakeMonitor()
        prov.monitors[aoc.uuid] = a; prov.monitors[lg.uuid] = l
        let ctl = DisplayControl(api: api, ddc: prov, gamma: FakeGamma(), builtin: FakeBuiltin(),
                                 store: LevelStore(url: tmp.appendingPathComponent("levels.json")))
        return Rig(control: ctl, layout: LayoutGuard(api: api, store: StateStore(url: tmp.appendingPathComponent("s.json"))),
                   prov: prov, aocMon: a, lgMon: l)
    }

    func power(_ r: Rig, _ cfg: DismenaConfig) -> PowerActions {
        PowerActions(control: r.control, layout: r.layout, api: api, config: cfg)
    }

    func testWakeDoesNothingToDDCWhenToggleOff() throws {
        let r = rig()
        try r.control.setBrightness(aoc.uuid, level: 0.625)
        let before = r.aocMon.writes.count
        var cfg = DismenaConfig.fixture; cfg.reapplyOnWake = false
        let rep = power(r, cfg).didWake()
        XCTAssertEqual(r.aocMon.writes.count, before)
        XCTAssertEqual(rep.reapplied, []); XCTAssertEqual(rep.failed, [])
    }

    func testWakeReappliesBrightnessAndMacInput() throws {
        let r = rig()
        try r.control.setBrightness(aoc.uuid, level: 0.625)           // DDC 50
        r.control.rememberInput(aoc.uuid, code: 16)                    // wejście Maca
        r.aocMon.values[0x10] = 100                                    // monitor po uśpieniu zresetowany
        r.aocMon.writes = []
        var cfg = DismenaConfig.fixture; cfg.reapplyOnWake = true
        let rep = power(r, cfg).didWake()
        XCTAssertEqual(rep.failed, [])
        XCTAssertTrue(rep.reapplied.contains(aoc.uuid))
        XCTAssertEqual(r.aocMon.values[0x10], 50)
        XCTAssertEqual(r.aocMon.writes.first { $0.code == 0x60 }?.value, 16)
        XCTAssertTrue(r.aocMon.writes.allSatisfy { [0x10, 0x60].contains($0.code) })   // tylko dozwolone kody, bez 0xD6
    }

    func testWakeNeverForcesNonMacInput() throws {
        let r = rig()
        r.control.rememberInput(aoc.uuid, code: 17)                    // tgpc
        var cfg = DismenaConfig.fixture; cfg.reapplyOnWake = true
        let rep = power(r, cfg).didWake()
        XCTAssertNil(r.aocMon.writes.first { $0.code == 0x60 })
        XCTAssertTrue(rep.notes.contains { $0.contains("nie jest ponawiane") })
    }

    func testWakeSkipsBuiltinAndInactiveDisplays() throws {
        let r = rig()
        api.asleepIDs = [lg.id]
        var cfg = DismenaConfig.fixture; cfg.reapplyOnWake = true
        let rep = power(r, cfg).didWake()
        XCTAssertEqual(rep.reapplied, [aoc.uuid])
        XCTAssertEqual(r.lgMon.writes.count, 0)
    }

    func testWakeFailureIsReportedAndRetryTouchesOnlyFailed() throws {
        let r = rig()
        _ = try r.control.setBrightness(aoc.uuid, level: 0.625)
        _ = try r.control.setBrightness(lg.uuid, level: 0.625)
        r.aocMon.failWrites = true
        var cfg = DismenaConfig.fixture; cfg.reapplyOnWake = true
        let p = power(r, cfg)
        let first = p.didWake()
        XCTAssertEqual(first.failed, [aoc.uuid])
        XCTAssertTrue(first.reapplied.contains(lg.uuid))
        let lgWrites = r.lgMon.writes.count
        r.aocMon.failWrites = false
        let second = p.didWake(only: Set(first.failed))
        XCTAssertEqual(second.failed, []); XCTAssertEqual(second.reapplied, [aoc.uuid])
        XCTAssertEqual(r.lgMon.writes.count, lgWrites)
    }

    func testWakeRestoresLayoutWhenEnabled() throws {
        api.displays = [lg, aoc]
        let r = rig()
        XCTAssertTrue(r.layout.remember())
        api.displays[1].x = 0; api.displays[1].y = 2000
        var cfg = DismenaConfig.fixture; cfg.protectLayout = true
        XCTAssertEqual(power(r, cfg).didWake().layoutMoved, 1)
        XCTAssertEqual(api.displays[1].x, 3360)
        api.displays[1].x = 0; api.displays[1].y = 2000
        cfg.protectLayout = false
        XCTAssertEqual(power(r, cfg).didWake().layoutMoved, 0)
        XCTAssertEqual(api.displays[1].x, 0)
    }

    func testWillSleepRemembersLayoutOnlyWhenStable() {
        api.displays = [lg, aoc]
        let r = rig()
        let p = power(r, .fixture)
        XCTAssertFalse(p.willSleep(stableFor: 3))
        XCTAssertTrue(p.willSleep(stableFor: 30))
        XCTAssertFalse(p.willSleep(stableFor: 30))   // bez zmian = bez zapisu
        var off = DismenaConfig.fixture; off.protectLayout = false
        XCTAssertFalse(power(r, off).willSleep(stableFor: 30))
    }

    func wakeCfg() -> DismenaConfig { var c = DismenaConfig.fixture; c.reapplyOnWake = true; return c }

    func testWakeDoesNotSwitchMonitorThatIsOnPCInput() throws {
        let r = rig()
        try r.control.setBrightness(aoc.uuid, level: 0.625)
        r.control.rememberInput(aoc.uuid, code: 16)
        r.aocMon.values[0x60] = 17                                    // ktoś przełączył AOC na PC przyciskiem
        r.aocMon.writes = []
        let rep = power(r, wakeCfg()).didWake()
        XCTAssertNil(r.aocMon.writes.first { $0.code == 0x60 })
        XCTAssertEqual(r.aocMon.values[0x60], 17)
        XCTAssertTrue(rep.notes.contains { $0.contains("komputera PC") })
    }

    func testWakeSwitchesBackWhenMonitorFellToUnrelatedInput() throws {
        let r = rig()
        r.control.rememberInput(aoc.uuid, code: 16)
        _ = try r.control.setBrightness(aoc.uuid, level: 1)
        r.aocMon.values[0x60] = 15                                    // reset do DP1
        _ = power(r, wakeCfg()).didWake()
        XCTAssertEqual(r.aocMon.values[0x60], 16)
    }

    func testWakeDoesNotWriteInputWhenAlreadyMacOrReadFails() throws {
        let r = rig()
        _ = try r.control.setBrightness(aoc.uuid, level: 1)
        r.control.rememberInput(aoc.uuid, code: 16)
        r.aocMon.values[0x60] = 16; r.aocMon.writes = []
        _ = power(r, wakeCfg()).didWake()
        XCTAssertNil(r.aocMon.writes.first { $0.code == 0x60 })       // już na Macu
        r.aocMon.values[0x60] = 15; r.aocMon.unsupported = [0x60]; r.aocMon.writes = []
        let rep = power(r, wakeCfg()).didWake()
        XCTAssertNil(r.aocMon.writes.first { $0.code == 0x60 })       // odczyt zawiódł = nie ruszamy
        XCTAssertTrue(rep.notes.contains { $0.contains("nie odczytano wejścia") })
    }

    func testWakeSkipsMonitorWithoutRememberedLevels() throws {
        let r = rig()                                                  // brak wpisów w levels
        let rep = power(r, wakeCfg()).didWake()
        XCTAssertEqual(r.aocMon.writes.count, 0)
        XCTAssertTrue(rep.notes.contains { $0.contains("brak zapamiętanych") })
        XCTAssertEqual(rep.failed, [])
    }

    func testRevertWorksWhenPreviousModeWasDuplicateOrFiltered() throws {
        // bieżący tryb 5 jest duplikatem trybu 3 (ten sam rozmiar i Hz): presentable go pomija, revert musi i tak wrócić
        modes.current[aoc.id] = 5
        let sw = ModeSwitcher(api: api, modes: modes)
        try sw.set(aoc.uuid, modeID: 1)
        XCTAssertEqual(sw.previousMode(aoc.uuid)?.modeID, 5)
        let r = try sw.revert(aoc.uuid)
        XCTAssertEqual(r.requested.modeID, 5)
        XCTAssertEqual(modes.current[aoc.id], 5)
        XCTAssertTrue(modes.setCalls.allSatisfy { $0.option == .forSession })
    }

    func testGammaIsReappliedOnWake() {
        let gamma = FakeGamma()
        let ctl = DisplayControl(api: api, ddc: FakeProvider(), gamma: gamma, builtin: FakeBuiltin(),
                                 store: LevelStore(url: tmp.appendingPathComponent("levels.json")))
        let p = PowerActions(control: ctl, layout: LayoutGuard(api: api, store: StateStore(url: tmp.appendingPathComponent("s.json"))),
                             api: api, config: .fixture)
        _ = p.didWake()
        XCTAssertFalse(gamma.applied.isEmpty)
    }
}
