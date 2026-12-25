import AppKit
import ApplicationServices
import DismenaKit

/// CGEventTap na NX_SYSDEFINED (klawisze jasności i głośności). Wymaga zgody Dostępność.
/// Obsługa zdarzenia: `handler` (wątek główny, ma być szybki) zwraca true = zdarzenie zjadamy, false = system obsługuje sam.
final class MediaKeyTap {
    typealias Handler = (MediaKeyEvent, CGPoint, CGEventFlags) -> Bool
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private let handler: Handler

    init(handler: @escaping Handler) { self.handler = handler }
    deinit { stop() }

    var isRunning: Bool { tap != nil }

    /// false = brak zgody Dostępność (albo system odmówił).
    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        guard AXIsProcessTrusted() else { return false }
        let mask = CGEventMask(1 << 14)   // NX_SYSDEFINED
        let ptr = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: { _, type, event, user in
            guard let user else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<MediaKeyTap>.fromOpaque(user).takeUnretainedValue()
            return me.receive(type: type, event: event)
        }, userInfo: ptr) else { return false }
        tap = t
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        return true
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        source = nil; tap = nil
    }

    private func receive(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type.rawValue == 14, let ns = NSEvent(cgEvent: event), ns.type == .systemDefined, ns.subtype.rawValue == 8,
              let key = MediaKeyEvent.decode(data1: ns.data1) else { return Unmanaged.passUnretained(event) }
        return handler(key, event.location, event.flags) ? nil : Unmanaged.passUnretained(event)
    }
}
