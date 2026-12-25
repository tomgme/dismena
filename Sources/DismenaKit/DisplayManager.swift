import Foundation

public struct DisplayRow: Equatable {
    public var uuid: String
    public var alias: String?
    public var id: UInt32
    public var name: String
    public var active: Bool
    /// Włączony, ale uśpiony (poza listą aktywnych).
    public var asleep: Bool = false
    public var width: Int
    public var height: Int
    public var x: Int
    public var y: Int
    /// Nazwa systemowa (gdy `name` to nazwa własna z config.names).
    public var systemName: String = ""
    public var isBuiltin: Bool = false
}

public final class DisplayManager {
    public let api: DisplayAPI
    public let store: StateStore
    public let config: DismenaConfig
    private let sleep: (TimeInterval) -> Void
    private let reappearTimeout: TimeInterval
    /// Zapis i odtwarzanie okien (AX); nil = wyłączone. Best effort, nie wpływa na wynik off/on.
    public var windows: WindowLayoutHandling?
    /// Ostatni komunikat pomocniczy (np. brak zgody Dostępność, liczba przywróconych okien).
    public private(set) var lastNotice: String?

    public init(api: DisplayAPI, store: StateStore, config: DismenaConfig,
                sleep: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
                reappearTimeout: TimeInterval = 15, windows: WindowLayoutHandling? = nil) {
        self.api = api; self.store = store; self.config = config
        self.sleep = sleep; self.reappearTimeout = reappearTimeout; self.windows = windows
    }

    /// Nowy ekran główny po wyłączeniu głównego: wbudowany, a gdy go nie ma - lewy górny z pozostałych.
    static func chooseNewMain(_ remaining: [DisplayInfo]) -> DisplayInfo? {
        remaining.first(where: \.isBuiltin)
            ?? remaining.min { ($0.x, $0.y, $0.id) < ($1.x, $1.y, $1.id) }
    }

    /// Aktywne ekrany + wyłączone zapamiętane w state.json (te znikają z list CG).
    public func list() -> [DisplayRow] {
        let activeUUIDs = Set(api.activeDisplays().map(\.uuid))
        let online = api.onlineDisplays()
        var rows = online.map {
            DisplayRow(uuid: $0.uuid, alias: config.aliasName(forUUID: $0.uuid), id: $0.id,
                       name: config.displayName(uuid: $0.uuid, system: $0.name),
                       active: true, asleep: !activeUUIDs.contains($0.uuid),
                       width: $0.width, height: $0.height, x: $0.x, y: $0.y, systemName: $0.name, isBuiltin: $0.isBuiltin)
        }
        let onlineUUIDs = Set(online.map(\.uuid))
        for s in store.load().disabled where !onlineUUIDs.contains(s.uuid) {
            rows.append(DisplayRow(uuid: s.uuid, alias: config.aliasName(forUUID: s.uuid), id: s.displayID,
                                   name: config.displayName(uuid: s.uuid, system: s.name), active: false,
                                   width: s.width, height: s.height, x: s.x, y: s.y, systemName: s.name,
                                   isBuiltin: s.layout?.first { $0.uuid == s.uuid }?.isBuiltin ?? false))
        }
        return rows
    }

    public func isActive(_ ref: String) throws -> Bool {
        let uuid = try config.resolveUUID(ref)
        return api.onlineDisplays().contains { $0.uuid == uuid }
    }

    /// Bezpiecznik bez skutków ubocznych: wolno wołać przed krokami poprzedzającymi `off` (np. DDC).
    public func checkCanOff(_ ref: String) throws {
        let uuid = try config.resolveUUID(ref)
        _ = try store.loadStrict()   // uszkodzony state.json = odmowa jeszcze przed krokami wstępnymi
        let active = api.activeDisplays()
        guard active.contains(where: { $0.uuid == uuid }) else { throw DismenaError.notActive(ref) }
        guard active.count > 1 else { throw DismenaError.wouldLeaveNoDisplay }
    }

    /// Symulacja całej sekwencji akcji względem bezpiecznika, zanim cokolwiek zostanie wykonane
    /// (DDC przed `off` nie może zostawić zera aktywnych ekranów). `steps`: (display, isOff).
    public func simulateFuse(_ steps: [(display: String, kind: String)]) throws {
        var saved = Set(try store.loadStrict().disabled.map(\.uuid))
        var active = Set(api.activeDisplays().map(\.uuid))
        let online = Set(api.onlineDisplays().map(\.uuid))
        for s in steps {
            let uuid = try config.resolveUUID(s.display)
            let isActive = active.contains(uuid)
            let turnsOff = s.kind == "off" || ((s.kind == "toggle" || s.kind == "smart-toggle") && isActive)
            if turnsOff {
                guard isActive else { throw DismenaError.notActive(s.display) }
                active.remove(uuid)
                saved.insert(uuid)   // off zapisuje ID, więc późniejsze on w tej sekwencji ma z czego wrócić
                guard !active.isEmpty else { throw DismenaError.wouldLeaveNoDisplay }
            } else if s.kind == "ensure-on" && (online.contains(uuid) || isActive) {
                continue   // już podłączony dla macOS: nic do włączania, kolejne kroki (np. wejście) idą dalej
            } else if s.kind == "on" || s.kind == "ensure-on" || s.kind == "toggle" || s.kind == "smart-toggle" {
                // on musi się udać: ekran nie może być już włączony i musi mieć zapamiętane ID
                if online.contains(uuid) || isActive { throw DismenaError.notDisabled(s.display) }
                guard saved.contains(uuid) else { throw DismenaError.noSavedState(s.display) }
                active.insert(uuid)
                saved.remove(uuid)
            }
        }
    }

    public func off(_ ref: String) throws {
        let uuid = try config.resolveUUID(ref)
        try store.withLock {
            var state = try store.loadStrict()
            // Bezpiecznik pod blokadą: zawsze musi zostać przynajmniej jeden aktywny ekran.
            let active = api.activeDisplays()
            guard let target = active.first(where: { $0.uuid == uuid }) else { throw DismenaError.notActive(ref) }
            guard active.count > 1 else { throw DismenaError.wouldLeaveNoDisplay }

            lastNotice = nil
            let before = state
            state.layoutBeforeOff = active
            state.disabled.removeAll { $0.uuid == uuid }
            state.disabled.append(SavedDisplay(uuid: uuid, displayID: target.id, name: target.name,
                                               x: target.x, y: target.y, width: target.width,
                                               height: target.height, disabledAt: Date(), layout: active))
            try store.save(state)   // najpierw zapis ID: bez niego nie da się włączyć z powrotem
            lastNotice = windows?.capture(display: target)
            // Zapis okien (AX) trwa chwilę: bezpiecznik ponownie tuż przed rekonfiguracją.
            let live = api.activeDisplays()
            guard live.contains(where: { $0.uuid == uuid }) else { try? store.save(before); throw DismenaError.notActive(ref) }
            guard live.count > 1 else { try? store.save(before); throw DismenaError.wouldLeaveNoDisplay }
            // Wyłączany ekran jest główny (origin 0,0, pasek menu): najpierw świadomie wyznaczamy nowy główny
            // (przesunięcie całego układu), żeby przeskok był przewidywalny, a nie wybrany przez macOS.
            var shifted = false
            if target.x == 0 && target.y == 0,
               let nm = Self.chooseNewMain(live.filter { $0.uuid != uuid }), nm.x != 0 || nm.y != 0 {
                let moves = live.map { (id: $0.id, x: $0.x - nm.x, y: $0.y - nm.y) }
                shifted = (try? api.setOrigins(moves, option: .forSession)) != nil
            }
            do {
                try api.setEnabled(id: target.id, enabled: false, option: .forSession)
            } catch {
                if shifted { try? api.setOrigins(live.map { (id: $0.id, x: $0.x, y: $0.y) }, option: .forSession) }
                try? store.save(before)
                throw error
            }
        }
    }

    public func on(_ ref: String) throws {
        let uuid = try config.resolveUUID(ref)
        try store.withLock {
            if api.onlineDisplays().contains(where: { $0.uuid == uuid }) { throw DismenaError.notDisabled(ref) }
            lastNotice = nil
            let state = try store.loadStrict()
            guard let saved = state.disabled.first(where: { $0.uuid == uuid }) else { throw DismenaError.noSavedState(ref) }

            try api.setEnabled(id: saved.displayID, enabled: true, option: .forSession)

            var waited: TimeInterval = 0
            var found: DisplayInfo?
            while waited <= reappearTimeout {
                found = api.activeDisplays().first { $0.uuid == uuid }
                if found != nil { break }
                sleep(0.5); waited += 0.5
            }
            guard let back = found else { throw DismenaError.didNotReappear(ref) }

            // Ekran wrócił: wpis znika od razu, a przywrócenie pozycji jest "best effort"
            // (jego porażka nie może zostawić wpisu blokującego kolejne `on`).
            var s = try store.loadStrict()
            s.disabled.removeAll { $0.uuid == uuid }
            try store.save(s)
            // Układ z chwili wyłączenia TEGO ekranu (każdy ma własną migawkę, więc kolejne `off` jej nie
            // nadpisują) wraca dla ekranów, które są teraz aktywne; bez migawki: tylko pozycja wracającego.
            let nowActive = api.activeDisplays()
            let layout = saved.layout ?? state.layoutBeforeOff
            if layout.contains(where: { $0.uuid == uuid }) {
                let moves = layout.compactMap { l -> (id: UInt32, x: Int, y: Int)? in
                    guard let cur = nowActive.first(where: { $0.uuid == l.uuid }), cur.x != l.x || cur.y != l.y else { return nil }
                    return (cur.id, l.x, l.y)
                }
                if !moves.isEmpty { try? api.setOrigins(moves, option: .forSession) }
            } else if back.x != saved.x || back.y != saved.y {
                try? api.setOrigin(id: back.id, x: saved.x, y: saved.y, option: .forSession)
            }
            if let w = windows {
                sleep(1.0)   // okna dopiero po ułożeniu ekranów i chwili na uspokojenie aplikacji
                lastNotice = w.restore(displayUUID: uuid)
            }
        }
    }

    public func toggle(_ ref: String) throws {
        if try isActive(ref) { try off(ref) } else { try on(ref) }
    }
}
