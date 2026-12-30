import Carbon
import CoreGraphics

/// Key names -> what the keyboard sends. Letters and signs go through the
/// user's keyboard layout: on a French keyboard the key at "a" types "q", so
/// cmd+a must not become cmd+q.
enum Keys {
    struct Stroke { var code: CGKeyCode, flags: CGEventFlags = [] }

    static let modifiers: [String: CGEventFlags] = [
        "cmd": .maskCommand, "shift": .maskShift, "option": .maskAlternate, "control": .maskControl, "fn": .maskSecondaryFn,
    ]
    private static let named: [String: CGKeyCode] = [
        "return": 36, "tab": 48, "space": 49, "delete": 51, "escape": 53, "forwarddelete": 117, "home": 115, "end": 119, "pageup": 116,
        "pagedown": 121, "left": 123, "right": 124, "down": 125, "up": 126, "help": 114, "capslock": 57,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
        "volumeup": 72, "volumedown": 73, "mute": 74, "cmd": 55, "shift": 56, "option": 58, "control": 59, "fn": 63,
    ]
    private static let aliases = ["rightcmd": "cmd", "rightoption": "option", "rightcontrol": "control", "rightshift": "shift"]

    /// The one name used here, or nil when there is no such key.
    static func name(_ key: String) -> String? {
        let k = aliases[key.lowercased()] ?? key.lowercased()
        return named[k] != nil || k.count == 1 ? k : nil
    }

    /// How a key is written in a shortcut.
    static func shown(_ code: Int) -> String {
        if let sign = [36: "↩", 48: "⇥", 51: "⌫", 53: "⎋", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑"][code] { return sign }
        if let name = named.first(where: { $0.value == code })?.key { return name.capitalized }
        if lock.withLock({ layout.isEmpty }) { readLayout() }
        return lock.withLock { layout.first { $0.value.code == code && $0.value.flags.isEmpty }?.key.uppercased() } ?? "Key \(code)"
    }

    static func flags(_ keys: [String]) -> CGEventFlags { keys.reduce(into: []) { $0.formUnion(modifiers[$1] ?? []) } }

    static func stroke(_ key: String) -> Stroke? {
        if let code = named[key] { return Stroke(code: code) }
        return lock.withLock { layout[key] }
    }

    /// Lock, log out and Force Quit work even when sent to one app only, so
    /// they are never sent. The others are for macOS, not for the app.
    static func isSystem(_ keys: [String]) -> Bool {
        let set = Set(keys.filter { $0 != "fn" })
        let system: [Set<String>] = [
            ["control", "cmd", "q"], ["cmd", "shift", "q"], ["cmd", "option", "shift", "q"], ["cmd", "option", "escape"], ["cmd", "option", "shift", "escape"],
            ["cmd", "space"], ["cmd", "option", "space"], ["cmd", "tab"], ["cmd", "shift", "tab"], ["cmd", "option", "d"],
            ["cmd", "f5"], ["cmd", "option", "f5"], ["control", "f2"], ["control", "f3"], ["control", "f8"],
        ]
        return system.contains(set) || ["3", "4", "5"].contains { set.subtracting(["control"]) == ["cmd", "shift", $0] }
    }

    // MARK: the keyboard layout

    private static let lock = NSLock()
    private static var layout: [String: Stroke] = [:]

    /// Read when a task starts or goes on. macOS answers this on the main thread only.
    static func readLayout() {
        // A layout without Latin letters gets them from the one macOS uses for shortcuts.
        let sources = [TISCopyCurrentKeyboardLayoutInputSource(), TISCopyCurrentASCIICapableKeyboardLayoutInputSource()].compactMap { $0?.takeRetainedValue() }
        let table = sources.map(read).reduce(into: [:]) { all, one in all.merge(one) { first, _ in first } }
        lock.withLock { layout = table }
    }

    private static func read(_ source: TISInputSource) -> [String: Stroke] {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return [:] }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes in
            let keys = bytes.baseAddress!.assumingMemoryBound(to: UCKeyboardLayout.self)
            return table { code, modifiers in
                var dead: UInt32 = 0, length = 0, letters = [UniChar](repeating: 0, count: 4)
                let error = UCKeyTranslate(keys, code, UInt16(kUCKeyActionDown), modifiers, UInt32(LMGetKbdType()),
                                           OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &letters)
                return error == noErr && length == 1 ? String(utf16CodeUnits: letters, count: 1) : nil
            }
        }
    }

    /// The plain key first, then with Shift and Option; the number pad last,
    /// so that its "=" does not win from Shift+0.
    static func table(_ types: (UInt16, UInt32) -> String?) -> [String: Stroke] {
        var out: [String: Stroke] = [:]
        for codes in [Array(0...50) + [93, 94], Array(65..<128)] as [[UInt16]] {
            for (modifiers, flags) in [(0, []), (shiftKey, .maskShift), (optionKey, .maskAlternate), (shiftKey | optionKey, [.maskShift, .maskAlternate])] as [(Int, CGEventFlags)] {
                for code in codes {
                    guard let s = types(code, UInt32(modifiers >> 8))?.lowercased(), s.count == 1, s.unicodeScalars.first!.value >= 0x20, out[s] == nil else { continue }
                    out[s] = Stroke(code: code, flags: flags)
                }
            }
        }
        return out
    }
}
