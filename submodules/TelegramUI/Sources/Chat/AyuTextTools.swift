import Foundation

enum AyuTextTools {
    private static let alphabet = Array("абвгдеёжзийклмнопрстуфхцчшщъыьэюяabcdefghijklmnopqrstuvwxyz")
    private static let codes = ("I l Il lI II ll IIl lIl IIll Ill lII lIlI IIlI IllI lIIl lll IIIl IlIl IIlIl lIIlI IllII IIIll lIll IIlII IlII llll IIlIIl llIl Illl lIIIl IlIll IIlIll IllIIl " +
        "Illll IIIII lIIII IlIII IIlIIlII IIIllI IlllI lIllI lllIl IIIlI lIIll IllIl IlIllI lIlII IIlIII IllIII lllII IIIlll IlIIl lIIIlI IllIIlI IIlIllI llIIlI IlllIl IIIlII lIllII").components(separatedBy: " ")
    private static let forward = Dictionary(uniqueKeysWithValues: zip(alphabet, codes))
    private static let reverse = Dictionary(uniqueKeysWithValues: zip(codes, alphabet.map { String($0) }))

    static func barcode(_ text: String, decode: Bool) -> String {
        var output = "", word = ""
        func flush() {
            guard let first = word.first else { return }
            defer { word = "" }
            if word.contains("://") || word.contains("@") || word.count > 1 && "/.#$".contains(first) || word.range(of: #"[\p{L}\d-]+\.[\p{L}]{2,}"#, options: .regularExpression) != nil {
                output += word
            } else if decode {
                let parts = word.components(separatedBy: "|")
                guard parts.contains(where: { reverse[$0] != nil || $0 == "¦¦" || $0 == "¦0" }) else { output += word; return }
                output += parts.map { reverse[$0] ?? ($0 == "¦¦" ? "|" : $0 == "¦0" ? "¦" : $0) }.joined()
            } else if !word.contains(where: { $0.lowercased().first.flatMap { forward[$0] } != nil || $0 == "|" || $0 == "¦" }) {
                output += word
            } else {
                output += word.map { c in
                    if c == "|" { return "¦¦" }
                    if c == "¦" { return "¦0" }
                    return c.lowercased().first.flatMap { forward[$0] } ?? String(c)
                }.joined(separator: "|")
            }
        }
        for char in text {
            if char.isWhitespace { flush(); output.append(char) } else { word.append(char) }
        }
        flush()
        return output
    }

    static func formula(_ input: String) -> String {
        let parts = input.components(separatedBy: "$$")
        return parts.enumerated().map { index, part in
            guard index % 2 != 0 else { return part }
            guard index + 1 < parts.count else { return "$$" + part }
            var text = part
            for (key, value) in ["alpha":"α", "beta":"β", "pi":"π", "sum":"∑", "int":"∫", "infty":"∞", "times":"×", "cdot":"·", "leq":"≤", "geq":"≥", "pm":"±", "theta":"θ", "Delta":"Δ"] {
                text = text.replacingOccurrences(of: "\\" + key, with: value)
            }
            if let regex = try? NSRegularExpression(pattern: #"([_^])(?:\{([+-]?[0-9]+)\}|([0-9]))"#) {
                let source = text as NSString
                let result = NSMutableString(string: text)
                for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
                    let glyphs = Array(source.substring(with: match.range(at: 1)) == "^" ? "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻" : "₀₁₂₃₄₅₆₇₈₉₊₋")
                    let digits = source.substring(with: match.range(at: match.range(at: 2).location == NSNotFound ? 3 : 2))
                    result.replaceCharacters(in: match.range, with: String(digits.map { glyphs[$0.wholeNumberValue ?? ($0 == "+" ? 10 : 11)] }))
                }
                text = result as String
            }
            for _ in 0..<8 {
                let previous = text
                for (pattern, replacement) in [(#"\\frac\{([^{}]*)\}\{([^{}]*)\}"#, "($1)⁄($2)"), (#"\\sqrt\{([^{}]*)\}"#, "√($1)")] {
                    text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
                }
                if text == previous { break }
            }
            return "\n" + text + "\n"
        }.joined()
    }

    static func isBarcode(_ word: String) -> Bool {
        let parts = word.components(separatedBy: "|")
        return parts.count > 1 && parts.contains { reverse[$0] != nil } && parts.allSatisfy {
            reverse[$0] != nil || $0 == "¦¦" || $0 == "¦0" || ($0.count == 1 && $0.first?.isLetter == false)
        }
    }

    static let tiktokPrefix = try? NSRegularExpression(pattern: #"(?i)(?:^|(?<=[\s(\[<«]))https?://(?:(?:vm|vt|www|m)\.)?tiktok\.com/"#)
    static let previewHosts = ["kktiktok.com", "tnktok.com", "tiktokfix.com"]

    static func previewLinks(_ input: String, proxy: Int) -> String {
        guard previewHosts.indices.contains(proxy), let tiktokPrefix else { return input }
        return tiktokPrefix.stringByReplacingMatches(in: input, range: NSRange(location: 0, length: input.utf16.count), withTemplate: "https://" + previewHosts[proxy] + "/")
    }

    static func translation(_ input: String, language: String) -> (language: String, text: String)? {
        let parts = input.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
        guard let first = parts.first else { return nil }
        let explicit = first.hasPrefix(":")
        let code = (explicit ? String(first.dropFirst()) : language).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard code.range(of: #"^[a-z]{2,3}(-[a-z]{2,4})?$"#, options: .regularExpression) != nil else { return nil }
        let text = (explicit ? String(input.drop(while: { $0.isWhitespace }).dropFirst(first.count)) : input).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : (code, text)
    }

    static func mention(_ text: String, range: NSRange) -> String? {
        guard let bounds = Range(range, in: text), text[bounds].first == "@", text[bounds].count > 1 else { return nil }
        return text[bounds].dropFirst().lowercased()
    }

    static func effect(_ text: String) -> String? {
        let routes = ["augh", "komaru", "lobster", "pipe", "relax", "saul", "xiaomi"]
        for token in text.split(whereSeparator: { $0.isWhitespace }) where token.first == "/" {
            let name = token.dropFirst().lowercased()
            if routes.contains(name) { return name }
        }
        return nil
    }

    static func svg(_ text: String) -> String? {
        guard let start = text.range(of: #"<svg(?=[\s>])"#, options: .regularExpression),
              let end = text.range(of: "</svg>", range: start.upperBound..<text.endIndex) else { return nil }
        let svg = String(text[start.lowerBound..<end.upperBound])
        guard svg.utf8.count <= 16384, !svg.contains("<!"),
              svg.range(of: #"(?i)href|<script|<foreignObject|url\s*\(\s*[^#]|@import"#, options: .regularExpression) == nil else { return nil }
        return svg
    }

    static func matchesID(_ query: String, in text: String) -> Bool {
        text.split(whereSeparator: { !$0.isNumber }).contains(Substring(query))
    }

    static func calculate(_ input: String, defaults: UserDefaults = .standard) -> Double? {
        guard input.utf8.count <= 128 else { return nil }
        guard input.range(of: #"[\d.]\s+[\d.]"#, options: .regularExpression) == nil else { return nil }
        let chars = Array(input.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/").replacingOccurrences(of: "−", with: "-").filter { !$0.isWhitespace })
        var cursor = 0
        func consume(_ c: Character) -> Bool {
            guard cursor < chars.count, chars[cursor] == c else { return false }
            cursor += 1
            return true
        }
        func term(_ precedence: Int) -> Double? {
            var value: Double
            if consume("+") {
                guard let n = term(3) else { return nil }
                value = n
            } else if consume("-") {
                guard let n = term(3) else { return nil }
                value = -n
            } else if consume("(") {
                guard let n = term(1), consume(")") else { return nil }
                value = n
            } else if cursor < chars.count, chars[cursor].isLetter {
                let begin = cursor
                while cursor < chars.count, chars[cursor].isLetter { cursor += 1 }
                let name = String(chars[begin..<cursor]).lowercased()
                if name == "pi" || name == "π" { value = .pi }
                else if name == "e" { value = exp(1.0) }
                else {
                    guard consume("("), let n = term(1), consume(")") else { return nil }
                    switch name {
                    case "sqrt": value = sqrt(n)
                    case "abs": value = abs(n)
                    case "ln": value = log(n)
                    case "log": value = log10(n)
                    case "sin": value = sin(n)
                    case "cos": value = cos(n)
                    case "tan": value = tan(n)
                    case "asin": value = asin(n)
                    case "acos": value = acos(n)
                    case "atan": value = atan(n)
                    case "exp": value = exp(n)
                    case "floor": value = floor(n)
                    case "ceil": value = ceil(n)
                    case "round": value = n.rounded()
                    default: return nil
                    }
                    guard value.isFinite else { return nil }
                }
            } else {
                let begin = cursor
                while cursor < chars.count, chars[cursor].isNumber || chars[cursor] == "." { cursor += 1 }
                guard let n = Double(String(chars[begin..<cursor])) else { return nil }
                value = n
            }
            if consume("!") {
                guard (0...170).contains(value), value.rounded() == value else { return nil }
                value = (1 ..< (Int(value) + 1)).reduce(1.0) { $0 * Double($1) }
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
        // Both draft entry points format a Double with up to 12 significant digits.
        let key = "ayu.plugin.runtime.shareui_advcalc"
        guard defaults.bool(forKey: key), let precision = defaults.object(forKey: key + ".precision") as? Int,
              (1..<12).contains(precision) else { return result }
        guard let rounded = Double(String(format: "%.*g", precision, result)), rounded.isFinite else { return nil }
        return rounded
    }
}
