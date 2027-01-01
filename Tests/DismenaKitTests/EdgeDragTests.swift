import XCTest
@testable import DismenaKit

final class EdgeDragTests: XCTestCase {
    let display = CGRect(x: 0, y: 0, width: 2000, height: 1030), area = CGRect(x: 0, y: 30, width: 2000, height: 1000)

    private func setup(_ n: Int, _ layout: TileLayout = .equal) -> (MockWindows, WindowTiler) {
        let m = MockWindows((1...n).map { WindowInfo(app: "a", title: "\($0)", x: $0 * 100, y: 100, width: 400, height: 300, handle: $0) })
        let t = WindowTiler(api: m); t.gap = 6
        _ = t.arrange(visible: (1...n).map(UInt32.init), display: display, area: area, layout: layout)
        m.moves = []
        return (m, t)
    }
    private func drag(_ m: MockWindows, _ t: WindowTiler, _ id: Int, _ change: (inout CGRect) -> Void) -> [UInt32: CGRect]? {
        m.moves = []
        let i = id - 1, start = m.list[i].frame
        var now = start; change(&now)
        let frames = Dictionary(uniqueKeysWithValues: m.listWindows().map { ($0.windowID!, $0.frame) })
        let r = EdgeResizer(api: m, id: UInt32(id), start: start, placed: t.placed(area: area, actual: frames), visible: m.list.map { UInt32($0.handle) }, gap: 6, area: area)!
        m.list[i].x = Int(now.minX); m.list[i].y = Int(now.minY); m.list[i].width = Int(now.width); m.list[i].height = Int(now.height)
        r.update(now)
        XCTAssertFalse(m.moves.contains { $0.0 == id }, "okno pod myszą nie jest ruszane w trakcie")
        let f = r.end(now)
        if let f { t.adopt(f, stood: r.stood) }
        return f
    }
    private func assertNoOverlap(_ m: MockWindows, line: UInt = #line) {
        for (i, a) in m.list.enumerated() {
            XCTAssertTrue(area.contains(a.frame), line: line)
            for b in m.list[(i + 1)...] { XCTAssertFalse(a.frame.intersects(b.frame), "\(a.title) \(b.title)", line: line) }
        }
    }

    func testSecondWindowFollowsTheFirst() {
        for d in [250, -300] {
            let (m, t) = setup(2)
            let right = m.list[1].frame.maxX
            XCTAssertNotNil(drag(m, t, 1) { $0.size.width += CGFloat(d) })
            XCTAssertEqual(m.list[1].frame.minX - m.list[0].frame.maxX, 6, "odstęp zostaje")
            XCTAssertEqual(m.list[1].frame.maxX, right)
            // I odwrotnie: lewa krawędź prawego okna.
            XCTAssertNotNil(drag(m, t, 2) { $0.origin.x += 100; $0.size.width -= 100 })
            XCTAssertEqual(m.list[1].frame.minX - m.list[0].frame.maxX, 6)
            assertNoOverlap(m)
        }
    }

    func testVerticalAndCornerDragInGrid() {
        for l in TileLayout.allCases { for n in 4...10 { for id in 1...n {
            let (m, t) = setup(n, l)
            _ = drag(m, t, id) { $0.size.height -= 90; $0.size.width -= 70 }
            assertNoOverlap(m)
            _ = drag(m, t, id) { $0.origin.y += 40; $0.size.height -= 40 }
            assertNoOverlap(m)
        } } }
    }

    func testOnlyWindowsAtTheSameLineMove() {
        let (m, t) = setup(4)   // 2 x 2: pionowa linia górnego rzędu nie rusza dolnego
        _ = drag(m, t, Int(m.list.first { $0.y < 100 && $0.x < 100 }!.handle)) { $0.size.width += 200 }
        XCTAssertEqual(Set(m.list.filter { $0.y > 300 }.map(\.width)).count, 1)
        XCTAssertEqual(Set(m.list.filter { $0.y < 300 }.map(\.width)).count, 2)
    }

    func testStopsAtMinimumAndProgramsOwnMinimum() {
        let (m, t) = setup(2)
        _ = drag(m, t, 1) { $0.size.width = 1990 }
        XCTAssertEqual(m.list[1].width, 200); assertNoOverlap(m)
        let (k, u) = setup(2); k.minWidth = [2: 700]
        _ = drag(k, u, 1) { $0.size.width = 1700 }
        XCTAssertEqual(k.list[1].width, 700); assertNoOverlap(k)
    }

    func testSizesSurviveAndArrangeResets() {
        let (m, t) = setup(2)
        _ = drag(m, t, 1) { $0.size.width += 250 }
        let mine = m.list
        func tick(_ v: [UInt32]) { for _ in 0..<2 { t.tick(visible: v, display: display, area: area, layout: .equal, mouseDown: false) } }
        tick([1, 2]); XCTAssertEqual(m.list, mine)
        m.list.append(WindowInfo(app: "a", title: "3", x: 900, y: 100, width: 400, height: 300, handle: 3))
        tick([1, 2, 3]); XCTAssertEqual(Set(m.list.map(\.width)).count, 1)
        m.list.removeLast()
        tick([1, 2]); XCTAssertEqual(m.list, mine, "po zamknięciu trzeciego wraca moja szerokość")
        _ = t.arrange(visible: [1, 2], display: display, area: area, layout: .equal)
        XCTAssertEqual(Set(m.list.map(\.width)).count, 1)
    }

    func testMoveIsNotResizeAndStrayWindowStays() {
        let a = CGRect(x: 0, y: 0, width: 500, height: 400)
        XCTAssertNil(EdgeDrag.edges(from: a, to: a.offsetBy(dx: 40, dy: 10)))
        XCTAssertNil(EdgeDrag.edges(from: a, to: a))
        XCTAssertNil(EdgeDrag.edges(from: a, to: CGRect(x: 90, y: 50, width: 300, height: 200)))
        let (m, t) = setup(2)
        m.list[1].x = 300; m.list[1].y = 600; m.list[1].width = 250; m.list[1].height = 200   // odsunięte przez użytkownika
        let before = m.list[1]
        _ = drag(m, t, 1) { $0.size.width -= 100 }
        XCTAssertEqual(m.list[1], before)
    }

    /// Nowe okno, którego program jeszcze nie pokazał, nie wstrzymuje reszty, a po pojawieniu się dostaje miejsce.
    func testSlowNewWindowDoesNotBlockOthers() {
        let (m, t) = setup(3)
        func tick(_ v: [UInt32]) -> Int { (0..<2).map { _ in t.tick(visible: v, display: display, area: area, layout: .equal, mouseDown: false) }.reduce(0, +) }
        m.list.removeLast()
        XCTAssertEqual(tick([1, 2, 9]), 2)
        m.list.append(WindowInfo(app: "a", title: "9", x: 900, y: 100, width: 400, height: 300, handle: 9))
        XCTAssertEqual(tick([1, 2, 9]), 3)
    }

    /// Okna ustawione skrótami: po przeciągnięciu krawędzi skrót znów daje połowę, a "przywróć" dawną ramkę.
    func testSnappedHalvesFollowAndKeepRestore() throws {
        let m = MockWindows([1, 2].map { WindowInfo(app: "a", title: "\($0)", x: 100, y: 200, width: 500, height: 400, handle: $0) })
        let s = WindowSnapper(api: m), screens = [SnapScreen(uuid: "A", frame: display, area: area), SnapScreen(uuid: "B", frame: display.offsetBy(dx: 2000, dy: 0), area: area.offsetBy(dx: 2000, dy: 0))]
        func go(_ a: SnapAction, _ i: Int) throws { try s.perform(a, m.listWindows()[i], screens: screens, gap: 6) { m.listWindows()[i] } }
        try go(.leftHalf, 0); try go(.rightHalf, 1)
        let half = m.list[0].frame, start = half
        let frames = Dictionary(uniqueKeysWithValues: m.listWindows().map { ($0.windowID!, $0.frame) })
        m.list[0].width += 300
        let r = try XCTUnwrap(EdgeResizer(api: m, id: 1, start: start, placed: s.placed(frames, gap: 6), visible: [1, 2], gap: 6, area: area))
        s.adopt(try XCTUnwrap(r.end(m.list[0].frame)), stood: r.stood)
        XCTAssertEqual(m.list[1].frame.minX - m.list[0].frame.maxX, 6)
        try go(.leftHalf, 0)
        XCTAssertEqual(m.list[0].frame, half)
        try go(.restore, 1)
        XCTAssertEqual(m.list[1].frame, CGRect(x: 100, y: 200, width: 500, height: 400))
    }

    // MARK: przypadki szczególne

    private func set(_ m: MockWindows, _ id: Int, _ f: CGRect) {
        m.list[id - 1].x = Int(f.minX); m.list[id - 1].y = Int(f.minY); m.list[id - 1].width = Int(f.width); m.list[id - 1].height = Int(f.height)
    }

    func testUnrelatedOversizedWindowIsNotTouched() {
        let (m, t) = setup(8)   // 4 x 2
        let corner = m.list.first { $0.y < 300 && $0.x > 1400 }!.handle
        m.minWidth = [corner: 700]; m.list[corner - 1].width = 700
        _ = t.arrange(visible: (1...8).map(UInt32.init), display: display, area: area, layout: .equal)
        let wide = m.list.firstIndex { $0.width == 700 }!, before = m.list[wide]
        XCTAssertEqual(before.frame.maxX, 2000)
        let other = m.list.first { $0.y > 300 && $0.x < 100 }!.handle
        _ = drag(m, t, other) { $0.size.width -= 50 }
        XCTAssertEqual(m.list[wide], before)
        // Chwycone samo: zostaje całe na monitorze.
        _ = drag(m, t, wide + 1) { $0.size.height -= 60 }
        XCTAssertLessThanOrEqual(m.list[wide].frame.maxX, 2000)
    }

    func testGrowingWindowStopsAtThirdWindow() {
        let (m, t) = setup(3, .twoBig)
        let small = m.list.max { $0.y < $1.y }!.handle, right = m.list.filter { $0.handle != small }.max { $0.x < $1.x }!.handle
        _ = drag(m, t, small) { $0.size.width -= 200 }
        _ = drag(m, t, right) { $0.size.height = 1024 - $0.minY }
        _ = drag(m, t, right) { $0.origin.x -= 500; $0.size.width += 500 }
        assertNoOverlap(m)
    }

    func testAlreadyOverlappingWindowsCanBeResized() {
        let m = MockWindows([WindowInfo(app: "a", title: "1", x: 6, y: 36, width: 1322, height: 988, handle: 1),
                             WindowInfo(app: "a", title: "2", x: 1003, y: 36, width: 991, height: 988, handle: 2)])
        let frames = Dictionary(uniqueKeysWithValues: m.listWindows().map { ($0.windowID!, $0.frame) }), start = m.list[0].frame
        m.list[0].height = 688
        let r = EdgeResizer(api: m, id: 1, start: start, placed: frames, visible: [1, 2], gap: 6, area: area)!
        XCTAssertNotNil(r.end(m.list[0].frame))
        XCTAssertEqual(m.list.map(\.height), [688, 988])
    }

    func testAbsentWindowReturnsBesideWidenedOne() {
        let (m, t) = setup(2)
        set(m, 2, CGRect(x: 1100, y: 500, width: 300, height: 300))   // odsunięte z ⌥
        _ = drag(m, t, 1) { $0.size.width += 500 }
        XCTAssertEqual(t.drop(2, at: CGPoint(x: 1900, y: 500), visible: [1, 2], display: display, area: area, layout: .equal), 1)
        assertNoOverlap(m)
        // Bez miejsca na drugie okno układ zostaje stary.
        let (k, u) = setup(2)
        set(k, 2, CGRect(x: 1100, y: 500, width: 300, height: 300))
        _ = drag(k, u, 1) { $0.size.width = 1980 }
        for _ in 0..<2 { u.tick(visible: [1], display: display, area: area, layout: .equal, mouseDown: false) }
        for _ in 0..<2 { u.tick(visible: [1, 2], display: display, area: area, layout: .equal, mouseDown: false) }
        assertNoOverlap(k)
    }

    /// Okno ustawione po ułożeniu gdzie indziej (skrót, ⌥) nie wraca na stare pole.
    func testWindowMovedAfterTilingIsNotPlaced() {
        let (m, t) = setup(4)
        let top = m.list.first { $0.y < 100 && $0.x < 100 }!.handle
        set(m, top, CGRect(x: 6, y: 36, width: 991, height: 988))
        let frames = Dictionary(uniqueKeysWithValues: m.listWindows().map { ($0.windowID!, $0.frame) })
        XCTAssertNil(t.placed(area: area, actual: frames)[UInt32(top)])
        XCTAssertEqual(t.placed(area: area, actual: frames).count, 3)
    }

    func testStaleWaitDoesNotBlockNextSlowWindow() {
        let (m, t) = setup(2)
        var clock: TimeInterval = 100
        t.now = { clock }
        func tick(_ v: [UInt32], _ n: Int = 2) { for _ in 0..<n { t.tick(visible: v, display: display, area: area, layout: .equal, mouseDown: false) } }
        tick([1, 2])
        let first = m.list.removeFirst()
        tick([1, 2, 9])                     // okienko 9, a program okna 1 nie odpowiada
        m.list.insert(first, at: 0)
        tick([1, 2]); clock += 60
        tick([1, 2, 3])                     // program okna 3 jeszcze go nie pokazał
        m.list.append(WindowInfo(app: "a", title: "3", x: 900, y: 100, width: 400, height: 300, handle: 3))
        clock += 1; tick([1, 2, 3])
        XCTAssertEqual(Set(m.list.map(\.width)).count, 1)
    }

    func testOnlyEdgeUnderMouseCounts() {
        let a = CGRect(x: 0, y: 30, width: 800, height: 900), zoomed = CGRect(x: 0, y: 30, width: 2000, height: 900)
        let e = EdgeDrag.edges(from: a, to: zoomed)!
        XCTAssertFalse(EdgeDrag.grabbed(a, at: CGPoint(x: 300, y: 40), e), "dwuklik paska tytułu")
        XCTAssertTrue(EdgeDrag.grabbed(a, at: CGPoint(x: 802, y: 400), e))
    }

    func testRefusedMoveDoesNotCountAsPlaced() {
        let (m, t) = setup(2)
        m.failMoveFor = [2]
        _ = drag(m, t, 1) { $0.size.width -= 400 }
        m.failMoveFor = []
        XCTAssertEqual(m.list[1].x, 1003)
        let frames = Dictionary(uniqueKeysWithValues: m.listWindows().map { ($0.windowID!, $0.frame) })
        XCTAssertNil(t.placed(area: area, actual: frames)[2])
    }

    func testSwapWithAbsentWindowForgetsItsPlace() {
        let (m, t) = setup(2)
        let gone = m.list.removeLast()
        XCTAssertEqual(t.drop(1, at: CGPoint(x: 1900, y: 500), visible: [1], display: display, area: area, layout: .equal), 1)
        XCTAssertNil(t.placed(area: area, actual: [2: gone.frame])[2])
    }

    /// Terminal staje węższy niż pole, a sąsiad i tak idzie za krawędzią.
    func testSnappedTerminalStillFollows() throws {
        for (gap, narrower) in [(CGFloat(6), 6), (6, 14), (6, 0)] {
            let m = MockWindows([1, 2].map { WindowInfo(app: "a", title: "\($0)", x: 100, y: 200, width: 500, height: 400, handle: $0) })
            let s = WindowSnapper(api: m), screens = [SnapScreen(uuid: "A", frame: display, area: area)]
            for (i, a) in [SnapAction.leftHalf, .rightHalf].enumerated() {
                try s.perform(a, m.listWindows()[i], screens: screens, gap: 6) { if i == 0 { m.list[0].width = 991 - narrower }; return m.listWindows()[i] }
            }
            let frames = Dictionary(uniqueKeysWithValues: m.listWindows().map { ($0.windowID!, $0.frame) }), start = m.list[0].frame
            m.list[0].width += 200
            let r = try XCTUnwrap(EdgeResizer(api: m, id: 1, start: start, placed: s.placed(frames, gap: 6), visible: [1, 2], gap: gap, area: area))
            XCTAssertNotNil(r.end(m.list[0].frame))
            XCTAssertEqual(m.list[1].frame.minX - m.list[0].frame.maxX, gap, accuracy: 1)
            XCTAssertGreaterThan(m.list[1].x, 1150)
            XCTAssertTrue(s.placed(frames, gap: 16).isEmpty, "po zmianie odstępu okna nie są już dopasowywane")
        }
    }

    /// Mały odstęp i rzędy przesunięte o 1-3 punkty: okno po przekątnej rusza się razem z linią, zamiast ją blokować.
    func testAlmostAlignedRowsDoNotBlockEdge() {
        for gap in [CGFloat(0), 2] { for d in 1...4 {
            let y = CGFloat(500 + d)
            let frames: [UInt32: CGRect] = [1: CGRect(x: 0, y: 0, width: 500, height: y), 2: CGRect(x: 500 + gap, y: 0, width: 500, height: 500),
                                            3: CGRect(x: 0, y: y + gap, width: 500, height: 400), 4: CGRect(x: 500 + gap, y: 500 + gap, width: 500, height: 400)]
            let p = EdgeDrag.plan(1, .right, to: 700, frames: frames, gap: gap, area: CGRect(x: 0, y: 0, width: 1002, height: 910))
            XCTAssertEqual(p[1]!.maxX, 700); XCTAssertEqual(p[2]!.minX, 700 + gap)
            for a in p { for b in p where a.key < b.key { XCTAssertFalse(a.value.intersects(b.value)) } }
        } }
    }

    /// Losowe przeciągnięcia: okna nie zaczynają na siebie zachodzić i zostają na monitorze.
    func testRandomDragsNeverOverlap() {
        var seed: UInt64 = 7
        func rnd(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        for _ in 0..<1500 {
            let n = 2 + rnd(9), (m, t) = setup(n, rnd(2) == 0 ? .equal : .twoBig)
            for _ in 0..<5 {
                let id = 1 + rnd(n), dx = rnd(800) - 400, dy = rnd(600) - 300, corner = rnd(4)
                _ = drag(m, t, id) { f in
                    if corner & 1 == 0 { f.size.width = max(60, f.width + CGFloat(dx)) } else { let x = min(f.maxX - 60, f.minX + CGFloat(dx)); f = CGRect(x: x, y: f.minY, width: f.maxX - x, height: f.height) }
                    if corner & 2 == 0 { f.size.height = max(60, f.height + CGFloat(dy)) } else { let y = min(f.maxY - 60, f.minY + CGFloat(dy)); f = CGRect(x: f.minX, y: y, width: f.width, height: f.maxY - y) }
                }
                assertNoOverlap(m)
            }
        }
    }

    private func resizer(_ m: MockWindows, _ t: WindowTiler) -> EdgeResizer {
        let frames = Dictionary(uniqueKeysWithValues: m.listWindows().map { ($0.windowID!, $0.frame) })
        return EdgeResizer(api: m, id: 1, start: m.list[0].frame, placed: t.placed(area: area, actual: frames), visible: [1, 2], gap: 6, area: area)!
    }

    func testNeighbourReturnsWithEdgeAndOnCancel() {
        for cancel in [false, true] {
            let (m, t) = setup(2), before = m.list, r = resizer(m, t)
            var f = before[0].frame; f.size.width -= 200
            r.update(f)
            XCTAssertEqual(m.list[1].x, before[1].x - 200)
            if cancel { r.cancel() } else { r.update(before[0].frame) }
            XCTAssertEqual(m.list[1], before[1])
        }
    }

    func testWindowNotAllowedIsNotMoved() {
        let (m, t) = setup(2), r = resizer(m, t)
        var f = m.list[0].frame; f.size.width -= 200
        m.list[1].x = 3000   // program przeniósł je tymczasem na inny monitor
        r.allowed = { [1] }
        r.update(f); XCTAssertNotNil(r.end(f))
        XCTAssertEqual(m.list[1].x, 3000)
        // Okno, które użytkownik już znowu trzyma, też stoi.
        let (k, u) = setup(2), z = resizer(k, u), mine = k.list[0]
        z.allowed = { [2] }
        XCTAssertNotNil(z.end(f))
        XCTAssertEqual(k.list[0], mine)
        XCTAssertEqual(k.list[1].frame.minX, f.maxX + 6)
    }

    /// Zawieszony program z układu nie wstrzymuje reszty, zachowuje miejsce i dostaje pole, gdy znów odpowie.
    func testHungTiledProgramDoesNotBlockOthers() {
        let (m, t) = setup(3)
        func tick(_ v: [UInt32]) { for _ in 0..<2 { t.tick(visible: v, display: display, area: area, layout: .equal, mouseDown: false) } }
        let hung = m.list[1]
        m.list = [m.list[0]]   // 3 zamknięte, 2 nie odpowiada
        tick([1, 2])
        XCTAssertEqual(m.list[0].width, 991)
        m.list.append(hung); tick([1, 2])
        XCTAssertEqual(m.list.map(\.width), [991, 991]); assertNoOverlap(m)
    }

    /// Kliknięcie albo zmiana biurka między ułożeniem a cofnięciem dużego okna nie zostawia go poza monitorem.
    func testOversizedWindowIsPulledInsideEvenWhenInterrupted() {
        for least in [1200, 1700] {   // przy 1700 środek okna wychodzi poza monitor
            let (m, t) = setup(1)
            var calls = 0
            t.unchanged = { calls += 1; return calls < 2 }
            m.minWidth = [2: least]
            m.list.append(WindowInfo(app: "a", title: "2", x: 900, y: 600, width: 400, height: 300, handle: 2))
            for _ in 0..<2 { t.tick(visible: [1, 2], display: display, area: area, layout: .equal, mouseDown: false) }
            XCTAssertEqual(m.list[1].width, least); XCTAssertEqual(m.list[1].frame.maxX, 2000)
        }
    }

    func testSpaceSwitchedDuringReadMovesNothing() {
        let (m, t) = setup(3)
        t.unchanged = { false }
        m.list.removeLast()
        for _ in 0..<3 { XCTAssertEqual(t.tick(visible: [1, 2], display: display, area: area, layout: .equal, mouseDown: false), 0) }
        t.unchanged = { true }
        XCTAssertEqual(t.tick(visible: [1, 2], display: display, area: area, layout: .equal, mouseDown: false), 2)
    }
}
