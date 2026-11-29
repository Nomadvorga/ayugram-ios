import UIKit

/// A character span of a label's text: what a spanned `TextView.setText` carries besides the string.
struct AyuBridgeTextSpan {
    enum Kind: String { case foreground, background, underline, strikethrough, style, typeface, relativeSize = "relative_size", absoluteSize = "absolute_size" }
    let range: NSRange
    let kind: Kind
    let value: AyuBridgeValue
}

/// Ranges are UTF-16 units. Spans are applied in attachment order, so a later one wins, as on Android.
enum AyuBridgeTextSpans {
    /// One text container: the UTF-8 bytes of its text and its spans. The SDK checks the same two numbers.
    static let textByteLimit = 1_048_576
    static let spanLimit = 65_536

    /// A spanned text as the SDK sends it in `setText`: `{"$text", "spans": [[start, end, kind, value], ...]}`.
    /// Nil for any other value; a malformed one is refused.
    static func spanned(_ value: AyuBridgeValue) throws -> (text: String, spans: [AyuBridgeValue])? {
        guard let fields = value.object, fields["$text"] != nil else { return nil }
        guard Set(fields.keys) == ["$text", "spans"], let text = fields["$text"]?.string, let spans = fields["spans"]?.array else {
            throw AyuBridgeFailure("invalid_arguments", "Malformed spanned text")
        }
        guard text.utf8.count <= self.textByteLimit else { throw AyuBridgeFailure("resource_limit", "Text exceeds the limit of a text container") }
        guard spans.count <= self.spanLimit else { throw AyuBridgeFailure("resource_limit", "Too many spans for a text container") }
        let length = Int64((text as NSString).length)
        for span in spans {
            guard let items = span.array, items.count == 4, let start = items[0].integer, let end = items[1].integer, start >= 0, end > start, end <= length,
                  let name = items[2].string, let kind = AyuBridgeTextSpan.Kind(rawValue: name), self.accepts(items[3], for: kind) else {
                throw AyuBridgeFailure("invalid_arguments", "Malformed span of a spanned text")
            }
        }
        return (text, spans)
    }

    static func accepts(_ value: AyuBridgeValue, for kind: AyuBridgeTextSpan.Kind) -> Bool {
        switch kind {
        case .foreground, .background: return value.integer.map { (Int64(Int32.min)...Int64(Int32.max)).contains($0) } ?? false
        case .underline, .strikethrough: return value == .null
        case .style: return value.integer.map { (0...3).contains($0) } ?? false
        case .typeface: return value.string.map { $0.utf8.count <= 256 } ?? false
        case .relativeSize: return value.number.map { $0.isFinite && $0 > 0 && $0 <= 100 } ?? false
        case .absoluteSize: return value.integer.map { (1...4096).contains($0) } ?? false
        }
    }

    private static let kinds: [String: AyuBridgeTextSpan.Kind] = [
        "android.text.style.ForegroundColorSpan": .foreground, "android.text.style.BackgroundColorSpan": .background,
        "android.text.style.UnderlineSpan": .underline, "android.text.style.StrikethroughSpan": .strikethrough,
        "android.text.style.StyleSpan": .style, "android.text.style.TypefaceSpan": .typeface,
    ]
    private static let valueKeys: [AyuBridgeTextSpan.Kind: String] = [.foreground: "color", .background: "color", .style: "style", .typeface: "family"]

    /// `[start, end, kind, value]` of one span of a host Spannable; a class no label draws is refused.
    static func wire(className: String, state: [String: AyuBridgeValue], start: Int64, end: Int64) throws -> AyuBridgeValue {
        guard let kind = self.kinds[className] else { throw AyuBridgeFailure.unsupported("TextView.setText with a " + className) }
        return .array([.integer(start), .integer(end), .string(kind.rawValue), self.valueKeys[kind].flatMap { state[$0] } ?? .null])
    }

    static func parse(_ value: AyuBridgeValue?) -> [AyuBridgeTextSpan] {
        (value?.array ?? []).compactMap { item in
            guard let record = item.array, record.count == 4, let start = record[0].integer, let end = record[1].integer,
                  start >= 0, end > start, let name = record[2].string, let kind = AyuBridgeTextSpan.Kind(rawValue: name) else { return nil }
            return AyuBridgeTextSpan(range: NSRange(location: Int(start), length: Int(end - start)), kind: kind, value: record[3])
        }
    }

    static func apply(_ spans: [AyuBridgeTextSpan], to text: NSMutableAttributedString) {
        for span in spans {
            let range = NSIntersectionRange(span.range, NSRange(location: 0, length: text.length))
            guard range.length > 0 else { continue }
            switch span.kind {
            case .foreground: text.addAttribute(.foregroundColor, value: self.color(span.value.integer ?? 0), range: range)
            case .background: text.addAttribute(.backgroundColor, value: self.color(span.value.integer ?? 0), range: range)
            case .underline: text.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            case .strikethrough: text.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            case .style:
                // `StyleSpan` adds its bold and italic bits to the style the text already has.
                let style = span.value.integer ?? 0
                self.changeFonts(of: text, in: range) { font in
                    var traits = font.fontDescriptor.symbolicTraits
                    if style & 1 != 0 { traits.insert(.traitBold) }
                    if style & 2 != 0 { traits.insert(.traitItalic) }
                    return font.fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: font.pointSize) }
                }
            case .typeface:
                // Android answers its default typeface for a family it does not know.
                let design: UIFontDescriptor.SystemDesign
                switch span.value.string ?? "" {
                case "monospace", "serif-monospace": design = .monospaced
                case "serif": design = .serif
                default: design = .default
                }
                self.changeFonts(of: text, in: range) { font in font.fontDescriptor.withDesign(design).map { UIFont(descriptor: $0, size: font.pointSize) } }
            case .relativeSize:
                let factor = CGFloat(span.value.number ?? 1)
                self.changeFonts(of: text, in: range) { $0.withSize($0.pointSize * factor) }
            case .absoluteSize:
                // Pixels of the unit model, which are points.
                let size = CGFloat(span.value.integer ?? 0)
                self.changeFonts(of: text, in: range) { size > 0 ? $0.withSize(size) : nil }
            }
        }
    }

    private static func changeFonts(of text: NSMutableAttributedString, in range: NSRange, _ change: (UIFont) -> UIFont?) {
        var runs: [(NSRange, UIFont)] = []
        text.enumerateAttribute(.font, in: range) { value, run, _ in
            guard let font = value as? UIFont, let changed = change(font) else { return }
            runs.append((run, changed))
        }
        for (run, font) in runs { text.addAttribute(.font, value: font, range: run) }
    }

    private static func color(_ raw: Int64) -> UIColor {
        let bits = UInt32(truncatingIfNeeded: raw)
        return UIColor(red: CGFloat((bits >> 16) & 255) / 255, green: CGFloat((bits >> 8) & 255) / 255,
                       blue: CGFloat(bits & 255) / 255, alpha: CGFloat((bits >> 24) & 255) / 255)
    }
}
