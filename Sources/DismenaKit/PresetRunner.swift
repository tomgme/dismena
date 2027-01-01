import Foundation
import CoreGraphics

/// Dostarcza DDC dla ekranu o danym UUID (w testach: mock).
public protocol DDCProvider {
    func controller(forUUID uuid: String) throws -> DDCController
}

public final class SystemDDCProvider: DDCProvider {
    public init() {}
    public func controller(forUUID uuid: String) throws -> DDCController {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var n: UInt32 = 0
        CGGetActiveDisplayList(32, &ids, &n)
        let active = Array(ids.prefix(Int(n)))
        guard let id = active.first(where: { CGDisplayAPI.uuid(of: $0) == uuid.uppercased() }) else {
            throw DismenaError.notActive(uuid)
        }
        guard CGDisplayIsBuiltin(id) == 0 else {
            throw DismenaError.ddcFailure(L("ekran wbudowany nie obsługuje DDC: \(str(uuid))"))
        }
        let external = try DDCResolver.activeExternalDisplays()
        let c = try DDCResolver.controller(display: DDCResolver.identity(id), externalDisplays: external)
        c.gate = DDCGates.gate(for: uuid)
        return c
    }
}

public final class PresetRunner {
    public let manager: DisplayManager
    public let ddc: DDCProvider
    /// B4: wołane po udanym zapisie wejścia DDC (UUID, kod) - aplikacja zapamiętuje wejście do ponowienia po wybudzeniu.
    public var onInputSet: ((String, Int) -> Void)?
    public init(manager: DisplayManager, ddc: DDCProvider) { self.manager = manager; self.ddc = ddc }

    public var config: DismenaConfig { manager.config }

    public func setInput(display: String, input: String) throws {
        let uuid = try config.resolveUUID(display)
        guard let code = try config.inputCode(input, display: display) else { return }   // nieustawione = pomijamy
        // Pod blokadą stanu (re-entrantną) i z kontrolą state.json: DDC nie wchodzi w środek cudzego presetu.
        try manager.store.withLock {
            _ = try manager.store.loadStrict()
            try ddc.controller(forUUID: uuid).setInput(code)
        }
        onInputSet?(uuid, code)
    }

    /// Cofnięcie kroku. Wejście DDC wraca na Maca (jedyne bezpieczne wejście: Mac ma widzieć obraz),
    /// wyłączony ekran jest włączany z powrotem, włączony wyłączany (bezpiecznik dalej obowiązuje).
    enum Undo { case inputToMac(String), turnOn(String), turnOff(String) }

    /// Zwraca opisy kroków, których cofnięcie się nie udało (puste = wszystko cofnięte).
    func rollback(_ undo: [Undo]) -> [String] {
        var failed: [String] = []
        for u in undo.reversed() {
            do {
                switch u {
                case .inputToMac(let d): try setInput(display: d, input: "mac")
                case .turnOn(let d): try manager.on(d)
                case .turnOff(let d): try manager.off(d)
                }
            } catch { failed.append("\(u): \(error)") }
        }
        return failed
    }

    /// Przełączenie monitora z Maca na inne wejście wymaga znanego kodu wejścia Maca: bez niego
    /// cofnięcie (setInput "mac") byłoby pustą operacją i Mac mógłby zostać bez obrazu.
    func requireMacInput(_ display: String) throws {
        guard let mac = try config.inputCode("mac", display: display) else {
            throw DismenaError.badConfig(L("nie znam wejścia Maca w tym monitorze, więc nie przełączam (nie byłoby powrotu). Ustaw je w Ustawieniach"))
        }
        guard (0...255).contains(mac) else {
            throw DismenaError.badConfig(L("wejście Maca poza zakresem 0...255: odmowa przełączenia wejścia bez drogi powrotu"))
        }
    }

    /// Błąd kroku + wynik cofania w jednym błędzie: nieudane cofnięcie nie może zniknąć po cichu.
    func failure(_ error: Error, undo: [Undo]) -> Error {
        let failed = rollback(undo)
        return failed.isEmpty ? error : DismenaError.rollbackFailed(cause: "\(error)", failures: failed)
    }

    /// Pojedyncza akcja; przy błędzie cofa własne wcześniejsze kroki (np. smart-toggle: input ok, off zawiódł).
    public func runAction(_ a: PresetAction) throws {
        var undo: [Undo] = []
        do { try execute(a, undo: &undo) } catch { throw failure(error, undo: undo) }
    }

    func execute(_ a: PresetAction, undo: inout [Undo]) throws {
        switch a.type {
        case "off":
            let was = try manager.isActive(a.display)
            try manager.off(a.display)
            if was { undo.append(.turnOn(a.display)) }
        case "on":
            let was = try manager.isActive(a.display)
            try manager.on(a.display)
            if !was { undo.append(.turnOff(a.display)) }
        case "ensure-on":
            // Włącza tylko ekran, którego macOS nie widzi; widoczny (np. przełączony na PC przyciskiem) zostaje.
            if try !manager.isActive(a.display) {
                try manager.on(a.display)
                undo.append(.turnOff(a.display))
            }
        case "toggle":
            if try manager.isActive(a.display) {
                try manager.off(a.display); undo.append(.turnOn(a.display))
            } else {
                try manager.on(a.display); undo.append(.turnOff(a.display))
            }
        case "input":
            guard let i = a.input else { throw DismenaError.badConfig(L("akcja input bez pola input")) }
            var leavesMac = false   // true tylko gdy będzie realny zapis DDC poza Maca (nil = brak zapisu)
            if i.lowercased() != "mac" { leavesMac = try config.inputCode(i, display: a.display) != nil }
            if leavesMac { try requireMacInput(a.display) }
            try setInput(display: a.display, input: i)
            if leavesMac { undo.append(.inputToMac(a.display)) }
        case "smart-toggle":
            // Aktywny: najpierw wejście drugiego komputera (potem monitor znika z DDC), potem off.
            // Wyłączony: on, po powrocie wejście na Maca.
            if try manager.isActive(a.display) {
                try manager.checkCanOff(a.display)   // bezpiecznik przed DDC, nie po
                let tgpcSet = try config.inputCode("tgpc", display: a.display) != nil
                if tgpcSet { try requireMacInput(a.display) }
                try setInput(display: a.display, input: "tgpc")
                if tgpcSet { undo.append(.inputToMac(a.display)) }   // cofamy tylko realny zapis DDC
                try manager.off(a.display)
                undo.append(.turnOn(a.display))
            } else {
                try manager.on(a.display)
                undo.append(.turnOff(a.display))
                try setInput(display: a.display, input: "mac")
            }
        default: throw DismenaError.badConfig(L("nieznana akcja: \(str(a.type))"))
        }
    }

    public func run(preset name: String) throws {
        guard let p = config.preset(named: name) else {
            throw DismenaError.badConfig(L("nieznany preset: \(str(name))"))
        }
        try run(p)
    }

    /// Dokładnie ta akcja, bez szukania po nazwie (własny preset w pliku może mieć nazwę akcji generowanej).
    public func run(_ p: Preset) throws {
        // Cały preset pod jedną blokadą: kontrola bezpiecznika, DDC i off są niepodzielne
        // względem innych presetów i procesów. Symulacja sekwencji przed pierwszym krokiem.
        // Błąd dowolnego kroku (np. "on" monitora fizycznie odłączonego) przerywa preset i cofa
        // wcześniejsze kroki, żeby Mac nie został bez obrazu.
        try manager.store.withLock {
            try manager.simulateFuse(p.actions.map { (display: $0.display, kind: $0.type) })
            var undo: [Undo] = []
            do {
                for a in p.actions { try execute(a, undo: &undo) }
            } catch {
                throw failure(error, undo: undo)
            }
        }
    }
}
