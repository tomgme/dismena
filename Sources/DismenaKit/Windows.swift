import Foundation
import ApplicationServices
import AppKit

/// Okno widziane przez Dostępność (AX). `handle` ważny tylko w obrębie jednego `listWindows()`.
public struct WindowInfo: Equatable {
    public var app: String
    public var title: String
    public var x: Int, y: Int, width: Int, height: Int
    public var handle: Int
    /// Numer okna w systemie (CGWindowID): stały przez życie okna, inny dla okna otwartego od nowa. nil = nieznany.
    public var windowID: UInt32?
    /// Zwykłe okno, któremu można zmienić rozmiar (nie dialog, nie pełny ekran). Używa tego tylko `WindowTiler`.
    public var tileable = true
    public init(app: String, title: String, x: Int, y: Int, width: Int, height: Int, handle: Int = 0, windowID: UInt32? = nil) {
        self.app = app; self.title = title; self.x = x; self.y = y
        self.width = width; self.height = height; self.handle = handle; self.windowID = windowID
    }
}

public struct SavedWindow: Codable, Equatable {
    public var app: String
    public var title: String
    /// Kolejność wśród okien o tej samej parze (app, title).
    public var ordinal: Int
    public var x: Int, y: Int, width: Int, height: Int
    /// Ile okien miało tę parę (app, title) przy zapisie; nil = plik sprzed tego pola.
    public var siblings: Int? = nil
    /// Numer okna (CGWindowID) przy zapisie; nil = plik sprzed tego pola albo numer nieznany.
    public var windowID: UInt32? = nil
}

public protocol WindowAPI {
    var isTrusted: Bool { get }
    func listWindows() -> [WindowInfo]
    func move(_ w: WindowInfo, x: Int, y: Int, width: Int, height: Int) throws
    /// Kilka okien naraz; wynik w tej samej kolejności, nil = udało się.
    func moveAll(_ m: [(WindowInfo, CGRect)]) -> [Error?]
}

public extension WindowAPI {
    func moveAll(_ m: [(WindowInfo, CGRect)]) -> [Error?] {
        m.map { w, f in
            do { try move(w, x: Int(f.minX), y: Int(f.minY), width: Int(f.width), height: Int(f.height)); return nil } catch { return error }
        }
    }
}

/// Zapis okien czekających na powrót ekranu: uuid ekranu -> okna. Plik obok state.json.
public final class WindowStore {
    public let url: URL
    public init(url: URL = StateStore.defaultDirectory.appendingPathComponent("windows.json")) { self.url = url }

    public func load() -> [String: [SavedWindow]] {
        guard let d = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: [SavedWindow]].self, from: d)) ?? [:]
    }

    public func save(_ v: [String: [SavedWindow]]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(v).write(to: url, options: .atomic)
    }
}

/// Wołane przez DisplayManager tuż przed wyłączeniem i po powrocie ekranu. Best effort: zwraca
/// komunikat dla użytkownika (nil = nic do powiedzenia), nigdy nie rzuca.
public protocol WindowLayoutHandling {
    func capture(display: DisplayInfo) -> String?
    func restore(displayUUID: String) -> String?
}

public final class WindowLayoutService: WindowLayoutHandling {
    let api: WindowAPI
    let store: WindowStore
    public init(api: WindowAPI, store: WindowStore = WindowStore()) { self.api = api; self.store = store }

    static func center(of w: WindowInfo) -> (Int, Int) { (w.x + w.width / 2, w.y + w.height / 2) }

    static func contains(_ d: DisplayInfo, _ p: (Int, Int)) -> Bool {
        p.0 >= d.x && p.0 < d.x + d.width && p.1 >= d.y && p.1 < d.y + d.height
    }

    public func capture(display: DisplayInfo) -> String? {
        guard api.isTrusted else {
            return L("Okna nie zostaną zapamiętane: dismena nie ma zgody (Ustawienia systemowe > Prywatność i ochrona > \(str(axPermissionName())))")
        }
        var seen: [String: Int] = [:]
        var saved: [SavedWindow] = []
        let listed = api.listWindows()
        var total: [String: Int] = [:]
        for w in listed { total["\(w.app)\u{0}\(w.title)", default: 0] += 1 }
        // Numeracja po WSZYSTKICH oknach (tak samo jak przy odtwarzaniu), zapis tylko okien z tego ekranu.
        for w in listed {
            let key = "\(w.app)\u{0}\(w.title)"
            let n = seen[key, default: 0]; seen[key] = n + 1
            guard Self.contains(display, Self.center(of: w)) else { continue }
            saved.append(SavedWindow(app: w.app, title: w.title, ordinal: n,
                                     x: w.x, y: w.y, width: w.width, height: w.height, siblings: total[key],
                                     windowID: w.windowID))
        }
        var all = store.load()
        all[display.uuid] = saved
        do { try store.save(all) } catch { return L("Nie zapisano okien: \(str(error))") }
        return nil
    }

    public func restore(displayUUID: String) -> String? {
        var all = store.load()
        guard let saved = all[displayUUID], !saved.isEmpty else { return nil }
        guard api.isTrusted else {
            return L("Okna nie wróciły na miejsce: dismena nie ma zgody (Prywatność i ochrona > \(str(axPermissionName())))")
        }
        let current = api.listWindows()
        var byKey: [String: [WindowInfo]] = [:]
        for w in current { byKey["\(w.app)\u{0}\(w.title)", default: []].append(w) }
        var moved = 0, failed = 0, ambiguous = 0, legacy = 0, unsure = 0
        for s in saved {
            guard let cands = byKey["\(s.app)\u{0}\(s.title)"], s.ordinal < cands.count else { continue }
            // Zapis bez `siblings` (wersja sprzed tego pola) nie mówi, ile okien miało ten tytuł: jedno pozostałe okno
            // mogło być siostrą zamkniętego. Nie ruszamy go.
            guard let siblings = s.siblings else { legacy += 1; continue }
            // Okna o tym samym tytule da się odróżnić tylko po kolejności na liście, a ta bywa inna niż przy zapisie
            // (zamknięte okno, zmiana kolejności). Lepiej pominąć niż przesunąć cudze okno.
            if cands.count > 1 || siblings > 1 { ambiguous += 1; continue }
            let w = cands[s.ordinal]
            // Ten sam tytuł nie znaczy to samo okno: zapisane mogło zostać zamknięte, a nowe dostać ten tytuł.
            // Ruszamy tylko okno o tym samym numerze systemowym; brak numeru po którejś stronie = niepewne, pomijamy.
            guard let id = s.windowID, w.windowID == id else { unsure += 1; continue }
            if abs(w.x - s.x) <= 2 && abs(w.y - s.y) <= 2 && abs(w.width - s.width) <= 2 && abs(w.height - s.height) <= 2 { continue }
            do { try api.move(w, x: s.x, y: s.y, width: s.width, height: s.height); moved += 1 }
            catch { failed += 1 }
        }
        all.removeValue(forKey: displayUUID)
        try? store.save(all)
        var parts: [String] = []
        if failed > 0 { parts.append(L("Okna: przywrócono \(str(moved)), nie udało się \(str(failed))")) }
        else if moved > 0 { parts.append(L("Okna: przywrócono \(str(moved))")) }
        if ambiguous > 0 { parts.append(L("Okna: pominięto \(str(ambiguous)) o powtórzonym tytule")) }
        if legacy > 0 { parts.append(L("Okna: pominięto \(str(legacy)) z zapisu starszej wersji")) }
        if unsure > 0 { parts.append(L("Okna: pominięto \(str(unsure)), bo nie ma pewności, że to te same okna")) }
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }
}

/// Prawdziwe AX. Wymaga zgody Dostępność (AXIsProcessTrusted).
public final class AXWindowAPI: WindowAPI {
    private var elements: [Int: AXUIElement] = [:]
    /// Tylko te programy; nil = wszystkie.
    public var only: Set<pid_t>?
    public init() {}

    public var isTrusted: Bool { AXIsProcessTrusted() }

    /// Pokazuje systemowy monit o zgodę (jednorazowo); zwraca stan po wywołaniu.
    @discardableResult
    public static func requestTrust() -> Bool {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    public func listWindows() -> [WindowInfo] {
        elements = [:]
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && only?.contains($0.processIdentifier) != false }
        // Każdy program odpowiada osobno, zwykle po 15-25 ms, więc pytamy wszystkie naraz.
        let found = Self.parallel(apps.count) { i -> [(AXUIElement, WindowInfo)] in
            let el = AXUIElementCreateApplication(apps[i].processIdentifier)
            AXUIElementSetMessagingTimeout(el, 0.5)
            var raw: CFTypeRef?
            guard AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &raw) == .success,
                  let wins = raw as? [AXUIElement] else { return [] }
            let name = Self.name(apps[i])
            return wins.compactMap { w in Self.info(w, name, 0).map { (w, $0) } }
        }
        var out: [WindowInfo] = []
        for (w, info) in found.joined() {
            var info = info
            info.handle = out.count + 1
            elements[info.handle] = w
            out.append(info)
        }
        return out
    }

    private static func parallel<T>(_ n: Int, _ work: @escaping (Int) -> T) -> [T] {
        var out = [T?](repeating: nil, count: n)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: n) { i in
            let r = work(i)
            lock.lock(); out[i] = r; lock.unlock()
        }
        return out.map { $0! }
    }

    public func moveAll(_ m: [(WindowInfo, CGRect)]) -> [Error?] {
        Self.parallel(m.count) { i in
            let (w, f) = m[i]
            do { try self.move(w, x: Int(f.minX), y: Int(f.minY), width: Int(f.width), height: Int(f.height)); return nil } catch { return error }
        }
    }

    private static func name(_ app: NSRunningApplication) -> String {
        app.bundleIdentifier ?? app.localizedName ?? "pid\(app.processIdentifier)"
    }

    private static func info(_ w: AXUIElement, _ name: String, _ handle: Int) -> WindowInfo? {
        guard string(w, kAXRoleAttribute) == kAXWindowRole as String, bool(w, kAXMinimizedAttribute) != true,
              let p = point(w), let s = size(w), s.width >= 50, s.height >= 50 else { return nil }
        var info = WindowInfo(app: name, title: string(w, kAXTitleAttribute) ?? "",
                              x: Int(p.x), y: Int(p.y), width: Int(s.width), height: Int(s.height), handle: handle, windowID: windowID(w))
        var resizable: DarwinBoolean = false
        AXUIElementIsAttributeSettable(w, kAXSizeAttribute as CFString, &resizable)
        info.tileable = resizable.boolValue && string(w, kAXSubroleAttribute) == kAXStandardWindowSubrole as String && bool(w, "AXFullScreen") != true
        return info
    }

    /// Numer okna z fokusem: dwa krótkie pytania do programu, każde najwyżej 0,5 s, więc wolno z głównego wątku.
    public static func focusedID(pid: pid_t) -> UInt32? {
        let el = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(el, 0.5)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXFocusedWindowAttribute as CFString, &raw) == .success,
              let r = raw, CFGetTypeID(r) == AXUIElementGetTypeID() else { return nil }
        let w = r as! AXUIElement
        AXUIElementSetMessagingTimeout(w, 0.5)   // numer okna to drugie pytanie do programu
        return windowID(w)
    }

    /// Jedno okno programu o numerze `id`; nil także dla pełnego ekranu. Pyta tylko ten jeden program, więc działa od razu.
    public func window(pid: pid_t, id: UInt32) -> WindowInfo? {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        let el = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(el, 0.5)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXWindowsAttribute as CFString, &raw) == .success,
              let w = (raw as? [AXUIElement])?.first(where: { Self.windowID($0) == id }) else { return nil }
        AXUIElementSetMessagingTimeout(w, 0.5)
        guard Self.bool(w, "AXFullScreen") != true, let i = Self.info(w, Self.name(app), 1) else { return nil }
        elements = [1: w]
        return i
    }

    public func move(_ w: WindowInfo, x: Int, y: Int, width: Int, height: Int) throws {
        guard let el = elements[w.handle] else { throw DismenaError.ddcFailure(L("okno zniknęło: \(str(w.app))")) }
        var p = CGPoint(x: x, y: y), s = CGSize(width: width, height: height)
        guard let pv = AXValueCreate(.cgPoint, &p), let sv = AXValueCreate(.cgSize, &s) else { return }
        let e1 = AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, pv)
        let e2 = AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, sv)
        guard e1 == .success else { throw DismenaError.cgError("AX position", e1.rawValue) }
        // Okno o stałym rozmiarze (nie `tileable`) przy odtwarzaniu wraca samym położeniem, jak dotąd.
        guard e2 == .success || !w.tileable else { throw DismenaError.cgError("AX size", e2.rawValue) }
    }

    /// Prywatne `_AXUIElementGetWindow` (HIServices) przez dlsym: numer CGWindowID okna AX. Brak symbolu = nil
    /// (odtwarzanie wtedy pomija okna, zamiast zgadywać po tytule).
    private typealias GetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let getWindow: GetWindowFn? = {
        guard let sym = dlsym(dlopen(nil, RTLD_NOW), "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(sym, to: GetWindowFn.self)
    }()
    private static func windowID(_ e: AXUIElement) -> UInt32? {
        guard let f = getWindow else { return nil }
        var id: CGWindowID = 0
        guard f(e, &id) == .success, id != 0 else { return nil }
        return id
    }

    private static func string(_ e: AXUIElement, _ a: String) -> String? {
        var r: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, a as CFString, &r) == .success else { return nil }
        return r as? String
    }
    private static func bool(_ e: AXUIElement, _ a: String) -> Bool? {
        var r: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, a as CFString, &r) == .success else { return nil }
        return r as? Bool
    }
    private static func point(_ e: AXUIElement) -> CGPoint? {
        var r: CFTypeRef?; var p = CGPoint.zero
        guard AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &r) == .success,
              let v = r, CFGetTypeID(v) == AXValueGetTypeID(),
              AXValueGetValue(v as! AXValue, .cgPoint, &p) else { return nil }
        return p
    }
    private static func size(_ e: AXUIElement) -> CGSize? {
        var r: CFTypeRef?; var s = CGSize.zero
        guard AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &r) == .success,
              let v = r, CFGetTypeID(v) == AXValueGetTypeID(),
              AXValueGetValue(v as! AXValue, .cgSize, &s) else { return nil }
        return s
    }
}
