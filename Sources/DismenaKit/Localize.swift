import Foundation

// Teksty PL/DE/EN. Kluczem jest tekst polski; tłumaczenia są w i18n/strings.json, a build/make-app.sh robi z nich
// <język>.lproj/Localizable.strings w pakiecie .app. Język wybiera macOS albo użytkownik (`AppLanguage`);
// brak polskiego i niemieckiego = angielski.

public func L(_ text: String.LocalizationValue) -> String { String(localized: text, bundle: AppLanguage.bundle) }

/// Wartość wstawiana do tłumaczonego tekstu jako zwykły napis (klucz ma wtedy zawsze `%@`, a liczby nie dostają separatorów).
public func str(_ value: Any) -> String { "\(value)" }

/// Nazwa ekranu w Ustawieniach systemowych, na którym daje się zgodę AX. Od macOS 27 to nie "Dostępność": tam są tylko
/// czytniki ekranu i podobne programy.
public func axPermissionName() -> String {
    ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 ? L("Obejście ochrony systemowej i aplikacji") : L("Dostępność")
}

/// Język wybrany w Ustawieniach. Zapis w `AppleLanguages` programu, czyli tam, gdzie trzyma go macOS
/// (Język i region > Aplikacje), więc oba miejsca pokazują to samo. Zmiana działa od razu, także dla kolejnych uruchomień.
public enum AppLanguage {
    public static let names = [("pl", "Polski"), ("de", "Deutsch"), ("en", "English")]
    private static let key = "AppleLanguages"
    private static let lock = NSLock()
    private static var override: (code: String, bundle: Bundle)?

    /// nil = jak w systemie.
    public static func choice(_ d: UserDefaults = .standard, domain: String? = Bundle.main.bundleIdentifier) -> String? {
        let l = domain.flatMap { d.persistentDomain(forName: $0)?[key] as? [String] }?.first.map { String($0.prefix(2)) }
        return names.contains { $0.0 == l } ? l : nil
    }

    public static func choose(_ code: String?, _ d: UserDefaults = .standard) {
        if let code { d.set([code], forKey: key) } else { d.removeObject(forKey: key) }
        // Po usunięciu własnego wyboru `AppleLanguages` podaje języki systemu.
        let now = code ?? resolve(d.stringArray(forKey: key) ?? [])
        let b = Bundle.main.path(forResource: now, ofType: "lproj").flatMap(Bundle.init(path:))
        lock.lock(); override = b.map { (now, $0) }; lock.unlock()
    }

    static func resolve(_ preferred: [String]) -> String {
        // Jak macOS: pierwszy język z listy, który program zna; żaden = angielski.
        preferred.map { String($0.prefix(2)) }.first { p in names.contains { $0.0 == p } } ?? "en"
    }

    static var current: String? { lock.lock(); defer { lock.unlock() }; return override?.code }
    static var bundle: Bundle { lock.lock(); defer { lock.unlock() }; return override?.bundle ?? .main }
}

/// Język, w którym działa program: pl, de albo en.
public func appLanguage() -> String {
    if let l = AppLanguage.current { return l }
    let l = String((Bundle.main.preferredLocalizations.first ?? "en").prefix(2))
    return ["pl", "de", "en"].contains(l) ? l : "en"
}
