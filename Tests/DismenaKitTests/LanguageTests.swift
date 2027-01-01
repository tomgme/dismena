import XCTest
@testable import DismenaKit

final class LanguageTests: XCTestCase {
    func testChoiceIsStoredWhereMacOSKeepsIt() {
        let name = "dismena-test-\(UUID().uuidString)", d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name); AppLanguage.choose(nil, d) }
        XCTAssertNil(AppLanguage.choice(d, domain: name))
        AppLanguage.choose("de", d)
        XCTAssertEqual(d.stringArray(forKey: "AppleLanguages"), ["de"])
        XCTAssertEqual(AppLanguage.choice(d, domain: name), "de")
        d.set(["pl-PL"], forKey: "AppleLanguages")   // zapis z Ustawień systemowych
        XCTAssertEqual(AppLanguage.choice(d, domain: name), "pl")
        AppLanguage.choose(nil, d)
        XCTAssertNil(AppLanguage.choice(d, domain: name))
    }

    func testSystemLanguageOrder() {
        XCTAssertEqual(AppLanguage.resolve(["fr-FR", "de-AT", "pl"]), "de")
        XCTAssertEqual(AppLanguage.resolve(["fr"]), "en")
        XCTAssertEqual(AppLanguage.resolve([]), "en")
    }
}
