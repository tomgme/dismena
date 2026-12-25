import XCTest
@testable import DismenaKit

final class DDCMatchingTests: XCTestCase {
    // PnP: "AOC" = 0x05E3, "GSM" (LG) = 0x1E6D
    let aoc: UInt16 = 0x05E3, lg: UInt16 = 0x1E6D

    func edidBytes(vendor: UInt16, product: UInt16, serial: UInt32, name: String? = nil, serialStr: String? = nil) -> [UInt8] {
        var d = [UInt8](repeating: 0, count: 128)
        d.replaceSubrange(1...6, with: [UInt8](repeating: 0xFF, count: 6))
        d[8] = UInt8(vendor >> 8); d[9] = UInt8(vendor & 0xFF)
        d[10] = UInt8(product & 0xFF); d[11] = UInt8(product >> 8)
        for i in 0..<4 { d[12 + i] = UInt8((serial >> (8 * UInt32(i))) & 0xFF) }
        func desc(_ off: Int, tag: UInt8, _ text: String) {
            d[off + 3] = tag
            var t = Array(text.utf8.prefix(13)); if t.count < 13 { t.append(0x0A); t += [UInt8](repeating: 0x20, count: 13 - t.count) }
            d.replaceSubrange((off + 5)..<(off + 18), with: t)
        }
        if let name { desc(54, tag: 0xFC, name) }
        if let serialStr { desc(72, tag: 0xFF, serialStr) }
        d[127] = UInt8((256 - d[0..<127].reduce(0) { ($0 + Int($1)) & 0xFF }) & 0xFF)   // suma kontrolna bloku
        return d
    }

    /// Skrót: ekran + (n-1) innych ekranów zewnętrznych o innym vendorze.
    func m(_ d: DisplayIdentity, _ s: [ServiceInfo], count n: Int) -> MatchOutcome {
        let others = (1..<max(n, 1)).map { DisplayIdentity(uuid: "O\($0)", vendor: 0xFFFF, model: UInt32($0), serial: 0) }
        return DDCMatcher.match(display: d, services: s, externalDisplays: [d] + others)
    }

    func svc(_ i: Int, _ vendor: UInt16, _ product: UInt16, _ serial: UInt32, loc: String = "External") -> ServiceInfo {
        ServiceInfo(path: "dispext\(i)", location: loc, edid: EDIDInfo(vendor: vendor, product: product, serial: serial))
    }

    func disp(_ uuid: String, _ v: UInt16, _ p: UInt16, _ s: UInt32) -> DisplayIdentity {
        DisplayIdentity(uuid: uuid, vendor: UInt32(v), model: UInt32(p), serial: s)
    }

    func testEDIDParse() {
        let e = EDIDInfo.parse(edidBytes(vendor: aoc, product: 0x2711, serial: 0x0102_0304, name: "U27G3X", serialStr: "AB12CD3EF4567"))
        XCTAssertEqual(e?.vendor, aoc)
        XCTAssertEqual(e?.vendorCode, "AOC")
        XCTAssertEqual(e?.product, 0x2711)
        XCTAssertEqual(e?.serial, 0x0102_0304)
        XCTAssertEqual(e?.name, "U27G3X")
        XCTAssertEqual(e?.serialString, "AB12CD3EF4567")
        XCTAssertNil(EDIDInfo.parse([UInt8](repeating: 0, count: 128)))   // zły nagłówek
        XCTAssertNil(EDIDInfo.parse([0, 255]))                              // za krótki
        XCTAssertEqual(EDIDInfo.pnpCode(lg), "GSM")
    }

    func testTwoMonitorsDifferentVendor() {
        // kolejność usług odwrotna niż ekranów: dopasowanie po EDID, nie po kolejności
        let s = [svc(0, aoc, 0x2711, 111), svc(1, lg, 0x5BBF, 222)]
        XCTAssertEqual(m(disp("LG", lg, 0x5BBF, 222), s, count: 2), .matched(1))
        XCTAssertEqual(m(disp("AOC", aoc, 0x2711, 111), s, count: 2), .matched(0))
    }

    func testSameVendorDifferentModel() {
        let s = [svc(0, aoc, 0x2711, 0), svc(1, aoc, 0x2712, 0)]
        XCTAssertEqual(m(disp("B", aoc, 0x2712, 0), s, count: 2), .matched(1))
    }

    func testSameVendorSameModelResolvedBySerial() {
        let s = [svc(0, aoc, 0x2711, 500), svc(1, aoc, 0x2711, 600)]
        XCTAssertEqual(m(disp("A", aoc, 0x2711, 600), s, count: 2), .matched(1))
        XCTAssertEqual(m(disp("B", aoc, 0x2711, 500), s, count: 2), .matched(0))
        // serial nieznany żadnej usłudze
        XCTAssertNotNil(m(disp("C", aoc, 0x2711, 700), s, count: 2).reason)
    }

    func testNoSerialAmbiguousRefuses() {
        let s = [svc(0, aoc, 0x2711, 0), svc(1, aoc, 0x2711, 0)]
        let o = m(disp("A", aoc, 0x2711, 0), s, count: 2)
        XCTAssertNil(o.index)
        XCTAssertNotNil(o.reason)
        // ekran z serialem, usługi bez serialu (EDID serial 0) - też odmowa
        XCTAssertNil(m(disp("A", aoc, 0x2711, 9), s, count: 2).index)
    }

    func testSingleMatchSerialConflictRefuses() {
        let s = [svc(0, aoc, 0x2711, 500)]
        XCTAssertNil(m(disp("A", aoc, 0x2711, 501), s, count: 1).index)
        // serial 0 po jednej ze stron nie jest konfliktem
        XCTAssertEqual(m(disp("A", aoc, 0x2711, 0), s, count: 1), .matched(0))
    }

    func testEmbeddedServiceIgnored() {
        let s = [svc(0, aoc, 0x2711, 1, loc: "Embedded")]
        XCTAssertNil(m(disp("A", aoc, 0x2711, 1), s, count: 1).index)
    }

    func testAttributesFallbackWhenEDIDMissing() {
        let a = ServiceInfo(path: "x", location: "External",
                            attrs: DisplayAttrs(legacyManufacturerID: UInt64(aoc), productID: 0x2711, alphanumericSerial: "AN1", productName: "U27G3X"))
        let b = ServiceInfo(path: "y", location: "External",
                            attrs: DisplayAttrs(legacyManufacturerID: UInt64(lg), productID: 0x5BBF))
        XCTAssertEqual(m(disp("A", aoc, 0x2711, 0), [b, a], count: 2), .matched(1))
    }

    func testUUIDFallbackAndNoInfo() {
        let u = ServiceInfo(path: "x", location: "External", edidUUID: "05E3-1127-0000")
        XCTAssertEqual(m(disp("A", aoc, 0x2711, 0), [u], count: 1), .matched(0))
        // usługa bez żadnej tożsamości: tylko gdy jedyna i jedyny ekran
        let n = ServiceInfo(path: "n", location: "External")
        XCTAssertEqual(m(disp("A", aoc, 1, 0), [n], count: 1), .matched(0))
        XCTAssertNil(m(disp("A", aoc, 1, 0), [n], count: 2).index)
        XCTAssertNil(m(disp("A", aoc, 1, 0), [n, n], count: 2).index)
    }

    func testMismatchedIdentityIsNotFallback() {
        // jedyna usługa z EDID innego monitora = odmowa, nie zgadywanie
        let s = [svc(0, lg, 0x5BBF, 1)]
        XCTAssertNil(m(disp("A", aoc, 0x2711, 1), s, count: 1).index)
    }

    func testTwinsWithOneIdentifiedServiceRefuse() {
        // dwa identyczne ekrany bez serialu, jedna usługa z EDID, druga bez tożsamości: odmowa dla obu
        let a = disp("A", aoc, 0x2711, 0), b = disp("B", aoc, 0x2711, 0)
        let s = [svc(0, aoc, 0x2711, 0), ServiceInfo(path: "n", location: "External")]
        XCTAssertNil(DDCMatcher.match(display: a, services: s, externalDisplays: [a, b]).index)
        XCTAssertNil(DDCMatcher.match(display: b, services: s, externalDisplays: [a, b]).index)
    }

    func testPartialAttributesWithOtherVendorAreMismatch() {
        // znany producent LG, brak ProductID: nie wolno wziąć tej usługi dla ekranu AOC
        let n = ServiceInfo(path: "x", location: "External", attrs: DisplayAttrs(legacyManufacturerID: UInt64(lg)))
        XCTAssertNil(m(disp("A", aoc, 0x2711, 0), [n], count: 1).index)
        // ten sam producent, brak ProductID: tożsamość niepełna, jedyna usługa i jedyny ekran
        let same = ServiceInfo(path: "y", location: "External", attrs: DisplayAttrs(legacyManufacturerID: UInt64(aoc)))
        XCTAssertEqual(m(disp("A", aoc, 0x2711, 0), [same], count: 1), .matched(0))
        XCTAssertNil(m(disp("A", aoc, 0x2711, 0), [same], count: 2).index)
    }

    func testPartialAttributesProductOnlyMismatch() {
        let n = ServiceInfo(path: "x", location: "External", attrs: DisplayAttrs(productID: 0x5BBF))
        XCTAssertNil(m(disp("A", aoc, 0x2711, 0), [n], count: 1).index)
    }

    func testOversizedProductIDIsConflictNotUnknown() {
        let big = ServiceInfo(path: "x", location: "External", attrs: DisplayAttrs(productID: 0x1_0000_2711))
        XCTAssertNil(m(disp("A", aoc, 0x2711, 0), [big], count: 1).index)
    }

    func testOversizedLegacyManufacturerIDIsConflictNotTruncated() {
        // 0x105E3 nie może być obcięte do 0x05E3 (AOC)
        let big = ServiceInfo(path: "x", location: "External",
                              attrs: DisplayAttrs(legacyManufacturerID: 0x1_05E3, productID: 0x2711))
        XCTAssertNil(m(disp("A", 0x05E3, 0x2711, 0), [big], count: 1).index)
        let ok = ServiceInfo(path: "x", location: "External",
                             attrs: DisplayAttrs(legacyManufacturerID: 0x05E3, productID: 0x2711))
        XCTAssertEqual(m(disp("A", 0x05E3, 0x2711, 0), [ok], count: 1).index, 0)
    }

    func testReadableEDIDWithConflictingAttrsRefuses() {
        let e = EDIDInfo(vendor: aoc, product: 0x2711, serial: 0)
        let bigVendor = ServiceInfo(path: "x", location: "External", edid: e,
                                    attrs: DisplayAttrs(legacyManufacturerID: 0x1_05E3, productID: 0x2711))
        XCTAssertNil(m(disp("A", aoc, 0x2711, 0), [bigVendor], count: 1).index)
        let bigProduct = ServiceInfo(path: "x", location: "External", edid: e,
                                     attrs: DisplayAttrs(legacyManufacturerID: UInt64(aoc), productID: 0x1_0000_2711))
        XCTAssertNil(m(disp("A", aoc, 0x2711, 0), [bigProduct], count: 1).index)
    }

    func testConflictingEDIDUUIDRefuses() {
        let e = EDIDInfo(vendor: aoc, product: 0x2711, serial: 0)
        // UUID innego modelu przy zgodnym EDID
        let bad = ServiceInfo(path: "x", location: "External", edid: e, edidUUID: "05E3-5BBF-0000")
        XCTAssertNil(m(disp("A", aoc, 0x2711, 0), [bad], count: 1).index)
        let good = ServiceInfo(path: "x", location: "External", edid: e, edidUUID: "05E3-1127-0000")
        XCTAssertEqual(m(disp("A", aoc, 0x2711, 0), [good], count: 1).index, 0)
    }

    func testTargetMissingFromListRefusesEvenWithIdentity() {
        // cel odłączony między enumeracjami, pozostały ekran tego samego modelu bez serialu
        let s = ServiceInfo(path: "x", location: "External", edid: EDIDInfo(vendor: aoc, product: 0x2711, serial: 0))
        let target = disp("GONE", aoc, 0x2711, 0), remaining = disp("LEFT", aoc, 0x2711, 0)
        XCTAssertNil(DDCMatcher.match(display: target, services: [s], externalDisplays: [remaining]).index)
    }

    func testConflictingTextSerialsRefuse() {
        let e = EDIDInfo(vendor: aoc, product: 0x2711, serial: 0, serialString: "AN1")
        let bad = ServiceInfo(path: "x", location: "External", edid: e,
                              attrs: DisplayAttrs(legacyManufacturerID: UInt64(aoc), productID: 0x2711, alphanumericSerial: "AN2"))
        XCTAssertNil(m(disp("A", aoc, 0x2711, 0), [bad], count: 1).index)
        let good = ServiceInfo(path: "x", location: "External", edid: e,
                               attrs: DisplayAttrs(legacyManufacturerID: UInt64(aoc), productID: 0x2711, alphanumericSerial: "AN1"))
        XCTAssertEqual(m(disp("A", aoc, 0x2711, 0), [good], count: 1).index, 0)
    }

    func testFallbackRequiresTargetInDisplayList() {
        let n = ServiceInfo(path: "x", location: "External")
        let target = disp("GONE", aoc, 0x2711, 0), other = disp("OTHER", lg, 0x5BBF, 0)
        XCTAssertNil(DDCMatcher.match(display: target, services: [n], externalDisplays: [other]).index)
        XCTAssertEqual(DDCMatcher.match(display: other, services: [n], externalDisplays: [other]).index, 0)
    }

    func testDisplaysWithSameSerialRefuse() {
        // dwa ekrany z tym samym niezerowym serialem, dwie usługi o tym vendor/model, jedna bez serialu
        let a = disp("A", aoc, 0x2711, 77), b = disp("B", aoc, 0x2711, 77)
        let s = [svc(0, aoc, 0x2711, 77), svc(1, aoc, 0x2711, 0)]
        XCTAssertNil(DDCMatcher.match(display: a, services: s, externalDisplays: [a, b]).index)
        XCTAssertNil(DDCMatcher.match(display: b, services: s, externalDisplays: [a, b]).index)
    }

    func testSleepingTwinCountsAsPeer() {
        // uśpiony bliźniak (jest w externalDisplays), jego usługa z modelem, druga usługa bez tożsamości
        let a = disp("A", aoc, 0x2711, 0), sleeping = disp("S", aoc, 0x2711, 0)
        let s = [svc(0, aoc, 0x2711, 0)]
        XCTAssertNil(DDCMatcher.match(display: a, services: s, externalDisplays: [a, sleeping]).index)
    }

    /// Regresja: dane z działającego zestawu: AOC U27G3X + LG UltraFine, dopasowanie działało.
    func testRealSetupFixtureMatchesBothMonitors() throws {
        let aocEDID = try XCTUnwrap(EDIDInfo.parse(edidBytes(vendor: 0x05E3, product: 0xB320, serial: 1234,
                                                              name: "U27G3X", serialStr: "00ABCDE001234")))
        let lgEDID = try XCTUnwrap(EDIDInfo.parse(edidBytes(vendor: 0x1E6D, product: 0x5BCB, serial: 567890,
                                                             name: "LG ULTRAFINE", serialStr: "000ABCDEF567")))
        XCTAssertEqual(aocEDID.vendorCode, "AOC")
        XCTAssertEqual(lgEDID.vendorCode, "GSM")
        let services = [ServiceInfo(path: "dispext0", location: "External", edid: aocEDID),
                        ServiceInfo(path: "dispext1", location: "External", edid: lgEDID)]
        let aocDisp = DisplayIdentity(uuid: "AAAAAAAA-1111-4111-8111-000000000001", vendor: 0x5E3, model: 0xB320, serial: 1234)
        let lgDisp = DisplayIdentity(uuid: "BBBBBBBB-2222-4222-8222-000000000002", vendor: 0x1E6D, model: 0x5BCB, serial: 567890)
        let all = [aocDisp, lgDisp]
        XCTAssertEqual(DDCMatcher.match(display: aocDisp, services: services, externalDisplays: all).index, 0)
        XCTAssertEqual(DDCMatcher.match(display: lgDisp, services: services, externalDisplays: all).index, 1)
        // format "EDID UUID": vendor BE, produkt LE (0xB320 -> "20B3")
        XCTAssertTrue(EDIDMatcher.matches(edidUUID: "05E3-20B3-0000", vendor: 0x5E3, model: 0xB320))
        XCTAssertTrue(EDIDMatcher.matches(edidUUID: "1E6D-CB5B-0000", vendor: 0x1E6D, model: 0x5BCB))
    }

    func testEDIDChecksumRequired() {
        var d = edidBytes(vendor: aoc, product: 0x2711, serial: 1)
        XCTAssertNotNil(EDIDInfo.parse(d))
        d[20] ^= 0x01   // uszkodzenie
        XCTAssertNil(EDIDInfo.parse(d))
    }

    func testReportWarnsAboutMissingTransport() {
        let s = ServiceInfo(path: "p", location: "External", edid: EDIDInfo(vendor: aoc, product: 1, serial: 1), hasTransport: false)
        let rep = DDCMatcher.report(displays: [disp("U", aoc, 1, 1)], services: [s]).joined(separator: "\n")
        XCTAssertTrue(rep.contains("nie zwróciło uchwytu"))
        XCTAssertTrue(rep.contains("brak uchwytu"))
    }

    func testReportListsServicesAndMatches() {
        var s0 = svc(0, aoc, 0x2711, 111)
        s0.edid?.name = "U27G3X"
        let rep = DDCMatcher.report(displays: [disp("UUID-A", aoc, 0x2711, 111), disp("UUID-X", lg, 0x1, 5)],
                                    services: [s0, ServiceInfo(path: "emb", location: "Embedded")]).joined(separator: "\n")
        XCTAssertTrue(rep.contains("vendor=AOC"))
        XCTAssertTrue(rep.contains("name=U27G3X"))
        XCTAssertTrue(rep.contains("Location=Embedded"))
        XCTAssertTrue(rep.contains("UUID-A vendor=0x5e3 model=0x2711 serial=111 -> usługa [0]"))
        XCTAssertTrue(rep.contains("UUID-X vendor=0x1e6d model=0x1 serial=5 -> BRAK:"))
    }
}
