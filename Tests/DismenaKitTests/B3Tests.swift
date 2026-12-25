import XCTest
@testable import DismenaKit

/// Monitor DDC w pamięci: zapis VCP zmienia wartość, odczyt zwraca ostatnio zapytany kod.
final class FakeMonitor: DDCTransport {
    var values: [UInt8: UInt16]
    var maxes: [UInt8: UInt16]
    var writes: [(code: UInt8, value: UInt16)] = []
    var failWrites = false
    var unsupported: Set<UInt8> = []
    private var lastRequest: UInt8 = 0
    init(values: [UInt8: UInt16] = [0x10: 50, 0x62: 30, 0x8D: 2], maxes: [UInt8: UInt16] = [0x10: 100, 0x62: 100, 0x8D: 2]) {
        self.values = values; self.maxes = maxes
    }
    func write(_ b: [UInt8]) throws {
        if b[0] == 0x84 {
            if failWrites { throw DismenaError.ddcFailure("mock zapis") }
            let v = UInt16(b[3]) << 8 | UInt16(b[4]); values[b[2]] = v; writes.append((b[2], v))
        } else { lastRequest = b[2] }
    }
    var reads = 0
    func read(count: Int) throws -> [UInt8] {
        reads += 1
        if unsupported.contains(lastRequest) { return DDCPacket.makeReply(code: lastRequest, max: 0, current: 0, result: 1) }
        return DDCPacket.makeReply(code: lastRequest, max: maxes[lastRequest] ?? 100, current: values[lastRequest] ?? 0)
    }
}

final class FakeProvider: DDCProvider {
    var monitors: [String: FakeMonitor] = [:]
    var asked = 0
    func controller(forUUID uuid: String) throws -> DDCController {
        asked += 1
        guard let m = monitors[uuid] else { throw DismenaError.ddcNoService(uuid) }
        return DDCController(transport: m, sleep: { _ in })
    }
}

final class FakeGamma: GammaAPI {
    var applied: [(UInt32, GammaTable?)] = []
    var restored = 0
    func apply(displayID: UInt32, table: GammaTable?) { applied.append((displayID, table)) }
    func restoreAll() { restored += 1 }
    /// nil = nigdy nie ustawiano; .some(nil) = tablica tożsamościowa.
    func last(_ id: UInt32) -> GammaTable?? { applied.last { $0.0 == id }.map { $0.1 } }
}

final class FakeBuiltin: BuiltinBrightnessAPI {
    var level: Double? = 0.5
    var setCalls: [(UInt32, Double)] = []
    var failSet = false
    func get(displayID: UInt32) -> Double? { level }
    func set(displayID: UInt32, level: Double) -> Bool {
        if failSet { return false }
        setCalls.append((displayID, level)); self.level = level; return true
    }
}

let mbp = DisplayInfo(id: 1, uuid: "0000AAAA-0000-0000-0000-000000000001", name: "MacBook", x: -1512, y: 0, width: 1512, height: 982, isBuiltin: true)

final class B3Tests: XCTestCase {
    var tmp: URL!
    var api: MockAPI!, prov: FakeProvider!, gamma: FakeGamma!, builtin: FakeBuiltin!
    var aocMon: FakeMonitor!, lgMon: FakeMonitor!

    override func setUp() {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-b3-\(UUID().uuidString)")
        api = MockAPI([mbp, lg, aoc]); prov = FakeProvider(); gamma = FakeGamma(); builtin = FakeBuiltin()
        aocMon = FakeMonitor(); lgMon = FakeMonitor()
        prov.monitors[aoc.uuid] = aocMon; prov.monitors[lg.uuid] = lgMon
    }
    override func tearDown() { try? FileManager.default.removeItem(at: tmp) }

    func control() -> DisplayControl {
        DisplayControl(api: api, ddc: prov, gamma: gamma, builtin: builtin, store: LevelStore(url: tmp.appendingPathComponent("levels.json")))
    }

    // MARK: łączona jasność

    func testSplitAboveZoneIsDDCOnly() {
        let s = CombinedBrightness.split(level: 1)
        XCTAssertEqual(s.ddc, 1, accuracy: 1e-9); XCTAssertEqual(s.software, 1)
        let m = CombinedBrightness.split(level: 0.625)
        XCTAssertEqual(m.ddc, 0.5, accuracy: 1e-9); XCTAssertEqual(m.software, 1)
    }

    func testSplitBelowZoneIsSoftwareOnly() {
        let z = CombinedBrightness.split(level: 0)
        XCTAssertEqual(z.ddc, 0); XCTAssertEqual(z.software, CombinedBrightness.minSoftware, accuracy: 1e-9)
        let h = CombinedBrightness.split(level: 0.125)
        XCTAssertEqual(h.ddc, 0); XCTAssertEqual(h.software, (1 + CombinedBrightness.minSoftware) / 2, accuracy: 1e-9)
        let edge = CombinedBrightness.split(level: CombinedBrightness.defaultZone)
        XCTAssertEqual(edge.ddc, 0, accuracy: 1e-9); XCTAssertEqual(edge.software, 1, accuracy: 1e-9)
    }

    func testSplitClampsAndRoundTrips() {
        XCTAssertEqual(CombinedBrightness.split(level: 7).ddc, 1)
        XCTAssertEqual(CombinedBrightness.split(level: -3).software, CombinedBrightness.minSoftware, accuracy: 1e-9)
        XCTAssertEqual(CombinedBrightness.split(level: .nan).ddc, 0)
        for l in stride(from: 0.0, through: 1.0, by: 0.05) {
            let s = CombinedBrightness.split(level: l)
            XCTAssertEqual(CombinedBrightness.level(ddc: s.ddc, software: s.software), l, accuracy: 1e-9)
        }
    }

    func testSetBrightnessHighWritesDDCOnly() throws {
        let c = control()
        let r = try c.setBrightness(aoc.uuid, level: 0.625)
        XCTAssertNil(r.note)
        XCTAssertEqual(aocMon.writes.last?.code, 0x10); XCTAssertEqual(aocMon.writes.last?.value, 50)
        // gamma bez ściemniania: tylko filtr niebieskiego (domyślne 12%), czerwony pełny
        XCTAssertNil(try XCTUnwrap(gamma.last(aoc.id)))   // pełna jasność, filtr wyłączony: bez korekty kolorów
    }

    func testSetBrightnessLowKeepsDDCAtMinimumAndDimsSoftware() throws {
        let c = control()
        try c.setBrightness(aoc.uuid, level: 0.1)
        XCTAssertEqual(aocMon.writes.last?.code, 0x10); XCTAssertEqual(aocMon.writes.last?.value, 0)
        let sw = CombinedBrightness.split(level: 0.1).software
        let t = try XCTUnwrap(gamma.last(aoc.id) ?? nil)
        XCTAssertEqual(Double(t.red[255]), sw, accuracy: 1e-6)
    }

    func testDDCWriteSkippedWhenValueUnchanged() throws {
        let c = control()
        try c.setBrightness(aoc.uuid, level: 0.1); try c.setBrightness(aoc.uuid, level: 0.05)
        XCTAssertEqual(aocMon.writes.filter { $0.code == 0x10 }.count, 1)   // oba poziomy = DDC 0
    }

    func testDDCFailureStillAppliesSoftwareAndReportsNote() throws {
        aocMon.failWrites = true
        let r = try control().setBrightness(aoc.uuid, level: 0.1)
        XCTAssertNotNil(r.note)
        XCTAssertNotNil(gamma.last(aoc.id) ?? nil)
        XCTAssertEqual(r.level, 0.1)
    }

    func testNoDDCServiceReportsNoteAndDoesNotThrow() throws {
        prov.monitors[aoc.uuid] = nil
        let r = try control().setBrightness(aoc.uuid, level: 0.9)
        XCTAssertNotNil(r.note)
    }

    func testUnknownOrInactiveDisplayThrows() {
        XCTAssertThrowsError(try control().setBrightness("NIE-MA", level: 0.5))
        api.displays.removeAll { $0.uuid == aoc.uuid }
        XCTAssertThrowsError(try control().setBrightness(aoc.uuid, level: 0.5)) { XCTAssertEqual($0 as? DismenaError, .notActive(aoc.uuid)) }
    }

    func testBuiltinUsesSystemBrightnessAndNoDDCOrDim() throws {
        let c = control()
        let r = try c.setBrightness(mbp.uuid, level: 0.3)
        XCTAssertNil(r.note)
        XCTAssertEqual(builtin.setCalls.last?.1 ?? -1, 0.3, accuracy: 1e-9)
        XCTAssertEqual(prov.asked, 0)
        XCTAssertTrue(aocMon.writes.isEmpty && lgMon.writes.isEmpty)
        // ekran wbudowany: brak ściemniania programowego (tabela tylko z filtrem niebieskiego)
        XCTAssertTrue(gamma.applied.allSatisfy { $0.0 != mbp.id || ($0.1?.red[255] ?? 1) == 1 })
    }

    func testBuiltinFailureReportsNote() throws {
        builtin.failSet = true
        XCTAssertNotNil(try control().setBrightness(mbp.uuid, level: 0.3).note)
    }

    func testAdjustBuiltinStartsFromSystemLevel() throws {
        builtin.level = 0.5
        try control().adjustBrightness(mbp.uuid, by: 1.0 / 16)
        XCTAssertEqual(builtin.setCalls.last?.1 ?? -1, 0.5625, accuracy: 1e-9)
    }

    // MARK: synchronizacja

    func testSyncOffLeavesOtherMonitorAlone() throws {
        try control().setBrightness(aoc.uuid, level: 0.8)
        XCTAssertTrue(lgMon.writes.isEmpty)
    }

    func testSyncOnCopiesLevelToOtherExternalsButNotBuiltin() throws {
        let c = control(); c.syncBrightness = true
        try c.setBrightness(aoc.uuid, level: 0.625)
        XCTAssertEqual(lgMon.writes.last?.code, 0x10); XCTAssertEqual(lgMon.writes.last?.value, 50)
        XCTAssertTrue(builtin.setCalls.isEmpty)
        XCTAssertEqual(c.snapshot()[lg.uuid]?.brightness ?? -1, 0.625, accuracy: 1e-9)
    }

    func testSyncPeerFailureDoesNotBlockSource() throws {
        lgMon.failWrites = true
        let c = control(); c.syncBrightness = true
        let r = try c.setBrightness(aoc.uuid, level: 0.9)
        XCTAssertEqual(aocMon.writes.last?.code, 0x10)
        XCTAssertNotNil(r.note)
    }

    func testSyncFromBuiltinDoesNotTouchExternals() throws {
        let c = control(); c.syncBrightness = true
        try c.setBrightness(mbp.uuid, level: 0.4)
        XCTAssertTrue(aocMon.writes.isEmpty && lgMon.writes.isEmpty)
    }

    // MARK: głośność

    func testVolumeWritesDDC0x62() throws {
        let r = try control().setVolume(aoc.uuid, level: 0.4)
        XCTAssertEqual(aocMon.writes.last?.code, 0x62); XCTAssertEqual(aocMon.writes.last?.value, 40)
        XCTAssertEqual(r.osd.symbol, "speaker.wave.2.fill")
    }

    func testVolumeUsesMonitorMax() throws {
        aocMon.maxes[0x62] = 50
        try control().setVolume(aoc.uuid, level: 0.5)
        XCTAssertEqual(aocMon.writes.last?.value, 25)
    }

    func testMuteToggleWritesVCP0x8D() throws {
        let c = control()
        let a = try c.toggleMute(aoc.uuid)
        XCTAssertTrue(a.muted); XCTAssertEqual(aocMon.writes.last?.code, 0x8D); XCTAssertEqual(aocMon.writes.last?.value, 1)
        XCTAssertEqual(a.osd.symbol, "speaker.slash.fill"); XCTAssertEqual(a.osd.segments, 0)
        let b = try c.toggleMute(aoc.uuid)
        XCTAssertFalse(b.muted); XCTAssertEqual(aocMon.writes.last?.value, 2)
    }

    func testVolumeChangeWhileMutedUnmutes() throws {
        let c = control()
        try c.toggleMute(aoc.uuid)
        let r = try c.setVolume(aoc.uuid, level: 0.3)
        XCTAssertFalse(r.muted); XCTAssertFalse(c.snapshot()[aoc.uuid]!.muted)
        XCTAssertTrue(aocMon.writes.contains { $0.code == 0x8D && $0.value == 2 })
    }

    /// nieudany zapis nie może oznaczyć monitora jako odciszonego; następna zmiana ponawia odciszenie.
    func testFailedUnmuteKeepsMutedAndNextVolumeRetries() throws {
        let c = control()
        try c.toggleMute(aoc.uuid)
        aocMon.failWrites = true
        let r = try c.setVolume(aoc.uuid, level: 0.3)
        XCTAssertNotNil(r.note)
        XCTAssertTrue(r.muted)
        XCTAssertTrue(c.snapshot()[aoc.uuid]!.muted)
        aocMon.failWrites = false
        let r2 = try c.setVolume(aoc.uuid, level: 0.5)
        XCTAssertNil(r2.note); XCTAssertFalse(r2.muted)
        XCTAssertFalse(c.snapshot()[aoc.uuid]!.muted)
        XCTAssertEqual(aocMon.writes.last?.code, 0x8D); XCTAssertEqual(aocMon.writes.last?.value, 2)
    }

    func testVolumeOnBuiltinRefused() {
        XCTAssertThrowsError(try control().setVolume(mbp.uuid, level: 0.5))
        XCTAssertThrowsError(try control().toggleMute(mbp.uuid))
    }

    func testVolumeFailureReportedInNote() throws {
        aocMon.failWrites = true
        XCTAssertNotNil(try control().setVolume(aoc.uuid, level: 0.5).note)
    }

    // MARK: niebieski

    func testUntouchedDisplayKeepsItsColorProfile() {
        var log: [String] = []
        let g = CGGammaAPI(set: { id, _ in log.append("set \(id)") }, restore: { log.append("restore") })
        g.apply(displayID: 1, table: nil)
        g.restoreAll()
        XCTAssertEqual(log, [])                       // świeża instalacja nie rusza kalibracji
        g.apply(displayID: 1, table: .make(dim: 0.5, blue: 0))
        g.apply(displayID: 2, table: .make(dim: 1, blue: 0.3))
        g.apply(displayID: 1, table: nil)
        XCTAssertEqual(log, ["set 1", "set 2", "restore", "set 2"])   // korekta drugiego ekranu zostaje
        g.restoreAll(); g.restoreAll()
        XCTAssertEqual(log.filter { $0 == "restore" }.count, 2)
    }

    func testBlueIsOffByDefaultAndTable() throws {
        XCTAssertEqual(DisplayLevels().blue, 0)
        let t = GammaTable.make(dim: 1, blue: 0.12)
        XCTAssertEqual(t.red[255], 1, accuracy: 1e-6)
        XCTAssertEqual(Double(t.blue[255]), 1 - 0.65 * 0.12, accuracy: 1e-6)
        XCTAssertEqual(t.blue[0], 0)
        XCTAssertLessThan(t.blue[128], t.red[128])
    }

    func testBlueZeroAtFullBrightnessUsesIdentity() throws {
        let c = control()
        try c.setBrightness(aoc.uuid, level: 1)
        try c.setBlue(aoc.uuid, fraction: 0)
        let last = try XCTUnwrap(gamma.last(aoc.id))   // ustawiano
        XCTAssertNil(last)                              // nil = tożsamość
    }

    func testBlueClampedAndIndependentPerDisplay() throws {
        let c = control()
        try c.setBlue(aoc.uuid, fraction: 5)
        try c.setBlue(lg.uuid, fraction: 0.3)
        XCTAssertEqual(c.snapshot()[aoc.uuid]?.blue, 1)
        XCTAssertEqual(c.snapshot()[lg.uuid]?.blue, 0.3)
        XCTAssertEqual(Double(try XCTUnwrap(gamma.last(aoc.id) ?? nil).blue[255]), 0.35, accuracy: 1e-6)
    }

    func testReapplyGammaAndRestore() {
        let c = control()
        c.reapplyGamma()
        XCTAssertEqual(Set(gamma.applied.map { $0.0 }), [mbp.id, lg.id, aoc.id])
        c.restoreGamma(); XCTAssertEqual(gamma.restored, 1)
    }

    // MARK: trwałość i odczyt sprzętu

    func testLevelsPersistAcrossInstances() throws {
        let c = control()
        try c.setBrightness(aoc.uuid, level: 0.7); try c.setVolume(aoc.uuid, level: 0.2); try c.setBlue(aoc.uuid, fraction: 0.4)
        let l = control().snapshot()[aoc.uuid]
        XCTAssertEqual(l, DisplayLevels(brightness: 0.7, volume: 0.2, muted: false, blue: 0.4))
    }

    func testCorruptLevelsFileFallsBackToDefaults() throws {
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try Data("{nie json".utf8).write(to: tmp.appendingPathComponent("levels.json"))
        XCTAssertTrue(control().snapshot().isEmpty)
    }

    func testRefreshReadsBrightnessAndVolumeFromMonitor() {
        aocMon.values[0x10] = 80; aocMon.values[0x62] = 25
        let c = control()
        XCTAssertTrue(c.refreshFromHardware(aoc.uuid))
        let l = c.snapshot()[aoc.uuid]!
        XCTAssertEqual(l.brightness, 0.25 + 0.8 * 0.75, accuracy: 1e-9)
        XCTAssertEqual(l.volume, 0.25, accuracy: 1e-9)
    }

    func testRefreshKeepsSoftwareDimLevelWhenDDCAtMinimum() throws {
        let c = control()
        try c.setBrightness(aoc.uuid, level: 0.1)       // DDC 0 + dim
        XCTAssertTrue(c.refreshFromHardware(aoc.uuid))
        XCTAssertEqual(c.snapshot()[aoc.uuid]!.brightness, 0.1, accuracy: 1e-9)
    }

    func testRefreshWithoutVolumeSupportReturnsFalse() {
        aocMon.unsupported = [0x62]
        XCTAssertFalse(control().refreshFromHardware(aoc.uuid))
    }

    func testUnreadableMonitorIsReadOnlyOnceForMax() throws {
        aocMon.unsupported = [0x10]
        let c = control()
        try c.setBrightness(aoc.uuid, level: 0.9); try c.setBrightness(aoc.uuid, level: 0.8); try c.setBrightness(aoc.uuid, level: 0.7)
        XCTAssertEqual(aocMon.writes.filter { $0.code == 0x10 }.count, 3)   // zapisy idą z max=100
        XCTAssertEqual(aocMon.reads, 4)   // tylko jeden nieudany odczyt max (4 próby), nie po jednym na zapis
    }

    func testRefreshReadsMuteState() {
        aocMon.values[0x8D] = 1
        let c = control(); c.refreshFromHardware(aoc.uuid)
        XCTAssertTrue(c.snapshot()[aoc.uuid]!.muted)
    }

    func testActiveUUIDsListsCurrentDisplays() {
        XCTAssertEqual(Set(control().activeUUIDs()), [mbp.uuid, lg.uuid, aoc.uuid])
    }

    func testRefreshBuiltinTakesSystemLevel() {
        builtin.level = 0.77
        let c = control(); c.refreshFromHardware(mbp.uuid)
        XCTAssertEqual(c.snapshot()[mbp.uuid]!.brightness, 0.77, accuracy: 1e-9)
    }

    // MARK: klawisze

    func data1(code: Int, state: Int, rep: Int = 0) -> Int { (code << 16) | (state << 8) | rep }

    func testMediaKeyDecode() {
        XCTAssertEqual(MediaKeyEvent.decode(data1: data1(code: 2, state: 0xA)), MediaKeyEvent(key: .brightnessUp, isDown: true, isRepeat: false))
        XCTAssertEqual(MediaKeyEvent.decode(data1: data1(code: 3, state: 0xB))?.isDown, false)
        XCTAssertEqual(MediaKeyEvent.decode(data1: data1(code: 0, state: 0xA, rep: 1)), MediaKeyEvent(key: .volumeUp, isDown: true, isRepeat: true))
        XCTAssertEqual(MediaKeyEvent.decode(data1: data1(code: 1, state: 0xA))?.key, .volumeDown)
        XCTAssertEqual(MediaKeyEvent.decode(data1: data1(code: 7, state: 0xA))?.key, .mute)
        XCTAssertNil(MediaKeyEvent.decode(data1: data1(code: 16, state: 0xA)))   // play/pause
        XCTAssertNil(MediaKeyEvent.decode(data1: data1(code: 2, state: 0x5)))
    }

    func testRouteByCursorDisplay() {
        let ds = [mbp, lg, aoc]
        XCTAssertEqual(MediaKeyRouter.route(.brightnessUp, at: CGPoint(x: 100, y: 100), displays: ds, enabled: true), .handle(uuid: lg.uuid))
        XCTAssertEqual(MediaKeyRouter.route(.volumeUp, at: CGPoint(x: 3400, y: 10), displays: ds, enabled: true), .handle(uuid: aoc.uuid))
        XCTAssertEqual(MediaKeyRouter.route(.brightnessUp, at: CGPoint(x: -100, y: 100), displays: ds, enabled: true), .passThrough)   // MacBook
        XCTAssertEqual(MediaKeyRouter.route(.brightnessUp, at: CGPoint(x: 99999, y: 0), displays: ds, enabled: true), .passThrough)
        XCTAssertEqual(MediaKeyRouter.route(.brightnessUp, at: CGPoint(x: 100, y: 100), displays: ds, enabled: false), .passThrough)
    }

    func testRouteBoundaryBelongsToNextDisplay() {
        XCTAssertEqual(MediaKeyRouter.display(at: CGPoint(x: 3360, y: 0), in: [lg, aoc])?.uuid, aoc.uuid)
        XCTAssertEqual(MediaKeyRouter.display(at: CGPoint(x: 3359, y: 1889), in: [lg, aoc])?.uuid, lg.uuid)
    }

    func testKeyStepsAndFineStep() throws {
        let c = control()
        try c.setBrightness(aoc.uuid, level: 0.5)
        let r = try c.handle(.brightnessUp, uuid: aoc.uuid, fine: false)
        XCTAssertEqual(r.level, 0.5625, accuracy: 1e-9)
        let f = try c.handle(.brightnessDown, uuid: aoc.uuid, fine: true)
        XCTAssertEqual(f.level, 0.5625 - 1.0 / 64, accuracy: 1e-9)
        XCTAssertEqual(r.osd.segments, 9)
    }

    func testKeyBrightnessClampsAtEnds() throws {
        let c = control()
        try c.setBrightness(aoc.uuid, level: 0.99)
        XCTAssertEqual(try c.handle(.brightnessUp, uuid: aoc.uuid, fine: false).level, 1)
        try c.setBrightness(aoc.uuid, level: 0.01)
        XCTAssertEqual(try c.handle(.brightnessDown, uuid: aoc.uuid, fine: false).level, 0)
    }

    func testKeyVolumeAndMute() throws {
        let c = control()
        try c.setVolume(aoc.uuid, level: 0.5)
        XCTAssertEqual(try c.handle(.volumeDown, uuid: aoc.uuid, fine: false).level, 0.4375, accuracy: 1e-9)
        XCTAssertTrue(try c.handle(.mute, uuid: aoc.uuid, fine: false).muted)
    }

    // MARK: OSD

    func testOSDSegmentsAndSymbols() {
        XCTAssertEqual(OSDContent.segments(0), 0); XCTAssertEqual(OSDContent.segments(1), 16)
        XCTAssertEqual(OSDContent.segments(0.5), 8); XCTAssertEqual(OSDContent.segments(2), 16); XCTAssertEqual(OSDContent.segments(-1), 0)
        let b = OSDContent.make(kind: .brightness, level: 0.5, muted: false, name: "AOC")
        XCTAssertEqual(b, OSDContent(symbol: "sun.max.fill", segments: 8, caption: "AOC"))
        XCTAssertEqual(OSDContent.make(kind: .volume, level: 0, muted: false, name: "x").symbol, "speaker.slash.fill")
        XCTAssertEqual(OSDContent.make(kind: .volume, level: 0.2, muted: false, name: "x").symbol, "speaker.wave.1.fill")
        XCTAssertEqual(OSDContent.make(kind: .volume, level: 0.9, muted: false, name: "x").symbol, "speaker.wave.3.fill")
    }

    // MARK: ograniczenia DDC i config

    func testAllowlistKeepsStandbyForbidden() {
        for c: UInt8 in [0x10, 0x62, 0x8D, 0x60] { XCTAssertNoThrow(try DDCPacket.setVCP(c, value: 1)) }
        for c: UInt8 in [0xD6, 0x12, 0x00, 0xE1] {
            XCTAssertThrowsError(try DDCPacket.setVCP(c, value: 1)) { XCTAssertEqual($0 as? DismenaError, .forbiddenVCP(c)) }
            XCTAssertThrowsError(try DDCPacket.getVCP(c))
        }
    }

    func testBrightnessPacketBytes() throws {
        let p = try DDCPacket.setVCP(VCP.brightness, value: 0x0032)
        XCTAssertEqual(Array(p.prefix(5)), [0x84, 0x03, 0x10, 0x00, 0x32])
    }

    func testControllerReadAndWriteGeneric() throws {
        let m = FakeMonitor()
        let c = DDCController(transport: m, sleep: { _ in })
        XCTAssertEqual(try c.read(0x10).current, 50)
        XCTAssertThrowsError(try c.read(0xD6))
        XCTAssertThrowsError(try c.write(0x10, value: 70000))
        try c.write(0x10, value: 12); XCTAssertEqual(m.values[0x10], 12)
    }

    func testConfigNewFieldsDefaultsAndOldConfig() throws {
        XCTAssertFalse(DismenaConfig.fixture.syncBrightness); XCTAssertTrue(DismenaConfig.fixture.mediaKeys)
        var c = DismenaConfig.fixture; c.syncBrightness = true; c.mediaKeys = false
        let back = try JSONDecoder().decode(DismenaConfig.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(back, c)
        let old = #"{"aliases":{},"inputs":{},"presets":[],"hotkeys":[]}"#
        let d = try JSONDecoder().decode(DismenaConfig.self, from: Data(old.utf8))
        XCTAssertFalse(d.syncBrightness); XCTAssertTrue(d.mediaKeys)
    }
}
