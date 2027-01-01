import Foundation

// Teksty PL/DE/EN. Kluczem jest tekst polski; tłumaczenia są w i18n/strings.json, a build/make-app.sh robi z nich
// <język>.lproj/Localizable.strings w pakiecie .app. Język wybiera macOS; brak polskiego i niemieckiego = angielski.

public func L(_ text: String.LocalizationValue) -> String { String(localized: text, bundle: .main) }

/// Wartość wstawiana do tłumaczonego tekstu jako zwykły napis (klucz ma wtedy zawsze `%@`, a liczby nie dostają separatorów).
public func str(_ value: Any) -> String { "\(value)" }

/// Nazwa ekranu w Ustawieniach systemowych, na którym daje się zgodę AX. Od macOS 27 to nie "Dostępność": tam są tylko
/// czytniki ekranu i podobne programy.
public func axPermissionName() -> String {
    ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 ? L("Obejście ochrony systemowej i aplikacji") : L("Dostępność")
}

/// Język, w którym działa program: pl, de albo en.
public func appLanguage() -> String {
    let l = String((Bundle.main.preferredLocalizations.first ?? "en").prefix(2))
    return ["pl", "de", "en"].contains(l) ? l : "en"
}
