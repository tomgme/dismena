import Foundation

/// Czekanie na koniec operacji na monitorze przed zamknięciem programu (aktualizacja). Samo sprawdzenie
/// `canRestart()` przed pobraniem nie wystarcza: skrót może uruchomić przełączenie monitora w trakcie pobierania
/// i odmontowywania obrazu, a `terminate` przerwałby preset po zmianie wejścia DDC, zanim zostanie cofnięty.
public enum RestartGate {
    /// true = `isIdle` zwróciło true w ciągu `timeout`; false = operacja nadal trwa.
    /// Wołający po `true` powinien jeszcze raz sprawdzić stan w tym samym kroku, w którym zamyka program (bez `await` pomiędzy).
    public static func waitUntilIdle(timeout: TimeInterval, interval: TimeInterval = 0.5,
                                     isIdle: () -> Bool,
                                     sleep: (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }) async -> Bool {
        var waited: TimeInterval = 0
        while !isIdle() {
            if waited >= timeout { return false }
            await sleep(interval)
            waited += interval
        }
        return true
    }
}
