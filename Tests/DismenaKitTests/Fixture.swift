import Foundation
@testable import DismenaKit

/// Przykładowa konfiguracja w formacie sprzed 0.6 (dwa monitory, wspólne wejścia). Tylko dane testowe.
extension DismenaConfig {
    static let aocUUID = "AAAAAAAA-1111-4111-8111-000000000001"
    static let lgUUID = "BBBBBBBB-2222-4222-8222-000000000002"
    static let toggleName = "AOC: odłącz/podłącz"
    static let toPCName = "AOC na komputer PC"
    static let toMacName = "AOC z powrotem na Maca"

    static var fixture: DismenaConfig {
        DismenaConfig(
            aliases: ["aoc": aocUUID, "lg": lgUUID],
            inputs: ["mac": 16, "tgpc": 17],
            presets: [
                Preset(name: toggleName, actions: [PresetAction(type: "smart-toggle", display: "aoc")]),
                Preset(name: toPCName, actions: [
                    PresetAction(type: "input", display: "aoc", input: "tgpc"),
                    PresetAction(type: "off", display: "aoc")]),
                Preset(name: toMacName, actions: [
                    PresetAction(type: "on", display: "aoc"),
                    PresetAction(type: "input", display: "aoc", input: "mac")]),
            ],
            hotkeys: [HotkeyConfig(preset: toggleName, key: "A", modifiers: ["control", "option", "command"])]
        )
    }
}
