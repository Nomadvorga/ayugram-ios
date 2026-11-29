import UIKit

/// `TextView.getLayout()` (`ui.text_layout`): the lines of a label's text as TextKit breaks them at the label's
/// width, which is where the label draws them for plain word wrapping. Offsets are UTF-16, lengths are points.
enum AyuBridgeTextLayout {
    static let operation = "ui.text_layout"

    struct Lines: Equatable {
        /// The label's text width.
        var width: CGFloat
        /// The first character of every line, then the length of the text.
        var starts: [Int]
        /// The top of every line, then the bottom of the last one.
        var tops: [CGFloat]
    }

    @MainActor static func lines(of text: NSAttributedString, width: CGFloat) -> Lines {
        let storage = NSTextStorage(attributedString: text)
        // A label without a line limit wraps whatever its break mode; TextKit would cut a truncating paragraph at one line.
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let style = value as? NSParagraphStyle, style.lineBreakMode != .byWordWrapping,
                  let wrapping = style.mutableCopy() as? NSMutableParagraphStyle else { return }
            wrapping.lineBreakMode = .byWordWrapping
            storage.addAttribute(.paragraphStyle, value: wrapping, range: range)
        }
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.lineBreakMode = .byWordWrapping
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        return self.lines(of: manager, container: container, length: text.length, width: width)
    }

    @MainActor private static func lines(of manager: NSLayoutManager, container: NSTextContainer, length: Int, width: CGFloat) -> Lines {
        manager.ensureLayout(for: container)
        var lines = Lines(width: width, starts: [], tops: [])
        var bottom: CGFloat = 0
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { rect, _, _, glyphs, _ in
            lines.starts.append(manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil).location)
            lines.tops.append(rect.minY)
            bottom = rect.maxY
        }
        // The empty line after a final line break, and the one line of an empty text.
        let extra = manager.extraLineFragmentRect
        if extra.height > 0 {
            lines.starts.append(length)
            lines.tops.append(extra.minY)
            bottom = extra.maxY
        }
        lines.starts.append(length)
        lines.tops.append(bottom)
        return lines
    }

    /// Null until the label has a width, as Android has no layout before the first measure.
    @MainActor static func snapshot(of view: AyuBridgeView) throws -> AyuBridgeValue {
        if let editor = view.textView {
            // A multi-line field: the lines of its own layout manager, which are the ones it draws. Tops are from
            // the top of the text, without the field's padding, as Android's.
            view.layoutBridgeHierarchy()
            let container = editor.textContainer
            let width = container.size.width - 2 * container.lineFragmentPadding
            guard editor.bounds.width > 0, width > 0 else { return .null }
            return self.wire(self.lines(of: editor.layoutManager, container: container, length: editor.textStorage.length, width: width))
        }
        guard let label = view.label else { throw AyuBridgeFailure.unsupported(view.className + ".getLayout") }
        // Android lays a single-line text out as one unbroken line and cuts an ellipsized one at its line limit,
        // and the label ends a limited text with an ellipsis of its own: only unlimited wrapped text is answered.
        guard !view.textLayoutOptions.isSingleLine, label.numberOfLines == 0 else {
            throw AyuBridgeFailure.unsupported("getLayout of a TextView with a line limit")
        }
        view.layoutBridgeHierarchy()
        let width = label.bounds.width
        guard width > 0 else { return .null }
        var text = label.attributedText ?? NSAttributedString()
        if text.length == 0 {
            // An empty text still has one line of the label's font.
            text = NSAttributedString(string: "", attributes: [.font: label.font ?? UIFont.systemFont(ofSize: UIFont.labelFontSize)])
        }
        return self.wire(self.lines(of: text, width: width))
    }

    private static func wire(_ lines: Lines) -> AyuBridgeValue {
        .object([
            "width": .integer(Int64(lines.width.rounded())),
            "starts": .array(lines.starts.map { .integer(Int64($0)) }),
            "tops": .array(lines.tops.map { .integer(Int64($0.rounded())) }),
        ])
    }
}
