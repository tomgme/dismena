import Foundation
import IOKit

// DDC/CI przez IOAVService. Protokół (ramka VCP, sumy kontrolne, adresy I2C 0x37/0x51)
// jest opisany w specyfikacji VESA DDC/CI; wzór dostępu do IOAVService: m1ddc (MIT,
// Copyright (c) 2022 Giacomo Randazzo / waydabber). Kod napisany od zera, nic nie skopiowano.

public enum VCP {
    public static let inputSource: UInt8 = 0x60
    public static let brightness: UInt8 = 0x10
    public static let volume: UInt8 = 0x62
    /// Wyciszenie (MCCS: 1 = wyciszony, 2 = głośno).
    public static let mute: UInt8 = 0x8D
    /// Wejście (B1) oraz jasność, głośność i wyciszenie (B3). 0xD6 (standby/power) jest zabronione: gasi monitor także dla drugiego komputera.
    static let allowed: Set<UInt8> = [inputSource, brightness, volume, mute]

    public static func check(_ code: UInt8) throws {
        guard allowed.contains(code) else { throw DismenaError.forbiddenVCP(code) }
    }
}

public enum DDCPacket {
    public static let chipAddress: UInt32 = 0x37
    public static let dataAddress: UInt32 = 0x51

    static func checksum(_ body: [UInt8]) -> UInt8 {
        body.reduce(UInt8(chipAddress << 1) ^ UInt8(dataAddress)) { $0 ^ $1 }
    }

    /// Bufor dla IOAVServiceWriteI2C(chip 0x37, offset 0x51).
    public static func setVCP(_ code: UInt8, value: UInt16) throws -> [UInt8] {
        try VCP.check(code)
        let body: [UInt8] = [0x84, 0x03, code, UInt8(value >> 8), UInt8(value & 0xFF)]
        return body + [checksum(body)]
    }

    public static func getVCP(_ code: UInt8) throws -> [UInt8] {
        try VCP.check(code)
        let body: [UInt8] = [0x82, 0x01, code]
        return body + [checksum(body)]
    }

    public struct Reply: Equatable { public var current: UInt16; public var max: UInt16 }

    public static let replyLength = 11
    /// Adres źródłowy ramki odpowiedzi (wyświetlacz, I2C 0x37 << 1) i seed sumy kontrolnej odpowiedzi
    /// (adres wirtualnego hosta 0x50), wg DDC/CI.
    static let replySource: UInt8 = 0x6E
    static let replySumSeed: UInt8 = 0x50

    public static func hex(_ r: [UInt8]) -> String {
        r.isEmpty ? L("(pusta)") : r.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    private static func h(_ b: UInt8) -> String { String(format: "0x%02X", b) }

    /// Odpowiedź 11 B: [0]=src 0x6E [1]=0x88 (0x80|8) [2]=0x02 [3]=wynik [4]=VCP [5]=typ [6..7]=max [8..9]=bieżąca
    /// [10]=suma (0x50 ^ bajty 0..9). Każde odrzucenie niesie surowe bajty odpowiedzi.
    public static func parseReply(_ r: [UInt8], expecting code: UInt8) throws -> Reply {
        let name = "VCP " + h(code)
        func bad(_ why: String) -> DismenaError {
            DismenaError.ddcFailure(L("niepoprawna odpowiedź \(str(name)): \(str(why)); bajty: \(str(hex(r)))"))
        }
        guard r.count >= replyLength else { throw bad(L("za krótka (\(str(r.count)) B, trzeba \(str(replyLength)))")) }
        guard r[0] == replySource else { throw bad(L("adres źródła \(str(h(r[0]))), oczekiwano 0x6E")) }
        guard r[1] == 0x88 else { throw bad(L("długość \(str(h(r[1]))), oczekiwano 0x88")) }
        guard r[2] == 0x02 else { throw bad(L("opcode \(str(h(r[2]))), oczekiwano 0x02")) }
        guard r[3] == 0x00 else { throw bad(L("kod wyniku \(str(h(r[3]))) (0x01 = nieobsługiwany)")) }
        guard r[4] == code else { throw bad(L("odpowiedź dotyczy VCP \(str(h(r[4])))")) }
        let sum = r[0..<10].reduce(replySumSeed) { $0 ^ $1 }
        guard r[10] == sum else { throw bad(L("suma kontrolna \(str(h(r[10]))), oczekiwano \(str(h(sum)))")) }
        return Reply(current: UInt16(r[8]) << 8 | UInt16(r[9]), max: UInt16(r[6]) << 8 | UInt16(r[7]))
    }

    /// Składa poprawną ramkę odpowiedzi (testy).
    public static func makeReply(code: UInt8, max: UInt16, current: UInt16, result: UInt8 = 0) -> [UInt8] {
        let body: [UInt8] = [0x6E, 0x88, 0x02, result, code, 0x00, UInt8(max >> 8), UInt8(max & 0xFF),
                             UInt8(current >> 8), UInt8(current & 0xFF)]
        return body + [body.reduce(replySumSeed) { $0 ^ $1 }]
    }
}

public protocol DDCTransport {
    func write(_ bytes: [UInt8]) throws
    func read(count: Int) throws -> [UInt8]
}

public enum EDIDMatcher {
    /// "EDID UUID" z IORegistry zaczyna się od ID producenta (4 hex), potem kod produktu (4 hex)
    /// w kolejności bajtów EDID (little-endian: produkt 0x2711 = "1127"). Jedna kolejność, bez tolerancji,
    /// bo obie naraz mylą modele 0x2711 i 0x1127.
    /// UWAGA: format potwierdzony tylko z opisu, nie z żywego sprzętu.
    public static func matches(edidUUID: String, vendor: UInt32, model: UInt32) -> Bool {
        let hex = edidUUID.uppercased().filter { $0.isHexDigit }
        guard hex.count >= 8 else { return false }
        // identyfikatory spoza 16 bitów nie mogą pasować do 16-bitowego UUID (bez obcinania)
        guard vendor <= 0xFFFF, model <= 0xFFFF else { return false }
        let v = String(hex.prefix(4)), p = String(hex.dropFirst(4).prefix(4))
        let vendorStr = String(format: "%04X", vendor & 0xFFFF)
        let m = model & 0xFFFF
        let modelLE = String(format: "%04X", ((m & 0xFF) << 8) | (m >> 8))
        return v == vendorStr && p == modelLE
    }
}

/// Jedna szeregowa bramka na monitor (klucz: UUID): zapis zapytania, przerwa i odczyt odpowiedzi nie mogą się
/// przeplatać z innym zapytaniem do tego samego monitora, niezależnie od kolejki, z której przyszło.
public enum DDCGates {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var gates: [String: NSRecursiveLock] = [:]
    public static func gate(for uuid: String) -> NSRecursiveLock {
        lock.lock(); defer { lock.unlock() }
        let key = uuid.uppercased()
        if let g = gates[key] { return g }
        let g = NSRecursiveLock(); gates[key] = g
        return g
    }
}

public final class DDCController {
    /// Bramka monitora; kontrolery tego samego monitora (UUID) dostają tę samą (`DDCGates`).
    public var gate = NSRecursiveLock()
    private let transport: DDCTransport
    private let sleep: (TimeInterval) -> Void
    /// Odstęp zapis -> odczyt (m1ddc: 50 ms) i liczba prób odczytu; każda próba ponawia też zapytanie.
    public let readWait: TimeInterval
    public let readAttempts: Int
    public init(transport: DDCTransport, readWait: TimeInterval = 0.05, readAttempts: Int = 4,
                sleep: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) {
        self.transport = transport; self.sleep = sleep
        self.readWait = readWait; self.readAttempts = max(1, readAttempts)
    }

    public func setInput(_ code: Int) throws {
        gate.lock(); defer { gate.unlock() }
        guard (0...255).contains(code) else { throw DismenaError.ddcFailure(L("kod wejścia poza zakresem: \(str(code))")) }
        let pkt = try DDCPacket.setVCP(VCP.inputSource, value: UInt16(code))
        var last: Error?
        for _ in 0..<2 {
            do { try transport.write(pkt); return } catch { last = error; sleep(0.01) }
        }
        throw last ?? DismenaError.ddcFailure(L("zapis nieudany"))
    }

    public func getInput() throws -> Int {
        Int(try read(VCP.inputSource).current & 0xFF)
    }

    /// Odczyt dowolnego dozwolonego kodu VCP z ponowieniami (każda próba ponawia też zapytanie).
    public func read(_ code: UInt8) throws -> DDCPacket.Reply {
        gate.lock(); defer { gate.unlock() }
        let request = try DDCPacket.getVCP(code)
        var last: Error?
        for attempt in 0..<readAttempts {
            if attempt > 0 { sleep(readWait) }
            do {
                try transport.write(request)
                sleep(readWait)
                return try DDCPacket.parseReply(try transport.read(count: DDCPacket.replyLength), expecting: code)
            } catch { last = error }
        }
        if case DismenaError.ddcFailure(let msg)? = last, readAttempts > 1 {
            throw DismenaError.ddcFailure(L("\(str(msg)) (po \(str(readAttempts)) próbach)"))
        }
        throw last ?? DismenaError.ddcFailure(L("odczyt nieudany"))
    }

    /// Zapis dozwolonego kodu VCP (dwie próby).
    public func write(_ code: UInt8, value: Int) throws {
        gate.lock(); defer { gate.unlock() }
        guard (0...0xFFFF).contains(value) else { throw DismenaError.ddcFailure(L("wartość poza zakresem: \(str(value))")) }
        let pkt = try DDCPacket.setVCP(code, value: UInt16(value))
        var last: Error?
        for _ in 0..<2 {
            do { try transport.write(pkt); return } catch { last = error; sleep(0.01) }
        }
        throw last ?? DismenaError.ddcFailure(L("zapis nieudany"))
    }
}

// MARK: - IOAVService (prywatne symbole IOKit, ładowane przez dlsym)

public final class IOAVServiceTransport: DDCTransport {
    private typealias CreateFn = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias I2CFn = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> Int32

    private let service: CFTypeRef
    private let writeFn: I2CFn
    private let readFn: I2CFn

    init(service: CFTypeRef, writeFn: UnsafeMutableRawPointer, readFn: UnsafeMutableRawPointer) {
        self.service = service
        self.writeFn = unsafeBitCast(writeFn, to: I2CFn.self)
        self.readFn = unsafeBitCast(readFn, to: I2CFn.self)
    }

    public func write(_ bytes: [UInt8]) throws {
        var buf = bytes
        let r = writeFn(service, DDCPacket.chipAddress, DDCPacket.dataAddress, &buf, UInt32(buf.count))
        guard r == 0 else { throw DismenaError.ddcFailure("IOAVServiceWriteI2C=\(r)") }
    }

    public func read(count: Int) throws -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: count)
        let r = readFn(service, DDCPacket.chipAddress, DDCPacket.dataAddress, &buf, UInt32(count))
        guard r == 0 else { throw DismenaError.ddcFailure("IOAVServiceReadI2C=\(r)") }
        return buf
    }

    public struct Candidate {
        public var transport: IOAVServiceTransport?   // nil = usługa nie jest zewnętrzna (tylko diagnostyka)
        public var info: ServiceInfo
    }

    private typealias CopyEDIDFn = @convention(c) (CFTypeRef, UnsafeMutablePointer<Unmanaged<CFData>?>) -> Int32

    private static func num(_ any: Any?) -> UInt64? { (any as? NSNumber)?.uint64Value }

    /// Szuka DisplayAttributes / EDID UUID we wpisie i jego rodzicach (plan IOService, do 8 poziomów).
    private static func parentProps(_ entry: io_registry_entry_t) -> (attrs: DisplayAttrs?, uuid: String?) {
        var attrs: DisplayAttrs?, uuid: String?
        var cur = entry
        IOObjectRetain(cur)
        for _ in 0..<8 {
            if attrs == nil,
               let da = IORegistryEntryCreateCFProperty(cur, "DisplayAttributes" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
               let pa = da["ProductAttributes"] as? [String: Any] {
                attrs = DisplayAttrs(legacyManufacturerID: num(pa["LegacyManufacturerID"]),
                                     productID: num(pa["ProductID"]),
                                     alphanumericSerial: pa["AlphanumericSerialNumber"] as? String,
                                     productName: pa["ProductName"] as? String)
            }
            if uuid == nil {
                uuid = IORegistryEntryCreateCFProperty(cur, "EDID UUID" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
            }
            var parent: io_registry_entry_t = 0
            let kr = IORegistryEntryGetParentEntry(cur, kIOServicePlane, &parent)
            IOObjectRelease(cur)
            if kr != KERN_SUCCESS { return (attrs, uuid) }
            cur = parent
        }
        IOObjectRelease(cur)
        return (attrs, uuid)
    }

    /// Wszystkie DCPAVServiceProxy (także Embedded, do diagnostyki); transport tylko dla External.
    public static func allCandidates() -> [Candidate] {
        let h = dlopen(nil, RTLD_NOW)
        guard let c = dlsym(h, "IOAVServiceCreateWithService"),
              let w = dlsym(h, "IOAVServiceWriteI2C"),
              let r = dlsym(h, "IOAVServiceReadI2C") else { return [] }
        let create = unsafeBitCast(c, to: CreateFn.self)
        let copyEDID = dlsym(h, "IOAVServiceCopyEDID").map { unsafeBitCast($0, to: CopyEDIDFn.self) }
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iter) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iter) }
        var out: [Candidate] = []
        while case let entry = IOIteratorNext(iter), entry != 0 {
            defer { IOObjectRelease(entry) }
            let loc = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
            var pathBuf = [CChar](repeating: 0, count: 512)
            IORegistryEntryGetPath(entry, kIOServicePlane, &pathBuf)
            let svc = create(kCFAllocatorDefault, entry)?.takeRetainedValue()
            var edid: EDIDInfo?
            if let svc, let copyEDID {
                var data: Unmanaged<CFData>?
                if copyEDID(svc, &data) == 0, let d = data?.takeRetainedValue() {
                    edid = EDIDInfo.parse([UInt8](d as Data))
                }
            }
            let props = parentProps(entry)
            let info = ServiceInfo(path: String(cString: pathBuf), location: loc, edid: edid,
                                   edidUUID: props.uuid, attrs: props.attrs, hasTransport: svc != nil)
            var transport: IOAVServiceTransport?
            if loc == "External", let svc { transport = IOAVServiceTransport(service: svc, writeFn: w, readFn: r) }
            out.append(Candidate(transport: transport, info: info))
        }
        return out
    }
}
