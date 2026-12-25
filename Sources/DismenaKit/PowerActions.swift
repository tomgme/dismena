import Foundation

// B4: akcje przy uśpieniu i wybudzeniu. Podłączenie docka obsługuje LayoutGuard (callback rekonfiguracji w aplikacji).

public struct WakeReport: Equatable {
    /// UUID monitorów, którym ponowiono DDC.
    public var reapplied: [String] = []
    /// UUID monitorów, którym ponowienie DDC się nie udało (np. monitor jeszcze śpi).
    public var failed: [String] = []
    public var layoutMoved = 0
    public var notes: [String] = []
}

public final class PowerActions {
    private let control: DisplayControl
    private let layout: LayoutGuard
    private let api: DisplayAPI
    private let config: DismenaConfig

    public init(control: DisplayControl, layout: LayoutGuard, api: DisplayAPI, config: DismenaConfig) {
        self.control = control; self.layout = layout; self.api = api; self.config = config
    }

    /// Przed uśpieniem: zapamiętaj układ, ale tylko gdy zestaw ekranów jest stabilny (świeża rekonfiguracja
    /// mogłaby zapisać układ w połowie przestawiania). Zwraca, czy zapisano.
    @discardableResult
    public func willSleep(stableFor seconds: TimeInterval, minimum: TimeInterval = 10) -> Bool {
        guard config.protectLayout, seconds >= minimum else { return false }
        return layout.remember()
    }

    /// Po wybudzeniu: gamma wraca (macOS ją zeruje), cache DDC jest unieważniany, potem (zależnie od ustawień)
    /// ponawiamy jasność i wejście Maca i przywracamy układ. `only` = ponowienie tylko dla wskazanych UUID (druga próba).
    public func didWake(only: Set<String>? = nil) -> WakeReport {
        var r = WakeReport()
        control.invalidateDDC()
        control.reapplyGamma()
        if config.reapplyOnWake {
            for d in api.activeDisplays() where !d.isBuiltin && (only?.contains(d.uuid) ?? true) {
                do {
                    let i = config.inputs(for: d.uuid)
                    let notes = try control.reapplyDDC(d.uuid, macInput: i.mac, pcInput: i.pc)
                    r.reapplied.append(d.uuid); r.notes += notes
                } catch { r.failed.append(d.uuid); r.notes.append("\(d.name): \(error)") }
            }
        }
        if config.protectLayout {
            do { r.layoutMoved = try layout.protect() } catch { r.notes.append(L("układ: \(str(error))")) }
        }
        return r
    }
}
