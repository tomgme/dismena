import Foundation

// Dopasowanie ekran (CoreGraphics) <-> usługa IOAVService (IORegistry). Czysta logika, bez IOKit,
// żeby dało się ją testować na mocku. Metoda wzorowana na m1ddc (MIT, Copyright (c) 2022
// Giacomo Randazzo / waydabber, github.com/waydabber/m1ddc): przejście po wpisach
// DCPAVServiceProxy z Location = External i powiązanie z ekranem przez EDID
// (IOAVServiceCopyEDID) albo atrybuty ekranu w rodzicu (DisplayAttributes/ProductAttributes).
// Kod własny, odtworzony z opisu metody; nic nie skopiowano.

/// Pola EDID istotne dla dopasowania.
public struct EDIDInfo: Equatable {
    public var vendor: UInt16        // ID producenta PnP (bajty 8-9, big-endian) = CGDisplayVendorNumber
    public var product: UInt16       // kod produktu (bajty 10-11, little-endian) = CGDisplayModelNumber
    public var serial: UInt32        // numeryczny serial (bajty 12-15, little-endian) = CGDisplaySerialNumber
    public var serialString: String? // deskryptor 0xFF
    public var name: String?         // deskryptor 0xFC

    public init(vendor: UInt16, product: UInt16, serial: UInt32, serialString: String? = nil, name: String? = nil) {
        self.vendor = vendor; self.product = product; self.serial = serial
        self.serialString = serialString; self.name = name
    }

    public static func parse(_ d: [UInt8]) -> EDIDInfo? {
        guard d.count >= 128, d[0] == 0, d[7] == 0, d[1...6].allSatisfy({ $0 == 0xFF }) else { return nil }
        // suma kontrolna bloku bazowego (128 B) musi dawać 0 mod 256; uszkodzony EDID nie służy do dopasowania
        guard d[0..<128].reduce(0, { ($0 &+ Int($1)) & 0xFF }) == 0 else { return nil }
        var info = EDIDInfo(vendor: UInt16(d[8]) << 8 | UInt16(d[9]),
                            product: UInt16(d[11]) << 8 | UInt16(d[10]),
                            serial: UInt32(d[15]) << 24 | UInt32(d[14]) << 16 | UInt32(d[13]) << 8 | UInt32(d[12]))
        for off in [54, 72, 90, 108] {
            guard d[off] == 0, d[off + 1] == 0, d[off + 2] == 0 else { continue }
            let raw = d[(off + 5)..<(off + 18)].prefix { $0 != 0x0A }
            let text = String(decoding: raw, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            switch d[off + 3] {
            case 0xFC: info.name = text
            case 0xFF: info.serialString = text
            default: break
            }
        }
        return info
    }

    /// Trzyliterowy kod PnP (np. "AOC", "GSM").
    public var vendorCode: String { EDIDInfo.pnpCode(vendor) }

    public static func pnpCode(_ v: UInt16) -> String {
        let letters = [(v >> 10) & 0x1F, (v >> 5) & 0x1F, v & 0x1F].map { n -> Character in
            (1...26).contains(n) ? Character(UnicodeScalar(UInt8(64 + n))) : "?"
        }
        return String(letters)
    }
}

/// Atrybuty ekranu z rodzica wpisu (DisplayAttributes/ProductAttributes), gdy EDID jest nieczytelny.
public struct DisplayAttrs: Equatable {
    public var legacyManufacturerID: UInt64?
    public var productID: UInt64?
    public var alphanumericSerial: String?
    public var productName: String?
    public init(legacyManufacturerID: UInt64? = nil, productID: UInt64? = nil,
                alphanumericSerial: String? = nil, productName: String? = nil) {
        self.legacyManufacturerID = legacyManufacturerID; self.productID = productID
        self.alphanumericSerial = alphanumericSerial; self.productName = productName
    }
}

/// Opis jednej usługi DCPAVServiceProxy (bez uchwytu - ten trzyma transport).
public struct ServiceInfo: Equatable {
    public var path: String
    public var location: String?
    public var edid: EDIDInfo?
    public var edidUUID: String?
    public var attrs: DisplayAttrs?
    public var hasTransport: Bool   // czy IOAVServiceCreateWithService zwróciło uchwyt
    public init(path: String, location: String?, edid: EDIDInfo? = nil, edidUUID: String? = nil,
                attrs: DisplayAttrs? = nil, hasTransport: Bool = true) {
        self.path = path; self.location = location; self.edid = edid; self.edidUUID = edidUUID
        self.attrs = attrs; self.hasTransport = hasTransport
    }
    public var isExternal: Bool { location == "External" }

    /// true/false = wiemy, czy vendor+model pasują; nil = usługa nie podała żadnej tożsamości.
    func modelMatch(vendor: UInt32, model: UInt32) -> Bool? {
        // Atrybuty rejestru: wartość spoza 16 bitów to znany, niezgodny producent/model (konflikt),
        // także gdy EDID jest czytelny i zgodny - sprzeczne źródła = odmowa.
        let attrVendor = attrs?.legacyManufacturerID, attrProduct = attrs?.productID
        if let v = attrVendor, v != UInt64(vendor) { return false }
        if let p = attrProduct, p != UInt64(model) { return false }
        // Dwa różne numery seryjne tekstowe (EDID vs atrybuty) = dwa różne monitory.
        if let a = edid?.serialString?.trimmingCharacters(in: .whitespacesAndNewlines), !a.isEmpty,
           let b = attrs?.alphanumericSerial?.trimmingCharacters(in: .whitespacesAndNewlines), !b.isEmpty, a != b {
            return false
        }
        // EDID UUID, jeśli jest, to trzecie źródło: sprzeczność z EDID/atrybutami = odmowa.
        let uuidOK: Bool? = {
            guard let u = edidUUID, u.uppercased().filter({ $0.isHexDigit }).count >= 8 else { return nil }
            return EDIDMatcher.matches(edidUUID: u, vendor: vendor, model: model)
        }()
        if uuidOK == false { return false }
        if let e = edid { return UInt32(e.vendor) == vendor && UInt32(e.product) == model }
        if attrVendor != nil, attrProduct != nil { return true }
        if let ok = uuidOK { return ok }
        return nil
    }
}

/// Tożsamość ekranu z CoreGraphics.
public struct DisplayIdentity: Equatable {
    public var uuid: String
    public var vendor: UInt32
    public var model: UInt32
    public var serial: UInt32
    public init(uuid: String, vendor: UInt32, model: UInt32, serial: UInt32) {
        self.uuid = uuid; self.vendor = vendor; self.model = model; self.serial = serial
    }
}

public enum MatchOutcome: Equatable {
    case matched(Int)          // indeks w tablicy usług
    case none(String)          // powód
    public var index: Int? { if case .matched(let i) = self { return i }; return nil }
    public var reason: String? { if case .none(let r) = self { return r }; return nil }
}

public enum DDCMatcher {
    /// Zasada: vendor+model muszą się zgadzać. Gdy pasuje kilka usług (ten sam monitor x2),
    /// rozstrzyga numeryczny serial. Bez serialu = odmowa (zły monitor na złym wejściu jest gorszy niż błąd).
    public static func match(display: DisplayIdentity, services: [ServiceInfo], externalDisplays: [DisplayIdentity]) -> MatchOutcome {
        let externalDisplayCount = externalDisplays.count
        // Cel musi być na liście ekranów z tej samej enumeracji (odłączony między enumeracjami = odmowa).
        guard externalDisplays.contains(where: { $0.uuid == display.uuid }) else {
            return .none(L("ekran \(str(display.uuid)) nie jest na liście ekranów zewnętrznych (odłączony między enumeracjami?)"))
        }
        let ext = services.indices.filter { services[$0].isExternal }
        guard !ext.isEmpty else { return .none(L("brak usług z Location=External")) }
        var pool: [Int] = [], noInfo: [Int] = []
        for i in ext {
            switch services[i].modelMatch(vendor: display.vendor, model: display.model) {
            case .some(true): pool.append(i)
            case .none: noInfo.append(i)
            case .some(false): break
            }
        }
        func serialOf(_ i: Int) -> UInt32? { services[i].edid.map { $0.serial } }
        // Ekrany o tym samym vendor/model (razem z tym): każdy musi mieć własną zidentyfikowaną usługę.
        let twins = externalDisplays.filter { $0.vendor == display.vendor && $0.model == display.model }.count
        if twins > 1, pool.count == 1 {
            return .none(L("\(str(twins)) ekrany o tym samym vendor/model, a tylko jedna usługa ma pasującą tożsamość (reszta bez EDID)"))
        }
        if pool.count == 1 {
            let i = pool[0]
            if display.serial != 0, let s = serialOf(i), s != 0, s != display.serial {
                return .none(L("vendor/model pasują do usługi [\(str(i))], ale serial różni się (ekran \(str(display.serial)), EDID \(str(s)))"))
            }
            return .matched(i)
        }
        if pool.count > 1 {
            guard display.serial != 0 else {
                return .none(L("\(str(pool.count)) usług ma ten sam vendor/model, a ekran nie podaje serialu"))
            }
            let sameSerialDisplays = externalDisplays.filter {
                $0.vendor == display.vendor && $0.model == display.model && $0.serial == display.serial
            }.count
            if sameSerialDisplays > 1 {
                return .none(L("\(str(sameSerialDisplays)) ekrany mają ten sam vendor/model/serial \(str(display.serial)), serial nie rozstrzyga"))
            }
            let bySerial = pool.filter { serialOf($0) == display.serial }
            if bySerial.count == 1 { return .matched(bySerial[0]) }
            return .none(bySerial.isEmpty
                         ? L("\(str(pool.count)) usług ma ten sam vendor/model, żadna nie ma serialu \(str(display.serial))")
                         : L("\(str(bySerial.count)) usług ma ten sam vendor/model i serial \(str(display.serial))"))
        }
        // Brak dopasowania po tożsamości. Awaryjnie tylko, gdy rejestr nie podał tożsamości wcale
        // i usługa oraz zewnętrzny ekran są jedyne; niezgodna tożsamość = inny monitor.
        if noInfo.count == 1, ext.count == 1, externalDisplayCount == 1 { return .matched(noInfo[0]) }
        if ext.count > noInfo.count {
            return .none(L("żadna usługa nie ma vendor 0x\(str(String(display.vendor, radix: 16))) / model 0x\(str(String(display.model, radix: 16)))"))
        }
        return .none(L("usługi bez tożsamości (EDID/atrybuty), niejednoznaczne (\(str(noInfo.count)) usług, \(str(externalDisplayCount)) ekranów)"))
    }

    /// Tekst dla `dismena ddc-debug`.
    public static func report(displays: [DisplayIdentity], services: [ServiceInfo]) -> [String] {
        var out: [String] = ["usługi DCPAVServiceProxy: \(services.count)"]
        for (i, s) in services.enumerated() {
            out.append("[\(i)] Location=\(s.location ?? "?") path=\(s.path)"
                       + (s.hasTransport ? "" : " UWAGA: IOAVServiceCreateWithService nie zwróciło uchwytu"))
            if let e = s.edid {
                out.append("    EDID: vendor=\(e.vendorCode) (0x\(String(e.vendor, radix: 16))) product=0x\(String(e.product, radix: 16)) "
                           + "serial=\(e.serial) serialStr=\(e.serialString ?? "-") name=\(e.name ?? "-")")
            } else {
                out.append("    EDID: brak lub niepoprawny (IOAVServiceCopyEDID, suma kontrolna)")
            }
            if let u = s.edidUUID { out.append("    EDID UUID: \(u)") }
            if let a = s.attrs {
                out.append("    atrybuty: legacyVendor=\(a.legacyManufacturerID.map { "0x" + String($0, radix: 16) } ?? "-") "
                           + "productID=\(a.productID.map(String.init) ?? "-") alnumSerial=\(a.alphanumericSerial ?? "-") name=\(a.productName ?? "-")")
            }
        }
        out.append("ekrany zewnętrzne: \(displays.count)")
        for d in displays {
            let o = match(display: d, services: services, externalDisplays: displays)
            let head = "\(d.uuid) vendor=0x\(String(d.vendor, radix: 16)) model=0x\(String(d.model, radix: 16)) serial=\(d.serial)"
            switch o {
            case .matched(let i):
                out.append("\(head) -> usługa [\(i)]" + (services[i].hasTransport ? "" : " (ALE brak uchwytu - DDC odmówi)"))
            case .none(let r): out.append("\(head) -> BRAK: \(r)")
            }
        }
        return out
    }
}
