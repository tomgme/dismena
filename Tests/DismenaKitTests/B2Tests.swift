import XCTest
@testable import DismenaKit

final class MockWindows: WindowAPI {
    var trusted = true
    var list: [WindowInfo]
    var moves: [(Int, Int, Int, Int, Int)] = []
    var failMoveFor: Set<Int> = []
    var failSizeOnceFor: Set<Int> = []
    /// Najmniejsza szerokość, na jaką zgadza się program.
    var minWidth: [Int: Int] = [:]
    init(_ l: [WindowInfo]) { list = l }
    var isTrusted: Bool { trusted }
    /// W mocku `handle` jest stały przez życie okna, więc służy też za numer okna (CGWindowID), jeśli test go nie poda.
    /// `noWindowIDs` = system nie podał numeru (np. brak symbolu AX).
    var noWindowIDs = false
    func listWindows() -> [WindowInfo] {
        list.map { var w = $0; w.windowID = noWindowIDs ? nil : (w.windowID ?? UInt32(w.handle)); return w }
    }
    func move(_ w: WindowInfo, x: Int, y: Int, width: Int, height: Int) throws {
        if failMoveFor.contains(w.handle) { throw DismenaError.ddcFailure("mock") }
        if failSizeOnceFor.remove(w.handle) != nil {   // położenie przyjęte, rozmiar odrzucony
            if let i = list.firstIndex(where: { $0.handle == w.handle }) { list[i].x = x; list[i].y = y }
            throw DismenaError.ddcFailure("mock")
        }
        moves.append((w.handle, x, y, width, height))
        if let i = list.firstIndex(where: { $0.handle == w.handle }) {
            list[i].x = x; list[i].y = y; list[i].width = max(width, minWidth[w.handle] ?? 0); list[i].height = height
        }
    }
}

final class B2Tests: XCTestCase {
    var tmp: URL!
    override func setUp() { tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-b2-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: tmp) }

    let mb = DisplayInfo(id: 1, uuid: "MB-UUID", name: "Built-in", x: 3360, y: 0, width: 1512, height: 982, isBuiltin: true)

    func make(_ api: MockAPI, windows: WindowLayoutHandling? = nil) -> (DisplayManager, StateStore) {
        let store = StateStore(url: tmp.appendingPathComponent("state.json"))
        return (DisplayManager(api: api, store: store, config: .fixture, sleep: { _ in }, reappearTimeout: 2, windows: windows), store)
    }

    // MARK: nowy ekran główny

    func testOffMainDisplayShiftsLayoutToPredictableNewMain() throws {
        // LG (główny, 0,0), AOC (3360,0). Off LG: nowy główny = AOC (lewy górny z pozostałych), układ przesunięty.
        let api = MockAPI([lg, aoc]); let (m, store) = make(api)
        try m.off("lg")
        XCTAssertEqual(api.displays.count, 1)
        XCTAssertEqual(api.displays[0].x, 0)
        XCTAssertEqual(api.displays[0].y, 0)
        XCTAssertTrue(api.originCalls.allSatisfy { $0.3 == .forSession })
        XCTAssertEqual(store.load().layoutBeforeOff.map(\.x).sorted(), [0, 3360])   // stary układ zapamiętany
    }

    func testNewMainPrefersBuiltinThenLeftmost() {
        XCTAssertEqual(DisplayManager.chooseNewMain([aoc, mb])?.uuid, "MB-UUID")
        var right = aoc; right.x = 5000
        var left = aoc; left.id = 9; left.uuid = "L"; left.x = 100
        XCTAssertEqual(DisplayManager.chooseNewMain([right, left])?.uuid, "L")
        XCTAssertNil(DisplayManager.chooseNewMain([]))
    }

    func testOffNonMainDoesNotShiftLayout() throws {
        let api = MockAPI([lg, aoc]); let (m, _) = make(api)
        try m.off("aoc")
        XCTAssertTrue(api.originCalls.isEmpty)
    }

    func testFailedOffRevertsShift() throws {
        let api = MockAPI([lg, aoc]); let (m, _) = make(api)
        api.failEnable = true
        XCTAssertThrowsError(try m.off("lg"))
        XCTAssertEqual(api.displays.first { $0.id == 4 }?.x, 0)
        XCTAssertEqual(api.displays.first { $0.id == 2 }?.x, 3360)
    }

    func testOnRestoresWholeLayoutIncludingMain() throws {
        let api = MockAPI([lg, aoc]); let (m, store) = make(api)
        try m.off("lg")
        api.returnOrigin = (-3360, 0)   // macOS wstawia LG w złym miejscu
        try m.on("lg")
        XCTAssertEqual(api.displays.first { $0.id == 4 }?.x, 0)
        XCTAssertEqual(api.displays.first { $0.id == 2 }?.x, 3360)
        XCTAssertTrue(store.load().disabled.isEmpty)
    }

    // MARK: okna

    func testWindowsCapturedOnOffAndRestoredOnOn() throws {
        let wins = MockWindows([
            WindowInfo(app: "com.a", title: "Doc", x: 100, y: 100, width: 800, height: 600, handle: 1),     // na LG
            WindowInfo(app: "com.b", title: "Mail", x: 4000, y: 100, width: 800, height: 600, handle: 2),   // na AOC
        ])
        let svc = WindowLayoutService(api: wins, store: WindowStore(url: tmp.appendingPathComponent("windows.json")))
        let api = MockAPI([lg, aoc]); let (m, _) = make(api, windows: svc)
        try m.off("lg")
        // macOS zepchnął okno LG na AOC
        wins.list[0].x = 3500; wins.list[0].y = 50; wins.list[0].width = 500
        try m.on("lg")
        XCTAssertEqual(wins.moves.count, 1)
        XCTAssertEqual(wins.moves[0].0, 1)
        XCTAssertEqual(wins.moves[0].1, 100)
        XCTAssertEqual(wins.moves[0].2, 100)
        XCTAssertEqual(wins.moves[0].3, 800)
        XCTAssertEqual(m.lastNotice, "Okna: przywrócono 1")
        XCTAssertTrue(svc.store.load().isEmpty)
    }

    /// okna o tym samym tytule są niejednoznaczne (kolejność listy bywa inna niż przy zapisie), więc zostają.
    func testSameTitleWindowsAreSkippedAsAmbiguous() throws {
        let wins = MockWindows([
            WindowInfo(app: "t", title: "", x: 10, y: 10, width: 300, height: 300, handle: 1),
            WindowInfo(app: "t", title: "", x: 400, y: 10, width: 300, height: 300, handle: 2),
        ])
        let svc = WindowLayoutService(api: wins, store: WindowStore(url: tmp.appendingPathComponent("w.json")))
        XCTAssertNil(svc.capture(display: lg))
        wins.list[0].x = 3400; wins.list[1].x = 3800
        XCTAssertEqual(svc.restore(displayUUID: lg.uuid), "Okna: pominięto 2 o powtórzonym tytule")
        XCTAssertEqual(wins.list.map(\.x), [3400, 3800])
        XCTAssertTrue(wins.moves.isEmpty)
    }

    func testWindowsNotTrustedReportsAndKeepsNothing() {
        let wins = MockWindows([WindowInfo(app: "a", title: "x", x: 0, y: 0, width: 300, height: 300, handle: 1)])
        wins.trusted = false
        let svc = WindowLayoutService(api: wins, store: WindowStore(url: tmp.appendingPathComponent("w.json")))
        XCTAssertNotNil(svc.capture(display: lg))
        XCTAssertTrue(svc.store.load().isEmpty)
        XCTAssertNil(svc.restore(displayUUID: lg.uuid))
    }

    func testMoveFailureCountedAndEntryCleared() {
        let wins = MockWindows([WindowInfo(app: "a", title: "x", x: 10, y: 10, width: 300, height: 300, handle: 1)])
        let svc = WindowLayoutService(api: wins, store: WindowStore(url: tmp.appendingPathComponent("w.json")))
        _ = svc.capture(display: lg)
        wins.list[0].x = 5000; wins.failMoveFor = [1]
        XCTAssertEqual(svc.restore(displayUUID: lg.uuid), "Okna: przywrócono 0, nie udało się 1")
        XCTAssertTrue(svc.store.load().isEmpty)
    }

    func testWindowRestoreFailureNeverBreaksOn() throws {
        final class Boom: WindowLayoutHandling {
            func capture(display: DisplayInfo) -> String? { "x" }
            func restore(displayUUID: String) -> String? { "y" }
        }
        let api = MockAPI([lg, aoc]); let (m, store) = make(api, windows: Boom())
        try m.off("aoc"); try m.on("aoc")
        XCTAssertTrue(store.load().disabled.isEmpty)
        XCTAssertEqual(m.lastNotice, "y")
    }

    func testFuseRecheckedAfterWindowCapture() throws {
        // Podczas zapisu okien znika drugi ekran: off nie może zostawić 0 aktywnych i nie zostawia wpisu w state.json.
        final class Vanish: WindowLayoutHandling {
            let api: MockAPI; init(_ a: MockAPI) { api = a }
            func capture(display: DisplayInfo) -> String? { api.displays.removeAll { $0.id != display.id }; return nil }
            func restore(displayUUID: String) -> String? { nil }
        }
        let api = MockAPI([lg, aoc]); let (m, store) = make(api, windows: Vanish(api))
        XCTAssertThrowsError(try m.off("aoc")) { XCTAssertEqual($0 as? DismenaError, .wouldLeaveNoDisplay) }
        XCTAssertTrue(store.load().disabled.isEmpty)
        XCTAssertTrue(api.calls.isEmpty)   // setEnabled nie wywołane
    }

    func testOrdinalCountedAcrossAllDisplays() throws {
        // Dwa okna o tym samym tytule: pierwsze na AOC, drugie na LG. Zapisujemy tylko LG, z ordinal 1.
        let wins = MockWindows([
            WindowInfo(app: "f", title: "Dok", x: 4000, y: 10, width: 300, height: 300, handle: 1),
            WindowInfo(app: "f", title: "Dok", x: 100, y: 10, width: 300, height: 300, handle: 2),
        ])
        let svc = WindowLayoutService(api: wins, store: WindowStore(url: tmp.appendingPathComponent("w.json")))
        XCTAssertNil(svc.capture(display: lg))
        XCTAssertEqual(svc.store.load()[lg.uuid]?.map(\.ordinal), [1])
        XCTAssertEqual(svc.store.load()[lg.uuid]?.map(\.siblings), [2])
        wins.list[1].x = 3500   // tylko okno LG zepchnięte
        // okna o tym samym tytule są niejednoznaczne - nie ruszamy żadnego (zamiast zgadywać po kolejności).
        XCTAssertEqual(svc.restore(displayUUID: lg.uuid), "Okna: pominięto 1 o powtórzonym tytule")
        XCTAssertEqual(wins.list.map(\.x), [4000, 3500])
    }

    /// jedno z dwóch okien o tym samym tytule zamknięto - ocalałe nie może dostać cudzego miejsca.
    func testRestoreSkipsWindowWhenSameTitleSiblingDisappeared() throws {
        let wins = MockWindows([
            WindowInfo(app: "f", title: "Dok", x: 4000, y: 10, width: 300, height: 300, handle: 1),
            WindowInfo(app: "f", title: "Dok", x: 100, y: 10, width: 300, height: 300, handle: 2),
        ])
        let svc = WindowLayoutService(api: wins, store: WindowStore(url: tmp.appendingPathComponent("w.json")))
        XCTAssertNil(svc.capture(display: lg))
        wins.list = [WindowInfo(app: "f", title: "Dok", x: 3500, y: 10, width: 300, height: 300, handle: 1)]   // ocalało okno z AOC
        _ = svc.restore(displayUUID: lg.uuid)
        XCTAssertEqual(wins.list.map(\.x), [3500])
        XCTAssertTrue(wins.moves.isEmpty)
    }

    func testRestoreMovesUniquelyTitledWindow() throws {
        let wins = MockWindows([WindowInfo(app: "f", title: "Jedyne", x: 100, y: 10, width: 300, height: 300, handle: 1)])
        let svc = WindowLayoutService(api: wins, store: WindowStore(url: tmp.appendingPathComponent("w.json")))
        XCTAssertNil(svc.capture(display: lg))
        wins.list[0].x = 3500
        XCTAssertEqual(svc.restore(displayUUID: lg.uuid), "Okna: przywrócono 1")
        XCTAssertEqual(wins.list.map(\.x), [100])
    }

    func testSequentialOffsKeepPerDisplayLayout() throws {
        // Trzy ekrany: off A (główny), potem off B; on A odtwarza układ z chwili off A dla aktywnych (C).
        let a = DisplayInfo(id: 10, uuid: DismenaConfig.lgUUID, name: "A", x: 0, y: 0, width: 1000, height: 800)
        let b = DisplayInfo(id: 11, uuid: DismenaConfig.aocUUID, name: "B", x: 1000, y: 0, width: 1000, height: 800)
        let c = DisplayInfo(id: 12, uuid: "C-UUID", name: "C", x: 2000, y: 0, width: 1000, height: 800)
        let api = MockAPI([a, b, c]); let (m, _) = make(api)
        try m.off("lg")
        try m.off("aoc")
        api.returnOrigin = (-1000, 0)
        try m.on("lg")
        XCTAssertEqual(api.displays.first { $0.id == 10 }?.x, 0)
        XCTAssertEqual(api.displays.first { $0.id == 12 }?.x, 2000)
    }

    // MARK: ochrona układu

    func testLayoutGuardRestoresRememberedLayoutAfterReplug() throws {
        let api = MockAPI([lg, aoc])
        let store = StateStore(url: tmp.appendingPathComponent("s.json"))
        let g = LayoutGuard(api: api, store: store)
        XCTAssertTrue(g.remember())
        XCTAssertFalse(g.remember())           // bez zmian = bez zapisu
        api.displays[1].x = 0; api.displays[1].y = 2000   // macOS ułożył AOC inaczej
        XCTAssertEqual(try g.protect(), 1)
        XCTAssertEqual(api.displays[1].x, 3360)
        XCTAssertEqual(api.displays[1].y, 0)
        XCTAssertEqual(try g.protect(), 0)     // idempotentne
    }

    func testLayoutGuardIgnoresUnknownSetAndSingleDisplay() throws {
        let api = MockAPI([lg])
        let g = LayoutGuard(api: api, store: StateStore(url: tmp.appendingPathComponent("s.json")))
        XCTAssertFalse(g.remember())
        XCTAssertEqual(try g.protect(), 0)
        api.displays = [lg, aoc]
        XCTAssertEqual(try g.protect(), 0)     // brak zapisu dla tego zestawu
    }

    func testOldStateWithoutKnownLayoutsStillDecodes() throws {
        let store = StateStore(url: tmp.appendingPathComponent("s.json"))
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try Data(#"{"disabled":[],"layoutBeforeOff":[]}"#.utf8).write(to: store.url)
        XCTAssertEqual(try store.loadStrict().knownLayouts.count, 0)
    }

    // MARK: blokada uśpienia

    func testSleepBlockerCreatesAndReleasesOnce() {
        var created = 0; var released: [UInt32] = []
        let b = SleepBlocker(create: { _ in created += 1; return 42 }, release: { released.append($0) })
        XCTAssertFalse(b.isActive)
        XCTAssertTrue(b.set(true)); XCTAssertTrue(b.set(true))
        XCTAssertEqual(created, 1)
        XCTAssertTrue(b.set(false)); XCTAssertTrue(b.set(false))
        XCTAssertEqual(released, [42])
        XCTAssertFalse(b.isActive)
    }

    func testSleepBlockerReportsRefusal() {
        let b = SleepBlocker(create: { _ in nil }, release: { _ in })
        XCTAssertFalse(b.set(true))
        XCTAssertFalse(b.isActive)
    }

    func testSleepBlockerReleasesOnDeinit() {
        var released = 0
        var b: SleepBlocker? = SleepBlocker(create: { _ in 7 }, release: { _ in released += 1 })
        b?.set(true); b = nil
        XCTAssertEqual(released, 1)
    }

    func testSleepBlockedByDefaultOff() { XCTAssertFalse(DismenaConfig.fixture.preventSleep) }

    // MARK: config, menu, walidacja

    func testOldConfigWithoutNewFieldsDecodesWithDefaults() throws {
        let json = #"{"aliases":{"aoc":"\#(DismenaConfig.aocUUID)"},"inputs":{"mac":16,"tgpc":null},"presets":[],"hotkeys":[]}"#
        let c = try JSONDecoder().decode(DismenaConfig.self, from: Data(json.utf8))
        XCTAssertFalse(c.preventSleep); XCTAssertTrue(c.protectLayout); XCTAssertTrue(c.restoreWindows)
        XCTAssertNil(c.inputs["tgpc"]!)
    }

    func testDefaultPolishMenuAndInputs() {
        let c = DismenaConfig.fixture
        XCTAssertEqual(c.presets.map(\.name), ["AOC: odłącz/podłącz", "AOC na komputer PC", "AOC z powrotem na Maca"])
        XCTAssertEqual(try c.inputCode("tgpc", display: "aoc"), 17)
        XCTAssertEqual(try c.inputCode("mac", display: "aoc"), 16)
        XCTAssertEqual(c.hotkeys[0].symbols, "⌃⌥⌘A")
        XCTAssertEqual(c.hotkeys[0].preset, "AOC: odłącz/podłącz")
        XCTAssertNoThrow(try c.validate())
    }

    func testDescribeGivesHintsWithInputsAndHotkey() {
        let c = DismenaConfig.fixture
        XCTAssertTrue(c.describe(c.presets[0]).contains("drugi komputer (wejście 17)"))
        XCTAssertTrue(c.describe(c.presets[0]).hasSuffix("Skrót ⌃⌥⌘A"))
        XCTAssertTrue(c.describe(c.presets[1]).lowercased().contains("przełącza aoc na drugi komputer (wejście 17)"))
        XCTAssertTrue(c.describe(c.presets[2]).contains("Mac (wejście 16)"))
        var custom = Preset(name: "x", actions: []); custom.hint = "własny opis"
        XCTAssertEqual(c.describe(custom), "własny opis")
    }

    func testPCPresetsUnavailableUntilInputSet() {
        var c = DismenaConfig.fixture
        XCTAssertNil(c.unavailableReason(c.presets[1]))
        c.inputs["tgpc"] = .some(nil)
        XCTAssertNotNil(c.unavailableReason(c.presets[1]))
        XCTAssertNil(c.unavailableReason(c.presets[0]))   // smart-toggle działa bez DDC
        XCTAssertNil(c.unavailableReason(c.presets[2]))   // powrót na Maca nie zależy od wejścia PC
    }

    func testValidationRejectsBadSettings() {
        var c = DismenaConfig.fixture
        c.aliases["AOC2"] = DismenaConfig.aocUUID
        XCTAssertThrowsError(try c.validate())
        c = .fixture; c.aliases["lg2"] = DismenaConfig.lgUUID
        XCTAssertThrowsError(try c.validate())            // dwa aliasy na ten sam monitor
        c = .fixture; c.inputs["tgpc"] = 300
        XCTAssertThrowsError(try c.validate())
        c = .fixture; c.hotkeys.append(c.hotkeys[0])
        XCTAssertThrowsError(try c.validate())            // powtórzony skrót
        c = .fixture; c.hotkeys[0].modifiers = []
        XCTAssertThrowsError(try c.validate())
        c = .fixture; c.hotkeys[0].key = "#"
        XCTAssertThrowsError(try c.validate())
        c = .fixture; c.hotkeys[0].preset = "nie ma"
        XCTAssertThrowsError(try c.validate())
    }
}
