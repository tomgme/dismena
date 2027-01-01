import Foundation

// Akcje i wejścia powstają z monitorów, które są podłączone. W programie nie ma żadnego monitora wpisanego na stałe.

/// Wejścia jednego monitora (kody VCP 0x60); nil = nieznane.
public struct MonitorInputs: Codable, Equatable {
    /// Wejście, do którego jest podłączony ten Mac. Tylko potwierdzone przez użytkownika (Ustawienia).
    public var mac: Int?
    /// Wejście drugiego komputera. Mac nie ma skąd go znać, więc wybiera je użytkownik.
    public var pc: Int?
    /// Wejście odczytane z monitora po podłączeniu, bez potwierdzenia. macOS widzi monitor także wtedy, gdy ten
    /// pokazuje inne wejście, więc odczyt nie dowodzi, że to Mac. Nigdy nie służy do przełączania.
    public var macDetected: Int?
    public init(mac: Int? = nil, pc: Int? = nil, macDetected: Int? = nil) {
        self.mac = mac; self.pc = pc; self.macDetected = macDetected
    }
}

/// Akcja generowana dla monitora. Nazwa zawiera UUID, nie nazwę monitora, więc skrót działa też po zmianie nazwy
/// i przy dwóch takich samych monitorach.
public enum AutoPreset: String, CaseIterable {
    case toggle, toPC, toMac

    public func name(uuid: String) -> String { "auto:\(rawValue):\(uuid.uppercased())" }

    public static func parse(_ name: String) -> (kind: AutoPreset, uuid: String)? {
        let p = name.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard p.count == 3, p[0].lowercased() == "auto", UUID(uuidString: p[2]) != nil,
              let k = allCases.first(where: { $0.rawValue.lowercased() == p[1].lowercased() }) else { return nil }
        return (k, p[2].uppercased())
    }

    public func preset(uuid: String) -> Preset {
        let u = uuid.uppercased()
        switch self {
        case .toggle: return Preset(name: name(uuid: u), actions: [PresetAction(type: "smart-toggle", display: u)])
        case .toPC: return Preset(name: name(uuid: u), actions: [
            PresetAction(type: "input", display: u, input: "tgpc"), PresetAction(type: "off", display: u)])
        // "ensure-on", nie "on": monitor przełączony na PC przyciskiem bywa dalej podłączony dla macOS,
        // a wtedy samo "on" odpadłoby w symulacji i wejście nigdy nie wróciłoby na Maca.
        case .toMac: return Preset(name: name(uuid: u), actions: [
            PresetAction(type: "ensure-on", display: u), PresetAction(type: "input", display: u, input: "mac")])
        }
    }

    /// Czy kształt akcji (starego presetu) to ta akcja. "z powrotem na Maca" z 0.5 miał "on" zamiast "ensure-on".
    func matches(_ shape: [PresetAction], uuid: String) -> Bool {
        if preset(uuid: uuid).actions == shape { return true }
        let u = uuid.uppercased()
        return self == .toMac && shape == [PresetAction(type: "on", display: u),
                                           PresetAction(type: "input", display: u, input: "mac")]
    }

    /// Nazwy presetów domyślnych z wersji 0.5 (i wcześniejszych B1) -> rodzaj akcji i alias monitora, którego dotyczyły.
    /// Małe litery. Tylko nazwy; monitor wskazuje alias z `config.json` użytkownika.
    public static let legacyDefaults: [String: (kind: AutoPreset, alias: String)] = [
        "aoc: odłącz/podłącz": (.toggle, "aoc"),
        "aoc na komputer pc": (.toPC, "aoc"),
        "aoc z powrotem na maca": (.toMac, "aoc"),
        "aoc toggle": (.toggle, "aoc"),
        "aoc -> pc": (.toPC, "aoc"),
        "aoc -> mac": (.toMac, "aoc"),
    ]

    public func title(monitor: String) -> String {
        switch self {
        case .toggle: return L("\(str(monitor)): odłącz/podłącz")
        case .toPC: return L("\(str(monitor)) na drugi komputer")
        case .toMac: return L("\(str(monitor)) z powrotem na Maca")
        }
    }
}

extension DismenaConfig {
    /// Preset użytkownika albo akcja generowana dla monitora.
    public func preset(named name: String) -> Preset? {
        if let p = presets.first(where: { $0.name.lowercased() == name.lowercased() }) { return p }
        if let a = AutoPreset.parse(name) { return a.kind.preset(uuid: a.uuid) }
        // Stara nazwa presetu zastąpionego akcją generowaną (skrypty z `dismena preset "<stara nazwa>"` działają dalej).
        if let target = presetAliases[name.lowercased()], let a = AutoPreset.parse(target) { return a.kind.preset(uuid: a.uuid) }
        // Stare nazwy domyślne z 0.5 (i B1) w pliku zapisanym przez 0.6 bez `presetAliases` uzupełnia `migrated()`
        // przy wczytaniu, z UUID przypiętym na stałe. Nie szukamy tu monitora po bieżącym aliasie: po zmianie aliasów
        // stary skrypt "AOC toggle" odłączyłby inny monitor.
        return nil
    }

    /// Plik zapisany przez 0.6 przed `presetAliases`: stare nazwy domyślne z 0.5 (i B1) dostają wpisy w `presetAliases`
    /// z UUID monitora, który przy wczytaniu ma alias z tamtych presetów (np. "aoc"). Raz zapisane nie podążają
    /// za aliasem, gdy ten później przejdzie na inny monitor. Istniejących wpisów nie zmienia. Zwraca, czy coś dodało.
    @discardableResult
    mutating func pinLegacyPresetNames() -> Bool {
        var changed = false
        for (old, def) in AutoPreset.legacyDefaults where presetAliases[old] == nil {
            guard let u = aliases[def.alias], UUID(uuidString: u) != nil else { continue }
            presetAliases[old] = def.kind.name(uuid: u)
            changed = true
        }
        return changed
    }

    /// Krótka nazwa monitora w akcjach: własna, potem alias, potem systemowa.
    public func actionLabel(_ row: DisplayRow) -> String {
        customName(forUUID: row.uuid) ?? row.alias?.uppercased() ?? (row.systemName.isEmpty ? row.name : row.systemName)
    }

    /// Nazwa akcji dla człowieka. Monitor spoza `rows` jest niepodłączony.
    public func title(_ p: Preset, rows: [DisplayRow]) -> String {
        guard let a = AutoPreset.parse(p.name) else { return p.name }
        if let r = rows.first(where: { $0.uuid.uppercased() == a.uuid }) { return a.kind.title(monitor: actionLabel(r)) }
        let label = customName(forUUID: a.uuid) ?? aliasName(forUUID: a.uuid)?.uppercased() ?? "Monitor"
        return a.kind.title(monitor: L("\(str(label)) (niepodłączony)"))
    }

    /// Wszystkie akcje do wyboru w Ustawieniach: presety użytkownika i akcje podłączonych monitorów zewnętrznych.
    public func availablePresets(rows: [DisplayRow]) -> [Preset] {
        presets + rows.filter { !$0.isBuiltin }.flatMap { r in
            AutoPreset.allCases.filter { $0 == .toggle || inputs(for: r.uuid).pc != nil }.map { $0.preset(uuid: r.uuid) }
        }
    }

    /// Szybkie akcje w panelu. Samo odłączanie jest już na karcie monitora, więc tu tylko gdy ma skrót albo drugi komputer.
    public func quickPresets(rows: [DisplayRow]) -> [Preset] {
        availablePresets(rows: rows).filter { p in
            guard let a = AutoPreset.parse(p.name), a.kind == .toggle else { return true }
            return inputs(for: a.uuid).pc != nil || hotkeys.contains { $0.preset.lowercased() == p.name.lowercased() }
        }
    }

    /// Powrót obrazu na Maca dla monitorów ze znanym wejściem Maca. Panel pokazuje to także bez zgody Dostępność.
    public func returnPresets(rows: [DisplayRow]) -> [Preset] {
        rows.filter { !$0.isBuiltin && inputs(for: $0.uuid).mac != nil }.map { AutoPreset.toMac.preset(uuid: $0.uuid) }
    }

    /// Wejścia monitora; wspólne `inputs` to zapis ze starszych wersji.
    public func inputs(for uuid: String) -> MonitorInputs {
        let own = monitorInputs[uuid.uppercased()]
        return MonitorInputs(mac: own?.mac ?? (inputs["mac"] ?? nil), pc: own?.pc ?? (inputs["tgpc"] ?? nil))
    }

    /// Monitory zewnętrzne, których wejścia Maca jeszcze nie znamy.
    public func needsMacInput(rows: [DisplayRow]) -> [String] {
        rows.filter { !$0.isBuiltin && $0.active && !$0.asleep && inputs(for: $0.uuid).mac == nil }.map(\.uuid)
    }

    /// Zapamiętuje wejście odczytane z monitora jako wykryte (`macDetected`), nie jako wejście Maca: monitor mógł
    /// w tej chwili pokazywać inny komputer, a macOS i tak go widzi. Wejście Maca ustawia dopiero użytkownik
    /// (`confirmMacInput` albo wybór w Ustawieniach). Pomija monitory ze znanym wejściem Maca, 0 i wejście drugiego
    /// komputera. Zwraca, czy coś się zmieniło.
    public mutating func learnMacInputs(_ read: [String: Int]) -> Bool {
        var changed = false
        for (uuid, code) in read {
            let known = inputs(for: uuid)
            let u = uuid.uppercased()
            guard known.mac == nil, (1...255).contains(code), code != known.pc,
                  monitorInputs[u]?.macDetected != code else { continue }
            monitorInputs[u, default: MonitorInputs()].macDetected = code
            changed = true
        }
        return changed
    }

    /// Użytkownik potwierdza, że wykryte wejście to wejście tego Maca. Zwraca, czy coś się zmieniło.
    @discardableResult
    public mutating func confirmMacInput(_ uuid: String) -> Bool {
        let u = uuid.uppercased()
        guard let code = monitorInputs[u]?.macDetected, code != inputs(for: u).pc else { return false }
        monitorInputs[u]?.mac = code
        monitorInputs[u]?.macDetected = nil
        return true
    }

    /// Plik sprzed 0.6: wspólne wejścia przechodzą na monitor, którego dotyczyły, a presety o kształcie akcji
    /// generowanych stają się tymi akcjami (skróty wskazują dalej to samo).
    public func migrated() -> DismenaConfig {
        var c = migratedPresets()
        c.pinLegacyPresetNames()   // po migracji presetów: ich własne wpisy mają pierwszeństwo
        return c
    }

    private func migratedPresets() -> DismenaConfig {
        var c = self
        var touched = Set<String>()
        for p in presets {
            for a in p.actions where a.type == "input" || a.type == "smart-toggle" {
                if let u = try? resolveUUID(a.display) { touched.insert(u) }
            }
        }
        guard !touched.isEmpty else { return c }
        for u in touched { c.monitorInputs[u] = inputs(for: u) }
        c.inputs["mac"] = nil; c.inputs["tgpc"] = nil
        for p in presets where p.hint == nil {
            guard let d = p.actions.first?.display, let u = try? resolveUUID(d),
                  p.actions.allSatisfy({ (try? resolveUUID($0.display)) == u }) else { continue }
            let shape = p.actions.map { PresetAction(type: $0.type, display: u, input: $0.input?.lowercased()) }
            guard let kind = AutoPreset.allCases.first(where: { $0.matches(shape, uuid: u) }) else { continue }
            c.presets.removeAll { $0.name == p.name }
            c.presetAliases[p.name.lowercased()] = kind.name(uuid: u)
            for i in c.hotkeys.indices where c.hotkeys[i].preset.lowercased() == p.name.lowercased() {
                c.hotkeys[i].preset = kind.name(uuid: u)
            }
        }
        return c
    }
}
