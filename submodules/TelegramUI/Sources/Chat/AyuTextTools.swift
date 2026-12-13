import Foundation

enum AyuTextTools {
    private static let alphabet = Array("абвгдеёжзийклмнопрстуфхцчшщъыьэюяabcdefghijklmnopqrstuvwxyz")
    private static let codes = ("I l Il lI II ll IIl lIl IIll Ill lII lIlI IIlI IllI lIIl lll IIIl IlIl IIlIl lIIlI IllII IIIll lIll IIlII IlII llll IIlIIl llIl Illl lIIIl IlIll IIlIll IllIIl " +
        "Illll IIIII lIIII IlIII IIlIIlII IIIllI IlllI lIllI lllIl IIIlI lIIll IllIl IlIllI lIlII IIlIII IllIII lllII IIIlll IlIIl lIIIlI IllIIlI IIlIllI llIIlI IlllIl IIIlII lIllII").components(separatedBy: " ")
    private static let forward = Dictionary(uniqueKeysWithValues: zip(alphabet, codes))
    private static let reverse = Dictionary(uniqueKeysWithValues: zip(codes, alphabet.map { String($0) }))

    static func barcode(_ text: String, decode: Bool) -> String {
        text.components(separatedBy: " ").map { word in
            if word.count > 1, let first = word.first, "/@.".contains(first) { return word }
            if decode { return word.components(separatedBy: "|").map { reverse[$0] ?? $0 }.joined() }
            return word.map { c in c.lowercased().first.flatMap { forward[$0] } ?? String(c) }.joined(separator: "|")
        }.joined(separator: " ")
    }

    static func formula(_ input: String) -> String {
        input.components(separatedBy: "$$").enumerated().map { index, part in
            guard index % 2 != 0 else { return part }
            var text = part
            for (pattern, replacement) in [(#"\\frac\{([^{}]*)\}\{([^{}]*)\}"#, "($1)⁄($2)"), (#"\\sqrt\{([^{}]*)\}"#, "√($1)")] {
                text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
            }
            for (key, value) in ["alpha":"α", "beta":"β", "pi":"π", "sum":"∑", "int":"∫", "infty":"∞", "times":"×", "cdot":"·", "leq":"≤", "geq":"≥", "pm":"±", "theta":"θ", "Delta":"Δ"] {
                text = text.replacingOccurrences(of: "\\" + key, with: value)
            }
            for (number, glyph) in "⁰¹²³⁴⁵⁶⁷⁸⁹".enumerated() {
                text = text.replacingOccurrences(of: "^\(number)", with: String(glyph)).replacingOccurrences(of: "^{\(number)}", with: String(glyph))
            }
            return "\n" + text + "\n"
        }.joined()
    }

    static func tiktok(_ input: String, host: String) -> String {
        input.replacingOccurrences(of: #"(?i)(?<![\w./])https?://(?:(?:vm|vt|www|m)\.)?tiktok\.com/"#, with: "https://" + host + "/", options: .regularExpression)
    }

    static func calculate(_ input: String) -> Double? {
        guard input.utf8.count <= 128 else { return nil }
        let chars = Array(input.replacingOccurrences(of: ",", with: ".").filter { !$0.isWhitespace })
        var cursor = 0
        func consume(_ c: Character) -> Bool {
            guard cursor < chars.count, chars[cursor] == c else { return false }
            cursor += 1
            return true
        }
        func term(_ precedence: Int) -> Double? {
            var value: Double
            if consume("-") {
                guard let n = term(3) else { return nil }
                value = -n
            } else if consume("(") {
                guard let n = term(1), consume(")") else { return nil }
                value = n
            } else {
                let begin = cursor
                while cursor < chars.count, chars[cursor].isNumber || chars[cursor] == "." { cursor += 1 }
                guard let n = Double(String(chars[begin..<cursor])) else { return nil }
                value = n
            }
            if consume("%") { value /= 100 }
            while cursor < chars.count {
                let op = chars[cursor]
                let level = op == "^" ? 3 : "*/".contains(op) ? 2 : "+-".contains(op) ? 1 : 0
                if level < precedence { break }
                cursor += 1
                guard let rhs = term(op == "^" ? level : level + 1) else { return nil }
                switch op {
                case "+": value += rhs
                case "-": value -= rhs
                case "*": value *= rhs
                case "/": value /= rhs
                default: value = pow(value, rhs)
                }
                if !value.isFinite { return nil }
            }
            return value
        }
        guard let result = term(1), cursor == chars.count, result.isFinite else { return nil }
        return result
    }
}
