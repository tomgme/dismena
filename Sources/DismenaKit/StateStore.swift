import Foundation

/// Wyłączność między procesami (aplikacja i CLI `dismena`). W aplikacji: `StateStore` (flock obok state.json).
public protocol InterProcessLock: AnyObject {
    func withLock<T>(_ body: () throws -> T) throws -> T
}

public final class StateStore: InterProcessLock {
    public let url: URL

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dismena", isDirectory: true)
    }

    public init(url: URL = StateStore.defaultDirectory.appendingPathComponent("state.json")) {
        self.url = url
    }

    /// Do odczytu "na oko" (lista, menu): uszkodzony plik = pusty stan.
    public func load() -> DismenaState {
        (try? loadStrict()) ?? DismenaState()
    }

    /// Do operacji zmieniających stan: brak pliku = pusty stan, ale plik uszkodzony = błąd,
    /// żeby kolejny zapis nie skasował zapamiętanych ID wyłączonych ekranów.
    public func loadStrict() throws -> DismenaState {
        guard FileManager.default.fileExists(atPath: url.path) else { return DismenaState() }
        let data = try Data(contentsOf: url)
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        do { return try dec.decode(DismenaState.self, from: data) }
        catch { throw DismenaError.badConfig(L("uszkodzony \(str(url.path)): \(str(error))")) }
    }

    public func save(_ state: DismenaState) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(state).write(to: url, options: .atomic)
    }

    private let threadLock = NSRecursiveLock()
    private var depth = 0
    private var lockFD: Int32 = -1

    /// Wyłączność między wątkami i procesami (CLI + aplikacja): flock na pliku obok state.json.
    /// Re-entrantna (preset trzyma blokadę, a off/on wewnątrz wchodzą ponownie bez zakleszczenia).
    public func withLock<T>(_ body: () throws -> T) throws -> T {
        threadLock.lock()
        defer { threadLock.unlock() }
        if depth == 0 {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let fd = open(url.path + ".lock", O_CREAT | O_RDWR, 0o600)
            guard fd >= 0 else { throw DismenaError.badConfig(L("nie można otworzyć pliku blokady")) }
            guard flock(fd, LOCK_EX) == 0 else { close(fd); throw DismenaError.badConfig(L("flock nieudany")) }
            lockFD = fd
        }
        depth += 1
        defer {
            depth -= 1
            if depth == 0 { flock(lockFD, LOCK_UN); close(lockFD); lockFD = -1 }
        }
        return try body()
    }
}
