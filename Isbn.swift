import Foundation

/// 书号规范化与分段规则，与安卓端 Isbn.kt / 电脑端保持一致
enum Isbn {
    static func clean(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "")
            .uppercased()
        guard cleaned.count == 10 || cleaned.count == 13 else { return nil }
        let prefixChars = cleaned.dropLast()
        guard prefixChars.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        guard let last = cleaned.last, (last.isASCII && last.isNumber) || last == "X" else { return nil }
        return cleaned
    }

    static func isbn10To13(_ s10: String) -> String {
        guard s10.count == 10 else { return s10 }
        let core = "978" + String(s10.prefix(9))
        var sum = 0
        for (idx, ch) in core.enumerated() {
            let d = Int(String(ch)) ?? 0
            sum += d * (idx % 2 == 0 ? 1 : 3)
        }
        let chk = (10 - sum % 10) % 10
        return core + String(chk)
    }

    static func isbn13To10(_ s13: String) -> String? {
        guard s13.count == 13, s13.hasPrefix("978") else { return nil }
        let start = s13.index(s13.startIndex, offsetBy: 3)
        let end = s13.index(s13.startIndex, offsetBy: 12)
        let core = String(s13[start..<end])
        guard core.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        var total = 0
        for (idx, ch) in core.enumerated() {
            let d = Int(String(ch)) ?? 0
            total += (10 - idx) * d
        }
        let chk = (11 - total % 11) % 11
        return core + (chk == 10 ? "X" : String(chk))
    }

    static func canon(_ raw: String) -> String {
        let s = clean(raw) ?? raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return s.count == 10 ? isbn10To13(s) : s
    }

    static func forms(_ raw: String) -> Set<String> {
        let s = clean(raw) ?? raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        var out = Set<String>()
        if !s.isEmpty { out.insert(s) }
        if s.count == 10 {
            out.insert(isbn10To13(s))
        } else if s.count == 13 && s.hasPrefix("978") {
            if let s10 = isbn13To10(s) { out.insert(s10) }
        }
        return out
    }

    /// 13 位 ISBN -> 带连字符写法（文津搜索要求）
    static func hyphen(_ isbn13: String) -> String {
        let s = isbn13.replacingOccurrences(of: "-", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.count == 13, s.allSatisfy({ $0.isASCII && $0.isNumber }) else { return "" }
        let chars = Array(s)
        let d = chars[4]
        let pl: Int
        switch d {
        case "0": pl = 2
        case "1"..."4": pl = 3
        case "5"..."7": pl = 4
        case "8": pl = 5
        default: pl = 6
        }
        let p1 = String(chars[0..<3])
        let p2 = String(chars[3])
        let p3 = String(chars[4..<(4 + pl)])
        let p4 = String(chars[(4 + pl)..<12])
        let p5 = String(chars[12])
        return "\(p1)-\(p2)-\(p3)-\(p4)-\(p5)"
    }
}
