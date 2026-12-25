import Foundation

/// Ochrona układu monitorów: pamięta pozycje dla zestawu ekranów (klucz = posortowane UUID)
/// i przywraca je, gdy po (ponownym) podłączeniu macOS ułożył ekrany inaczej.
public final class LayoutGuard {
    let api: DisplayAPI
    let store: StateStore
    public init(api: DisplayAPI, store: StateStore) { self.api = api; self.store = store }

    static func key(_ d: [DisplayInfo]) -> String { d.map(\.uuid).sorted().joined(separator: "+") }

    /// Zapamiętuje bieżący układ, jeśli jest sensowny (>= 2 ekrany, jeden w (0,0)) i inny od zapisanego.
    @discardableResult
    public func remember() -> Bool {
        let active = api.activeDisplays()
        guard active.count >= 2, active.contains(where: { $0.x == 0 && $0.y == 0 }) else { return false }
        return (try? store.withLock {
            var s = try store.loadStrict()
            let k = Self.key(active)
            if s.knownLayouts[k] == active { return false }
            s.knownLayouts[k] = active
            try store.save(s)
            return true
        }) ?? false
    }

    /// Przywraca zapisany układ dla bieżącego zestawu ekranów. Zwraca liczbę przestawionych ekranów.
    @discardableResult
    public func protect() throws -> Int {
        try store.withLock {
            let active = api.activeDisplays()
            guard active.count >= 2, let known = try store.loadStrict().knownLayouts[Self.key(active)] else { return 0 }
            var moves: [(id: UInt32, x: Int, y: Int)] = []
            for d in active {
                guard let k = known.first(where: { $0.uuid == d.uuid }) else { return 0 }
                if k.x != d.x || k.y != d.y { moves.append((d.id, k.x, k.y)) }
            }
            guard !moves.isEmpty else { return 0 }
            try api.setOrigins(moves, option: .forSession)
            return moves.count
        }
    }
}
