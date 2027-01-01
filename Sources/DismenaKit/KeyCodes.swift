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

    private static let special: [UInt32: String] = [
        123: "←", 124: "→", 125: "↓", 126: "↑", 36: "↩", 76: "⌅", 51: "⌫", 117: "⌦", 48: "⇥", 53: "⎋",
        115: "↖", 119: "↘", 116: "⇞", 121: "⇟", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]

    /// Znak na klawiszu w bieżącym układzie klawiatury.
    public static func label(_ code: UInt32) -> String {
        if code == 49 { return L("Spacja") }
        if let s = special[code] { return s }
        guard let key = UInt16(exactly: code) else { return "#\(code)" }   // ręcznie wpisany w config.json
        if let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
           let raw = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) {
            let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
            var dead: UInt32 = 0, n = 0, buf = [UniChar](repeating: 0, count: 4)
            let st = data.withUnsafeBytes { b in
                UCKeyTranslate(b.bindMemory(to: UCKeyboardLayout.self).baseAddress!, key, UInt16(kUCKeyActionDisplay), 0,
                               UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, buf.count, &n, &buf)
            }
            let s = String(utf16CodeUnits: buf, count: n)
            if st == noErr, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return s == "ß" ? s : s.uppercased() }
        }
        return map.first { $0.value == code }?.key ?? "#\(code)"
    }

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
