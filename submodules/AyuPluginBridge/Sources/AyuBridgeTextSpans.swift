import UIKit

/// A character span of a label's text: what a spanned `TextView.setText` carries besides the string.
struct AyuBridgeTextSpan {
    enum Kind: String { case foreground, background, underline, strikethrough, style, typeface }
    let range: NSRange
    let kind: Kind
    let value: AyuBridgeValue
}

/// Ranges are UTF-16 units. Spans are applied in attachment order, so a later one wins, as on Android.
enum AyuBridgeTextSpans {
    private static let kinds: [String: AyuBridgeTextSpan.Kind] = [
        "android.text.style.ForegroundColorSpan": .foreground, "android.text.style.BackgroundColorSpan": .background,
        "android.text.style.UnderlineSpan": .underline, "android.text.style.StrikethroughSpan": .strikethrough,
        "android.text.style.StyleSpan": .style, "android.text.style.TypefaceSpan": .typeface,
    ]
    private static let valueKeys: [AyuBridgeTextSpan.Kind: String] = [.foreground: "color", .background: "color", .style: "style", .typeface: "family"]

    /// `{start, end, kind, value}` of one span of a Spannable; a class no label draws is refused.
    static func wire(className: String, state: [String: AyuBridgeValue], start: Int64, end: Int64) throws -> AyuBridgeValue {
        guard let kind = self.kinds[className] else { throw AyuBridgeFailure.unsupported("TextView.setText with a " + className) }
        return .object(["start": .integer(start), "end": .integer(end), "kind": .string(kind.rawValue),
                        "value": self.valueKeys[kind].flatMap { state[$0] } ?? .null])
    }

    static func parse(_ value: AyuBridgeValue?) -> [AyuBridgeTextSpan] {
        (value?.array ?? []).compactMap { item in
            guard let record = item.object, let start = record["start"]?.integer, let end = record["end"]?.integer,
                  start >= 0, end > start, let name = record["kind"]?.string, let kind = AyuBridgeTextSpan.Kind(rawValue: name) else { return nil }
            return AyuBridgeTextSpan(range: NSRange(location: Int(start), length: Int(end - start)), kind: kind, value: record["value"] ?? .null)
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
                    return font.fontDescriptor.withSymbolicTraits(traits)
                }
            case .typeface:
                // Android answers its default typeface for a family it does not know.
                let design: UIFontDescriptor.SystemDesign
                switch span.value.string ?? "" {
                case "monospace", "serif-monospace": design = .monospaced
                case "serif": design = .serif
                default: design = .default
                }
                self.changeFonts(of: text, in: range) { $0.fontDescriptor.withDesign(design) }
            }
        }
    }

    private static func changeFonts(of text: NSMutableAttributedString, in range: NSRange, _ change: (UIFont) -> UIFontDescriptor?) {
        var runs: [(NSRange, UIFont)] = []
        text.enumerateAttribute(.font, in: range) { value, run, _ in
            guard let font = value as? UIFont, let descriptor = change(font) else { return }
            runs.append((run, UIFont(descriptor: descriptor, size: font.pointSize)))
        }
        for (run, font) in runs { text.addAttribute(.font, value: font, range: run) }
    }

    private static func color(_ raw: Int64) -> UIColor {
        let bits = UInt32(truncatingIfNeeded: raw)
        return UIColor(red: CGFloat((bits >> 16) & 255) / 255, green: CGFloat((bits >> 8) & 255) / 255,
                       blue: CGFloat(bits & 255) / 255, alpha: CGFloat((bits >> 24) & 255) / 255)
    }
}
