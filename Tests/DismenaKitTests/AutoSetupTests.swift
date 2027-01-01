import XCTest
@testable import DismenaKit

/// Obcy użytkownik: inne monitory, pusta konfiguracja.
final class AutoSetupTests: XCTestCase {
    let dell = DisplayRow(uuid: "AAAAAAAA-0000-0000-0000-000000000001", id: 7, name: "DELL U2723QE", active: true,
                          width: 2560, height: 1440, x: 0, y: 0, systemName: "DELL U2723QE")
    let eizo = DisplayRow(uuid: "AAAAAAAA-0000-0000-0000-000000000002", id: 8, name: "EV2785", active: true,
                          width: 2560, height: 1440, x: 2560, y: 0, systemName: "EV2785")
    let builtin = DisplayRow(uuid: "AAAAAAAA-0000-0000-0000-000000000003", id: 1, name: "Color LCD", active: true,
                             width: 1512, height: 982, x: 0, y: 1440, systemName: "Color LCD", isBuiltin: true)

    func testDefaultHasNoMonitors() throws {
        let c = DismenaConfig.default
        XCTAssertTrue(c.aliases.isEmpty && c.inputs.isEmpty && c.presets.isEmpty && c.hotkeys.isEmpty && c.monitorInputs.isEmpty)
        XCTAssertNoThrow(try c.validate())
        XCTAssertTrue(c.quickPresets(rows: []).isEmpty)
    }

    func testActionsFollowConnectedMonitors() {
        var c = DismenaConfig.default
        XCTAssertEqual(c.availablePresets(rows: [builtin, dell, eizo]).map { c.title($0, rows: [dell, eizo]) },
                       ["DELL U2723QE: odłącz/podłącz", "EV2785: odłącz/podłącz"])
        XCTAssertTrue(c.quickPresets(rows: [builtin, dell]).isEmpty)
        c.monitorInputs[dell.uuid] = MonitorInputs(mac: 15, pc: 17)
        XCTAssertEqual(c.quickPresets(rows: [builtin, dell, eizo]).map { c.title($0, rows: [dell, eizo]) },
                       ["DELL U2723QE: odłącz/podłącz", "DELL U2723QE na drugi komputer", "DELL U2723QE z powrotem na Maca"])
        XCTAssertTrue(c.quickPresets(rows: [builtin, eizo]).isEmpty)   // Dell odpięty = jego akcji nie ma
    }

    /// Bez zgody Dostępność panel ma tylko te akcje: także dla odłączonego monitora, a bez znanego wejścia Maca żadnej.
    func testReturnToMacNeedsOnlyKnownMacInput() {
        var c = DismenaConfig.default, off = dell
        off.active = false
        c.monitorInputs[dell.uuid] = MonitorInputs(mac: 15); c.monitorInputs[eizo.uuid] = MonitorInputs(pc: 17)
        XCTAssertEqual(c.returnPresets(rows: [builtin, off, eizo]), [AutoPreset.toMac.preset(uuid: dell.uuid)])
        XCTAssertEqual(c.returnPresets(rows: [dell]).count, 1)
    }

    func testLearnsMacInputPerMonitor() {
        var c = DismenaConfig.default
        XCTAssertEqual(c.needsMacInput(rows: [builtin, dell, eizo]), [dell.uuid, eizo.uuid])
        XCTAssertTrue(c.learnMacInputs([dell.uuid: 27, eizo.uuid: 0]))
        XCTAssertNil(c.inputs(for: dell.uuid).mac)                      // odczyt bez potwierdzenia to nie wejście Maca
        XCTAssertEqual(c.monitorInputs[dell.uuid]?.macDetected, 27)
        XCTAssertNil(c.monitorInputs[eizo.uuid]?.macDetected)           // 0 = brak odpowiedzi
        XCTAssertTrue(c.confirmMacInput(dell.uuid))                     // użytkownik potwierdza w Ustawieniach
        XCTAssertEqual(c.inputs(for: dell.uuid).mac, 27)
        XCTAssertFalse(c.learnMacInputs([dell.uuid: 17]))               // znane zostaje
        XCTAssertEqual(c.needsMacInput(rows: [dell, eizo]), [eizo.uuid])
        c.monitorInputs[eizo.uuid] = MonitorInputs(pc: 17)
        XCTAssertFalse(c.learnMacInputs([eizo.uuid: 17]))               // monitor pokazuje drugi komputer
    }

    func testHotkeySurvivesUnpluggedAndRenamedMonitor() throws {
        var c = DismenaConfig.default
        c.hotkeys = [HotkeyConfig(preset: AutoPreset.toggle.name(uuid: dell.uuid), key: "D", modifiers: ["control", "command"])]
        XCTAssertNoThrow(try c.validate())
        XCTAssertEqual(c.title(c.preset(named: c.hotkeys[0].preset)!, rows: []), "Monitor (niepodłączony): odłącz/podłącz")
        c.names[dell.uuid] = "Biurko"
        XCTAssertNoThrow(try c.validate())
        XCTAssertEqual(c.quickPresets(rows: [dell]).map { c.title($0, rows: [dell]) }, ["Biurko: odłącz/podłącz"])
        c.hotkeys[0].preset = "auto:toggle:nie-uuid"
        XCTAssertThrowsError(try c.validate())
    }

    func testValidateRejectsSameInputForBoth() {
        var c = DismenaConfig.default
        c.monitorInputs[dell.uuid] = MonitorInputs(mac: 17, pc: 17)
        XCTAssertThrowsError(try c.validate())
        c.monitorInputs[dell.uuid] = MonitorInputs(mac: 15, pc: 300)
        XCTAssertThrowsError(try c.validate())
    }

    /// Plik z wersji 0.5 zachowuje się tak samo, a wejścia nie przeciekają na inny monitor.
    func testMigrationKeepsOldBehaviour() throws {
        let c = DismenaConfig.fixture.migrated()
        XCTAssertNoThrow(try c.validate())
        XCTAssertTrue(c.presets.isEmpty)
        XCTAssertEqual(c.inputs(for: aoc.uuid), MonitorInputs(mac: 16, pc: 17))
        XCTAssertEqual(c.inputs(for: lg.uuid), MonitorInputs())
        XCTAssertEqual(c.hotkeys[0].preset, AutoPreset.toggle.name(uuid: aoc.uuid))
        let row = DisplayRow(uuid: aoc.uuid, alias: "aoc", id: 2, name: "U27G3X", active: true, width: 1, height: 1, x: 0, y: 0, systemName: "U27G3X")
        XCTAssertEqual(c.quickPresets(rows: [row]).map { c.title($0, rows: [row]) },
                       ["AOC: odłącz/podłącz", "AOC na drugi komputer", "AOC z powrotem na Maca"])
        XCTAssertEqual(c.migrated(), c)
    }

    /// stare nazwy presetów dalej działają w CLI (`dismena preset "<stara nazwa>"`).
    func testMigrationKeepsOldPresetNamesAsAliases() throws {
        let old = DismenaConfig.fixture
        let oldNames = old.presets.map(\.name)
        let c = old.migrated()
        XCTAssertTrue(c.presets.isEmpty)
        XCTAssertEqual(oldNames.count, 3)
        for n in oldNames {
            let p = try XCTUnwrap(c.preset(named: n), "preset \(n) zgubiony po migracji")
            // "on" z 0.5 w akcji "z powrotem na Maca" to teraz "ensure-on" (bez "on" na podłączonym monitorze).
            XCTAssertEqual(p.actions, old.presets.first { $0.name == n }!.actions.map {
                PresetAction(type: $0.type == "on" ? "ensure-on" : $0.type, display: aoc.uuid, input: $0.input?.lowercased())
            })
            XCTAssertNotNil(c.preset(named: n.uppercased()))
        }
        // alias przetrwa zapis i odczyt oraz powtórną migrację
        let again = try JSONDecoder().decode(DismenaConfig.self, from: JSONEncoder().encode(c)).migrated()
        XCTAssertEqual(again, c)
        XCTAssertNil(c.preset(named: "nie ma takiego"))
    }

    /// alias innego monitora nie jest przepisywany przed walidacją.
    func testSetAliasRefusesAliasOfOtherMonitorWithoutChange() throws {
        var c = DismenaConfig.default
        try c.setAlias("Biurko", forUUID: aoc.uuid)
        try c.setAlias("lewy", forUUID: lg.uuid)
        let before = c
        XCTAssertThrowsError(try c.setAlias("biurko", forUUID: lg.uuid))
        XCTAssertEqual(c, before)
        XCTAssertEqual(try c.resolveUUID("biurko"), aoc.uuid.uppercased())
        XCTAssertEqual(c.aliasName(forUUID: lg.uuid), "lewy")
    }

    func testSetAliasRenamesClearsAndAllowsSameValue() throws {
        var c = DismenaConfig.default
        try c.setAlias("a", forUUID: aoc.uuid)
        try c.setAlias("A", forUUID: aoc.uuid)       // ten sam monitor, ten sam alias
        try c.setAlias("b", forUUID: aoc.uuid)       // zmiana nazwy zdejmuje starą
        XCTAssertNil(c.aliases["a"]); XCTAssertEqual(c.aliases["b"], aoc.uuid)
        try c.setAlias("  ", forUUID: aoc.uuid)      // puste = usuń
        XCTAssertTrue(c.aliases.isEmpty)
        XCTAssertNoThrow(try c.validate())
    }

    func testMigrationKeepsCustomPresets() {
        var old = DismenaConfig.fixture
        old.presets.append(Preset(name: "Praca", actions: [PresetAction(type: "off", display: "lg"), PresetAction(type: "on", display: "aoc")]))
        XCTAssertEqual(old.migrated().presets.map(\.name), ["Praca"])
    }
}
