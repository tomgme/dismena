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
/// `tick` układa tylko wtedy, gdy zmieni się zestaw okien albo obszar monitora. Krawędź przeciągnięta ręcznie (`adopt`) zmienia
/// pola dla tej liczby okien; polecenie `arrange` przywraca równy układ.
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

    public let api: WindowAPI
    /// Odstęp między oknami.
    public var gap: CGFloat = 4
    /// Numery okien w kolejności, w jakiej dostały miejsce; zamknięte zostają na liście (numery się nie powtarzają).
    private var order: [UInt32] = []
    private var tiled: [UInt32] = []
    private var tiledArea = CGRect.null
    private var tiledGap: CGFloat = 0
    private var tiledDisplay = CGRect.null
    private var tiledLayout = TileLayout.equal
    /// Pola zmienione przeciąganiem krawędzi, osobno dla każdej liczby okien: po zamknięciu dodatkowego okna wracają.
    private var custom: [Int: [CGRect]] = [:]
    /// Gdzie okna naprawdę stanęły: program o większym rozmiarze minimalnym stoi inaczej, niż wynika z pola.
    private var stood: [UInt32: CGRect] = [:]
    private var settled: Set<UInt32>?
    private var previous: Set<UInt32>?
    /// Od kiedy czekamy na okno, którego program jeszcze nie pokazał.
    private var waiting: TimeInterval?
    /// Okna z polem, których nie dało się ustawić, bo ich program nie odpowiadał.
    private var late: Set<UInt32> = []
    private var failures = 0
    private var retryAt: TimeInterval = 0
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    /// Sprawdzane tuż przed ruszeniem okien: odczyt okien trwa, a w tym czasie mogło się przełączyć biurko albo monitor.
    public var unchanged: () -> Bool = { true }

    public init(api: WindowAPI) { self.api = api }

    private var slots: [CGRect] { custom[tiled.count] ?? Self.grid(tiled.count, tiledLayout, in: tiledArea, gap: tiledGap) }

    /// Pola okien z ostatniego układania, które nadal stoją tam, gdzie je postawiliśmy (`actual` = obecne ramki).
    /// Puste, gdy od tego czasu zmienił się monitor albo odstęp.
    public func placed(area: CGRect, actual: [UInt32: CGRect]) -> [UInt32: CGRect] {
        guard area == tiledArea, gap == tiledGap else { return [:] }
        return Dictionary(uniqueKeysWithValues: zip(tiled, slots)).filter { k, slot in
            actual[k].map { f in WindowSnapper.close(f, slot) || stood[k].map { WindowSnapper.close(f, $0) } ?? false } ?? false
        }
    }

    /// Zapamiętuje pola po przeciągnięciu krawędzi; `stood` = ramki, które programy naprawdę przyjęły.
    /// Pole okna, które nie brało udziału (odsunięte, zakryte), ustępuje temu, co na nie weszło.
    public func adopt(_ frames: [UInt32: CGRect], stood now: [UInt32: CGRect]) {
        let mine = tiled.compactMap { frames[$0] }
        guard !mine.isEmpty else { return }
        var out: [CGRect] = [], squeezed: [UInt32] = []
        for (id, slot) in zip(tiled, slots) {
            if let f = frames[id] { out.append(f); continue }
            var s = slot
            for f in mine where f.intersects(s) {
                let parts = [CGRect(x: s.minX, y: s.minY, width: f.minX - gap - s.minX, height: s.height),
                             CGRect(x: f.maxX + gap, y: s.minY, width: s.maxX - f.maxX - gap, height: s.height),
                             CGRect(x: s.minX, y: s.minY, width: s.width, height: f.minY - gap - s.minY),
                             CGRect(x: s.minX, y: f.maxY + gap, width: s.width, height: s.maxY - f.maxY - gap)]
                    .filter { $0.size.width >= EdgeDrag.floor.width && $0.size.height >= EdgeDrag.floor.height }
                guard let best = parts.max(by: { $0.width * $0.height < $1.width * $1.height }) else {
                    // Nie ma dla niego miejsca: układ zostaje stary, a zmienione okna nie liczą się już jako stojące na swoich polach.
                    for k in frames.keys { stood[k] = nil }
                    return
                }
                s = best; squeezed.append(id)
            }
            out.append(s)
        }
        // Zmienione pole bez nowej ramki = program odrzucił ruch albo nie odpowiada: okno nie liczy się jako ustawione.
        for (k, old) in zip(tiled, slots) { if let f = frames[k], f != old || now[k] != nil { stood[k] = now[k] } }
        for k in squeezed { stood[k] = nil }
        custom[tiled.count] = out
    }

    /// Polecenie użytkownika: układa od razu okna, które teraz widać. Gdy jest ich więcej niż miejsc, bierze te z wierzchu,
    /// a miejsca przydziela według obecnego położenia (okno z lewej góry zostaje w lewej górze). nil = brak zgody Dostępność.
    /// `visible` = numery okien na tym monitorze od wierzchu.
    public func arrange(visible: [UInt32], display: CGRect, area: CGRect, layout: TileLayout) -> (moved: Int, failed: Int)? {
        guard api.isTrusted else { return nil }
        let here = windows(api.listWindows(), visible: visible, display: display)
        let front = visible.filter { here[$0] != nil }.prefix(Self.limit).compactMap { here[$0] }
        // Te same okna co ostatnio: zostaje kolejność ustawiona przeciąganiem.
        order = Set(front.compactMap(\.windowID)) == Set(tiled) ? tiled : Self.byPosition(front, display)
        custom = [:]   // polecenie przywraca równy układ
        return place(order, here, visible: visible, display: display, area: area, layout: layout)
    }

    /// Wołane co sekundę, a po zmianie okien co 0,1 s, gdy układanie automatyczne jest włączone. `area` = obszar roboczy (początek układu w lewym górnym
    /// rogu), `display` = cały monitor. Zwraca liczbę przesuniętych okien.
    @discardableResult
    public func tick(visible: [UInt32], display: CGRect, area: CGRect, layout: TileLayout, mouseDown: Bool) -> Int {
        let ids = Set(visible)
        defer { previous = ids }
        if ids != previous { waiting = nil }
        // Czekamy, aż zestaw okien się ustali (animacja, zmiana biurka) i użytkownik puści przeciągane okno.
        guard !mouseDown, ids == previous, ids != settled || area != tiledArea || gap != tiledGap || failures > 0 && now() >= retryAt,
              api.isTrusted else { return 0 }

        let all = api.listWindows()
        // Program, który chwilowo nie odpowiada, nie traci miejsca, a na jego nowe okno czekamy do 5 s.
        // Ani jedno, ani drugie nie wstrzymuje układania pozostałych.
        let missing = ids.subtracting(all.compactMap(\.windowID))
        if missing.isEmpty { waiting = nil } else if waiting == nil { waiting = now() }
        let wait = waiting.map { now() - $0 < 5 } ?? false
        let held = wait ? missing.intersection(tiled) : []

        let here = windows(all, visible: visible, display: display)
        let known = Set(order)
        order += Self.byPosition(here.filter { !known.contains($0.key) }.map(\.value), display)
        let next = Array(order.filter { here[$0] != nil || held.contains($0) }.prefix(Self.limit))
        defer { if wait { settled = nil } else { waiting = nil } }
        guard next != tiled || area != tiledArea || gap != tiledGap || failures > 0 || late.contains(where: { here[$0] != nil }) else { settled = ids; return 0 }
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
        guard unchanged() else { return (0, 0) }
        if area != tiledArea || gap != tiledGap || layout != tiledLayout { custom = [:] }
        late = Set(next.filter { here[$0] == nil })
        tiled = next; tiledArea = area; tiledGap = gap; tiledDisplay = display; tiledLayout = layout; settled = Set(visible)
        stood = [:]
        let results = api.moveAll(zip(next, slots).compactMap { id, f in here[id].flatMap { $0.frame == f ? nil : ($0, f) } })
        let failed = results.filter { $0 != nil }.count, moved = results.count - failed
        // Program, który odrzucił zmianę, dostaje od automatu jeszcze najwyżej 3 próby, co sekundę.
        failures = failed > 0 ? (failures + 1) % 4 : 0
        retryAt = now() + 1
        if moved > 0 { keepInside(next) }
        return (moved, failed)
    }

    /// Program z większym rozmiarem minimalnym niż pole wystaje z niego w prawo i w dół: przy krawędzi wyszedłby poza
    /// monitor albo na sąsiedni. Takie okno cofamy tak, żeby było całe widoczne; zachodzi wtedy na sąsiada.
    /// Bez pytania `unchanged`: to dokończenie ruchu, który już zrobiliśmy, a przerwane zostawiłoby okno poza monitorem.
    private func keepInside(_ ids: [UInt32]) {
        let slot = Dictionary(uniqueKeysWithValues: zip(tiled, slots)), all = api.listWindows()
        for w in all {
            guard let id = w.windowID, ids.contains(id), let s = slot[id] else { continue }
            let x = max(Int(tiledArea.minX), min(w.x, Int(tiledArea.maxX) - w.width))
            let y = max(Int(tiledArea.minY), min(w.y, Int(tiledArea.maxY) - w.height))
            if (x, y) != (w.x, w.y) { try? api.move(w, x: x, y: y, width: w.width, height: w.height) }
            // Odmowa = okno stoi gdzie indziej i nie liczy się jako ustawione.
            let took = abs(CGFloat(w.x) - s.minX) <= 2 && abs(CGFloat(w.y) - s.minY) <= 2
            stood[id] = took ? CGRect(x: x, y: y, width: w.width, height: w.height) : nil
        }
    }

    /// Okno puszczone po przeciągnięciu: zamienia się miejscem i wielkością z oknem na polu pod kursorem (w odstępie,
    /// na pasku menu albo przy krawędzi ekranu: na najbliższym), a na swoim polu
    /// wraca na miejsce. Kolejność zostaje zapamiętana. `visible`, `display` i `area` = stan z tej chwili: okna spoza bieżącego
    /// biurka zostają, a po zmianie rozdzielczości stare pola są nieważne. Zwraca liczbę przesuniętych okien (0 = to nie okno z układu).
    @discardableResult
    public func drop(_ id: UInt32, at p: CGPoint, visible: [UInt32], display: CGRect, area: CGRect, layout: TileLayout) -> Int {
        let slots = self.slots
        func distance(_ r: CGRect) -> CGFloat { hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY)) }
        guard api.isTrusted, display == tiledDisplay, area == tiledArea, layout == tiledLayout, visible.contains(id), display.contains(p), let i = tiled.firstIndex(of: id),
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
            stood[id] = nil; stood[other] = nil   // wpisze je `keepInside`, gdy okna naprawdę tam staną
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

    /// Które z tych okien są na bieżącym biurku swojego monitora. W trakcie przesuwania biurek na liście widocznych są okna z obu.
    /// Prywatne `CGSCopySpacesForWindows`; brak odpowiedzi dla okna = zostaje na liście, jak dotąd.
    public static func onCurrentSpace(_ ids: [UInt32]) -> [UInt32] {
        let h = dlopen(nil, RTLD_NOW)
        guard let c = dlsym(h, "CGSMainConnectionID"), let f = dlsym(h, "CGSCopyManagedDisplaySpaces"), let g = dlsym(h, "CGSCopySpacesForWindows"),
              case let conn = unsafeBitCast(c, to: ConnectionFn.self)(),
              let raw = unsafeBitCast(f, to: SpacesFn.self)(conn)?.takeRetainedValue() as? [[String: Any]] else { return ids }
        let current = Set(raw.compactMap { (($0["Current Space"] as? [String: Any])?["id64"] as? NSNumber)?.uint64Value })
        let spaces = unsafeBitCast(g, to: WindowSpacesFn.self)
        return ids.filter { id in
            guard !current.isEmpty, let on = spaces(conn, 7, [id] as CFArray)?.takeRetainedValue() as? [NSNumber], !on.isEmpty else { return true }
            return on.contains { current.contains($0.uint64Value) }
        }
    }

    private typealias WindowSpacesFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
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
