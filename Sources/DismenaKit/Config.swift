import Foundation

public struct PresetAction: Codable, Equatable {
    /// off | on | ensure-on (on tylko gdy macOS nie widzi ekranu) | toggle | smart-toggle | input
    public var type: String
    public var display: String
    /// tylko dla type == input: "mac", "tgpc" albo liczba
    public var input: String?
    public init(type: String, display: String, input: String? = nil) {
        self.type = type; self.display = display; self.input = input
    }
}

public struct Preset: Codable, Equatable {
    public var name: String
    public var actions: [PresetAction]
    /// Podpowiedź przy pozycji menu; brak = opis generowany z akcji (`DismenaConfig.describe`).
    public var hint: String?
    public init(name: String, actions: [PresetAction], hint: String? = nil) {
        self.name = name; self.actions = actions; self.hint = hint
    }
}

public struct HotkeyConfig: Codable, Equatable {
    public var preset: String
    public var key: String
    public var modifiers: [String]
    public init(preset: String, key: String, modifiers: [String]) {
        self.preset = preset; self.key = key; self.modifiers = modifiers
    }

    /// Zapis w stylu menu macOS, np. "⌃⌥⌘A".
    public var symbols: String {
        let lower = Set(modifiers.map { $0.lowercased() })
        var s = ""
        if lower.contains("control") || lower.contains("ctrl") { s += "⌃" }
        if lower.contains("option") || lower.contains("alt") { s += "⌥" }
        if lower.contains("shift") { s += "⇧" }
        if lower.contains("command") || lower.contains("cmd") { s += "⌘" }
        return s + key.uppercased()
    }
}

public struct DismenaConfig: Codable, Equatable {
    public var aliases: [String: String]
    /// Nazwy wejść wspólne dla wszystkich monitorów -> kod VCP 0x60 (zapis sprzed 0.6); null = nieustawione
    public var inputs: [String: Int?]
    public var presets: [Preset]
    public var hotkeys: [HotkeyConfig]
    /// Blokada uśpienia komputera i ekranu (IOPMAssertion). Domyślnie wyłączona.
    public var preventSleep: Bool
    /// Po (ponownym) podłączeniu przywracaj zapamiętany układ monitorów.
    public var protectLayout: Bool
    /// Zapamiętaj okna przed odłączeniem monitora i przywróć je po powrocie (wymaga zgody Dostępność).
    public var restoreWindows: Bool
    /// B3: ta sama jasność na wszystkich monitorach zewnętrznych (zmiana jednego przenosi się na pozostałe).
    public var syncBrightness: Bool
    /// B3: klawisze jasności i głośności sterują monitorem pod kursorem (wymaga zgody Dostępność).
    public var mediaKeys: Bool
    /// B4: nazwy własne monitorów (UUID wielkimi literami -> nazwa). Brak wpisu = nazwa systemowa.
    public var names: [String: String]
    /// B4: po wybudzeniu ponów ostatnie wartości DDC (jasność, wejście Maca). Domyślnie wyłączone.
    public var reapplyOnWake: Bool
    /// Wejścia per monitor (UUID wielkimi literami).
    public var monitorInputs: [String: MonitorInputs]
    /// Stare nazwy presetów (małe litery) zastąpionych akcjami generowanymi -> nazwa akcji. CLI i skróty nadal je rozumieją.
    public var presetAliases: [String: String]
    /// Układ okien, klucz "UUID monitora/UUID biurka" wielkimi literami. Brak wpisu = okien na tym biurku dismena nie układa.
    public var tiling: [String: TileSetting]
    /// Skróty do ustawiania pojedynczego okna: włącznik i zmiany względem `SnapAction.defaultKey` (null = bez skrótu).
    public var snapKeysOn = true
    public var snapKeys: [String: KeyCombo?] = [:]
    /// Przyciąganie przeciąganego okna do krawędzi i rogów ekranu.
    public var snapDrag = true
    /// Odstęp między układanymi oknami w punktach.
    public var windowGap = 6

    public init(aliases: [String: String], inputs: [String: Int?], presets: [Preset], hotkeys: [HotkeyConfig],
                preventSleep: Bool = false, protectLayout: Bool = true, restoreWindows: Bool = true,
                syncBrightness: Bool = false, mediaKeys: Bool = true,
                names: [String: String] = [:], reapplyOnWake: Bool = false,
                monitorInputs: [String: MonitorInputs] = [:],
                presetAliases: [String: String] = [:],
                tiling: [String: TileSetting] = [:]) {
        self.aliases = aliases; self.inputs = inputs; self.presets = presets; self.hotkeys = hotkeys
        self.preventSleep = preventSleep; self.protectLayout = protectLayout; self.restoreWindows = restoreWindows
        self.syncBrightness = syncBrightness; self.mediaKeys = mediaKeys
        self.names = names; self.reapplyOnWake = reapplyOnWake
        self.monitorInputs = monitorInputs
        self.presetAliases = presetAliases
        self.tiling = tiling
    }

    private enum CodingKeys: String, CodingKey {
        case aliases, inputs, presets, hotkeys, preventSleep, protectLayout, restoreWindows, syncBrightness, mediaKeys, names, reapplyOnWake, monitorInputs, presetAliases, tiling
        case snapKeysOn, snapKeys, snapDrag, windowGap
    }

    /// Starsze config.json (bez nowych pól) nadal się wczytują.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        aliases = try c.decode([String: String].self, forKey: .aliases)
        inputs = try c.decode([String: Int?].self, forKey: .inputs)
        presets = try c.decode([Preset].self, forKey: .presets)
        hotkeys = try c.decode([HotkeyConfig].self, forKey: .hotkeys)
        preventSleep = try c.decodeIfPresent(Bool.self, forKey: .preventSleep) ?? false
        protectLayout = try c.decodeIfPresent(Bool.self, forKey: .protectLayout) ?? true
        restoreWindows = try c.decodeIfPresent(Bool.self, forKey: .restoreWindows) ?? true
        syncBrightness = try c.decodeIfPresent(Bool.self, forKey: .syncBrightness) ?? false
        mediaKeys = try c.decodeIfPresent(Bool.self, forKey: .mediaKeys) ?? true
        names = try c.decodeIfPresent([String: String].self, forKey: .names) ?? [:]
        reapplyOnWake = try c.decodeIfPresent(Bool.self, forKey: .reapplyOnWake) ?? false
        monitorInputs = try c.decodeIfPresent([String: MonitorInputs].self, forKey: .monitorInputs) ?? [:]
        presetAliases = try c.decodeIfPresent([String: String].self, forKey: .presetAliases) ?? [:]
        tiling = try c.decodeIfPresent([String: TileSetting].self, forKey: .tiling) ?? [:]
        snapKeysOn = try c.decodeIfPresent(Bool.self, forKey: .snapKeysOn) ?? true
        snapKeys = try c.decodeIfPresent([String: KeyCombo?].self, forKey: .snapKeys) ?? [:]
        snapDrag = try c.decodeIfPresent(Bool.self, forKey: .snapDrag) ?? true
        windowGap = min(max(try c.decodeIfPresent(Int.self, forKey: .windowGap) ?? 6, 0), 40)
    }

    /// Skrót ruchu oknem; nil = bez skrótu.
    public func snapKey(_ a: SnapAction) -> KeyCombo? {
        if let own = snapKeys[a.rawValue] { return own }
        return a.defaultKey
    }

    /// Bez monitorów: akcje i wejścia powstają z tego, co jest podłączone (AutoSetup).
    public static var `default`: DismenaConfig {
        DismenaConfig(aliases: [:], inputs: [:], presets: [], hotkeys: [])
    }

    public static var defaultURL: URL {
        StateStore.defaultDirectory.appendingPathComponent("config.json")
    }

    /// Brak pliku = domyślna konfiguracja (plik nie jest tworzony automatycznie).
    public static func load(from url: URL = defaultURL) throws -> DismenaConfig {
        guard FileManager.default.fileExists(atPath: url.path) else { return .default }
        do { return try JSONDecoder().decode(DismenaConfig.self, from: Data(contentsOf: url)).migrated() }
        catch { throw DismenaError.badConfig("\(url.path): \(error)") }
    }

    /// Zapis szkicu z Ustawień bez cofania zmian zrobionych w tym czasie gdzie indziej (panel: blokada uśpienia,
    /// synchronizacja jasności, klawisze; tło: wejścia Maca). `base` = konfiguracja z chwili otwarcia szkicu,
    /// `current` = bieżąca. Pole zmienione w szkicu bierze wartość ze szkicu, pozostałe zostają z `current`.
    /// Porównanie po polach JSON, więc obejmuje też pola dodane w przyszłości.
    public static func merge(draft: DismenaConfig, base: DismenaConfig, current: DismenaConfig) throws -> DismenaConfig {
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        func fields(_ c: DismenaConfig) throws -> [String: Any] {
            guard let d = try JSONSerialization.jsonObject(with: enc.encode(c)) as? [String: Any] else {
                throw DismenaError.badConfig("config: JSON")
            }
            return d
        }
        func same(_ a: Any?, _ b: Any?) throws -> Bool {
            guard let a, let b else { return a == nil && b == nil }
            let opts: JSONSerialization.WritingOptions = [.sortedKeys, .fragmentsAllowed]
            return try JSONSerialization.data(withJSONObject: a, options: opts) == JSONSerialization.data(withJSONObject: b, options: opts)
        }
        let d = try fields(draft), b = try fields(base)
        var out = try fields(current)
        for k in Set(d.keys).union(b.keys) {
            guard try !same(d[k], b[k]) else { continue }
            // Układy okien scalamy po biurkach, a skróty okien po ruchach: zmiana jednego nie kasuje wpisu drugiego.
            if k == "tiling" || k == "snapKeys", let dt = d[k] as? [String: Any], let bt = b[k] as? [String: Any], var ot = out[k] as? [String: Any] {
                for t in Set(dt.keys).union(bt.keys) where try !same(dt[t], bt[t]) { ot[t] = dt[t] }
                out[k] = ot
            } else { out[k] = d[k] }
        }
        return try JSONDecoder().decode(DismenaConfig.self, from: JSONSerialization.data(withJSONObject: out))
    }

    public func save(to url: URL = DismenaConfig.defaultURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(self).write(to: url, options: .atomic)
    }

    /// alias albo UUID -> UUID (wielkie litery)
    /// UUID ma pierwszeństwo przed aliasem: alias w postaci UUID innego monitora (stary plik) nie przekieruje akcji
    /// wygenerowanej dla tego monitora na inny ekran.
    public func resolveUUID(_ ref: String) throws -> String {
        if UUID(uuidString: ref) != nil { return ref.uppercased() }
        if let u = aliases[ref.lowercased()] { return u.uppercased() }
        throw DismenaError.unknownDisplay(ref)
    }

    /// Ustawia alias monitora z pola tekstowego (pusty = usuń). Alias zajęty przez INNY monitor jest odrzucany
    /// bez zmiany konfiguracji, żeby nie przepisać cudzego przypisania (CLI i presety sterowałyby innym ekranem).
    /// Alias w postaci UUID jest odrzucany zawsze (myliłby się z UUID monitora).
    public mutating func setAlias(_ raw: String, forUUID uuid: String) throws {
        let a = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if UUID(uuidString: a) != nil {
            throw DismenaError.badConfig(L("alias '\(str(a))' wygląda jak UUID monitora, wybierz inną nazwę"))
        }
        if !a.isEmpty, let other = aliases[a], other.uppercased() != uuid.uppercased() {
            throw DismenaError.badConfig(L("alias '\(str(a))' jest już użyty dla innego monitora"))
        }
        aliases = aliases.filter { $0.value.uppercased() != uuid.uppercased() }
        if !a.isEmpty { aliases[a] = uuid }
    }

    public func aliasName(forUUID uuid: String) -> String? {
        aliases.first { $0.value.uppercased() == uuid.uppercased() }?.key
    }

    /// Nazwa własna monitora (przycięta) albo nil.
    public func customName(forUUID uuid: String) -> String? {
        let n = names[uuid.uppercased()]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (n?.isEmpty ?? true) ? nil : n
    }

    /// Nazwa do wyświetlania: własna, a gdy jej nie ma - systemowa.
    public func displayName(uuid: String, system: String) -> String { customName(forUUID: uuid) ?? system }

    /// "mac" | "tgpc" (albo "pc") | liczba -> kod VCP dla tego monitora; nil gdy wejście nie jest ustawione
    public func inputCode(_ name: String, display: String) throws -> Int? {
        if let n = Int(name) { return n }
        switch name.lowercased() {
        case "mac": return inputs(for: try resolveUUID(display)).mac
        case "tgpc", "pc": return inputs(for: try resolveUUID(display)).pc
        default: break
        }
        guard let entry = inputs[name.lowercased()] else { throw DismenaError.badConfig(L("nieznane wejście: \(str(name))")) }
        return entry
    }

    // MARK: okno Ustawienia: walidacja i opisy

    /// Sprawdza konfigurację zapisywaną z okna Ustawienia; pierwszy błąd = czytelny komunikat PL.
    public func validate() throws {
        var seenUUID: [String: String] = [:]
        for (alias, uuid) in aliases {
            guard !alias.isEmpty, alias == alias.lowercased(), !alias.contains(where: \.isWhitespace) else {
                throw DismenaError.badConfig(L("alias '\(str(alias))': małe litery, bez spacji, niepusty"))
            }
            guard UUID(uuidString: alias) == nil else {
                throw DismenaError.badConfig(L("alias '\(str(alias))' wygląda jak UUID monitora, wybierz inną nazwę"))
            }
            guard UUID(uuidString: uuid) != nil else { throw DismenaError.badConfig(L("alias '\(str(alias))': zły UUID monitora")) }
            if let other = seenUUID[uuid.uppercased()] {
                throw DismenaError.badConfig(L("aliasy '\(str(other))' i '\(str(alias))' wskazują ten sam monitor"))
            }
            seenUUID[uuid.uppercased()] = alias
        }
        var seenNames = Set<String>()
        for (uuid, name) in names {
            guard UUID(uuidString: uuid) != nil else { throw DismenaError.badConfig(L("nazwa własna: zły UUID monitora '\(str(uuid))'")) }
            let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !n.isEmpty, n.count <= 40, !n.contains(where: { $0.isNewline || $0.asciiValue.map { $0 < 32 } ?? false }) else {
                throw DismenaError.badConfig(L("nazwa własna monitora: 1...40 znaków, bez znaków sterujących"))
            }
            guard seenNames.insert(n.lowercased()).inserted else { throw DismenaError.badConfig(L("nazwa własna '\(str(n))' użyta dla dwóch monitorów")) }
        }
        for (name, code) in inputs {
            if let c = code, !(0...255).contains(c) { throw DismenaError.badConfig(L("wejście '\(str(name))': kod \(str(c)) poza 0...255")) }
        }
        for (uuid, i) in monitorInputs {
            guard UUID(uuidString: uuid) != nil else { throw DismenaError.badConfig(L("wejścia: zły UUID monitora '\(str(uuid))'")) }
            for c in [i.mac, i.pc, i.macDetected].compactMap({ $0 }) where !(0...255).contains(c) {
                throw DismenaError.badConfig(L("wejście monitora: kod \(str(c)) poza 0...255"))
            }
            if let m = i.mac, m == i.pc { throw DismenaError.badConfig(L("Mac i drugi komputer nie mogą być na tym samym wejściu monitora")) }
        }
        var names = Set<String>()
        for p in presets {
            guard names.insert(p.name.lowercased()).inserted else { throw DismenaError.badConfig(L("powtórzony preset: \(str(p.name))")) }
        }
        var combos = Set<String>()
        for h in hotkeys {
            guard preset(named: h.preset) != nil else {
                throw DismenaError.badConfig(L("skrót \(str(h.symbols)): nie ma presetu '\(str(h.preset))'"))
            }
            guard KeyCodes.keyCode(h.key) != nil, !h.modifiers.isEmpty, KeyCodes.carbonModifiers(h.modifiers) != nil else {
                throw DismenaError.badConfig(L("skrót \(str(h.symbols)): zły klawisz albo brak modyfikatora"))
            }
            guard combos.insert(h.symbols).inserted else { throw DismenaError.badConfig(L("skrót \(str(h.symbols)) użyty dwa razy")) }
        }
        guard snapKeysOn else { return }
        var used = Set(hotkeys.compactMap { h in KeyCodes.keyCode(h.key).map { KeyCombo($0, h.modifiers).id } })
        for a in SnapAction.allCases {
            guard let k = snapKey(a) else { continue }
            guard !k.modifiers.isEmpty, KeyCodes.carbonModifiers(k.modifiers) != nil else {
                throw DismenaError.badConfig(L("skrót \(str(k.symbols)): zły klawisz albo brak modyfikatora"))
            }
            // Skrót z listy akcji monitora ma pierwszeństwo przed domyślnym skrótem okna (tamten się wtedy nie rejestruje).
            if snapKeys[a.rawValue] == nil, used.contains(k.id) { continue }
            guard used.insert(k.id).inserted else { throw DismenaError.badConfig(L("skrót \(str(k.symbols)) użyty dwa razy")) }
        }
    }

    /// Preset wymagający wejścia, które nie jest ustawione (np. wejście drugiego komputera), jest niedostępny.
    public func unavailableReason(_ p: Preset) -> String? {
        for a in p.actions where a.type == "input" {
            guard let i = a.input else { continue }
            if (try? inputCode(i, display: a.display)) == .some(nil) {
                if i == "mac" { continue }   // powrót: samo podłączenie działa też bez znanego wejścia
                return L("Najpierw ustaw wejście '\(str(i == "tgpc" ? L("drugi komputer") : i))' w Ustawieniach")
            }
        }
        return nil
    }

    /// Opis do podpowiedzi przy pozycji menu.
    public func describe(_ p: Preset, rows: [DisplayRow] = []) -> String {
        if let h = p.hint, !h.isEmpty { return h }
        func label(_ d: String) -> String {
            if aliases[d.lowercased()] != nil { return d.uppercased() }
            return rows.first { $0.uuid.uppercased() == d.uppercased() }.map(actionLabel) ?? d
        }
        func inputText(_ i: String, _ d: String) -> String {
            if let n = try? inputCode(i, display: d) {
                switch i.lowercased() {
                case "tgpc": return L("drugi komputer (wejście \(str(n)))")
                case "mac": return L("Mac (wejście \(str(n)))")
                default: return L("wejście \(str(n))")
                }
            }
            return i
        }
        let parts = p.actions.map { a -> String in
            switch a.type {
            case "off": return L("odłącza \(str(label(a.display))) od Maca")
            case "on", "ensure-on": return L("podłącza \(str(label(a.display))) do Maca")
            case "toggle": return L("odłącza \(str(label(a.display))), a jeśli jest odłączony - podłącza")
            case "smart-toggle":
                let off = L("odłącza \(str(label(a.display)))")
                guard (try? inputCode("tgpc", display: a.display)) ?? nil != nil else { return off + L(", a jeśli jest odłączony - podłącza") }
                return off + L(" i przełącza go na \(str(inputText("tgpc", a.display))); gdy jest odłączony - podłącza i wraca na \(str(inputText("mac", a.display)))")
            case "input": return L("przełącza \(str(label(a.display))) na \(str(inputText(a.input ?? "?", a.display)))")
            default: return a.type
            }
        }
        var text = parts.joined(separator: L(", potem "))
        text = text.prefix(1).uppercased() + text.dropFirst()
        if let h = hotkeys.first(where: { $0.preset.lowercased() == p.name.lowercased() }) { text += L(". Skrót \(str(h.symbols))") }
        return text
    }
}
