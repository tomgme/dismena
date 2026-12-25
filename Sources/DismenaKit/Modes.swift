import Foundation
import CoreGraphics

// B4: wybór trybu ekranu (rozdzielczość skalowana, Hz). Tylko publiczne API CoreGraphics:
// CGDisplayCopyAllDisplayModes (z kCGDisplayShowDuplicateLowResolutionModes) i CGConfigureDisplayWithDisplayMode.
// Kod własny; BetterDisplay (prywatne CGS/SLS do trybów ProMotion/VRR) nie jest używany.

public struct DisplayModeInfo: Equatable, Hashable, Codable {
    /// ioDisplayModeID: unikalny w obrębie ekranu (ten sam rozmiar HiDPI i niskiej rozdzielczości mają różne ID).
    public var modeID: Int32
    /// Rozmiar w punktach (to, co widzi użytkownik jako "rozdzielczość").
    public var width: Int
    public var height: Int
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// 0 = system nie podaje (np. ekran wbudowany).
    public var refreshRate: Double
    /// CGDisplayModeIsUsableForDesktopGUI.
    public var usable: Bool

    public init(modeID: Int32, width: Int, height: Int, pixelWidth: Int? = nil, pixelHeight: Int? = nil,
                refreshRate: Double = 60, usable: Bool = true) {
        self.modeID = modeID; self.width = width; self.height = height
        self.pixelWidth = pixelWidth ?? width; self.pixelHeight = pixelHeight ?? height
        self.refreshRate = refreshRate; self.usable = usable
    }

    public var isHiDPI: Bool { pixelWidth > width }

    /// "3360 x 1890, 160 Hz" (bez Hz, gdy system ich nie podaje).
    public var label: String {
        let hz = refreshRate > 0 ? ", \(Int(refreshRate.rounded())) Hz" : ""
        return "\(width) x \(height)\(hz)"
    }

    /// Dłuższy opis do okna Informacje: "3360 x 1890 (HiDPI, 6720 x 3780 px), 160 Hz".
    public var detail: String {
        let hz = refreshRate > 0 ? ", \(Int(refreshRate.rounded())) Hz" : ""
        let px = isHiDPI ? " (HiDPI, \(pixelWidth) x \(pixelHeight) px)" : ""
        return "\(width) x \(height)\(px)\(hz)"
    }
}

public struct ModeGroup: Equatable {
    public var title: String
    public var modes: [DisplayModeInfo]
}

public enum ModeCatalog {
    /// Tylko tryby użyteczne dla pulpitu, bez duplikatów (ten sam rozmiar, piksele i Hz), posortowane:
    /// większa rozdzielczość pierwsza, w obrębie rozmiaru więcej Hz pierwsze.
    public static func presentable(_ modes: [DisplayModeInfo]) -> [DisplayModeInfo] {
        struct Key: Hashable { var w, h, pw, ph, hz: Int }
        var seen = Set<Key>()
        var out: [DisplayModeInfo] = []
        for m in modes where m.usable && m.width > 0 && m.height > 0 {
            let k = Key(w: m.width, h: m.height, pw: m.pixelWidth, ph: m.pixelHeight, hz: Int(m.refreshRate.rounded()))
            if seen.insert(k).inserted { out.append(m) }
        }
        return out.sorted {
            if $0.width != $1.width { return $0.width > $1.width }
            if $0.height != $1.height { return $0.height > $1.height }
            if $0.refreshRate != $1.refreshRate { return $0.refreshRate > $1.refreshRate }
            return $0.modeID < $1.modeID
        }
    }

    /// Skalowane (HiDPI) osobno od pozostałych; puste grupy znikają.
    public static func groups(_ modes: [DisplayModeInfo]) -> [ModeGroup] {
        let p = presentable(modes)
        return [ModeGroup(title: L("Skalowane (HiDPI)"), modes: p.filter(\.isHiDPI)),
                ModeGroup(title: L("Pozostałe"), modes: p.filter { !$0.isHiDPI })].filter { !$0.modes.isEmpty }
    }
}

public protocol ModeAPI {
    func modes(displayID: UInt32) -> [DisplayModeInfo]
    func currentMode(displayID: UInt32) -> DisplayModeInfo?
    func setMode(displayID: UInt32, modeID: Int32, option: ConfigOption) throws
}

public final class CGModeAPI: ModeAPI {
    public init() {}

    private func raw(_ id: UInt32) -> [CGDisplayMode] {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        return (CGDisplayCopyAllDisplayModes(id, opts) as? [CGDisplayMode]) ?? []
    }

    static func info(_ m: CGDisplayMode) -> DisplayModeInfo {
        DisplayModeInfo(modeID: m.ioDisplayModeID, width: m.width, height: m.height,
                        pixelWidth: m.pixelWidth, pixelHeight: m.pixelHeight,
                        refreshRate: m.refreshRate, usable: m.isUsableForDesktopGUI())
    }

    public func modes(displayID: UInt32) -> [DisplayModeInfo] { raw(displayID).map(Self.info) }

    public func currentMode(displayID: UInt32) -> DisplayModeInfo? {
        CGDisplayCopyDisplayMode(displayID).map(Self.info)
    }

    public func setMode(displayID: UInt32, modeID: Int32, option: ConfigOption) throws {
        guard option != .permanently else { throw DismenaError.permanentRefused }
        guard let mode = raw(displayID).first(where: { $0.ioDisplayModeID == modeID }) else {
            throw DismenaError.unknownMode("\(modeID)")
        }
        var cfg: CGDisplayConfigRef?
        var err = CGBeginDisplayConfiguration(&cfg)
        guard err == .success else { throw DismenaError.cgError("CGBeginDisplayConfiguration", err.rawValue) }
        err = CGConfigureDisplayWithDisplayMode(cfg, displayID, mode, nil)
        guard err == .success else {
            CGCancelDisplayConfiguration(cfg)
            throw DismenaError.cgError("CGConfigureDisplayWithDisplayMode", err.rawValue)
        }
        err = CGCompleteDisplayConfiguration(cfg, option == .forSession ? .forSession : .forAppOnly)
        guard err == .success else { throw DismenaError.cgError("CGCompleteDisplayConfiguration", err.rawValue) }
    }
}

public struct ModeChange: Equatable {
    public var requested: DisplayModeInfo
    public var previous: DisplayModeInfo?
    /// Czy odczyt trybu po zmianie potwierdził żądany tryb (false = ustawiono, ale odczyt tego nie potwierdza).
    public var confirmed: Bool
    public var changed: Bool
}

/// Zmiana trybu per monitor. Zawsze `.forSession`; poprzedni tryb jest pamiętany, żeby dało się go przywrócić.
public final class ModeSwitcher: @unchecked Sendable {
    private let api: DisplayAPI
    private let modes: ModeAPI
    private let lock = NSLock()
    private var previous: [String: DisplayModeInfo] = [:]
    /// Tryb sprzed pierwszej niepotwierdzonej zmiany. Kolejna zmiana bez potwierdzenia go nie nadpisuje,
    /// więc automatyczny powrót prowadzi do ostatniego trybu, który użytkownik widział (nie do pierwszej, może czarnej próby).
    private var unconfirmedBase: [String: DisplayModeInfo] = [:]

    public init(api: DisplayAPI, modes: ModeAPI) { self.api = api; self.modes = modes }

    private func active(_ uuid: String) throws -> DisplayInfo {
        guard let d = api.activeDisplays().first(where: { $0.uuid == uuid.uppercased() }) else { throw DismenaError.notActive(uuid) }
        return d
    }

    public func current(_ uuid: String) throws -> DisplayModeInfo? { modes.currentMode(displayID: try active(uuid).id) }

    public func groups(_ uuid: String) throws -> [ModeGroup] {
        ModeCatalog.groups(modes.modes(displayID: try active(uuid).id))
    }

    public func previousMode(_ uuid: String) -> DisplayModeInfo? {
        lock.lock(); defer { lock.unlock() }; return previous[uuid.uppercased()]
    }

    @discardableResult
    public func set(_ uuid: String, modeID: Int32) throws -> ModeChange {
        let d = try active(uuid)
        guard let target = ModeCatalog.presentable(modes.modes(displayID: d.id)).first(where: { $0.modeID == modeID }) else {
            throw DismenaError.unknownMode(L("\(str(modeID)) (nie ma go na liście trybów \(str(d.name)))"))
        }
        return try apply(d, target)
    }

    /// Użytkownik zachował bieżący tryb: kolejne zmiany znów mają własny punkt powrotu.
    public func confirm(_ uuid: String) {
        lock.lock(); unconfirmedBase[uuid.uppercased()] = nil; lock.unlock()
    }

    /// `discardRejected`: cofnięcie odrzuconej (niepotwierdzonej) zmiany. Odrzucony tryb nie zostaje zapamiętany
    /// jako "poprzedni", więc "Wróć do poprzedniego trybu" nie włączy go ponownie bez licznika (czarny ekran).
    private func apply(_ d: DisplayInfo, _ target: DisplayModeInfo, isRevert: Bool = false,
                       discardRejected: Bool = false) throws -> ModeChange {
        let cur = modes.currentMode(displayID: d.id)
        if cur?.modeID == target.modeID {
            // Cofnięcie, gdy ekran już jest w trybie docelowym (np. macOS sam wrócił): niepotwierdzona zmiana jest zamknięta.
            if isRevert { lock.lock(); unconfirmedBase[d.uuid] = nil; lock.unlock() }
            return ModeChange(requested: target, previous: cur, confirmed: true, changed: false)
        }
        try modes.setMode(displayID: d.id, modeID: target.modeID, option: .forSession)
        if let cur {
            lock.lock()
            if isRevert { unconfirmedBase[d.uuid] = nil; previous[d.uuid] = discardRejected ? nil : cur }
            else {
                if unconfirmedBase[d.uuid] == nil { unconfirmedBase[d.uuid] = cur }
                previous[d.uuid] = unconfirmedBase[d.uuid]
            }
            lock.unlock()
        }
        let after = modes.currentMode(displayID: d.id)
        return ModeChange(requested: target, previous: cur, confirmed: after?.modeID == target.modeID, changed: true)
    }

    /// Wraca do trybu sprzed ostatniej zmiany (kolejne cofnięcie wraca w przód). `discardRejected` = cofamy zmianę,
    /// której użytkownik nie potwierdził (licznik albo "Wróć" w trakcie odliczania): bez drogi "w przód" do niej.
    @discardableResult
    public func revert(_ uuid: String, discardRejected: Bool = false) throws -> ModeChange {
        guard let prev = previousMode(uuid) else { throw DismenaError.unknownMode(L("brak zapamiętanego poprzedniego trybu")) }
        let d = try active(uuid)
        // Poprzedni tryb był bieżącym, więc szukamy w surowej liście (filtr `presentable` mógłby go odrzucić jako duplikat).
        guard let target = modes.modes(displayID: d.id).first(where: { $0.modeID == prev.modeID }) else {
            throw DismenaError.unknownMode(L("poprzedni tryb \(str(prev.label)) nie jest już dostępny"))
        }
        return try apply(d, target, isRevert: true, discardRejected: discardRejected)
    }
}

/// Zmiana trybu z menu z ochroną przed czarnym ekranem. Wołane zawsze z jednej kolejki (w aplikacji: główna), więc
/// zmiana trybu i uzbrojenie licznika są jednym krokiem: między nimi nie odpali stary licznik ani restart aktualizatora.
/// Ekran jest "w toku" od rozpoczęcia zmiany do potwierdzenia albo cofnięcia; wtedy `isIdle` = false (blokada restartu).
/// Każde uzbrojenie dostaje nowy żeton, więc licznik z wcześniejszej zmiany nie cofa późniejszej.
/// Nieudane cofnięcie (automatyczne albo z menu) nie zamyka zmiany: ekran zostaje "w toku" (blokada restartu),
/// automatyczne cofnięcie jest ponawiane co `retryInterval`, a ręczne ponowienie nadal odrzuca tryb (bez "poprzedni").
public final class ModeConfirmGuard {
    public typealias Schedule = (_ after: TimeInterval, _ work: @escaping () -> Void) -> Void
    private let switcher: ModeSwitcher
    private let schedule: Schedule
    public let timeout: TimeInterval
    /// Odstęp kolejnych prób, gdy CoreGraphics odrzuci automatyczne cofnięcie.
    public let retryInterval: TimeInterval
    private var pending: [String: (name: String, token: Int)] = [:]
    private var nextToken = 0
    /// Wynik automatycznego cofnięcia (uuid, nazwa, wynik). Przy błędzie kolejna próba jest już zaplanowana.
    public var onAutoRevert: ((String, String, Result<ModeChange, Error>) -> Void)?

    public init(switcher: ModeSwitcher, timeout: TimeInterval = 15, retryInterval: TimeInterval = 5,
                schedule: @escaping Schedule) {
        self.switcher = switcher; self.timeout = timeout; self.retryInterval = retryInterval; self.schedule = schedule
    }

    /// UUID -> nazwa ekranów czekających na potwierdzenie.
    public var pendingNames: [String: String] { pending.mapValues(\.name) }
    public var isIdle: Bool { pending.isEmpty }

    private func arm(_ u: String, _ name: String, after: TimeInterval? = nil) {
        nextToken += 1
        let token = nextToken
        pending[u] = (name, token)
        schedule(after ?? timeout) { [weak self] in self?.fire(u, token) }
    }

    private func fire(_ u: String, _ token: Int) {
        guard let p = pending[u], p.token == token else { return }
        // Tryb, który nie doczekał potwierdzenia (np. czarny ekran), nie może wrócić przez "Wróć do poprzedniego trybu".
        let r = Result { try switcher.revert(u, discardRejected: true) }
        switch r {
        case .success: pending[u] = nil
        // Ekran może nadal być czarny: zmiana zostaje w toku (aktualizator nie zamknie aplikacji), próbujemy dalej.
        case .failure: arm(u, p.name, after: retryInterval)
        }
        onAutoRevert?(u, p.name, r)
    }

    /// Zmienia tryb i od razu uzbraja licznik. Blokada restartu obejmuje też samo wywołanie CoreGraphics.
    @discardableResult
    public func set(_ uuid: String, name: String, modeID: Int32) throws -> ModeChange {
        let u = uuid.uppercased()
        let hadPending = pending[u] != nil
        arm(u, name)   // nowy żeton unieważnia licznik poprzedniej zmiany
        do {
            let c = try switcher.set(u, modeID: modeID)
            // Bez zmiany i bez wcześniejszej niepotwierdzonej zmiany nie ma czego cofać.
            if !c.changed && !hadPending { pending[u] = nil }
            return c
        } catch {
            if !hadPending { pending[u] = nil }
            throw error
        }
    }

    /// "Zachowaj nowy tryb".
    public func keep(_ uuid: String) {
        let u = uuid.uppercased()
        pending[u] = nil
        switcher.confirm(u)
    }

    /// "Wróć do poprzedniego trybu" z menu. W trakcie odliczania (także po nieudanym automatycznym cofnięciu)
    /// to odrzucenie niepotwierdzonej zmiany, więc odrzucony tryb nie zostaje jako "poprzedni". Licznik przestaje
    /// obowiązywać dopiero po udanym cofnięciu; po błędzie odliczanie i ponawianie trwają dalej.
    @discardableResult
    public func revert(_ uuid: String) throws -> ModeChange {
        let u = uuid.uppercased()
        let rejecting = pending[u] != nil
        let c = try switcher.revert(u, discardRejected: rejecting)
        pending[u] = nil
        return c
    }
}
