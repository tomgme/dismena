import CoreGraphics
import Foundation

/// Przeciąganie krawędzi okna stojącego obok innych: wspólna linia podziału przesuwa się razem z sąsiadami,
/// w poziomie i w pionie, bez zachodzenia okien na siebie.
public enum EdgeDrag {
    public enum Edge: CaseIterable { case left, right, top, bottom }

    /// Krawędzie, które użytkownik przesunął, i ich nowe położenie. nil = okno przeniesiono albo nic się nie zmieniło.
    public static func edges(from a: CGRect, to b: CGRect) -> [Edge: CGFloat]? {
        func same(_ x: CGFloat, _ y: CGFloat) -> Bool { abs(x - y) <= 1 }
        // Przy zmianie rozmiaru w każdym kierunku jedna krawędź stoi; przeniesione okno zmienia obie.
        guard same(a.minX, b.minX) || same(a.maxX, b.maxX), same(a.minY, b.minY) || same(a.maxY, b.maxY) else { return nil }
        var out: [Edge: CGFloat] = [:]
        if !same(a.minX, b.minX) { out[.left] = b.minX }
        if !same(a.maxX, b.maxX) { out[.right] = b.maxX }
        if !same(a.minY, b.minY) { out[.top] = b.minY }
        if !same(a.maxY, b.maxY) { out[.bottom] = b.maxY }
        return out.isEmpty ? nil : out
    }

    /// Czy któraś z przesuniętych krawędzi leżała pod myszą w chwili chwycenia. Nie = rozmiar zmienił sam program (np. dwuklik paska tytułu).
    public static func grabbed(_ f: CGRect, at p: CGPoint, _ changed: [Edge: CGFloat]) -> Bool {
        changed.keys.contains { e in
            switch e {
            case .left: return abs(p.x - f.minX) <= 20
            case .right: return abs(p.x - f.maxX) <= 20
            case .top: return abs(p.y - f.minY) <= 20
            case .bottom: return abs(p.y - f.maxY) <= 20
            }
        }
    }

    static let floor = CGSize(width: 200, height: 150)

    /// Nowe ramki po przesunięciu krawędzi `edge` okna `id` do `pos`. Ruszają się tylko okna przy tej samej linii podziału.
    /// `minimum` = rozmiary, poniżej których dany program nie zejdzie. Linia zatrzymuje się, zanim któreś okno zrobi się za małe.
    public static func plan(_ id: UInt32, _ edge: Edge, to pos: CGFloat, frames: [UInt32: CGRect], gap: CGFloat, area: CGRect,
                            minimum: [UInt32: CGSize] = [:]) -> [UInt32: CGRect] {
        func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minY, y: r.minX, width: r.height, height: r.width) }
        if edge == .top || edge == .bottom {
            return plan(id, edge == .top ? .left : .right, to: pos, frames: frames.mapValues(flip), gap: gap, area: flip(area),
                        minimum: minimum.mapValues { CGSize(width: $0.height, height: $0.width) }, floor: floor.height).mapValues(flip)
        }
        return plan(id, edge, to: pos, frames: frames, gap: gap, area: area, minimum: minimum, floor: floor.width)
    }

    /// Linia pionowa: `before` kończą się na `line`, `after` zaczynają na `line + gap`.
    private static func plan(_ id: UInt32, _ edge: Edge, to pos: CGFloat, frames: [UInt32: CGRect], gap: CGFloat, area: CGRect,
                             minimum: [UInt32: CGSize], floor: CGFloat) -> [UInt32: CGRect] {
        guard let f = frames[id] else { return frames }
        let line = edge == .right ? f.maxX : f.minX - gap
        var before: Set<UInt32> = edge == .right ? [id] : [], after: Set<UInt32> = edge == .right ? [] : [id]
        func beside(_ a: CGRect, _ b: CGRect) -> Bool { a.minY < b.maxY && b.minY < a.maxY }
        var grown = true
        while grown {   // sąsiad sąsiada przy tej samej linii też musi się ruszyć, inaczej okna by na siebie zaszły
            grown = false
            for (k, r) in frames {
                if !after.contains(k), abs(r.minX - line - gap) <= 3, before.contains(where: { beside(frames[$0]!, r) }) { after.insert(k); grown = true }
                if !before.contains(k), abs(r.maxX - line) <= 3, after.contains(where: { beside(frames[$0]!, r) }) { before.insert(k); grown = true }
            }
        }
        func least(_ k: UInt32) -> CGFloat { min(max(floor, minimum[k]?.width ?? 0), frames[k]!.width) }
        var low = before.map { frames[$0]!.minX + least($0) }.max() ?? area.minX
        var high = after.map { frames[$0]!.maxX - least($0) - gap }.min() ?? area.maxX
        // Okno spoza tej linii zatrzymuje rosnące przy swojej krawędzi. Pary, które zachodziły już wcześniej, nie liczą się.
        for (k, o) in frames where !before.contains(k) && !after.contains(k) {
            if before.contains(where: { beside(frames[$0]!, o) && o.minX >= frames[$0]!.maxX - 3 }) { high = min(high, max(line, o.minX - gap)) }
            if after.contains(where: { beside(frames[$0]!, o) && o.maxX <= frames[$0]!.minX + 3 }) { low = max(low, min(line, o.maxX)) }
        }
        let new = low > high ? line : min(max(edge == .right ? pos : pos - gap, low), high).rounded()
        var out = frames
        for k in before { let r = frames[k]!; out[k] = CGRect(x: r.minX, y: r.minY, width: new - r.minX, height: r.height) }
        for k in after { let r = frames[k]!; out[k] = CGRect(x: new + gap, y: r.minY, width: r.maxX - new - gap, height: r.height) }
        return out
    }
}

/// Jedno przeciągnięcie krawędzi od chwycenia do puszczenia. Wszystkie wywołania z jednej kolejki.
public final class EdgeResizer {
    private let api: WindowAPI
    private let id: UInt32, start: CGRect, gap: CGFloat, area: CGRect
    private var windows: [UInt32: WindowInfo] = [:]
    /// Miejsca okien w chwili chwycenia.
    private let base: [UInt32: CGRect]
    private var current: [UInt32: CGRect]
    /// Okna, których dotknęliśmy. Pozostałych nie ruszamy także na końcu.
    private var touched: Set<UInt32> = []
    /// Ramki dotkniętych okien odczytane po `end`: program o większym rozmiarze minimalnym stoi inaczej, niż wynika z miejsca.
    public private(set) var stood: [UInt32: CGRect] = [:]
    /// Okna, które wolno teraz ruszyć, pytane przed każdym zapisem; domyślnie wszystkie z układu. Bez okna przeniesionego tymczasem
    /// na inny monitor i bez okna, które użytkownik już znowu trzyma.
    public var allowed: (() -> Set<UInt32>)?

    /// `placed` = miejsca okien ustawionych przez dismena, które nadal na nich stoją, `visible` = numery okien od wierzchu.
    /// Okno schowane pod innym nie bierze udziału. nil = chwycone okno nie stoi na swoim miejscu albo nie ma zgody Dostępność.
    public init?(api: WindowAPI, id: UInt32, start: CGRect, placed: [UInt32: CGRect], visible: [UInt32], gap: CGFloat, area: CGRect) {
        guard api.isTrusted, placed[id] != nil else { return nil }
        self.api = api; self.id = id; self.start = start; self.gap = gap; self.area = area
        func covers(_ a: CGRect, _ b: CGRect) -> Bool { let x = a.intersection(b); return !x.isNull && x.width * x.height > 0.5 * b.width * b.height }
        var all: [UInt32: WindowInfo] = [:]
        for w in api.listWindows() { if let n = w.windowID { all[n] = w } }
        var taken: [UInt32: CGRect] = [:]
        for n in [id] + visible.filter({ $0 != id }) {
            guard let slot = placed[n], let w = all[n], w.tileable,
                  !taken.values.contains(where: { covers($0, slot) }) else { continue }
            taken[n] = slot; windows[n] = w
        }
        guard taken[id] != nil else { return nil }
        base = taken; current = taken
    }

    private func plan(_ now: CGRect, _ minimum: [UInt32: CGSize] = [:]) -> [UInt32: CGRect]? {
        guard let e = EdgeDrag.edges(from: start, to: now) else { return nil }
        let slot = base[id]!
        // Program o większym rozmiarze minimalnym wystaje ze swojego miejsca, więc liczy się przesunięcie, a nie samo położenie.
        let home: [EdgeDrag.Edge: CGFloat] = [.left: slot.minX - start.minX, .right: slot.maxX - start.maxX,
                                              .top: slot.minY - start.minY, .bottom: slot.maxY - start.maxY]
        return EdgeDrag.Edge.allCases.reduce(base) { f, k in
            guard let pos = e[k] else { return f }
            return EdgeDrag.plan(id, k, to: pos + home[k]!, frames: f, gap: gap, area: area, minimum: minimum)
        }
    }

    private func apply(_ next: [UInt32: CGRect]) {
        let allowed = self.allowed?()
        let changed = next.filter { $0.key != id && allowed?.contains($0.key) != false && current[$0.key] != $0.value }
        touched.formUnion(changed.keys)
        _ = api.moveAll(changed.compactMap { k, f in windows[k].map { ($0, f) } })
        current = next
    }

    /// W trakcie ciągnięcia ruszają się tylko sąsiedzi: chwyconym oknem steruje mysz.
    /// Krawędź z powrotem na starcie = sąsiedzi też wracają.
    public func update(_ now: CGRect) { apply(plan(now) ?? base) }

    /// Czy okno stoi tam, gdzie je ostatnio postawiliśmy (duże okno może wystawać środkiem poza monitor).
    public func holds(_ n: UInt32, _ f: CGRect) -> Bool { current[n].map { abs($0.minX - f.minX) <= 2 && abs($0.minY - f.minY) <= 2 } ?? false }

    /// ⌥ w trakcie ciągnięcia: sąsiedzi wracają na swoje miejsca, chwycone okno zostaje, jakie jest.
    public func cancel() { apply(base); keepInside() }

    /// Po puszczeniu. Program, który nie zmieścił się w swoim miejscu, odsuwa linię podziału z powrotem.
    /// Zwraca nowe miejsca; nil = to nie była zmiana rozmiaru.
    public func end(_ now: CGRect) -> [UInt32: CGRect]? {
        guard var p = plan(now) else { apply(base); keepInside(); return nil }
        var actual: [UInt32: WindowInfo] = [:], least: [UInt32: CGSize] = [:]
        // Kilka razy, bo nowy plan (ciągnięcie za róg) może odsłonić następny rozmiar minimalny.
        for _ in 0..<3 {
            apply(p)
            actual = [:]
            for w in api.listWindows() { if let n = w.windowID, base[n] != nil { actual[n] = w } }
            windows = actual
            var found = false
            for (n, w) in actual where n != id && touched.contains(n) {
                let f = p[n]!, old = least[n] ?? .zero
                let new = CGSize(width: w.frame.width > f.width + 2 ? max(old.width, w.frame.width) : old.width,
                                 height: w.frame.height > f.height + 2 ? max(old.height, w.frame.height) : old.height)
                if new != old { least[n] = new; found = true }
            }
            guard found, let q = plan(now, least), q != p else { break }
            p = q
        }
        touched.insert(id)
        let allowed = self.allowed?()
        _ = api.moveAll(p.compactMap { k, f in actual[k].flatMap { !touched.contains(k) || allowed?.contains(k) == false || WindowSnapper.close($0.frame, f) ? nil : ($0, f) } })
        current = p
        keepInside()
        return p
    }

    /// Jak w `WindowTiler`: program, który nie zmieścił się w swoim miejscu, zostaje cały na swoim monitorze.
    private func keepInside() {
        guard !touched.isEmpty else { return }
        let all = api.listWindows(), allowed = self.allowed?()
        for w in all {
            guard let n = w.windowID, touched.contains(n), allowed?.contains(n) != false else { continue }
            let x = max(Int(area.minX), min(w.x, Int(area.maxX) - w.width)), y = max(Int(area.minY), min(w.y, Int(area.maxY) - w.height))
            if (x, y) != (w.x, w.y) { try? api.move(w, x: x, y: y, width: w.width, height: w.height) }
            // Program, który odrzucił ruch, stoi gdzie indziej i nie liczy się jako ustawiony.
            if let f = current[n], abs(CGFloat(w.x) - f.minX) <= 2, abs(CGFloat(w.y) - f.minY) <= 2 { stood[n] = CGRect(x: x, y: y, width: w.width, height: w.height) }
        }
    }
}
