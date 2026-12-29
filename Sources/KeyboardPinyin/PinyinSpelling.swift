/// Alternate keyboard spellings share the dictionary index but keep their
/// original bytes for editing, literal commits, and user-defined shortcuts.
enum PinyinSpelling {
    private static func takesPlainU(after initial: UInt8) -> Bool {
        switch initial {
        case UInt8(ascii: "j"), UInt8(ascii: "q"), UInt8(ascii: "x"): true
        default: false
        }
    }

    static func lookupKey(_ typed: [UInt8], boundaries: UInt64 = 0) -> [UInt8] {
        // n and l distinguish u and ü. A separator between j/q/x and v
        // also prevents the two letters from forming one syllable.
        guard typed.contains(UInt8(ascii: "v")) else { return typed }
        var key = typed
        for i in typed.indices.dropFirst() where typed[i] == UInt8(ascii: "v") {
            if boundaries & (1 << i) == 0 && takesPlainU(after: typed[i - 1]) {
                key[i] = UInt8(ascii: "u")
            }
        }
        return key
    }

    /// Some accepted spellings leave Tab inactive in Apple Pinyin.
    static func allowsTone(_ spelling: String) -> Bool {
        let first = spelling.prefix { $0 != " " && $0 != "'" }
        if first.contains("v") {
            return first == "nv" || first == "lv" || first == "lve" || first == "nve"
        }
        return first != "nue"
    }
}
