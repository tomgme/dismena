import XCTest
@testable import DismenaKit

final class TilerTests: XCTestCase {
    let aoc = CGRect(x: 3360, y: 0, width: 3360, height: 1890)
    let area = CGRect(x: 3360, y: 30, width: 3360, height: 1860)

    func win(_ id: Int, x: Int, y: Int = 100, tileable: Bool = true) -> WindowInfo {
        var w = WindowInfo(app: "a", title: "t\(id)", x: x, y: y, width: 400, height: 300, handle: id)
        w.tileable = tileable
        return w
    }
    /// Dwa takty: pierwszy widzi zmianę, drugi potwierdza, że zestaw się ustalił.
    @discardableResult
    func settle(_ t: WindowTiler, _ ids: [Int]) -> Int {
        let v = ids.map(UInt32.init)
        return (0..<2).map { _ in t.tick(visible: v, display: aoc, area: area, layout: .equal, mouseDown: false) }.reduce(0, +)
    }

    func testGridFitsWithoutOverlap() {
        for l in TileLayout.allCases { for n in 0...10 {
            let g = WindowTiler.grid(n, l, in: area)
            XCTAssertEqual(g.count, n)
            for (i, r) in g.enumerated() {
                XCTAssertTrue(area.contains(r), "\(l) \(n)/\(i)")
                for o in g[(i + 1)...] { XCTAssertFalse(r.intersects(o), "\(l) \(n)/\(i)") }
            }
        } }
        for n in 1...10 { XCTAssertEqual(Set(WindowTiler.grid(n, .equal, in: area).map { "\($0.size)" }).count, 1, "\(n)") }
        for n in 3...10 { let g = WindowTiler.grid(n, .twoBig, in: area); XCTAssertTrue(g[2...].allSatisfy { $0.width * $0.height < g[0].width * g[0].height * 0.63 }, "\(n)") }
        let big = WindowTiler.grid(6, .twoBig, in: area)
        XCTAssertEqual(big[0].height / (big[0].height + big[5].height), 0.618, accuracy: 0.002)
        XCTAssertEqual(big[0].size, big[1].size)
        XCTAssertGreaterThan(big[0].width, big[2].width * 1.9)
    }

    func testArrangeTakesFrontTenKeepsPositionsAndLeavesOtherMonitors() {
        // Lista od wierzchu: 11 jest na samym spodzie, 12 leży na innym monitorze.
        let m = MockWindows((1...11).map { win($0, x: 6500 - $0 * 250) } + [win(12, x: 10)])
        let t = WindowTiler(api: m)
        let r = t.arrange(visible: [12] + (1...11).map(UInt32.init), display: aoc, area: area, layout: .twoBig)
        XCTAssertEqual(r?.moved, 10); XCTAssertEqual(r?.failed, 0)
        XCTAssertEqual(m.moves.map(\.0), Array((1...10).reversed()))   // od lewej, jak stały
        // Układanie automatyczne zaraz po poleceniu niczego nie przestawia.
        m.moves = []
        XCTAssertEqual(settle(t, Array(1...12)), 0)
    }

    /// Małe okno puszczone na dużym polu staje się duże, a kolejność przeżywa następne układanie.
    func testDropSwapsPlacesAndIsRemembered() {
        let m = MockWindows((1...6).map { win($0, x: 3400 + $0 * 100) })
        let t = WindowTiler(api: m)
        _ = t.arrange(visible: [1, 2, 3, 4, 5, 6], display: aoc, area: area, layout: .twoBig)
        let g = WindowTiler.grid(6, .twoBig, in: area)
        m.moves = []
        XCTAssertEqual(t.drop(5, at: CGPoint(x: g[0].midX, y: g[0].midY), visible: m.list.map { UInt32($0.handle) }, display: aoc, area: area, layout: .twoBig), 2)
        for (id, r) in [(5, g[0]), (1, g[4])] {
            let mv = m.moves.first { $0.0 == id }!
            XCTAssertEqual([mv.1, mv.2, mv.3, mv.4], [Int(r.minX), Int(r.minY), Int(r.width), Int(r.height)])
        }
        XCTAssertEqual(settle(t, Array(1...6)), 0)
        m.moves = []
        _ = t.arrange(visible: [1, 2, 3, 4, 5, 6], display: aoc, area: area, layout: .equal)
        XCTAssertEqual(m.moves.first?.0, 5)
        // Własne pole: wraca na miejsce, nikt inny się nie rusza. Poza układem i obce okno: nic.
        m.moves = []
        t.drop(5, at: CGPoint(x: area.minX + 50, y: area.minY + 50), visible: m.list.map { UInt32($0.handle) }, display: aoc, area: area, layout: .equal)
        XCTAssertTrue(m.moves.allSatisfy { $0.0 == 5 })
        m.moves = []
        XCTAssertEqual(t.drop(5, at: CGPoint(x: 10, y: 10), visible: m.list.map { UInt32($0.handle) }, display: aoc, area: area, layout: .equal), 0)
        XCTAssertEqual(t.drop(99, at: CGPoint(x: g[0].midX, y: g[0].midY), visible: m.list.map { UInt32($0.handle) }, display: aoc, area: area, layout: .equal), 0)
        XCTAssertTrue(m.moves.isEmpty)
    }

    /// Kursor na krawędzi ekranu, w odstępie albo na pasku menu to nadal upuszczenie na najbliższe pole.
    func testDropOutsideSlotTakesNearest() {
        for p in [CGPoint(x: aoc.minX, y: 500), CGPoint(x: aoc.minX + 900, y: aoc.minY + 1), CGPoint(x: aoc.minX + 1, y: aoc.minY)] {
            let m = MockWindows((1...6).map { win($0, x: 3400 + $0 * 100) })
            let t = WindowTiler(api: m)
            _ = t.arrange(visible: [1, 2, 3, 4, 5, 6], display: aoc, area: area, layout: .twoBig)
            XCTAssertEqual(t.drop(6, at: p, visible: m.list.map { UInt32($0.handle) }, display: aoc, area: area, layout: .twoBig), 2, "\(p)")
            XCTAssertEqual(m.list[5].x, m.list.map(\.x).min())
        }
    }

    func testDropLeavesPartnerMovedToOtherMonitor() {
        let m = MockWindows((1...6).map { win($0, x: 3400 + $0 * 100) })
        let t = WindowTiler(api: m)
        _ = t.arrange(visible: [1, 2, 3, 4, 5, 6], display: aoc, area: area, layout: .equal)
        let g = WindowTiler.grid(6, .equal, in: area)
        m.list[0].x = 100; m.list[5].x = 6700   // 1 jest na LG, 6 trzymane za róg ma środek poza monitorem
        m.moves = []
        t.drop(6, at: CGPoint(x: g[0].midX, y: g[0].midY), visible: m.list.map { UInt32($0.handle) }, display: aoc, area: area, layout: .equal)
        XCTAssertEqual(m.moves.map(\.0), [6])
        XCTAssertEqual(m.list[5].x, Int(g[0].minX))
    }

    func testWindowWiderThanSlotStaysOnMonitor() {
        let m = MockWindows((1...6).map { win($0, x: 3400 + $0 * 100) })
        m.minWidth = [6: 1500]
        let t = WindowTiler(api: m)
        _ = t.arrange(visible: [1, 2, 3, 4, 5, 6], display: aoc, area: area, layout: .equal)
        XCTAssertEqual(m.list[5].x + m.list[5].width, Int(area.maxX))
    }

    func testSpacesParsingSkipsFullScreenAndUnknown() {
        let r = TileScreen.parse([
            ["Display Identifier": "aa", "Current Space": ["type": 0, "uuid": "bb"]],
            ["Display Identifier": "cc", "Current Space": ["type": 4, "uuid": "dd"]],
            ["Display Identifier": "Main", "Current Space": ["type": 0, "uuid": ""]],
            ["x": 1]])
        XCTAssertEqual(r, ["AA": "BB", "MAIN": "PIERWSZE"])
    }

    func testArrangeWithoutPermission() {
        let m = MockWindows([win(1, x: 3400)]); m.trusted = false
        XCTAssertNil(WindowTiler(api: m).arrange(visible: [1], display: aoc, area: area, layout: .equal))
        XCTAssertTrue(m.moves.isEmpty)
    }

    func testOtherMonitorIsNeverTouched() {
        let m = MockWindows([win(1, x: 10), win(2, x: 4000)])
        let t = WindowTiler(api: m)
        settle(t, [1, 2])   // nawet gdyby numer okna z LG trafił na listę widocznych
        XCTAssertEqual(m.moves.map(\.0), [2])
    }

    /// Każde nowe okno dostaje miejsce i wszystkie zostają równe; jedenaste czeka.
    func testNewWindowsGetPlaceUpToTen() {
        let m = MockWindows([win(1, x: 3400)])
        let t = WindowTiler(api: m)
        settle(t, [1])
        for n in 2...10 {
            m.list.append(win(n, x: 3400 + n * 100)); settle(t, Array(1...n))
            XCTAssertEqual(Set(m.list.map { "\($0.width)x\($0.height)" }).count, 1, "\(n)")
            XCTAssertEqual(Set(m.list.map { "\($0.x),\($0.y)" }).count, n)
        }
        m.moves = []; m.list.append(win(11, x: 5000))
        XCTAssertEqual(settle(t, Array(1...11)), 0)
        m.list.removeAll { $0.handle == 2 }
        settle(t, [1] + Array(3...11))
        XCTAssertTrue(m.moves.contains { $0.0 == 11 })
    }

    func testDropRolledBackWhenPartnerRefuses() {
        let m = MockWindows((1...4).map { win($0, x: 3400 + $0 * 100) })
        let t = WindowTiler(api: m)
        _ = t.arrange(visible: [1, 2, 3, 4], display: aoc, area: area, layout: .equal)
        m.list[0].width -= 200   // rozmiar poprawiony ręcznie też wraca
        let before = m.list
        for refuse in [1, 4] {
            m.failSizeOnceFor = [refuse]
            t.drop(4, at: CGPoint(x: area.minX + 50, y: area.minY + 50), visible: [1, 2, 3, 4], display: aoc, area: area, layout: .equal)
            XCTAssertEqual(m.list, before, "\(refuse)")
        }
    }

    func testUnreadableConfigIsNotTreatedAsMissing() throws {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("dismena-\(UUID().uuidString).json")
        XCTAssertEqual(try DismenaConfig.load(from: u), .default)
        try Data("{}".utf8).write(to: u); defer { try? FileManager.default.removeItem(at: u) }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: u.path)
        XCTAssertThrowsError(try DismenaConfig.load(from: u))
    }

    func testMergeKeepsOtherDesktops() throws {
        var mine = DismenaConfig.default, disk = DismenaConfig.default
        mine.tiling["M/A"] = TileSetting(auto: true); disk.tiling["M/B"] = TileSetting(layout: .twoBig)
        XCTAssertEqual(Set(try DismenaConfig.merge(draft: mine, base: .default, current: disk).tiling.keys), ["M/A", "M/B"])
    }

    func testRejectedMoveIsRetriedWithLimit() {
        let m = MockWindows([win(1, x: 3400), win(2, x: 4000)]); m.failMoveFor = [2]
        let t = WindowTiler(api: m)
        var clock = 0.0; t.now = { clock }
        settle(t, [1, 2]); m.failMoveFor = []
        XCTAssertEqual(settle(t, [1, 2]), 0)   // następna próba dopiero po sekundzie
        clock = 2
        XCTAssertEqual(settle(t, [1, 2]), 1)
        XCTAssertEqual(settle(t, [1, 2]), 0)
    }

    /// Okno z innego biurka i pola sprzed zmiany rozdzielczości: nic się nie rusza.
    func testDropIgnoresHiddenPartnerAndStaleGeometry() {
        let m = MockWindows((1...4).map { win($0, x: 3400 + $0 * 100) })
        let t = WindowTiler(api: m)
        _ = t.arrange(visible: [1, 2, 3, 4], display: aoc, area: area, layout: .equal)
        let p = CGPoint(x: area.minX + 50, y: area.minY + 50), small = CGRect(x: 3360, y: 0, width: 2560, height: 1440)
        m.moves = []
        XCTAssertEqual(t.drop(4, at: p, visible: [1, 2, 3, 4], display: small, area: small, layout: .equal), 0)
        XCTAssertTrue(m.moves.isEmpty)
        t.drop(4, at: p, visible: [2, 3, 4], display: aoc, area: area, layout: .equal)
        XCTAssertEqual(m.moves.map(\.0), [4])
    }

    func testManualResizeStaysUntilWindowsChange() {
        let m = MockWindows([win(1, x: 3400), win(2, x: 4000)])
        let t = WindowTiler(api: m)
        settle(t, [1, 2]); m.moves = []
        m.list[0].width = 2000
        XCTAssertEqual(settle(t, [1, 2]), 0)
        m.list.append(win(3, x: 5000))
        XCTAssertGreaterThan(settle(t, [1, 2, 3]), 0)
    }

    func testPopupAndFixedSizeWindowDoNotRearrange() {
        let m = MockWindows([win(1, x: 3400)])
        let t = WindowTiler(api: m)
        settle(t, [1]); m.moves = []
        m.list.append(win(9, x: 4000, tileable: false))
        XCTAssertEqual(settle(t, [1, 9]), 0)
    }

    func testWaitsForMouseAndForStableSet() {
        let m = MockWindows([win(1, x: 3400)])
        let t = WindowTiler(api: m)
        for _ in 0..<3 { XCTAssertEqual(t.tick(visible: [1], display: aoc, area: area, layout: .equal, mouseDown: true), 0) }
        XCTAssertEqual(t.tick(visible: [1], display: aoc, area: area, layout: .equal, mouseDown: false), 1)
        let u = WindowTiler(api: m)
        XCTAssertEqual(u.tick(visible: [1], display: aoc, area: area, layout: .equal, mouseDown: false), 0)
    }

    func testSilentAppKeepsItsPlaceAndDoesNotBlockOthers() {
        let m = MockWindows([win(1, x: 3400), win(2, x: 4000)])
        let t = WindowTiler(api: m)
        settle(t, [1, 2]); m.moves = []
        m.list.append(win(3, x: 5000))
        let full = m.list
        m.list.removeAll { $0.handle == 2 }   // program okna 2 chwilowo nie odpowiada
        // Reszta układa się od razu, a okno 2 zachowuje swoje pole i dostaje je, gdy program odpowie.
        XCTAssertEqual(settle(t, [1, 2, 3]), 2)
        XCTAssertEqual(Set(m.moves.map(\.0)), [1, 3])
        m.list = m.list + full.filter { $0.handle == 2 }
        settle(t, [1, 2, 3])
        XCTAssertEqual(Set(m.moves.map(\.0)), [1, 2, 3])
    }

    func testNoPermissionMovesNothing() {
        let m = MockWindows([win(1, x: 3400)]); m.trusted = false
        XCTAssertEqual(settle(WindowTiler(api: m), [1]), 0)
    }

    func testConfigDefaultsOffAndRoundTrip() throws {
        let old = #"{"aliases":{},"inputs":{},"presets":[],"hotkeys":[]}"#
        var c = try JSONDecoder().decode(DismenaConfig.self, from: Data(old.utf8))
        XCTAssertTrue(c.tiling.isEmpty); XCTAssertFalse(TileSetting().auto)
        c.tiling[DismenaConfig.aocUUID + "/BIURKO"] = TileSetting(layout: .twoBig, auto: true)
        XCTAssertEqual(try JSONDecoder().decode(DismenaConfig.self, from: JSONEncoder().encode(c)), c)
        // Ustawienia otwarte przed wyborem układu w panelu nie kasują go przy zapisie.
        XCTAssertEqual(try DismenaConfig.merge(draft: .default, base: .default, current: c).tiling, c.tiling)
    }
}
