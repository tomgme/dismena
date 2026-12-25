import XCTest
@testable import DismenaKit

final class ReleaseTests: XCTestCase {
    func testVersionOrder() {
        XCTAssertTrue(Release.newer("0.10.1", than: "0.9.3"))
        XCTAssertTrue(Release.newer("1.0", than: "0.9.9"))
        XCTAssertFalse(Release.newer("0.6.0", than: "0.6"))
        XCTAssertFalse(Release.newer("0.5.1", than: "0.6.0"))
    }

    func testFeedOnlyFromOwnDomainOverHTTPS() throws {
        func feed(_ u: String) -> Data { Data(#"{"version":"0.7.0","url":"\#(u)","sha256":"ab"}"#.utf8) }
        XCTAssertEqual(try Release.latest(feed("https://dismena.gmerek.at/download/dismena-0.7.0.dmg")).version, "0.7.0")
        for bad in ["http://dismena.gmerek.at/a.dmg", "https://dismena.gmerek.at.evil.example/a.dmg", "file:///tmp/a.dmg"] {
            XCTAssertThrowsError(try Release.latest(feed(bad)), bad)
        }
        XCTAssertThrowsError(try Release.latest(Data("{}".utf8)))
    }

    func testNotesShownOnceAfterUpdateOnly() {
        let d = UserDefaults(suiteName: "dismena-test-\(UUID().uuidString)")!
        let n = [Release.Notes(version: "0.6.0", date: "", items: ["x"])]
        XCTAssertFalse(Release.shouldShowNotes(current: "0.6.0", notes: n, usedBefore: false, defaults: d))   // świeża instalacja
        d.removeObject(forKey: "lastSeenVersion")
        XCTAssertTrue(Release.shouldShowNotes(current: "0.6.0", notes: n, usedBefore: true, defaults: d))     // z 0.5
        XCTAssertFalse(Release.shouldShowNotes(current: "0.6.0", notes: n, usedBefore: true, defaults: d))    // drugi raz już nie
    }

    func testChangelogFilesHaveThreeLanguages() {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("changelog")
        for l in ["pl", "de", "en"] {
            let n = Release.notes(dir: dir, lang: l)
            XCTAssertGreaterThanOrEqual(n.count, 3)
            XCTAssertTrue(n.allSatisfy { !$0.items.isEmpty && !$0.date.isEmpty }, l)
            XCTAssertEqual(n.map(\.version), n.map(\.version).sorted { Release.newer($0, than: $1) })
        }
    }
}

/// aktualizacja nie zamyka programu w trakcie operacji na monitorze.
final class RestartGateTests: XCTestCase {
    func testWaitsUntilBusyOperationFinishes() async {
        var polls = 0
        var slept: [TimeInterval] = []
        let ok = await RestartGate.waitUntilIdle(timeout: 10, interval: 1, isIdle: { polls += 1; return polls > 3 }, sleep: { slept.append($0) })
        XCTAssertTrue(ok)
        XCTAssertEqual(slept.count, 3)
    }

    func testGivesUpAfterTimeoutWhileStillBusy() async {
        var slept = 0
        let ok = await RestartGate.waitUntilIdle(timeout: 5, interval: 1, isIdle: { false }, sleep: { _ in slept += 1 })
        XCTAssertFalse(ok)
        XCTAssertEqual(slept, 5)
    }

    func testIdleReturnsImmediatelyWithoutSleeping() async {
        var slept = 0
        let ok = await RestartGate.waitUntilIdle(timeout: 5, isIdle: { true }, sleep: { _ in slept += 1 })
        XCTAssertTrue(ok); XCTAssertEqual(slept, 0)
    }
}
