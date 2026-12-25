import Foundation
import CoreGraphics

// B3: jasność łączona (DDC + ściemnianie programowe), redukcja niebieskiego (gamma), jasność wbudowanego ekranu.
// Kod własny. MonitorControl (MIT, Copyright (c) the MonitorControl Contributors) posłużył tylko jako wzór pomysłu
// (klawisze mediów przez NX_SYSDEFINED, DisplayServices dla ekranu wbudowanego); nic nie skopiowano.

/// Suwak 0...1: od progu w górę steruje DDC (VCP 0x10), poniżej DDC stoi na minimum i ściemnia gamma.
public enum CombinedBrightness {
    /// Dolna część suwaka (0...zone) to ściemnianie programowe.
    public static let defaultZone = 0.25
    /// Mnożnik gamma przy suwaku 0 (nie czarny ekran).
    public static let minSoftware = 0.15

    public static func clamp(_ v: Double) -> Double { v.isNaN ? 0 : min(1, max(0, v)) }

    /// ddc = ułamek zakresu DDC (0...1), software = mnożnik gamma (minSoftware...1).
    public static func split(level: Double, zone: Double = defaultZone) -> (ddc: Double, software: Double) {
        let l = clamp(level)
        if l >= zone { return (zone >= 1 ? 1 : (l - zone) / (1 - zone), 1) }
        return (0, minSoftware + (1 - minSoftware) * (l / zone))
    }

    /// Odwrotność `split` (po odczycie DDC z monitora).
    public static func level(ddc: Double, software: Double, zone: Double = defaultZone) -> Double {
        if software < 1 - 1e-9 { return clamp(zone * (software - minSoftware) / (1 - minSoftware)) }
        return clamp(zone + clamp(ddc) * (1 - zone))
    }
}

public struct GammaTable: Equatable {
    public var red: [Float], green: [Float], blue: [Float]
    public static let identity = GammaTable(red: ramp(1), green: ramp(1), blue: ramp(1))
    static func ramp(_ f: Double) -> [Float] { (0..<256).map { Float(Double($0) / 255 * f) } }

    /// dim = mnożnik jasności (0...1); blue = redukcja niebieskiego 0...1 (0 = brak). Czerwony zostaje, zielony lekko
    /// i niebieski mocniej maleją (założenie: współczynniki 0.25 i 0.65, bo BD nie ujawnia swoich).
    public static func make(dim: Double, blue: Double) -> GammaTable {
        let d = CombinedBrightness.clamp(dim), b = CombinedBrightness.clamp(blue)
        return GammaTable(red: ramp(d), green: ramp(d * (1 - 0.25 * b)), blue: ramp(d * (1 - 0.65 * b)))
    }
}

public protocol GammaAPI {
    /// nil = bez korekty (profil systemowy ekranu).
    func apply(displayID: UInt32, table: GammaTable?)
    /// Przy wyjściu z aplikacji: wraca profil ColorSync wszystkich ekranów.
    func restoreAll()
}

/// Bez korekty nie dotykamy ekranu: tablica tożsamościowa skasowałaby profil (kalibrację) ColorSync użytkownika.
public final class CGGammaAPI: GammaAPI {
    private let set: (UInt32, GammaTable) -> Void
    private let restore: () -> Void
    private let lock = NSLock()
    private var tables: [UInt32: GammaTable] = [:]

    public init(set: @escaping (UInt32, GammaTable) -> Void = { _ = CGSetDisplayTransferByTable($0, 256, $1.red, $1.green, $1.blue) },
                restore: @escaping () -> Void = { CGDisplayRestoreColorSyncSettings() }) {
        self.set = set; self.restore = restore
    }

    public func apply(displayID: UInt32, table: GammaTable?) {
        lock.lock(); defer { lock.unlock() }
        if let table { tables[displayID] = table; set(displayID, table); return }
        guard tables.removeValue(forKey: displayID) != nil else { return }
        restore()   // CoreGraphics przywraca profile wszystkich ekranów naraz, więc korekty pozostałych wracają zaraz po tym
        for (id, t) in tables { set(id, t) }
    }

    public func restoreAll() {
        lock.lock(); defer { lock.unlock() }
        guard !tables.isEmpty else { return }
        tables = [:]; restore()
    }
}

/// Jasność ekranu wbudowanego (systemowa). Prywatne DisplayServices przez dlsym; brak = nil/false.
public protocol BuiltinBrightnessAPI {
    func get(displayID: UInt32) -> Double?
    func set(displayID: UInt32, level: Double) -> Bool
}

public final class DisplayServicesBrightness: BuiltinBrightnessAPI {
    private typealias GetFn = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (UInt32, Float) -> Int32
    private let getFn: GetFn?, setFn: SetFn?
    public init() {
        let h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
        getFn = dlsym(h, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: GetFn.self) }
        setFn = dlsym(h, "DisplayServicesSetBrightness").map { unsafeBitCast($0, to: SetFn.self) }
    }
    public func get(displayID: UInt32) -> Double? {
        guard let getFn else { return nil }
        var f: Float = 0
        return getFn(displayID, &f) == 0 ? Double(f) : nil
    }
    public func set(displayID: UInt32, level: Double) -> Bool {
        guard let setFn else { return false }
        return setFn(displayID, Float(CombinedBrightness.clamp(level))) == 0
    }
}

public struct DisplayLevels: Codable, Equatable {
    /// Suwak łączony 0...1.
    public var brightness: Double
    public var volume: Double
    public var muted: Bool
    /// Redukcja niebieskiego 0...1; domyślnie wyłączona, żeby pierwsze uruchomienie nie zmieniało kolorów.
    public var blue: Double
    /// B4: ostatnie wejście DDC (VCP 0x60) ustawione przez dismena; do ponowienia po wybudzeniu. Starsze levels.json: nil.
    public var input: Int?
    public static let defaultBlue = 0.0
    public init(brightness: Double = 1, volume: Double = 0.5, muted: Bool = false, blue: Double = DisplayLevels.defaultBlue,
                input: Int? = nil) {
        self.brightness = brightness; self.volume = volume; self.muted = muted; self.blue = blue; self.input = input
    }
}

/// Zapamiętane poziomy (`levels.json` obok state.json). Brak albo uszkodzony plik = wartości domyślne.
public final class LevelStore {
    public let url: URL
    public init(url: URL = StateStore.defaultDirectory.appendingPathComponent("levels.json")) { self.url = url }
    public func load() -> [String: DisplayLevels] {
        guard let d = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: DisplayLevels].self, from: d)) ?? [:]
    }
    public func save(_ v: [String: DisplayLevels]) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        if let d = try? enc.encode(v) { try? d.write(to: url, options: .atomic) }
    }
}

public enum MediaKey: Equatable, Sendable { case brightnessUp, brightnessDown, volumeUp, volumeDown, mute }

public struct MediaKeyEvent: Equatable, Sendable {
    public var key: MediaKey
    public var isDown: Bool
    public var isRepeat: Bool

    /// data1 zdarzenia NX_SYSDEFINED (subtype 8): bity 16-31 = kod klawisza, 8-15 = stan (0xA = wciśnięty, 0xB = puszczony),
    /// bit 0 = autopowtarzanie. Kody NX_KEYTYPE: 0 głośniej, 1 ciszej, 2 jaśniej, 3 ciemniej, 7 wycisz.
    public static func decode(data1: Int) -> MediaKeyEvent? {
        let code = (data1 & 0xFFFF0000) >> 16
        let flags = data1 & 0x0000FFFF
        let state = (flags & 0xFF00) >> 8
        guard state == 0xA || state == 0xB else { return nil }
        let key: MediaKey
        switch code {
        case 0: key = .volumeUp
        case 1: key = .volumeDown
        case 2: key = .brightnessUp
        case 3: key = .brightnessDown
        case 7: key = .mute
        default: return nil
        }
        return MediaKeyEvent(key: key, isDown: state == 0xA, isRepeat: flags & 1 == 1)
    }
}

public enum KeyRoute: Equatable {
    case passThrough
    case handle(uuid: String)
}

public enum MediaKeyRouter {
    /// Ekran pod kursorem (współrzędne CG: początek w lewym górnym rogu ekranu głównego).
    public static func display(at p: CGPoint, in displays: [DisplayInfo]) -> DisplayInfo? {
        displays.first { d in
            p.x >= CGFloat(d.x) && p.x < CGFloat(d.x + d.width) && p.y >= CGFloat(d.y) && p.y < CGFloat(d.y + d.height)
        }
    }

    /// Wbudowany ekran, brak ekranu pod kursorem albo wyłączone klawisze = system obsługuje sam.
    public static func route(_ key: MediaKey, at p: CGPoint, displays: [DisplayInfo], enabled: Bool) -> KeyRoute {
        guard enabled, let d = display(at: p, in: displays), !d.isBuiltin else { return .passThrough }
        return .handle(uuid: d.uuid)
    }

    /// 1/16 jak w macOS; z Shift+Option 1/64.
    public static func step(fine: Bool) -> Double { fine ? 1.0 / 64 : 1.0 / 16 }
}

public enum OSDKind: Equatable { case brightness, volume }

public struct OSDContent: Equatable {
    public var symbol: String
    public var segments: Int
    public var caption: String
    public static let totalSegments = 16

    public static func make(kind: OSDKind, level: Double, muted: Bool, name: String) -> OSDContent {
        switch kind {
        case .brightness:
            return OSDContent(symbol: "sun.max.fill", segments: segments(level), caption: name)
        case .volume:
            let sym = muted || level <= 0 ? "speaker.slash.fill" : (level < 0.34 ? "speaker.wave.1.fill" : (level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"))
            return OSDContent(symbol: sym, segments: muted ? 0 : segments(level), caption: name)
        }
    }

    public static func segments(_ level: Double) -> Int {
        Int((CombinedBrightness.clamp(level) * Double(totalSegments)).rounded())
    }
}

public struct ControlResult: Equatable {
    public var kind: OSDKind
    public var uuid: String
    public var name: String
    public var level: Double
    public var muted: Bool
    /// Niepusty = coś się nie udało (np. DDC); poziom programowy mógł mimo to zadziałać.
    public var note: String?
    public var osd: OSDContent { OSDContent.make(kind: kind, level: level, muted: muted, name: name) }
}

/// Logika sterowania: łączy DDC, gamma, jasność wbudowaną i zapamiętane poziomy. Wywołania blokujące (DDC trwa
/// dziesiątki ms): wołać z jednej kolejki roboczej, nie z wątku UI. Odczyt `snapshot()` jest bezpieczny wszędzie.
public final class DisplayControl: @unchecked Sendable {
    private let api: DisplayAPI
    private let ddc: DDCProvider
    private let gamma: GammaAPI
    private let builtin: BuiltinBrightnessAPI
    private let store: LevelStore
    private let lock = NSLock()
    private var levels: [String: DisplayLevels]
    private var controllers: [String: DDCController] = [:]
    private var ddcMax: [String: [UInt8: Int]] = [:]
    private var lastDDC: [String: [UInt8: Int]] = [:]
    private var _syncBrightness = false
    private var _names: [String: String] = [:]
    /// Blokada międzyprocesowa, pod którą CLI (`dismena input ...`, presety) zmienia wejście DDC. Odczyt i zapis
    /// wejścia po wybudzeniu biorą ją, więc osobny proces nie przełączy monitora na PC między nimi. nil = bez niej.
    public var inputLock: InterProcessLock?

    public init(api: DisplayAPI, ddc: DDCProvider, gamma: GammaAPI, builtin: BuiltinBrightnessAPI, store: LevelStore) {
        self.api = api; self.ddc = ddc; self.gamma = gamma; self.builtin = builtin; self.store = store
        levels = store.load()
    }

    public var syncBrightness: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _syncBrightness }
        set { lock.lock(); _syncBrightness = newValue; lock.unlock() }
    }

    /// Nazwy własne monitorów (UUID -> nazwa) do podpisów OSD.
    public var names: [String: String] {
        get { lock.lock(); defer { lock.unlock() }; return _names }
        set { lock.lock(); _names = newValue; lock.unlock() }
    }

    private func shownName(_ d: DisplayInfo) -> String {
        lock.lock(); defer { lock.unlock() }
        let n = _names[d.uuid.uppercased()]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return n.isEmpty ? d.name : n
    }

    public func snapshot() -> [String: DisplayLevels] { lock.lock(); defer { lock.unlock() }; return levels }

    private func current(_ uuid: String) -> DisplayLevels {
        lock.lock(); defer { lock.unlock() }; return levels[uuid] ?? DisplayLevels()
    }

    private func update(_ uuid: String, _ f: (inout DisplayLevels) -> Void) {
        lock.lock()
        var l = levels[uuid] ?? DisplayLevels(); f(&l); levels[uuid] = l
        let copy = levels
        lock.unlock()
        store.save(copy)
    }

    private func display(_ uuid: String) throws -> DisplayInfo {
        guard let d = api.activeDisplays().first(where: { $0.uuid == uuid.uppercased() }) else { throw DismenaError.notActive(uuid) }
        return d
    }

    /// Po zmianie konfiguracji ekranów (nowe IOAVService) dopasowanie DDC trzeba wykonać od nowa.
    public func invalidateDDC() { lock.lock(); controllers = [:]; lastDDC = [:]; lock.unlock() }

    private func controller(_ uuid: String) throws -> DDCController {
        lock.lock(); let c = controllers[uuid]; lock.unlock()
        if let c { return c }
        let n = try ddc.controller(forUUID: uuid)
        lock.lock(); controllers[uuid] = n; lock.unlock()
        return n
    }

    private func dropController(_ uuid: String) { lock.lock(); controllers[uuid] = nil; lastDDC[uuid] = nil; lock.unlock() }

    /// Zapis DDC tylko przy zmianie wartości (suwak wysyła dużo pośrednich).
    private func writeDDC(_ uuid: String, code: UInt8, fraction: Double) throws {
        let c = try controller(uuid)
        lock.lock(); let known = ddcMax[uuid]?[code]; lock.unlock()
        var mx = known ?? 100
        if known == nil {
            // Także po nieudanym odczycie zapamiętujemy 100: bez tego każdy zapis kosztowałby ponowny odczyt (~400 ms).
            if let r = try? c.read(code), r.max > 0 { mx = Int(r.max) }
            lock.lock(); ddcMax[uuid, default: [:]][code] = mx; lock.unlock()
        }
        let v = Int((CombinedBrightness.clamp(fraction) * Double(mx)).rounded())
        lock.lock(); let last = lastDDC[uuid]?[code]; lock.unlock()
        if last == v { return }
        do { try c.write(code, value: v) } catch { dropController(uuid); throw error }
        lock.lock(); lastDDC[uuid, default: [:]][code] = v; lock.unlock()
    }

    private func applyGamma(_ d: DisplayInfo, _ l: DisplayLevels) {
        let sw = d.isBuiltin ? 1 : CombinedBrightness.split(level: l.brightness).software
        gamma.apply(displayID: d.id, table: sw >= 1 && l.blue <= 0 ? nil : GammaTable.make(dim: sw, blue: l.blue))
    }

    // MARK: jasność

    @discardableResult
    public func setBrightness(_ uuid: String, level: Double) throws -> ControlResult {
        let d = try display(uuid)
        let lvl = CombinedBrightness.clamp(level)
        var note: String?
        update(d.uuid) { $0.brightness = lvl }
        if d.isBuiltin {
            if !builtin.set(displayID: d.id, level: lvl) { note = L("jasność wbudowanego ekranu niedostępna") }
        } else {
            applyGamma(d, current(d.uuid))
            do { try writeDDC(d.uuid, code: VCP.brightness, fraction: CombinedBrightness.split(level: lvl).ddc) }
            catch { note = "\(error)" }
            if syncBrightness { note = syncPeers(of: d, level: lvl) ?? note }
        }
        return ControlResult(kind: .brightness, uuid: d.uuid, name: shownName(d), level: lvl, muted: false, note: note)
    }

    private func syncPeers(of d: DisplayInfo, level: Double) -> String? {
        var notes: [String] = []
        for p in api.activeDisplays() where !p.isBuiltin && p.uuid != d.uuid {
            update(p.uuid) { $0.brightness = level }
            applyGamma(p, current(p.uuid))
            do { try writeDDC(p.uuid, code: VCP.brightness, fraction: CombinedBrightness.split(level: level).ddc) }
            catch { notes.append("\(p.name): \(error)") }
        }
        return notes.isEmpty ? nil : notes.joined(separator: "; ")
    }

    @discardableResult
    public func adjustBrightness(_ uuid: String, by delta: Double) throws -> ControlResult {
        let d = try display(uuid)
        let base = d.isBuiltin ? (builtin.get(displayID: d.id) ?? current(d.uuid).brightness) : current(d.uuid).brightness
        return try setBrightness(uuid, level: base + delta)
    }

    // MARK: głośność (tylko DDC, ekrany zewnętrzne)

    private func external(_ uuid: String) throws -> DisplayInfo {
        let d = try display(uuid)
        guard !d.isBuiltin else { throw DismenaError.ddcFailure(L("ekran wbudowany nie ma głośności DDC (steruje nią system)")) }
        return d
    }

    @discardableResult
    public func setVolume(_ uuid: String, level: Double) throws -> ControlResult {
        let d = try external(uuid)
        let lvl = CombinedBrightness.clamp(level)
        var note: String?
        let wasMuted = current(d.uuid).muted
        update(d.uuid) { $0.volume = lvl }
        do {
            try writeDDC(d.uuid, code: VCP.volume, fraction: lvl)
            if wasMuted {
                try controller(d.uuid).write(VCP.mute, value: 2)   // zmiana głośności zdejmuje wyciszenie jak w macOS
                update(d.uuid) { $0.muted = false }                // dopiero po potwierdzonym zapisie, inaczej kolejna próba pominie odciszenie
            }
        } catch { note = "\(error)" }
        return ControlResult(kind: .volume, uuid: d.uuid, name: shownName(d), level: lvl, muted: current(d.uuid).muted, note: note)
    }

    @discardableResult
    public func adjustVolume(_ uuid: String, by delta: Double) throws -> ControlResult {
        try setVolume(uuid, level: current(try external(uuid).uuid).volume + delta)
    }

    @discardableResult
    public func toggleMute(_ uuid: String) throws -> ControlResult {
        let d = try external(uuid)
        let muted = !current(d.uuid).muted
        var note: String?
        // Stan wyciszenia zmieniamy dopiero po udanym zapisie: inaczej po nieudanym odciszeniu kolejna zmiana
        // głośności pominęłaby odciszenie, choć monitor dalej milczy.
        do {
            try controller(d.uuid).write(VCP.mute, value: muted ? 1 : 2)
            update(d.uuid) { $0.muted = muted }
        } catch { dropController(d.uuid); note = "\(error)" }
        return ControlResult(kind: .volume, uuid: d.uuid, name: shownName(d), level: current(d.uuid).volume,
                             muted: current(d.uuid).muted, note: note)
    }

    // MARK: redukcja niebieskiego

    public func setBlue(_ uuid: String, fraction: Double) throws {
        let d = try display(uuid)
        update(d.uuid) { $0.blue = CombinedBrightness.clamp(fraction) }
        applyGamma(d, current(d.uuid))
    }

    /// Start i zmiana konfiguracji ekranów: gamma wraca na ekrany (macOS ją zeruje po rekonfiguracji i uśpieniu).
    public func reapplyGamma() {
        for d in api.activeDisplays() { applyGamma(d, current(d.uuid)) }
    }

    /// Wyjście z aplikacji: ekrany wracają do profilu systemowego (DDC zostaje tak, jak ustawiono).
    public func restoreGamma() { gamma.restoreAll() }

    // MARK: B4 ponowienie DDC po wybudzeniu

    /// Zapamiętuje wejście ustawione przez dismena (UUID, kod VCP 0x60).
    public func rememberInput(_ uuid: String, code: Int) {
        update(uuid.uppercased()) { $0.input = code }
    }

    /// Ponawia zapamiętaną jasność (część DDC suwaka) i - tylko gdy zapamiętane wejście to wejście Maca, monitor
    /// wskazuje teraz inne wejście niż komputera PC (`pcInput`) i odczyt się udał - wejście Maca. Wejścia PC nie
    /// ruszamy (ktoś przy PC straciłby obraz), tak samo gdy odczyt wejścia zawiódł. Brak zapamiętanych poziomów = nic nie robimy.
    /// Zwraca uwagi (puste = wszystko zrobione).
    @discardableResult
    public func reapplyDDC(_ uuid: String, macInput: Int?, pcInput: Int? = nil) throws -> [String] {
        let d = try external(uuid)
        lock.lock(); lastDDC[d.uuid] = nil; let saved = levels[d.uuid]; lock.unlock()
        guard let l = saved else { return [L("\(str(shownName(d))): brak zapamiętanych wartości, pomijam")] }
        var notes: [String] = []
        try writeDDC(d.uuid, code: VCP.brightness, fraction: CombinedBrightness.split(level: l.brightness).ddc)
        guard let want = l.input else { return notes }
        guard let mac = macInput, want == mac else {
            notes.append(L("\(str(shownName(d))): wejście inne niż Mac nie jest ponawiane")); return notes
        }
        let c = try controller(d.uuid)
        // Odczyt i zapis wejścia pod blokadą międzyprocesową (ta sama co `dismena input` w CLI) i pod bramką
        // monitora (presety w tym procesie): nikt nie przełączy go na PC między odczytem a zapisem
        // (inaczej wybudzenie nadpisałoby wybór użytkownika wejściem Maca). Kolejność jak w CLI: flock, potem bramka.
        let body = { () throws -> [String] in
            c.gate.lock(); defer { c.gate.unlock() }
            guard let now = try? c.getInput() else {
                notes.append(L("\(str(self.shownName(d))): nie odczytano wejścia, nie przełączam")); return notes
            }
            if now == mac { return notes }
            if let pc = pcInput, now == pc {
                notes.append(L("\(str(self.shownName(d))): monitor jest na wejściu komputera PC, nie przełączam")); return notes
            }
            do { try c.setInput(mac) } catch { self.dropController(d.uuid); throw error }
            return notes
        }
        if let l = inputLock { return try l.withLock(body) }
        return try body()
    }

    /// Odczyt stanu z monitora (DDC jasność i głośność) i uzgodnienie z zapamiętanymi poziomami. Błąd odczytu
    /// = zostają zapamiętane wartości. Zwraca, czy monitor odpowiedział na głośność.
    @discardableResult
    public func refreshFromHardware(_ uuid: String) -> Bool {
        guard let d = try? display(uuid) else { return false }
        if d.isBuiltin {
            if let b = builtin.get(displayID: d.id) { update(d.uuid) { $0.brightness = b } }
            return false
        }
        guard let c = try? controller(d.uuid) else { return false }
        if let r = try? c.read(VCP.brightness), r.max > 0 {
            lock.lock(); ddcMax[d.uuid, default: [:]][VCP.brightness] = Int(r.max); lock.unlock()
            let sw = CombinedBrightness.split(level: current(d.uuid).brightness).software
            let lvl = CombinedBrightness.level(ddc: Double(r.current) / Double(r.max), software: sw)
            if abs(lvl - current(d.uuid).brightness) > 0.02 { update(d.uuid) { $0.brightness = lvl } }
        }
        var hasVolume = false
        if let r = try? c.read(VCP.volume), r.max > 0 {
            hasVolume = true
            lock.lock(); ddcMax[d.uuid, default: [:]][VCP.volume] = Int(r.max); lock.unlock()
            update(d.uuid) { $0.volume = Double(r.current) / Double(r.max) }
        }
        if hasVolume, let r = try? c.read(VCP.mute), r.max > 0 { update(d.uuid) { $0.muted = r.current == 1 } }
        return hasVolume
    }

    /// UUID aktywnych ekranów (świeża lista, bez cache widoku).
    public func activeUUIDs() -> [String] { api.activeDisplays().map(\.uuid) }

    // MARK: klawisze

    /// Obsługa klawisza media dla ekranu zewnętrznego; zwraca dane do OSD.
    public func handle(_ key: MediaKey, uuid: String, fine: Bool) throws -> ControlResult {
        let s = MediaKeyRouter.step(fine: fine)
        switch key {
        case .brightnessUp: return try adjustBrightness(uuid, by: s)
        case .brightnessDown: return try adjustBrightness(uuid, by: -s)
        case .volumeUp: return try adjustVolume(uuid, by: s)
        case .volumeDown: return try adjustVolume(uuid, by: -s)
        case .mute: return try toggleMute(uuid)
        }
    }
}
