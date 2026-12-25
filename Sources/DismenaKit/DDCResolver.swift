import Foundation
import CoreGraphics

public enum DDCResolver {
    /// Dopasowanie w DDCMatcher (EDID z IOAVServiceCopyEDID, serial przy tym samym vendorze).
    public static func controller(display: DisplayIdentity, externalDisplays: [DisplayIdentity]) throws -> DDCController {
        let cands = IOAVServiceTransport.allCandidates()
        let outcome = DDCMatcher.match(display: display, services: cands.map { $0.info }, externalDisplays: externalDisplays)
        guard let i = outcome.index, let t = cands[i].transport else {
            throw DismenaError.ddcNoService(L("\(str(display.uuid)) (\(str(outcome.reason ?? "?"))); szczegóły: dismena ddc-debug"))
        }
        return DDCController(transport: t)
    }

    /// Online ekrany zewnętrzne (także uśpione: ich usługa IOAVService nadal istnieje i liczy się przy bliźniakach).
    /// Błąd enumeracji = odmowa (nieznana liczba ekranów uniemożliwia wykrycie bliźniaków).
    public static func activeExternalDisplays() throws -> [DisplayIdentity] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var n: UInt32 = 0
        let err = CGGetOnlineDisplayList(32, &ids, &n)
        guard err == .success else {
            throw DismenaError.ddcNoService(L("enumeracja ekranów nie powiodła się (CGError \(str(err.rawValue))); liczba ekranów nieznana"))
        }
        return ids.prefix(Int(n)).filter { CGDisplayIsBuiltin($0) == 0 }.map(identity)
    }

    /// EDID monitora (z usługi IOAVService dopasowanej jak do DDC); nil = brak dopasowania albo EDID nieczytelny.
    public static func edid(displayID: CGDirectDisplayID) -> EDIDInfo? {
        guard CGDisplayIsBuiltin(displayID) == 0, let externals = try? activeExternalDisplays() else { return nil }
        let cands = IOAVServiceTransport.allCandidates()
        let outcome = DDCMatcher.match(display: identity(displayID), services: cands.map { $0.info }, externalDisplays: externals)
        guard let i = outcome.index else { return nil }
        return cands[i].info.edid
    }

    public static func identity(_ id: CGDirectDisplayID) -> DisplayIdentity {
        DisplayIdentity(uuid: CGDisplayAPI.uuid(of: id), vendor: CGDisplayVendorNumber(id),
                        model: CGDisplayModelNumber(id), serial: CGDisplaySerialNumber(id))
    }

    public static func debugReport() -> [String] {
        let services = IOAVServiceTransport.allCandidates().map { $0.info }
        do {
            return DDCMatcher.report(displays: try activeExternalDisplays(), services: services)
        } catch {
            return [L("BŁĄD: \(str(error.localizedDescription))")]
        }
    }
}
