import Foundation
import CoreGraphics

// B4: okno Informacje o monitorze (EDID, połączenie, tryb, Hz, wejście DDC). Tylko odczyt.

public protocol DisplayProbe {
    func identity(displayID: UInt32) -> DisplayIdentity
    func edid(displayID: UInt32) -> EDIDInfo?
}

public final class SystemDisplayProbe: DisplayProbe {
    public init() {}
    public func identity(displayID: UInt32) -> DisplayIdentity { DDCResolver.identity(displayID) }
    public func edid(displayID: UInt32) -> EDIDInfo? { DDCResolver.edid(displayID: displayID) }
}

public enum InputNames {
    /// Standardowe kody VCP 0x60 (MCCS): 15 DP1, 16 DP2, 17 HDMI1, 18 HDMI2 (jak w Ustawieniach).
    public static func standard(_ code: Int) -> String? {
        switch code {
        case 1: return "VGA 1"
        case 3: return "DVI 1"
        case 15: return "DP1"
        case 16: return "DP2"
        case 17: return "HDMI1"
        case 18: return "HDMI2"
        default: return nil
        }
    }

    /// "DP2 (16), Mac" - nazwa standardowa, kod i rola w tym monitorze.
    public static func describe(_ code: Int, config: DismenaConfig, uuid: String) -> String {
        var s = standard(code).map { "\($0) (\(code))" } ?? L("kod \(str(code))")
        let i = config.inputs(for: uuid)
        var roles = config.inputs.compactMap { (k, v) -> String? in v == code && k != "mac" && k != "tgpc" ? k : nil }.sorted()
        if i.pc == code { roles.insert(L("drugi komputer"), at: 0) }
        if i.mac == code { roles.insert("Mac", at: 0) }
        if !roles.isEmpty { s += ", " + roles.joined(separator: "/") }
        return s
    }
}

public struct MonitorDetails: Equatable {
    public var uuid: String
    public var title: String
    /// Pary (etykieta, wartość) w kolejności wyświetlania.
    public var lines: [(label: String, value: String)]

    public static func == (a: MonitorDetails, b: MonitorDetails) -> Bool {
        a.uuid == b.uuid && a.title == b.title && a.lines.count == b.lines.count
            && zip(a.lines, b.lines).allSatisfy { $0.label == $1.label && $0.value == $1.value }
    }

    public func value(_ label: String) -> String? { lines.first { $0.label == label }?.value }
}

public final class MonitorInfoService {
    private let api: DisplayAPI
    private let modes: ModeAPI
    private let probe: DisplayProbe
    private let ddc: DDCProvider
    private let config: DismenaConfig

    public init(api: DisplayAPI, modes: ModeAPI, probe: DisplayProbe, ddc: DDCProvider, config: DismenaConfig) {
        self.api = api; self.modes = modes; self.probe = probe; self.ddc = ddc; self.config = config
    }

    /// Szczegóły ekranów online (także uśpionych). Odczyt DDC trwa setki ms na monitor: wołać poza wątkiem UI.
    public func all() -> [MonitorDetails] {
        let active = Set(api.activeDisplays().map(\.uuid))
        return api.onlineDisplays().map { details($0, awake: active.contains($0.uuid)) }
    }

    func details(_ d: DisplayInfo, awake: Bool) -> MonitorDetails {
        var lines: [(label: String, value: String)] = []
        let shown = config.displayName(uuid: d.uuid, system: d.name)
        lines.append((L("Nazwa"), shown))
        if shown != d.name { lines.append((L("Nazwa systemowa"), d.name)) }
        if let a = config.aliasName(forUUID: d.uuid) { lines.append(("Alias", a)) }
        lines.append(("UUID", d.uuid))
        lines.append((L("Stan"), awake ? L("aktywny") : L("uśpiony")))

        let ident = probe.identity(displayID: d.id)
        let edid = d.isBuiltin ? nil : probe.edid(displayID: d.id)
        let vendor = edid?.vendorCode ?? EDIDInfo.pnpCode(UInt16(truncatingIfNeeded: ident.vendor))
        lines.append((L("Producent (EDID)"), "\(vendor) (0x\(String(ident.vendor, radix: 16, uppercase: true)))"))
        lines.append(("Model (EDID)", "0x\(String(ident.model, radix: 16, uppercase: true))" + (edid?.name.map { ", \($0)" } ?? "")))
        var serial = ident.serial != 0 ? String(ident.serial) : "-"
        if let s = edid?.serialString, !s.isEmpty { serial += ", \(s)" }
        lines.append((L("Numer seryjny"), serial))
        if !d.isBuiltin && edid == nil { lines.append(("EDID", L("nie udało się odczytać (dismena ddc-debug)"))) }

        lines.append((L("Połączenie"), d.isBuiltin ? L("wbudowany") : L("zewnętrzny")))
        if let m = modes.currentMode(displayID: d.id) {
            lines.append((L("Tryb"), m.detail))
            lines.append((L("Częstotliwość"), m.refreshRate > 0 ? "\(Int(m.refreshRate.rounded())) Hz" : L("system nie podaje")))
        } else {
            lines.append((L("Tryb"), L("nieznany")))
        }
        lines.append((L("Obszar"), L("\(str(d.width)) x \(str(d.height)) przy (\(str(d.x)), \(str(d.y)))")))

        if d.isBuiltin {
            lines.append((L("Wejście (DDC)"), L("nie dotyczy")))
        } else if !awake {
            lines.append((L("Wejście (DDC)"), L("ekran uśpiony")))
        } else {
            do {
                let code = try ddc.controller(forUUID: d.uuid).getInput()
                lines.append((L("Wejście (DDC)"), InputNames.describe(code, config: config, uuid: d.uuid)))
            } catch { lines.append((L("Wejście (DDC)"), L("brak odczytu: \(str(error))"))) }
        }
        return MonitorDetails(uuid: d.uuid, title: shown, lines: lines)
    }
}
