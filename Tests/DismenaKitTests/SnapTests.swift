import XCTest
@testable import DismenaKit

final class SnapTests: XCTestCase {
    // Przykładowy zestaw: wbudowany z lewej, dwa duże obok siebie.
    let screens = [
        SnapScreen(uuid: "B", frame: CGRect(x: -1800, y: 1112, width: 1800, height: 1169), area: CGRect(x: -1800, y: 1150, width: 1800, height: 1131)),
        SnapScreen(uuid: "L", frame: CGRect(x: 0, y: 0, width: 3360, height: 1890), area: CGRect(x: 0, y: 30, width: 3360, height: 1860)),
        SnapScreen(uuid: "A", frame: CGRect(x: 3360, y: 0, width: 3360, height: 1890), area: CGRect(x: 3360, y: 30, width: 3360, height: 1860)),
    ]
    let start = CGRect(x: 500, y: 300, width: 900, height: 700)

    func make(_ r: CGRect? = nil) -> (MockWindows, WindowSnapper) {
        let r = r ?? start
        let m = MockWindows([WindowInfo(app: "a", title: "t", x: Int(r.minX), y: Int(r.minY), width: Int(r.width), height: Int(r.height), handle: 1)])
        return (m, WindowSnapper(api: m))
    }
    @discardableResult
    func run(_ a: SnapAction, _ m: MockWindows, _ s: WindowSnapper, on: Int? = nil, original: CGRect? = nil) throws -> CGRect {
        try s.perform(a, m.listWindows()[0], screens: screens, on: on, original: original, gap: 6) { m.listWindows().first }
        return m.list[0].frame
    }

    func testPlacementsStayInsideWithGap() {
        let area = screens[1].area
        for a in SnapAction.allCases where a.unit != nil {
            XCTAssertTrue(area.insetBy(dx: 5, dy: 5).contains(a.frame(in: area, gap: 6)!), a.rawValue)
        }
        let l = SnapAction.leftHalf.frame(in: area, gap: 6)!, r = SnapAction.rightHalf.frame(in: area, gap: 6)!
        XCTAssertEqual(l, CGRect(x: 6, y: 36, width: 1671, height: 1848)); XCTAssertEqual(r.minX - l.maxX, 6)
    }

    func testEveryActionIsInOneGroupAndHasUniqueKey() throws {
        XCTAssertEqual(SnapAction.groups.flatMap { $0 }.map(\.rawValue).sorted(), SnapAction.allCases.map(\.rawValue).sorted())
        try DismenaConfig.default.validate()
    }

    func testNothingMovesWhenScreensChange() throws {
        let (m, _) = make()
        let s = WindowSnapper(api: m) { _ in false }
        XCTAssertFalse(try s.perform(.leftHalf, m.listWindows()[0], screens: screens, gap: 6) { m.listWindows().first })
        XCTAssertEqual(m.moves.count, 0)
    }

    func testSkippedReleaseKeepsOriginalForRestore() throws {
        let (m, _) = make()
        var same = true
        let s = WindowSnapper(api: m) { _ in same }
        let placed = try run(.leftHalf, m, s)
        m.list[0].x += 400; m.list[0].y += 200
        same = false
        XCTAssertFalse(s.release(m.listWindows()[0], from: placed, at: CGPoint(x: 1000, y: 300), screens: screens))
        same = true
        XCTAssertEqual(try run(.restore, m, s), start)
    }

    func testRestoreAfterSeveralMoves() throws {
        let (m, s) = make()
        try run(.leftHalf, m, s); try run(.maximize, m, s); try run(.larger, m, s)
        XCTAssertEqual(try run(.restore, m, s), start)
        let n = m.moves.count
        try run(.restore, m, s)   // drugi raz: nie ma czego przywracać
        XCTAssertEqual(m.moves.count, n)
    }

    func testManualMoveBecomesNewOriginal() throws {
        let (m, s) = make()
        try run(.leftHalf, m, s)
        m.list[0].x = 900; m.list[0].width = 600
        let own = m.list[0].frame
        try run(.maximize, m, s)
        XCTAssertEqual(try run(.restore, m, s), own)
    }

    func testRepeatedHalfGoesToNeighbourAndStopsAtTheEnd() throws {
        let (m, s) = make()
        try run(.rightHalf, m, s)
        XCTAssertEqual(try run(.rightHalf, m, s), SnapAction.leftHalf.frame(in: screens[2].area, gap: 6))
        try run(.rightHalf, m, s)
        let end = m.list[0].frame
        XCTAssertEqual(end, SnapAction.rightHalf.frame(in: screens[2].area, gap: 6))
        XCTAssertEqual(try run(.rightHalf, m, s), end)
        XCTAssertEqual(try run(.restore, m, s), start)
    }

    func testDisplayChangeKeepsPlacementAndWraps() throws {
        let (m, s) = make()
        try run(.maximize, m, s)
        XCTAssertEqual(try run(.nextDisplay, m, s), SnapAction.maximize.frame(in: screens[2].area, gap: 6))
        XCTAssertEqual(try run(.nextDisplay, m, s), SnapAction.maximize.frame(in: screens[0].area, gap: 6))
        let (m2, s2) = make(CGRect(x: 0, y: 30, width: 3000, height: 1800))   // większe niż mały ekran
        let f = try run(.previousDisplay, m2, s2)
        XCTAssertTrue(screens[0].area.contains(f))
    }

    func testFixedSizeWindowIsCenteredAndBigMinimumStaysOnScreen() throws {
        let (m, s) = make()
        m.list[0].tileable = false
        let f = try run(.rightHalf, m, s)
        XCTAssertEqual(f.size, start.size)
        XCTAssertEqual(f.midX, SnapAction.rightHalf.frame(in: screens[1].area, gap: 6)!.midX, accuracy: 1)
        let (m2, s2) = make(); m2.minWidth[1] = 1500
        XCTAssertTrue(screens[1].area.contains(try run(.lastThird, m2, s2)))
    }

    func testRefusalPutsWindowBack() throws {
        let (m, s) = make()
        m.failSizeOnceFor = [1]
        XCTAssertThrowsError(try run(.leftHalf, m, s))
        XCTAssertEqual(m.list[0].frame, start)
    }

    func testDragOutRestoresSizeUnderCursor() throws {
        let (m, s) = make()
        let snapped = try run(.leftHalf, m, s)
        m.list[0].x = 1000; m.list[0].y = 400
        let p = CGPoint(x: 1000 + snapped.width / 2, y: 410)
        XCTAssertTrue(s.release(m.listWindows()[0], from: snapped, at: p, screens: screens))
        XCTAssertEqual(m.list[0].frame.size, start.size)
        XCTAssertEqual(m.list[0].frame.midX, p.x, accuracy: 1)
        XCTAssertFalse(s.release(m.listWindows()[0], from: m.list[0].frame, at: p, screens: screens))   // zwykłe okno zostaje
    }

    func testDragToEdgeRemembersFrameFromBeforeDrag() throws {
        let (m, s) = make(CGRect(x: 3300, y: 5, width: 900, height: 700))
        XCTAssertEqual(try run(.maximize, m, s, on: 2, original: start), SnapAction.maximize.frame(in: screens[2].area, gap: 6))
        XCTAssertEqual(try run(.restore, m, s), start)
    }

    func testZones() {
        let f = screens[1].frame
        func z(_ x: CGFloat, _ y: CGFloat, _ p: SnapAction? = nil) -> SnapAction? { SnapZone.action(at: CGPoint(x: x, y: y), in: f, previous: p) }
        XCTAssertEqual(z(3, 3), .topLeft); XCTAssertEqual(z(3357, 1887), .bottomRight)
        XCTAssertEqual(z(1500, 1), .maximize); XCTAssertEqual(z(1, 900), .leftHalf); XCTAssertEqual(z(3359, 900), .rightHalf)
        XCTAssertEqual(z(1, 100), .topHalf); XCTAssertEqual(z(3359, 1800), .bottomHalf)
        XCTAssertEqual(z(300, 1889), .firstThird); XCTAssertEqual(z(1700, 1889), .centerThird); XCTAssertEqual(z(3000, 1889), .lastThird)
        XCTAssertEqual(z(1700, 1889, .firstThird), .firstTwoThirds); XCTAssertEqual(z(1700, 1889, .lastTwoThirds), .lastTwoThirds)
        XCTAssertNil(z(1500, 900)); XCTAssertNil(z(-5, 900))
    }

    func testConfigKeysOverrideAndOldFile() throws {
        var c = DismenaConfig.default
        c.snapKeys = ["leftHalf": KeyCombo?.none, "firstFourth": KeyCombo(18)]
        let back = try JSONDecoder().decode(DismenaConfig.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(back, c); XCTAssertNil(back.snapKey(.leftHalf)); XCTAssertEqual(back.snapKey(.firstFourth), KeyCombo(18))
        XCTAssertEqual(back.snapKey(.rightHalf), KeyCombo(124)); try back.validate()
        c.snapKeys["secondFourth"] = KeyCombo(124)
        XCTAssertThrowsError(try c.validate())
        let old = try JSONDecoder().decode(DismenaConfig.self, from: Data(#"{"aliases":{},"inputs":{},"presets":[],"hotkeys":[]}"#.utf8))
        XCTAssertTrue(old.snapKeysOn && old.snapDrag); XCTAssertEqual(old.windowGap, 6)
    }

    func testBadKeyCodeAndMovedScreens() {
        XCTAssertEqual(KeyCombo(65536).symbols, "⌃⌥#65536")
        let a = CGRect(x: 0, y: 0, width: 100, height: 100), b = a.offsetBy(dx: 100, dy: 0)
        func s(_ u: String, _ f: CGRect) -> SnapScreen { SnapScreen(uuid: u, frame: f, area: f) }
        XCTAssertTrue(TileScreen.sameLayout([("A", a), ("B", b)], [s("B", b), s("A", a)]))
        XCTAssertTrue(TileScreen.sameLayout([("A", a), ("B", b)], [s("A", a)]))
        XCTAssertFalse(TileScreen.sameLayout([("A", a)], [s("A", a), s("B", b)]))
        XCTAssertFalse(TileScreen.sameLayout([("A", a), ("B", b)], [s("B", b.offsetBy(dx: 1, dy: 0))]))
        XCTAssertFalse(TileScreen.sameLayout([("C", a)], [s("A", a)]))   // inny monitor w tym samym miejscu
    }

    func testMergeKeepsOtherShortcutAndDisabledOne() throws {
        let base = DismenaConfig.default
        var mine = base, disk = base
        mine.snapKeys["leftHalf"] = KeyCombo?.none; disk.snapKeys["rightHalf"] = KeyCombo(18)
        let m = try DismenaConfig.merge(draft: mine, base: base, current: disk)
        XCTAssertNil(m.snapKey(.leftHalf)); XCTAssertEqual(m.snapKey(.rightHalf), KeyCombo(18))
        XCTAssertEqual(try DismenaConfig.merge(draft: base, base: m, current: m).snapKeys.count, 0)   // przywrócone domyślne
    }

    func testMissingScreenIsRefusedAndNewGapRetiles() throws {
        let (m, s) = make()
        XCTAssertFalse(try s.perform(.maximize, m.listWindows()[0], screens: [screens[1]], on: 1, gap: 6) { nil })
        let t = WindowTiler(api: m)
        for _ in 0..<2 { t.tick(visible: [1], display: screens[1].frame, area: screens[1].area, layout: .equal, mouseDown: false) }
        t.gap = 40
        t.tick(visible: [1], display: screens[1].frame, area: screens[1].area, layout: .equal, mouseDown: false)
        XCTAssertEqual(m.list[0].frame, screens[1].area.insetBy(dx: 40, dy: 40))
    }
}
