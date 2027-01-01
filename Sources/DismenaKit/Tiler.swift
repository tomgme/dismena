import AppKit
import CoreGraphics

/// Układ okien na monitorze.
public enum TileLayout: String, Codable, CaseIterable {
    /// Wszystkie takie same.
    case equal
    /// Dwa większe w górnym rzędzie, reszta pod nimi.
    case twoBig

    public var title: String {
        switch self {
        case .equal: return L("Równe")
        case .twoBig: return L("2 większe, reszta mniejsza")
        }
    }
}

/// Układ zapamiętany dla biurka na monitorze. `auto` = układaj sam po otwarciu, zamknięciu i przeniesieniu okna.
public struct TileSetting: Codable, Equatable {
    public var layout: TileLayout
    public var auto: Bool
    public init(layout: TileLayout = .equal, auto: Bool = false) { self.layout = layout; self.auto = auto }
}

/// Układanie okien na jednym biurku jednego monitora: na polecenie (`arrange`) i samo (`tick`). Okna na innych monitorach nigdy nie są ruszane.
/// `tick` układa tylko wtedy, gdy zmieni się zestaw okien albo obszar monitora, więc rozmiar poprawiony ręcznie zostaje
/// do następnej takiej zmiany.
public final class WindowTiler {
    public static let limit = 10

    /// Ramki dla `n` okien, rzędami od lewej. Liczba kolumn i rzędów wynika z liczby okien. Pola w siatce są identyczne,
    /// więc przy niepełnym rzędzie ostatnie zostaje puste i czeka na następne okno.
    public static func grid(_ n: Int, _ layout: TileLayout, in area: CGRect, gap: CGFloat = 4) -> [CGRect] {
        guard n > 0 else { return [] }
        let inner = area.insetBy(dx: gap / 2, dy: gap / 2)
        guard layout == .twoBig, n > 2 else { return cells(n, in: inner, gap: gap) }
        let small = n - 2
        // Złoty podział wysokości; gdy małe zajmują dwa rzędy, połowa, żeby nie były za niskie.
        let split = (inner.height * (small > 4 ? 0.5 : 0.618)).rounded()
        let (top, bottom) = inner.divided(atDistance: split, from: .minYEdge)
        return cells(2, in: top, gap: gap) + cells(small, rows: small > 4 ? 2 : 1, minCols: 2, in: bottom, gap: gap)
    }

    private static func cells(_ n: Int, rows fixed: Int? = nil, minCols: Int = 1, in r: CGRect, gap: CGFloat) -> [CGRect] {
        let rows = fixed ?? (n <= 3 ? 1 : n == 9 ? 3 : 2), cols = max(minCols, (n + rows - 1) / rows)
        let w = r.width / CGFloat(cols), h = r.height / CGFloat(rows)
        return (0..<n).map { i in
            CGRect(x: (r.minX + CGFloat(i % cols) * w + gap / 2).rounded(.up), y: (r.minY + CGFloat(i / cols) * h + gap / 2).rounded(.up),
                   width: (w - gap).rounded(.down), height: (h - gap).rounded(.down))
        }
    }

    let api: WindowAPI
    /// Odstęp między oknami.
    public var gap: CGFloat = 4
    /// Numery okien w kolejności, w jakiej dostały miejsce; zamknięte zostają na liście (numery się nie powtarzają).
    private var order: [UInt32] = []
    private var tiled: [UInt32] = []
    private var tiledArea = CGRect.null
    private var tiledGap: CGFloat = 0
    private var tiledDisplay = CGRect.null
    private var settled: Set<UInt32>?
    private var previous: Set<UInt32>?
    private var retries = 0
    private var failures = 0

    public init(api: WindowAPI) { self.api = api }

    /// Polecenie użytkownika: układa od razu okna, które teraz widać. Gdy jest ich więcej niż miejsc, bierze te z wierzchu,
    /// a miejsca przydziela według obecnego położenia (okno z lewej góry zostaje w lewej górze). nil = brak zgody Dostępność.
    /// `visible` = numery okien na tym monitorze od wierzchu.
    public func arrange(visible: [UInt32], display: CGRect, area: CGRect, layout: TileLayout) -> (moved: Int, failed: Int)? {
        guard api.isTrusted else { return nil }
        let here = windows(api.listWindows(), visible: visible, display: display)
        let front = visible.filter { here[$0] != nil }.prefix(Self.limit).compactMap { here[$0] }
        // Te same okna co ostatnio: zostaje kolejność ustawiona przeciąganiem.
        order = Set(front.compactMap(\.windowID)) == Set(tiled) ? tiled : Self.byPosition(front, display)
        return place(order, here, visible: visible, display: display, area: area, layout: layout)
    }

    /// Wołane co sekundę, gdy układanie automatyczne jest włączone. `area` = obszar roboczy (początek układu w lewym górnym
    /// rogu), `display` = cały monitor. Zwraca liczbę przesuniętych okien.
    @discardableResult
    public func tick(visible: [UInt32], display: CGRect, area: CGRect, layout: TileLayout, mouseDown: Bool) -> Int {
        let ids = Set(visible)
        defer { previous = ids }
        // Czekamy, aż zestaw okien się ustali (animacja, zmiana biurka) i użytkownik puści przeciągane okno.
        guard !mouseDown, ids == previous, ids != settled || area != tiledArea || gap != tiledGap || failures > 0, api.isTrusted else { return 0 }

        let all = api.listWindows()
        // Program, który chwilowo nie odpowiada, nie traci miejsca, a jego nowe okno dostaje kilka prób.
        if !ids.subtracting(all.compactMap(\.windowID)).isEmpty, retries < 5 { retries += 1; return 0 }

        let here = windows(all, visible: visible, display: display)
        let known = Set(order)
        order += Self.byPosition(here.filter { !known.contains($0.key) }.map(\.value), display)
        let next = Array(order.filter { here[$0] != nil }.prefix(Self.limit))
        guard next != tiled || area != tiledArea || gap != tiledGap || failures > 0 else { settled = ids; retries = 0; return 0 }
        return place(next, here, visible: visible, display: display, area: area, layout: layout).moved
    }

    /// Okna, które wolno ruszyć: zwykłe, widoczne i ze środkiem na tym monitorze.
    private func windows(_ all: [WindowInfo], visible: [UInt32], display: CGRect) -> [UInt32: WindowInfo] {
        let ids = Set(visible)
        var here: [UInt32: WindowInfo] = [:]
        for w in all {
            guard let id = w.windowID, w.tileable, ids.contains(id),
                  display.contains(CGPoint(x: w.x + w.width / 2, y: w.y + w.height / 2)) else { continue }
            here[id] = w
        }
        return here
    }

    private static func byPosition(_ w: [WindowInfo], _ display: CGRect) -> [UInt32] {
        let rows: CGFloat = w.count == 9 ? 3 : 2
        func row(_ i: WindowInfo) -> Int { Int((CGFloat(i.y + i.height / 2) - display.minY) * rows / display.height) }
        return w.sorted { a, b in
            let ra = row(a), rb = row(b)
            return ra != rb ? ra < rb : (a.x, a.y, a.windowID ?? 0) < (b.x, b.y, b.windowID ?? 0)
        }.compactMap(\.windowID)
    }

    private func place(_ next: [UInt32], _ here: [UInt32: WindowInfo], visible: [UInt32], display: CGRect,
                       area: CGRect, layout: TileLayout) -> (moved: Int, failed: Int) {
        tiled = next; tiledArea = area; tiledGap = gap; tiledDisplay = display; settled = Set(visible); retries = 0
        var moved = 0, failed = 0
        for (id, f) in zip(next, Self.grid(next.count, layout, in: area, gap: gap)) {
            guard let w = here[id] else { continue }
            do { if try move(w, to: f) { moved += 1 } } catch { failed += 1 }
        }
        // Program, który odrzucił zmianę, dostaje od automatu jeszcze najwyżej 3 próby.
        failures = failed > 0 ? (failures + 1) % 4 : 0
        if moved > 0 { keepInside(next) }
        return (moved, failed)
    }

    /// Program z większym rozmiarem minimalnym niż pole wystaje z niego w prawo i w dół: przy krawędzi wyszedłby poza
    /// monitor albo na sąsiedni. Takie okno cofamy tak, żeby było całe widoczne; zachodzi wtedy na sąsiada.
    private func keepInside(_ ids: [UInt32]) {
        for w in api.listWindows() where w.windowID.map(ids.contains) == true {
            let x = max(Int(tiledArea.minX), min(w.x, Int(tiledArea.maxX) - w.width))
            let y = max(Int(tiledArea.minY), min(w.y, Int(tiledArea.maxY) - w.height))
            if (x, y) != (w.x, w.y) { try? api.move(w, x: x, y: y, width: w.width, height: w.height) }
        }
    }

    /// Okno puszczone po przeciągnięciu: zamienia się miejscem i wielkością z oknem na polu pod kursorem (w odstępie,
    /// na pasku menu albo przy krawędzi ekranu: na najbliższym), a na swoim polu
    /// wraca na miejsce. Kolejność zostaje zapamiętana. `visible`, `display` i `area` = stan z tej chwili: okna spoza bieżącego
    /// biurka zostają, a po zmianie rozdzielczości stare pola są nieważne. Zwraca liczbę przesuniętych okien (0 = to nie okno z układu).
    @discardableResult
    public func drop(_ id: UInt32, at p: CGPoint, visible: [UInt32], display: CGRect, area: CGRect, layout: TileLayout) -> Int {
        let slots = Self.grid(tiled.count, layout, in: tiledArea, gap: tiledGap)
        func distance(_ r: CGRect) -> CGFloat { hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY)) }
        guard api.isTrusted, display == tiledDisplay, area == tiledArea, visible.contains(id), display.contains(p), let i = tiled.firstIndex(of: id),
              let j = slots.indices.min(by: { distance(slots[$0]) < distance(slots[$1]) }) else { return 0 }
        let all = api.listWindows()
        // Drugie okno, które użytkownik wyniósł tymczasem na inny monitor, zostaje tam. Puszczone okno liczy się wg kursora:
        // szerokie, chwycone za róg, może mieć środek poza monitorem.
        var here = windows(all, visible: visible, display: display)
        guard let dragged = all.first(where: { $0.windowID == id }), dragged.tileable else { return 0 }
        here[id] = dragged
        // Kolejność zmienia się dopiero, gdy oba okna przyjęły nowe pola; odmowa drugiego cofa pierwsze.
        // Program mógł przyjąć samo położenie, więc cofamy każde okno, którego dotknęliśmy: przeciągane na jego pole,
        // drugie do ramki sprzed zamiany (mogła być poprawiona ręcznie).
        let home = slots[i]
        func undo() {
            do { try api.move(dragged, x: Int(home.minX), y: Int(home.minY), width: Int(home.width), height: Int(home.height)) }
            catch { failures = 1 }   // cofnięcie też się nie udało: automat spróbuje ułożyć od nowa
        }
        guard let first = try? move(dragged, to: slots[j]) else { undo(); return 0 }
        var moved = first ? 1 : 0
        if i != j {
            let other = tiled[j]
            if let w = here[other] {
                do { if try move(w, to: slots[i]) { moved += 1 } } catch {
                    undo()
                    do { try api.move(w, x: w.x, y: w.y, width: w.width, height: w.height) } catch { failures = 1 }
                    return moved
                }
            }
            tiled.swapAt(i, j)
            if let a = order.firstIndex(of: id), let b = order.firstIndex(of: other) { order.swapAt(a, b) }
        }
        if moved > 0 { keepInside([tiled[i], tiled[j]].filter { here[$0] != nil }) }
        return moved
    }

    /// false = okno już tam stoi.
    private func move(_ w: WindowInfo, to f: CGRect) throws -> Bool {
        let (x, y, width, height) = (Int(f.minX), Int(f.minY), Int(f.width), Int(f.height))
        if (w.x, w.y, w.width, w.height) == (x, y, width, height) { return false }
        try api.move(w, x: x, y: y, width: width, height: height)
        return true
    }
}

/// Odczyt ekranu dla układania okien: okna, obszar roboczy, biurko.
public enum TileScreen {
    /// Zwykłe okna widoczne teraz, od wierzchu, z ramkami. Tylko odczyt, bez zgody Dostępność.
    public static func windows() -> [(id: UInt32, frame: CGRect, pid: pid_t)] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { w in
            guard w[kCGWindowLayer as String] as? Int == 0, let id = w[kCGWindowNumber as String] as? UInt32,
                  let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b),
                  r.width >= 50, r.height >= 50 else { return nil }
            return (id, r, w[kCGWindowOwnerPID as String] as? pid_t ?? 0)
        }
    }

    /// Obszar roboczy monitora (bez paska menu i Docka) w układzie z początkiem w lewym górnym rogu. Tylko wątek główny.
    @MainActor public static func area(displayID: UInt32) -> CGRect? {
        guard let main = NSScreen.screens.first,
              let s = NSScreen.screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID })
        else { return nil }
        let v = s.visibleFrame
        return CGRect(x: v.minX, y: main.frame.maxY - v.maxY, width: v.width, height: v.height)
    }

    /// Czy te same monitory są nadal aktywne i stoją tak samo. Sprawdzane tuż przed ruszeniem okna.
    public static func unchanged(_ screens: [SnapScreen]) -> Bool {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32), n: UInt32 = 0
        guard CGGetActiveDisplayList(32, &ids, &n) == .success else { return false }
        return sameLayout(ids.prefix(Int(n)).map { (CGDisplayAPI.uuid(of: $0), CGDisplayBounds($0)) }, screens)
    }

    static func sameLayout(_ active: [(uuid: String, frame: CGRect)], _ screens: [SnapScreen]) -> Bool {
        screens.allSatisfy { s in active.contains { $0.uuid == s.uuid && $0.frame == s.frame } }
    }

    private typealias ConnectionFn = @convention(c) () -> Int32
    private typealias SpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?

    /// Bieżące biurko każdego monitora: UUID monitora -> UUID biurka. macOS nie ma na to publicznego API, stąd prywatne
    /// `CGSCopyManagedDisplaySpaces` przez dlsym. Brak symbolu, pełny ekran albo nieznany format = brak wpisu,
    /// a wtedy na tym monitorze niczego nie układamy.
    public static func currentSpaces() -> [String: String] {
        let h = dlopen(nil, RTLD_NOW)
        guard let c = dlsym(h, "CGSMainConnectionID"), let f = dlsym(h, "CGSCopyManagedDisplaySpaces"),
              let raw = unsafeBitCast(f, to: SpacesFn.self)(unsafeBitCast(c, to: ConnectionFn.self)())?.takeRetainedValue() as? [[String: Any]]
        else { return [:] }
        return parse(raw)
    }

    static func parse(_ raw: [[String: Any]]) -> [String: String] {
        var out: [String: String] = [:]
        for d in raw {
            guard let display = d["Display Identifier"] as? String, let s = d["Current Space"] as? [String: Any],
                  s["type"] as? Int == 0, let uuid = s["uuid"] as? String else { continue }
            out[display.uppercased()] = uuid.isEmpty ? "PIERWSZE" : uuid.uppercased()   // pierwsze biurko bywa bez UUID
        }
        return out
    }
}
