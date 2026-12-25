import Foundation

public enum ConfigOption: String, Codable, Equatable {
    case forAppOnly, forSession, permanently
}

public struct DisplayInfo: Equatable, Codable {
    public var id: UInt32
    public var uuid: String
    public var name: String
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int
    public var isBuiltin: Bool

    public init(id: UInt32, uuid: String, name: String, x: Int = 0, y: Int = 0,
                width: Int = 0, height: Int = 0, isBuiltin: Bool = false) {
        self.id = id; self.uuid = uuid; self.name = name
        self.x = x; self.y = y; self.width = width; self.height = height
        self.isBuiltin = isBuiltin
    }
}

public enum DismenaError: Error, Equatable, CustomStringConvertible {
    case unknownDisplay(String)
    case notActive(String)
    case notDisabled(String)
    case wouldLeaveNoDisplay
    case permanentRefused
    case privateAPIUnavailable
    case cgError(String, Int32)
    case noSavedState(String)
    case didNotReappear(String)
    case forbiddenVCP(UInt8)
    case ddcNoService(String)
    case ddcFailure(String)
    case badConfig(String)
    case unknownMode(String)
    case rollbackFailed(cause: String, failures: [String])

    public var description: String {
        switch self {
        case .unknownDisplay(let s): return L("nieznany monitor: \(str(s))")
        case .notActive(let s): return L("monitor \(str(s)) nie jest aktywny")
        case .notDisabled(let s): return L("monitor \(str(s)) jest już aktywny")
        case .wouldLeaveNoDisplay: return L("odmowa: zostałby 0 aktywnych ekranów")
        case .permanentRefused: return L("odmowa: tylko .forSession, nigdy .permanently")
        case .privateAPIUnavailable: return L("brak CGSConfigureDisplayEnabled w tym macOS")
        case .cgError(let op, let c): return L("\(str(op)) zwróciło błąd \(str(c))")
        case .noSavedState(let s): return L("brak zapamiętanego ID dla \(str(s)) w state.json")
        case .didNotReappear(let s): return L("monitor \(str(s)) nie wrócił w limicie czasu")
        case .forbiddenVCP(let c): return L("kod VCP 0x\(str(String(c, radix: 16, uppercase: true))) zabroniony")
        case .ddcNoService(let s): return L("DDC: brak usługi IOAVService dla \(str(s))")
        case .ddcFailure(let s): return "DDC: \(s)"
        case .badConfig(let s): return L("config: \(str(s))")
        case .unknownMode(let s): return L("tryb ekranu: \(str(s))")
        case .rollbackFailed(let c, let f):
            return L("\(str(c)); COFNIĘCIE NIEPEŁNE: \(str(f.joined(separator: ", "))). Przełącz wejście monitora przyciskiem na obudowie")
        }
    }
}

public struct SavedDisplay: Codable, Equatable {
    public var uuid: String
    public var displayID: UInt32
    public var name: String
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int
    public var disabledAt: Date
    /// Układ aktywnych ekranów tuż przed wyłączeniem tego ekranu (starsze state.json: brak = nil).
    public var layout: [DisplayInfo]?
}

public struct DismenaState: Codable, Equatable {
    public var disabled: [SavedDisplay] = []
    /// Układ wszystkich aktywnych ekranów tuż przed ostatnim wyłączeniem.
    public var layoutBeforeOff: [DisplayInfo] = []
    /// Ostatni stabilny układ dla zestawu ekranów (klucz = posortowane UUID połączone "+"), dla LayoutGuard.
    public var knownLayouts: [String: [DisplayInfo]] = [:]
    public init() {}

    private enum CodingKeys: String, CodingKey { case disabled, layoutBeforeOff, knownLayouts }
    /// Starsze state.json (bez knownLayouts) muszą się nadal wczytywać.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        disabled = try c.decodeIfPresent([SavedDisplay].self, forKey: .disabled) ?? []
        layoutBeforeOff = try c.decodeIfPresent([DisplayInfo].self, forKey: .layoutBeforeOff) ?? []
        knownLayouts = try c.decodeIfPresent([String: [DisplayInfo]].self, forKey: .knownLayouts) ?? [:]
    }
}
