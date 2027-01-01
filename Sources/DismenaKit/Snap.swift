import CoreGraphics
import Foundation

/// Klawisz z modyfikatorami; `code` = położenie klawisza (kVK_*), niezależne od układu klawiatury.
public struct KeyCombo: Codable, Equatable {
    public var code: UInt32
    public var modifiers: [String]
    public init(_ code: UInt32, _ modifiers: [String] = ["control", "option"]) { self.code = code; self.modifiers = modifiers }

    public var symbols: String { HotkeyConfig(preset: "", key: "", modifiers: modifiers).symbols + KeyCodes.label(code) }
    var id: String { "\(KeyCodes.carbonModifiers(modifiers) ?? 0)/\(code)" }
}

/// Ruch jednym oknem: na część ekranu (`unit`), zmiana wielkości, przesunięcie, przywrócenie albo sąsiedni ekran.
public enum SnapAction: String, Codable, CaseIterable {
    case leftHalf, rightHalf, centerHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case maximize, almostMaximize, maxHeight, larger, smaller, center, restore
    case nextDisplay, previousDisplay
    case firstThird, centerThird, lastThird, firstTwoThirds, centerTwoThirds, lastTwoThirds
    case firstFourth, secondFourth, thirdFourth, lastFourth, firstThreeFourths, centerThreeFourths, lastThreeFourths
    case topLeftSixth, topCenterSixth, topRightSixth, bottomLeftSixth, bottomCenterSixth, bottomRightSixth
    case moveLeft, moveRight, moveUp, moveDown
    case wider, narrower
    case topThird, middleThird, bottomThird, topTwoThirds, bottomTwoThirds
    case eighth1, eighth2, eighth3, eighth4, eighth5, eighth6, eighth7, eighth8

    /// Grupy w Ustawieniach.
    public static let groups: [[SnapAction]] = [
        [.leftHalf, .rightHalf, .centerHalf, .topHalf, .bottomHalf],
        [.topLeft, .topRight, .bottomLeft, .bottomRight],
        [.maximize, .almostMaximize, .maxHeight, .larger, .smaller, .center, .restore],
        [.nextDisplay, .previousDisplay],
        [.firstThird, .centerThird, .lastThird, .firstTwoThirds, .centerTwoThirds, .lastTwoThirds],
        [.firstFourth, .secondFourth, .thirdFourth, .lastFourth, .firstThreeFourths, .centerThreeFourths, .lastThreeFourths],
        [.topLeftSixth, .topCenterSixth, .topRightSixth, .bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth],
        [.moveLeft, .moveRight, .moveUp, .moveDown, .wider, .narrower],
        [.topThird, .middleThird, .bottomThird, .topTwoThirds, .bottomTwoThirds],
        [.eighth1, .eighth2, .eighth3, .eighth4, .eighth5, .eighth6, .eighth7, .eighth8],
    ]

    /// Część obszaru roboczego (0...1, początek w lewym górnym rogu); nil = ruch zależny od obecnej ramki okna.
    public var unit: CGRect? {
        func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }
        let t: CGFloat = 1.0 / 3
        switch self {
        case .leftHalf: return r(0, 0, 0.5, 1)
        case .rightHalf: return r(0.5, 0, 0.5, 1)
        case .centerHalf: return r(0.25, 0, 0.5, 1)
        case .topHalf: return r(0, 0, 1, 0.5)
        case .bottomHalf: return r(0, 0.5, 1, 0.5)
        case .topLeft: return r(0, 0, 0.5, 0.5)
        case .topRight: return r(0.5, 0, 0.5, 0.5)
        case .bottomLeft: return r(0, 0.5, 0.5, 0.5)
        case .bottomRight: return r(0.5, 0.5, 0.5, 0.5)
        case .maximize: return r(0, 0, 1, 1)
        case .almostMaximize: return r(0.05, 0.05, 0.9, 0.9)
        case .firstThird: return r(0, 0, t, 1)
        case .centerThird: return r(t, 0, t, 1)
        case .lastThird: return r(2 * t, 0, t, 1)
        case .firstTwoThirds: return r(0, 0, 2 * t, 1)
        case .centerTwoThirds: return r(t / 2, 0, 2 * t, 1)
        case .lastTwoThirds: return r(t, 0, 2 * t, 1)
        case .firstFourth: return r(0, 0, 0.25, 1)
        case .secondFourth: return r(0.25, 0, 0.25, 1)
        case .thirdFourth: return r(0.5, 0, 0.25, 1)
        case .lastFourth: return r(0.75, 0, 0.25, 1)
        case .firstThreeFourths: return r(0, 0, 0.75, 1)
        case .centerThreeFourths: return r(0.125, 0, 0.75, 1)
        case .lastThreeFourths: return r(0.25, 0, 0.75, 1)
        case .topLeftSixth: return r(0, 0, t, 0.5)
        case .topCenterSixth: return r(t, 0, t, 0.5)
        case .topRightSixth: return r(2 * t, 0, t, 0.5)
        case .bottomLeftSixth: return r(0, 0.5, t, 0.5)
        case .bottomCenterSixth: return r(t, 0.5, t, 0.5)
        case .bottomRightSixth: return r(2 * t, 0.5, t, 0.5)
        case .topThird: return r(0, 0, 1, t)
        case .middleThird: return r(0, t, 1, t)
        case .bottomThird: return r(0, 2 * t, 1, t)
        case .topTwoThirds: return r(0, 0, 1, 2 * t)
        case .bottomTwoThirds: return r(0, t, 1, 2 * t)
        case .eighth1, .eighth2, .eighth3, .eighth4, .eighth5, .eighth6, .eighth7, .eighth8:
            let i = Int(rawValue.suffix(1))! - 1
            return r(CGFloat(i % 4) * 0.25, CGFloat(i / 4) * 0.5, 0.25, 0.5)
        case .maxHeight, .larger, .smaller, .center, .restore, .nextDisplay, .previousDisplay,
             .moveLeft, .moveRight, .moveUp, .moveDown, .wider, .narrower: return nil
        }
    }

    /// Ramka na ekranie. Odstęp liczony tak samo jak w siatce `WindowTiler.grid`.
    public func frame(in area: CGRect, gap: CGFloat) -> CGRect? {
        guard let u = unit else { return nil }
        let r = area.insetBy(dx: gap / 2, dy: gap / 2)
        return CGRect(x: (r.minX + u.minX * r.width + gap / 2).rounded(.up), y: (r.minY + u.minY * r.height + gap / 2).rounded(.up),
                      width: (u.width * r.width - gap).rounded(.down), height: (u.height * r.height - gap).rounded(.down))
    }

    /// Domyślne skróty; reszta ruchów jest bez skrótu.
    public var defaultKey: KeyCombo? {
        switch self {
        case .leftHalf: return KeyCombo(123)
        case .rightHalf: return KeyCombo(124)
        case .topHalf: return KeyCombo(126)
        case .bottomHalf: return KeyCombo(125)
        case .topLeft: return KeyCombo(32)            // U
        case .topRight: return KeyCombo(34)           // I
        case .bottomLeft: return KeyCombo(38)         // J
        case .bottomRight: return KeyCombo(40)        // K
        case .maximize: return KeyCombo(36)
        case .maxHeight: return KeyCombo(126, ["control", "option", "shift"])
        case .larger: return KeyCombo(24)
        case .smaller: return KeyCombo(27)
        case .center: return KeyCombo(8)              // C
        case .restore: return KeyCombo(51)
        case .nextDisplay: return KeyCombo(124, ["control", "option", "command"])
        case .previousDisplay: return KeyCombo(123, ["control", "option", "command"])
        case .firstThird: return KeyCombo(2)          // D
        case .centerThird: return KeyCombo(3)         // F
        case .lastThird: return KeyCombo(5)           // G
        case .firstTwoThirds: return KeyCombo(14)     // E
        case .centerTwoThirds: return KeyCombo(15)    // R
        case .lastTwoThirds: return KeyCombo(17)      // T
        default: return nil
        }
    }

    public var title: String {
        switch self {
        case .leftHalf: return L("Lewa połowa")
        case .rightHalf: return L("Prawa połowa")
        case .centerHalf: return L("Połowa na środku")
        case .topHalf: return L("Górna połowa")
        case .bottomHalf: return L("Dolna połowa")
        case .topLeft: return L("Lewy górny róg")
        case .topRight: return L("Prawy górny róg")
        case .bottomLeft: return L("Lewy dolny róg")
        case .bottomRight: return L("Prawy dolny róg")
        case .maximize: return L("Maksymalizuj")
        case .almostMaximize: return L("Prawie maksymalizuj")
        case .maxHeight: return L("Maksymalna wysokość")
        case .larger: return L("Powiększ")
        case .smaller: return L("Zmniejsz")
        case .center: return L("Na środek")
        case .restore: return L("Przywróć")
        case .nextDisplay: return L("Następny ekran")
        case .previousDisplay: return L("Poprzedni ekran")
        case .firstThird: return L("Lewa 1/3")
        case .centerThird: return L("Środkowa 1/3")
        case .lastThird: return L("Prawa 1/3")
        case .firstTwoThirds: return L("Lewe 2/3")
        case .centerTwoThirds: return L("Środkowe 2/3")
        case .lastTwoThirds: return L("Prawe 2/3")
        case .firstFourth: return L("Pierwsza 1/4")
        case .secondFourth: return L("Druga 1/4")
        case .thirdFourth: return L("Trzecia 1/4")
        case .lastFourth: return L("Ostatnia 1/4")
        case .firstThreeFourths: return L("Lewe 3/4")
        case .centerThreeFourths: return L("Środkowe 3/4")
        case .lastThreeFourths: return L("Prawe 3/4")
        case .topLeftSixth: return L("1/6 u góry z lewej")
        case .topCenterSixth: return L("1/6 u góry na środku")
        case .topRightSixth: return L("1/6 u góry z prawej")
        case .bottomLeftSixth: return L("1/6 na dole z lewej")
        case .bottomCenterSixth: return L("1/6 na dole na środku")
        case .bottomRightSixth: return L("1/6 na dole z prawej")
        case .moveLeft: return L("Przesuń w lewo")
        case .moveRight: return L("Przesuń w prawo")
        case .moveUp: return L("Przesuń w górę")
        case .moveDown: return L("Przesuń w dół")
        case .wider: return L("Szersze")
        case .narrower: return L("Węższe")
        case .topThird: return L("Górna 1/3")
        case .middleThird: return L("Środkowa 1/3 w pionie")
        case .bottomThird: return L("Dolna 1/3")
        case .topTwoThirds: return L("Górne 2/3")
        case .bottomTwoThirds: return L("Dolne 2/3")
        case .eighth1, .eighth2, .eighth3, .eighth4: return L("1/8 u góry, kolumna \(str(rawValue.suffix(1)))")
        case .eighth5, .eighth6, .eighth7, .eighth8: return L("1/8 na dole, kolumna \(str(Int(rawValue.suffix(1))! - 4))")
        }
    }
}

/// Ekran w układzie z początkiem w lewym górnym rogu głównego monitora.
public struct SnapScreen: Equatable {
    public var uuid: String
    public var frame: CGRect
    public var area: CGRect
    public init(uuid: String, frame: CGRect, area: CGRect) { self.uuid = uuid; self.frame = frame; self.area = area }
}

/// Strefy przy krawędziach ekranu: gdzie stanie przeciągane okno, gdy puścisz je w punkcie `p`.
public enum SnapZone {
    static let edge: CGFloat = 5, corner: CGFloat = 20, side: CGFloat = 145

    /// `previous` = poprzednia strefa w tym samym przeciągnięciu: na dole przejście z trzeciej do środka daje dwie trzecie.
    public static func action(at p: CGPoint, in f: CGRect, previous: SnapAction?) -> SnapAction? {
        guard f.contains(p) else { return nil }
        let l = p.x - f.minX, r = f.maxX - p.x, t = p.y - f.minY, b = f.maxY - p.y
        if min(l, r) < corner, min(t, b) < corner {
            return t < b ? (l < r ? .topLeft : .topRight) : (l < r ? .bottomLeft : .bottomRight)
        }
        if t < edge { return .maximize }
        if min(l, r) < edge { return t < side ? .topHalf : b < side ? .bottomHalf : l < r ? .leftHalf : .rightHalf }
        guard b < edge else { return nil }
        let third = Int(l * 3 / f.width)
        guard third == 1 else { return third == 0 ? .firstThird : .lastThird }
        switch previous {
        case .firstThird, .firstTwoThirds: return .firstTwoThirds
        case .lastThird, .lastTwoThirds: return .lastTwoThirds
        default: return .centerThird
        }
    }
}

/// Ustawia jedno okno i pamięta, jakie było wcześniej. Wszystkie wywołania z jednej kolejki.
public final class WindowSnapper {
    private struct State { var action: SnapAction; var frame: CGRect; var original: CGRect; var slot: CGRect; var gap: CGFloat }
    private let api: WindowAPI
    private var states: [UInt32: State] = [:]
    private let unchanged: ([SnapScreen]) -> Bool
    private struct ScreensChanged: Error {}
    /// `unchanged` sprawdza tuż przed każdym zapisem ramki, czy monitory są nadal te same i stoją tak samo.
    public init(api: WindowAPI, unchanged: @escaping ([SnapScreen]) -> Bool = { _ in true }) { self.api = api; self.unchanged = unchanged }

    /// `screens` od lewej do prawej, `on` = numer ekranu wybrany przeciągnięciem (nil = ekran, na którym jest okno).
    /// `original` = ramka sprzed przeciągnięcia. `reread` czyta to samo okno od nowa: program może nie przyjąć całej zmiany.
    /// false = nic do zrobienia (np. nie ma drugiego ekranu albo czego przywracać).
    @discardableResult
    public func perform(_ action: SnapAction, _ w: WindowInfo, screens: [SnapScreen], on: Int? = nil, original: CGRect? = nil,
                        gap: CGFloat, reread: () -> WindowInfo?) throws -> Bool {
        let cur = w.frame
        guard let here = on ?? Self.screen(of: cur, screens), screens.indices.contains(here) else { return false }
        let state = w.windowID.flatMap { states[$0] }
        // Okno wciąż stoi tam, gdzie je postawiliśmy: pamiętana ramka sprzed ruchu jest nadal ważna.
        let placed = state.flatMap { Self.close($0.frame, original ?? cur) ? $0 : nil }
        var act = action, at = here
        let target: CGRect
        switch action {
        case .restore:
            guard let o = state?.original else { return false }
            at = Self.screen(of: o, screens) ?? here
            target = Self.inside(o, screens[at].area)
        case .nextDisplay, .previousDisplay:
            at = here + (action == .nextDisplay ? 1 : -1)
            guard screens.count > 1 else { return false }
            at = (at + screens.count) % screens.count
            if let p = placed, let f = p.action.frame(in: screens[at].area, gap: gap) { act = p.action; target = f }
            else { target = Self.transfer(cur, from: screens[here].area, to: screens[at].area) }
        case .leftHalf where placed?.action == .leftHalf && on == nil,
             .rightHalf where placed?.action == .rightHalf && on == nil:
            // Drugi raz ten sam skrót: sąsiedni ekran w tę stronę, od strony, z której okno przyszło.
            at = here + (action == .leftHalf ? -1 : 1)
            guard screens.indices.contains(at) else { return false }
            act = action == .leftHalf ? .rightHalf : .leftHalf
            target = act.frame(in: screens[at].area, gap: gap)!
        default:
            target = action.frame(in: screens[here].area, gap: gap) ?? Self.adjust(action, cur, screens[here].area, gap)
        }

        // Okno o stałym rozmiarze staje na środku swojego pola.
        func fit(_ w: WindowInfo) -> CGRect {
            w.tileable ? target : Self.inside(CGRect(x: (target.midX - w.frame.width / 2).rounded(), y: (target.midY - w.frame.height / 2).rounded(),
                                                     width: w.frame.width, height: w.frame.height), screens[at].area)
        }
        var final = fit(w)
        do {
            try move(w, final, screens)
            // Przy przejściu na mniejszy ekran macOS potrafi przyciąć okno, zanim dojedzie: wtedy drugi raz.
            if let a = reread(), !Self.close(a.frame, final) { try move(a, fit(a), screens) }
        } catch is ScreensChanged {
            return false
        } catch {
            if let a = reread() { try? move(a, cur, screens) }
            throw error
        }
        // Pole, a nie ramka: Terminal zaokrągla rozmiar do znaków, a sąsiadów łączy wspólna linia pól.
        var slot = final
        if let a = reread() {
            if abs(a.frame.minX - final.minX) > 2 || abs(a.frame.minY - final.minY) > 2 { slot = Self.inside(a.frame, screens[at].area) }
            // Program z większym rozmiarem minimalnym zostaje cały na ekranie.
            final = Self.inside(a.frame, screens[at].area)
            if final.origin != a.frame.origin { do { try move(a, final, screens) } catch is ScreensChanged { return false } }
        }
        if let id = w.windowID {
            states[id] = action == .restore ? nil : State(action: act, frame: final, original: placed?.original ?? original ?? cur, slot: slot, gap: gap)
        }
        return true
    }

    /// Okno odciągnięte od miejsca, w którym je postawiliśmy, wraca do dawnej wielkości; kursor zostaje na jego pasku.
    /// ponytail: po puszczeniu, a nie w trakcie ciągnięcia, bo zmiana ramki pod kursorem szarpie oknem.
    @discardableResult
    public func release(_ w: WindowInfo, from start: CGRect, at p: CGPoint, screens: [SnapScreen]) -> Bool {
        guard let id = w.windowID, let s = states[id], Self.close(s.frame, start), w.tileable else { return false }
        guard let i = screens.firstIndex(where: { $0.frame.contains(p) }) else { return false }
        let share = min(max((p.x - w.frame.minX) / w.frame.width, 0), 1)
        let f = CGRect(x: (p.x - share * s.original.width).rounded(), y: w.frame.minY, width: s.original.width, height: s.original.height)
        guard (try? move(w, Self.inside(f, screens[i].area), screens)) != nil else { return false }   // dawna ramka zostaje dla "przywróć"
        states[id] = nil
        return true
    }

    /// Pola okien, które nadal stoją tam, gdzie je postawiliśmy, z tym samym odstępem co teraz.
    public func placed(_ actual: [UInt32: CGRect], gap: CGFloat) -> [UInt32: CGRect] {
        states.filter { k, s in s.gap == gap && actual[k].map { Self.close($0, s.frame) } ?? false }.mapValues(\.slot)
    }

    /// Nowe ramki po przeciągnięciu krawędzi: "przywróć" nadal zna ramkę sprzed ruchu. Okno nie stoi już na połowie,
    /// więc ten sam skrót ma je tam znów postawić, a nie przenieść na sąsiedni ekran (`restore` = miejsce bez nazwy).
    /// `frames` = nowe pola, `stood` = ramki, które programy przyjęły.
    public func adopt(_ frames: [UInt32: CGRect], stood: [UInt32: CGRect]) {
        for (k, f) in stood {
            guard let s = states[k], let slot = frames[k] else { continue }
            states[k] = State(action: Self.close(s.slot, slot) ? s.action : .restore, frame: f, original: s.original, slot: slot, gap: s.gap)
        }
    }

    private func move(_ w: WindowInfo, _ f: CGRect, _ screens: [SnapScreen]) throws {
        guard unchanged(screens) else { throw ScreensChanged() }
        try api.move(w, x: Int(f.minX), y: Int(f.minY), width: Int(f.width), height: Int(f.height))
    }

    static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }

    /// Ekran, na którym leży największa część okna.
    static func screen(of r: CGRect, _ screens: [SnapScreen]) -> Int? {
        func part(_ i: Int) -> CGFloat { let x = screens[i].frame.intersection(r); return x.isNull ? 0 : x.width * x.height }
        return screens.indices.max { part($0) < part($1) }.flatMap { part($0) > 0 ? $0 : nil }
    }

    /// Przesuwa ramkę do obszaru, a za dużą zmniejsza.
    static func inside(_ r: CGRect, _ a: CGRect) -> CGRect {
        let w = min(r.width, a.width), h = min(r.height, a.height)
        return CGRect(x: max(a.minX, min(r.minX, a.maxX - w)), y: max(a.minY, min(r.minY, a.maxY - h)), width: w, height: h)
    }

    /// To samo względne miejsce na innym ekranie: okno przy krawędzi zostaje przy tej samej krawędzi.
    static func transfer(_ r: CGRect, from a: CGRect, to b: CGRect) -> CGRect {
        let w = min(r.width, b.width), h = min(r.height, b.height)
        func pos(_ v: CGFloat, _ lo: CGFloat, _ free: CGFloat) -> CGFloat { free > 0 ? min(max((v - lo) / free, 0), 1) : 0 }
        return CGRect(x: (b.minX + pos(r.minX, a.minX, a.width - r.width) * (b.width - w)).rounded(),
                      y: (b.minY + pos(r.minY, a.minY, a.height - r.height) * (b.height - h)).rounded(), width: w, height: h)
    }

    private static let step: CGFloat = 30

    static func adjust(_ action: SnapAction, _ r: CGRect, _ area: CGRect, _ gap: CGFloat) -> CGRect {
        let a = area.insetBy(dx: gap, dy: gap)
        func centered(_ w: CGFloat, _ h: CGFloat, _ x: CGFloat, _ y: CGFloat) -> CGRect {
            inside(CGRect(x: (x - w / 2).rounded(), y: (y - h / 2).rounded(), width: w, height: h), a)
        }
        switch action {
        case .maxHeight: return CGRect(x: r.minX, y: a.minY, width: r.width, height: a.height)
        case .larger: return centered(r.width + step, r.height + step, r.midX, r.midY)
        // Dolna granica jak u najmniejszych okien, które Dismena w ogóle rusza, z zapasem.
        case .smaller: return centered(max(r.width - step, min(r.width, 200)), max(r.height - step, min(r.height, 150)), r.midX, r.midY)
        case .wider: return centered(r.width + step, r.height, r.midX, r.midY)
        case .narrower: return centered(max(r.width - step, min(r.width, 200)), r.height, r.midX, r.midY)
        case .center: return centered(r.width, r.height, area.midX, area.midY)
        case .moveLeft: return centered(r.width, r.height, a.minX + r.width / 2, area.midY)
        case .moveRight: return centered(r.width, r.height, a.maxX - r.width / 2, area.midY)
        case .moveUp: return centered(r.width, r.height, area.midX, a.minY + r.height / 2)
        case .moveDown: return centered(r.width, r.height, area.midX, a.maxY - r.height / 2)
        default: return r
        }
    }
}

public extension WindowInfo {
    var frame: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}
