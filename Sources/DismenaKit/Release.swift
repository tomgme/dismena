import Foundation

// Wersje, opis zmian i kanał aktualizacji (standard aplikacji pkt 5-6). Część bez AppKit, żeby dało się ją testować.

public enum Release {
    /// "0.10.1" > "0.9.3": porównanie liczbowe składników.
    public static func newer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    public struct Latest: Decodable, Equatable, Sendable {
        public let version: String
        public let url: URL
        public let sha256: String
    }

    /// Plik kanału: tylko https z naszej domeny.
    public static func latest(_ data: Data) throws -> Latest {
        let l = try JSONDecoder().decode(Latest.self, from: data)
        guard l.url.scheme == "https", l.url.host == "dismena.gmerek.at" else {
            throw DismenaError.badConfig(L("kanał aktualizacji wskazuje obcy adres"))
        }
        return l
    }

    public struct Notes: Identifiable, Equatable {
        public let version: String, date: String, items: [String]
        public var id: String { version }
    }

    /// Wszystkie changelog/*.json, najnowsze na górze.
    public static func notes(dir: URL?, lang: String) -> [Notes] {
        let files = dir.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { u in
            guard let d = try? Data(contentsOf: u), let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return nil }
            return Notes(version: u.deletingPathExtension().lastPathComponent, date: j["date"] as? String ?? "",
                         items: (j[lang] as? [String]) ?? (j["en"] as? [String]) ?? [])
        }
        .sorted { newer($0.version, than: $1.version) }
    }

    /// Pierwsze uruchomienie po aktualizacji. Świeża instalacja tylko zapamiętuje wersję; użytkownika wersji,
    /// które jeszcze tego nie zapisywały, poznajemy po istniejącym zapisie programu (`usedBefore`).
    public static func shouldShowNotes(current: String, notes: [Notes], usedBefore: Bool, defaults: UserDefaults) -> Bool {
        let seen = defaults.string(forKey: "lastSeenVersion") ?? (usedBefore ? "0" : nil)
        defaults.set(current, forKey: "lastSeenVersion")
        guard let seen else { return false }
        return newer(current, than: seen) && notes.contains { $0.version == current }
    }
}
