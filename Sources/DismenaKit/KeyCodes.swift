import Foundation
import Carbon.HIToolbox

public enum KeyCodes {
    private static let map: [String: UInt32] = [
        "A": 0, "S": 1, "D": 2, "F": 3, "H": 4, "G": 5, "Z": 6, "X": 7, "C": 8, "V": 9, "B": 11,
        "Q": 12, "W": 13, "E": 14, "R": 15, "Y": 16, "T": 17, "1": 18, "2": 19, "3": 20, "4": 21,
        "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29, "O": 31, "U": 32, "I": 34, "P": 35,
        "L": 37, "J": 38, "K": 40, "N": 45, "M": 46,
    ]
    public static func keyCode(_ key: String) -> UInt32? { map[key.uppercased()] }

    public static func carbonModifiers(_ names: [String]) -> UInt32? {
        var m: UInt32 = 0
        for n in names {
            switch n.lowercased() {
            case "command", "cmd": m |= UInt32(cmdKey)
            case "option", "alt": m |= UInt32(optionKey)
            case "control", "ctrl": m |= UInt32(controlKey)
            case "shift": m |= UInt32(shiftKey)
            default: return nil
            }
        }
        return m
    }
}
