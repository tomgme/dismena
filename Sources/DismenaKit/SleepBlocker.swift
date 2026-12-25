import Foundation
import IOKit.pwr_mgt

/// Blokada uśpienia (ekranu i systemu) przez IOPMAssertion. Domyślnie wyłączona (config.preventSleep).
public final class SleepBlocker {
    public typealias Create = (String) -> UInt32?
    public typealias Release = (UInt32) -> Void
    private let create: Create
    private let release: Release
    private var assertionID: UInt32?
    public var isActive: Bool { assertionID != nil }

    public init(create: @escaping Create = SleepBlocker.systemCreate, release: @escaping Release = SleepBlocker.systemRelease) {
        self.create = create; self.release = release
    }

    public static func systemCreate(_ reason: String) -> UInt32? {
        var id: IOPMAssertionID = 0
        let r = IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString,
                                            IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
        return r == kIOReturnSuccess ? id : nil
    }
    public static func systemRelease(_ id: UInt32) { IOPMAssertionRelease(id) }

    /// true = blokada aktywna po wywołaniu (false przy włączaniu = system odmówił).
    @discardableResult
    public func set(_ on: Bool) -> Bool {
        if on {
            if assertionID == nil { assertionID = create(L("dismena: blokada uśpienia włączona przez użytkownika")) }
        } else if let id = assertionID {
            release(id); assertionID = nil
        }
        return isActive == on
    }

    deinit { if let id = assertionID { release(id) } }
}
