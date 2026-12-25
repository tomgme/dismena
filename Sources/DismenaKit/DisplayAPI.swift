import Foundation
import CoreGraphics
import AppKit
import ApplicationServices

/// Cienka warstwa nad API ekranów; w testach podmieniana mockiem.
public protocol DisplayAPI {
    /// Ekrany aktywne (rysowalne). Uśpiony ekran z tej listy znika.
    func activeDisplays() -> [DisplayInfo]
    /// Ekrany podłączone i włączone (także uśpione). Wyłączone przez dismena (CGS) znikają z obu list.
    func onlineDisplays() -> [DisplayInfo]
    /// Jedna transakcja: Begin -> ConfigureDisplayEnabled -> Complete(option).
    func setEnabled(id: UInt32, enabled: Bool, option: ConfigOption) throws
    func setOrigin(id: UInt32, x: Int, y: Int, option: ConfigOption) throws
    /// Kilka ekranów naraz (jedna transakcja w prawdziwym API, żeby układ nie był pośrednio nieprawidłowy).
    func setOrigins(_ items: [(id: UInt32, x: Int, y: Int)], option: ConfigOption) throws
}

public extension DisplayAPI {
    func onlineDisplays() -> [DisplayInfo] { activeDisplays() }
    func setOrigins(_ items: [(id: UInt32, x: Int, y: Int)], option: ConfigOption) throws {
        for i in items { try setOrigin(id: i.id, x: i.x, y: i.y, option: option) }
    }
}

public final class CGDisplayAPI: DisplayAPI {
    private typealias EnabledFn = @convention(c) (CGDisplayConfigRef?, CGDirectDisplayID, Bool) -> CGError
    private let enabledFn: EnabledFn?

    public init() {
        let h = dlopen(nil, RTLD_NOW)
        if let s = dlsym(h, "CGSConfigureDisplayEnabled") {
            enabledFn = unsafeBitCast(s, to: EnabledFn.self)
        } else {
            enabledFn = nil
        }
    }

    public var privateAPIAvailable: Bool { enabledFn != nil }

    public func activeDisplays() -> [DisplayInfo] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(32, &ids, &count) == .success else { return [] }
        return Self.info(ids.prefix(Int(count)))
    }

    public func onlineDisplays() -> [DisplayInfo] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(32, &ids, &count) == .success else { return [] }
        return Self.info(ids.prefix(Int(count)))
    }

    private static func info(_ ids: ArraySlice<CGDirectDisplayID>) -> [DisplayInfo] {
        ids.map { id in
            let b = CGDisplayBounds(id)
            return DisplayInfo(id: id, uuid: Self.uuid(of: id), name: Self.name(of: id),
                               x: Int(b.origin.x), y: Int(b.origin.y),
                               width: Int(b.size.width), height: Int(b.size.height),
                               isBuiltin: CGDisplayIsBuiltin(id) != 0)
        }
    }

    static func uuid(of id: CGDirectDisplayID) -> String {
        guard let u = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
              let s = CFUUIDCreateString(nil, u) as String? else { return "ID-\(id)" }
        return s.uppercased()
    }

    static func name(of id: CGDirectDisplayID) -> String {
        for s in NSScreen.screens {
            if let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber, n.uint32Value == id {
                return s.localizedName
            }
        }
        return "Display \(id)"
    }

    public func setEnabled(id: UInt32, enabled: Bool, option: ConfigOption) throws {
        guard option != .permanently else { throw DismenaError.permanentRefused }
        guard let fn = enabledFn else { throw DismenaError.privateAPIUnavailable }
        var cfg: CGDisplayConfigRef?
        var err = CGBeginDisplayConfiguration(&cfg)
        guard err == .success else { throw DismenaError.cgError("CGBeginDisplayConfiguration", err.rawValue) }
        err = fn(cfg, id, enabled)
        guard err == .success else {
            CGCancelDisplayConfiguration(cfg)
            throw DismenaError.cgError("CGSConfigureDisplayEnabled", err.rawValue)
        }
        err = CGCompleteDisplayConfiguration(cfg, Self.cgOption(option))
        guard err == .success else { throw DismenaError.cgError("CGCompleteDisplayConfiguration", err.rawValue) }
    }

    public func setOrigin(id: UInt32, x: Int, y: Int, option: ConfigOption) throws {
        guard option != .permanently else { throw DismenaError.permanentRefused }
        guard let ox = Int32(exactly: x), let oy = Int32(exactly: y) else {
            throw DismenaError.badConfig(L("współrzędne poza zakresem Int32: \(str(x)),\(str(y))"))
        }
        var cfg: CGDisplayConfigRef?
        var err = CGBeginDisplayConfiguration(&cfg)
        guard err == .success else { throw DismenaError.cgError("CGBeginDisplayConfiguration", err.rawValue) }
        err = CGConfigureDisplayOrigin(cfg, id, ox, oy)
        guard err == .success else {
            CGCancelDisplayConfiguration(cfg)
            throw DismenaError.cgError("CGConfigureDisplayOrigin", err.rawValue)
        }
        err = CGCompleteDisplayConfiguration(cfg, Self.cgOption(option))
        guard err == .success else { throw DismenaError.cgError("CGCompleteDisplayConfiguration", err.rawValue) }
    }

    public func setOrigins(_ items: [(id: UInt32, x: Int, y: Int)], option: ConfigOption) throws {
        guard option != .permanently else { throw DismenaError.permanentRefused }
        guard !items.isEmpty else { return }
        var coords: [(UInt32, Int32, Int32)] = []
        for i in items {
            guard let ox = Int32(exactly: i.x), let oy = Int32(exactly: i.y) else {
                throw DismenaError.badConfig(L("współrzędne poza zakresem Int32: \(str(i.x)),\(str(i.y))"))
            }
            coords.append((i.id, ox, oy))
        }
        var cfg: CGDisplayConfigRef?
        var err = CGBeginDisplayConfiguration(&cfg)
        guard err == .success else { throw DismenaError.cgError("CGBeginDisplayConfiguration", err.rawValue) }
        for c in coords {
            err = CGConfigureDisplayOrigin(cfg, c.0, c.1, c.2)
            guard err == .success else {
                CGCancelDisplayConfiguration(cfg)
                throw DismenaError.cgError("CGConfigureDisplayOrigin", err.rawValue)
            }
        }
        err = CGCompleteDisplayConfiguration(cfg, Self.cgOption(option))
        guard err == .success else { throw DismenaError.cgError("CGCompleteDisplayConfiguration", err.rawValue) }
    }

    private static func cgOption(_ o: ConfigOption) -> CGConfigureOption {
        switch o {
        case .forAppOnly: return .forAppOnly
        case .forSession: return .forSession
        case .permanently: return .permanently
        }
    }
}
