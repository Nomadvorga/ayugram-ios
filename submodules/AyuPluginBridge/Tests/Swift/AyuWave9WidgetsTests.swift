import Foundation
import UIKit
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// `window.keyboard.hide` (`InputMethodManager.hideSoftInputFromWindow`, `AndroidUtilities.hideKeyboard`): the text
/// input that is first responder in the view's window resigns. The runner has no window, so no keyboard is up
/// and the answer is Android's false.
@MainActor final class AyuWave9WidgetsTests: XCTestCase {
    private final class Provider: AyuPluginHostProvider, AyuPluginOverlayHost, @unchecked Sendable {
        var capabilities: [String] { [] }
        func call(pluginID: String, operation: String, arguments: [String: AyuBridgeValue]) throws -> AyuBridgeValue {
            throw AyuBridgeFailure.unsupported(operation)
        }
        func detach(pluginID: String) {}
        @MainActor func bridgeOverlayParent(pluginID: String) -> UIView? { nil }
    }

    func testHidingAnswersFalseWhileNoKeyboardIsUp() async throws {
        let host = try await AyuMemberTestHost(provider: Provider())
        XCTAssertTrue(AyuBridgeWindowOperations.operations.contains("window.keyboard.hide"))
        let field = try await host.construct("android.widget.EditText")
        ayuExpect(try await host.call("window.keyboard.hide", ["view": field]), .bool(false))
        let layout = try await host.construct("android.widget.LinearLayout")
        _ = try await host.invoke(layout, "addView", [field])
        ayuExpect(try await host.call("window.keyboard.hide", ["view": layout]), .bool(false))
        XCTAssertFalse(AyuBridgeWindowOperations.hideKeyboard(in: nil))
    }

    func testHidingTakesExactlyOneOwnedView() async throws {
        let host = try await AyuMemberTestHost(provider: Provider())
        let none = await host.failure { try await host.call("window.keyboard.hide") }
        XCTAssertEqual(none, "INVALID_ARGUMENTS")
        let field = try await host.construct("android.widget.EditText")
        let extra = await host.failure { try await host.call("window.keyboard.hide", ["view": field, "flags": .integer(0)]) }
        XCTAssertEqual(extra, "INVALID_ARGUMENTS")
        let stranger = await host.failure { try await host.call("window.keyboard.hide", ["view": .string("field")]) }
        XCTAssertNotNil(stranger)
    }

    private let words = "привет как дела хорошо спасибо да нет можно нужно время слово текст скорость печать тест буква строка пример мир дом вода небо земля огонь книга"

    private func layout(_ host: AyuMemberTestHost, _ view: AyuBridgeValue) async throws -> (width: Int64, starts: [Int64], tops: [Int64]) {
        let found = try await host.call("ui.text_layout", ["view": view])
        let fields = try XCTUnwrap(found.object)
        return (try XCTUnwrap(fields["width"]?.integer), try XCTUnwrap(fields["starts"]?.array).compactMap(\.integer),
                try XCTUnwrap(fields["tops"]?.array).compactMap(\.integer))
    }

    func testTextLayoutBreaksLinesWhereTheLabelDrawsThem() async throws {
        for (size, padding, spacing) in [(18.0, 16, 0.0), (24.0, 0, 0.0), (11.0, 7, 6.0)] {
            let host = try await AyuMemberTestHost()
            let text = try await host.construct("android.widget.TextView")
            _ = try await host.invoke(text, "setText", [.string(self.words)])
            _ = try await host.invoke(text, "setTextSize", [.integer(2), .number(size)])
            _ = try await host.invoke(text, "setPadding", [.integer(Int64(padding)), .integer(3), .integer(Int64(padding)), .integer(5)])
            if spacing > 0 { _ = try await host.invoke(text, "setLineSpacing", [.number(spacing), .number(1)]) }
            let native = try await host.mount(text, size: CGSize(width: 300, height: 2000))
            let label = try XCTUnwrap(native.label)
            let found = try await self.layout(host, text)
            XCTAssertEqual(found.width, Int64(label.bounds.width.rounded()))
            XCTAssertEqual(found.width, Int64(300 - 2 * padding))
            let lines = found.starts.count - 1
            XCTAssertGreaterThan(lines, 2)
            XCTAssertEqual(found.starts.first, 0)
            XCTAssertEqual(found.starts.last, Int64(self.words.utf16.count))
            XCTAssertEqual(found.tops.first, 0)
            XCTAssertEqual(found.tops.count, found.starts.count)
            // The label measures the same lines: its own height at this width is the layout's.
            let fitted = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude)).height
            let lineHeight = label.font.lineHeight
            XCTAssertEqual(Int(((fitted + CGFloat(spacing)) / (lineHeight + CGFloat(spacing))).rounded()), lines, "size \(size)")
            if spacing == 0 { XCTAssertEqual(CGFloat(try XCTUnwrap(found.tops.last)), fitted, accuracy: 1.5, "size \(size)") }
            // Every line starts a word.
            let units = Array(self.words.utf16)
            for start in found.starts.dropFirst().dropLast() { XCTAssertEqual(units[Int(start) - 1], 32) }
        }
    }

    func testALabelDrawsTheSpansOfItsTextAndKeepsThemThroughRestyling() async throws {
        let host = try await AyuMemberTestHost()
        let text = try await host.construct("android.widget.TextView")
        _ = try await host.invoke(text, "setTextColor", [.integer(-1)])
        let source = "ab 😀cd ef"
        let builder = try await host.construct("android.text.SpannableStringBuilder", [.string(source)])
        func span(_ name: String, _ args: [AyuBridgeValue], _ start: Int64, _ end: Int64) async throws {
            let style = try await host.construct("android.text.style." + name, args)
            _ = try await host.invoke(builder, "setSpan", [style, .integer(start), .integer(end), .integer(33)])
        }
        try await span("ForegroundColorSpan", [.integer(-65536)], 0, 2)
        // The emoji is two UTF-16 units: the background covers "😀cd".
        try await span("BackgroundColorSpan", [.integer(-16711936)], 3, 7)
        try await span("ForegroundColorSpan", [.integer(-16776961)], 3, 7)
        try await span("ForegroundColorSpan", [.integer(-65536)], 5, 6)
        try await span("UnderlineSpan", [], 5, 6)
        try await span("UnderlineSpan", [], 7, 7)
        try await span("StrikethroughSpan", [], 8, 10)
        try await span("StyleSpan", [.integer(1)], 8, 9)
        try await span("TypefaceSpan", [.string("monospace")], 9, 10)
        _ = try await host.invoke(text, "setText", [builder])
        let native = try await host.mount(text, size: CGSize(width: 300, height: 200))
        let label = try XCTUnwrap(native.label)

        func drawn(_ key: NSAttributedString.Key, _ index: Int) -> Any? { label.attributedText?.attribute(key, at: index, effectiveRange: nil) }
        func argb(_ value: Any?) -> UInt32? {
            guard let color = value as? UIColor else { return nil }
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            return UInt32(alpha * 255) << 24 | UInt32(red * 255) << 16 | UInt32(green * 255) << 8 | UInt32(blue * 255)
        }
        func bold(_ index: Int) -> Bool { (drawn(.font, index) as? UIFont)?.fontDescriptor.symbolicTraits.contains(.traitBold) == true }
        func checkSpans(base: UInt32) {
            XCTAssertEqual(label.attributedText?.string, source)
            XCTAssertEqual([0, 1, 2, 3, 5, 6, 7].map { argb(drawn(.foregroundColor, $0)) }, [0xFFFF0000, 0xFFFF0000, base, 0xFF0000FF, 0xFFFF0000, 0xFF0000FF, base])
            XCTAssertEqual([2, 3, 6, 7].map { argb(drawn(.backgroundColor, $0)) }, [nil, 0xFF00FF00, 0xFF00FF00, nil])
            XCTAssertEqual([4, 5, 6].map { drawn(.underlineStyle, $0) as? Int }, [nil, 1, nil])
            XCTAssertEqual([7, 8, 9].map { drawn(.strikethroughStyle, $0) as? Int }, [nil, 1, 1])
            XCTAssertEqual([7, 8, 9].map(bold), [false, true, false])
            let plain = drawn(.font, 7) as? UIFont, mono = drawn(.font, 9) as? UIFont
            XCTAssertNotEqual(plain?.fontName, mono?.fontName)
            XCTAssertEqual(plain?.pointSize, mono?.pointSize)
        }
        checkSpans(base: 0xFFFFFFFF)

        // The label's own colour and size change under the spans, which stay.
        _ = try await host.invoke(text, "setTextColor", [.integer(-256)])
        checkSpans(base: 0xFFFFFF00)
        _ = try await host.invoke(text, "setTextSize", [.integer(0), .number(30)])
        checkSpans(base: 0xFFFFFF00)
        XCTAssertEqual((drawn(.font, 8) as? UIFont)?.pointSize, 30)
        _ = try await host.invoke(text, "setLetterSpacing", [.number(0.1)])
        checkSpans(base: 0xFFFFFF00)
        XCTAssertEqual(drawn(.kern, 0) as? CGFloat ?? 0, 3, accuracy: 0.01)
        _ = try await host.invoke(text, "setLetterSpacing", [.number(0)])
        checkSpans(base: 0xFFFFFF00)

        // The layout measures the drawn text.
        let found = try await self.layout(host, text)
        XCTAssertEqual(found.starts, [0, Int64(source.utf16.count)])

        // Plain text has no spans, and the label's own colour and font are back.
        _ = try await host.invoke(text, "setText", [.string("ab cd")])
        XCTAssertEqual(label.text, "ab cd")
        XCTAssertNil(drawn(.backgroundColor, 3))
        XCTAssertEqual(argb(label.textColor), 0xFFFFFF00)
        XCTAssertEqual(label.font.pointSize, 30)
        XCTAssertFalse(label.font.fontDescriptor.symbolicTraits.contains(.traitBold))
        XCTAssertEqual(argb(drawn(.foregroundColor, 0)), 0xFFFFFF00)

        // A field shows the plain text of a Spannable.
        let field = try await host.construct("android.widget.EditText")
        _ = try await host.invoke(field, "setText", [builder])
    }

    func testTextLayoutIsNullBeforeAWidthAndRefusedForTextThatDoesNotWrap() async throws {
        let host = try await AyuMemberTestHost()
        let text = try await host.construct("android.widget.TextView")
        _ = try await host.invoke(text, "setText", [.string(self.words)])
        ayuExpect(try await host.call("ui.text_layout", ["view": text]), .null)
        let native = try await host.mount(text, size: CGSize(width: 300, height: 2000))
        XCTAssertNotNil(native.label)
        // An empty text has one line; a final line break opens another.
        _ = try await host.invoke(text, "setText", [.string("")])
        var found = try await self.layout(host, text)
        XCTAssertEqual(found.starts, [0, 0])
        XCTAssertGreaterThan(try XCTUnwrap(found.tops.last), 0)
        _ = try await host.invoke(text, "setText", [.string("да\nнет\n")])
        found = try await self.layout(host, text)
        XCTAssertEqual(found.starts, [0, 3, 7, 7])
        _ = try await host.invoke(text, "setMaxLines", [.integer(2)])
        let limited = await host.failure { try await host.call("ui.text_layout", ["view": text]) }
        XCTAssertEqual(limited, "UNSUPPORTED_API")
        _ = try await host.invoke(text, "setSingleLine", [.bool(true)])
        let single = await host.failure { try await host.call("ui.text_layout", ["view": text]) }
        XCTAssertEqual(single, "UNSUPPORTED_API")
        let field = try await host.construct("android.widget.EditText")
        let editable = await host.failure { try await host.call("ui.text_layout", ["view": field]) }
        XCTAssertEqual(editable, "UNSUPPORTED_API")
        let malformed = await host.failure { try await host.call("ui.text_layout", ["view": text, "width": .integer(1)]) }
        XCTAssertEqual(malformed, "INVALID_ARGUMENTS")
    }

    private func replace(_ host: AyuMemberTestHost, _ field: AyuBridgeValue, _ start: AyuBridgeValue, _ end: AyuBridgeValue, _ text: String,
                         depth: Int64 = 0) async throws {
        _ = try await host.call("ui.text_replace", ["view": field, "start": start, "end": end, "text": .string(text), "depth": .integer(depth)])
    }

    func testTheEditableOfAFieldReadsAndEditsItAndItsWatchersHearTheEdit() async throws {
        let host = try await AyuMemberTestHost()
        let field = try await host.construct("android.widget.EditText")
        let watcher = try await host.proxy("android.text.TextWatcher", ["beforeTextChanged": "before", "onTextChanged": "changed", "afterTextChanged": "after"])
        _ = try await host.invoke(field, "addTextChangedListener", [watcher])
        ayuExpect(try await host.call("ui.text_read", ["view": field]), .string(""))
        // Append, then replace a UTF-16 range, then clear.
        try await self.replace(host, field, .null, .null, "да😀")
        ayuExpect(try await host.call("ui.text_read", ["view": field]), .string("да😀"))
        try await self.replace(host, field, .integer(0), .integer(2), "нет", depth: 3)
        ayuExpect(try await host.call("ui.text_read", ["view": field]), .string("нет😀"))
        try await self.replace(host, field, .integer(0), .null, "")
        ayuExpect(try await host.call("ui.text_read", ["view": field]), .string(""))
        let delivered = await host.deliveredCallbacks(count: 9)
        XCTAssertEqual(delivered.map(\.id), ["before", "changed", "after", "before", "changed", "after", "before", "changed", "after"])
        // Each delivery ends with the depth of the edit and the watched field.
        XCTAssertEqual(delivered[0].arguments, [.string(""), .integer(0), .integer(0), .integer(4), .integer(0), field])
        XCTAssertEqual(delivered[1].arguments, [.string("да😀"), .integer(0), .integer(0), .integer(4), .integer(0), field])
        XCTAssertEqual(delivered[2].arguments, [.string("да😀"), .integer(0), field])
        XCTAssertEqual(delivered[3].arguments, [.string("да😀"), .integer(0), .integer(2), .integer(3), .integer(3), field])
        XCTAssertEqual(delivered[5].arguments, [.string("нет😀"), .integer(3), field])
        XCTAssertEqual(delivered[8].arguments, [.string(""), .integer(0), field])

        for (start, end) in [(AyuBridgeValue.integer(1), AyuBridgeValue.integer(1)), (.integer(0), .integer(1)), (.integer(-1), .null)] {
            let outside = await host.failure { try await host.call("ui.text_replace", ["view": field, "start": start, "end": end, "text": .string("x"), "depth": .integer(0)]) }
            XCTAssertEqual(outside, "INVALID_ARGUMENTS")
        }
        try await self.replace(host, field, .null, .null, "ab")
        let backwards = await host.failure { try await host.call("ui.text_replace", ["view": field, "start": .integer(2), "end": .integer(1), "text": .string("x"), "depth": .integer(0)]) }
        XCTAssertEqual(backwards, "INVALID_ARGUMENTS")
        let deep = await host.failure { try await host.call("ui.text_replace", ["view": field, "start": .null, "end": .null, "text": .string("x"), "depth": .integer(65)]) }
        XCTAssertEqual(deep, "INVALID_ARGUMENTS")
        let missing = await host.failure { try await host.call("ui.text_replace", ["view": field, "text": .string("x")]) }
        XCTAssertEqual(missing, "INVALID_ARGUMENTS")
        let label = try await host.construct("android.widget.TextView")
        let read = await host.failure { try await host.call("ui.text_read", ["view": label]) }
        XCTAssertEqual(read, "UNSUPPORTED_API")
        let write = await host.failure { try await host.call("ui.text_replace", ["view": label, "start": .null, "end": .null, "text": .string("x"), "depth": .integer(0)]) }
        XCTAssertEqual(write, "UNSUPPORTED_API")
        ayuExpect(try await host.call("ui.text_read", ["view": field]), .string("ab"))
    }

    func testAnEditMovesTheSelectionAsAndroidMovesIt() async throws {
        let host = try await AyuMemberTestHost()
        let field = try await host.construct("android.widget.EditText")
        _ = try await host.invoke(field, "setSingleLine", [.bool(false)])
        _ = try await host.invoke(field, "setText", [.string("0123456789")])
        let native = try await host.mount(field)
        let editor = try XCTUnwrap(native.textView)
        // The caret after the edit moves with it, the caret before it stays, the caret inside it lands after the new text.
        for (caret, start, end, text, expected) in [(5, 0, 2, "abcd", 7), (5, 7, 9, "", 5), (5, 4, 6, "xyz", 7), (5, 5, 5, "++", 7), (5, 5, 8, "-", 5)] {
            _ = try await host.invoke(field, "setText", [.string("0123456789")])
            try await host.flush(field)
            editor.selectedRange = NSRange(location: caret, length: 0)
            try await self.replace(host, field, .integer(Int64(start)), .integer(Int64(end)), text)
            XCTAssertEqual(editor.selectedRange, NSRange(location: expected, length: 0), "\(start)..\(end) <- \(text)")
        }
    }

    func testOnlyPasswordInputTypesHideTheirText() async throws {
        // TYPE_CLASS_TEXT alone, with PASSWORD and with VISIBLE_PASSWORD, each with and without NO_SUGGESTIONS.
        let host = try await AyuMemberTestHost()
        let field = try await host.construct("android.widget.EditText")
        let native = try await host.mount(field)
        let input = try XCTUnwrap(native.textField)
        for (flags, secure, corrected) in [(0x81, true, true), (0x8_0091, false, false), (0x91, false, false), (0x8_0081, true, false), (0x8_0001, false, false), (0x1, false, true)] {
            _ = try await host.invoke(field, "setInputType", [.integer(Int64(flags))])
            try await host.flush(field)
            XCTAssertEqual(input.isSecureTextEntry, secure, String(flags, radix: 16))
            XCTAssertEqual(input.autocorrectionType, corrected ? .default : .no, String(flags, radix: 16))
        }
        // A whole number: a number pad that keeps the digits of what it is given.
        _ = try await host.invoke(field, "setInputType", [.integer(2)])
        try await host.flush(field)
        XCTAssertEqual(input.keyboardType, .numberPad)
        XCTAssertFalse(input.isSecureTextEntry)
        XCTAssertTrue(native.textField(input, shouldChangeCharactersIn: NSRange(location: 0, length: 0), replacementString: "60"))
        XCTAssertFalse(native.textField(input, shouldChangeCharactersIn: NSRange(location: 0, length: 0), replacementString: "x"))
        XCTAssertFalse(native.textField(input, shouldChangeCharactersIn: NSRange(location: 0, length: 0), replacementString: "1a2 "))
        ayuExpect(try await host.call("ui.text_read", ["view": field]), .string("12"))
        _ = try await host.invoke(field, "setInputType", [.integer(1)])
        try await host.flush(field)
        XCTAssertEqual(input.keyboardType, .default)
        XCTAssertTrue(native.textField(input, shouldChangeCharactersIn: NSRange(location: 0, length: 0), replacementString: "x"))
        for flags in [0xE1, 0x11, 0x12, 0x2_0091, 0x2002, 0x8_0002] {
            let refused = await host.failure { try await host.invoke(field, "setInputType", [.integer(Int64(flags))]) }
            XCTAssertEqual(refused, "UNSUPPORTED_API", String(flags, radix: 16))
        }
        // Filters keep correction off whatever the input type says afterwards.
        native.setEditFilter(callback: "filters")
        _ = try await host.invoke(field, "setInputType", [.integer(1)])
        try await host.flush(field)
        XCTAssertEqual(input.autocorrectionType, .no)
        XCTAssertFalse(native.textField(input, shouldChangeCharactersIn: NSRange(location: 0, length: 0), replacementString: "a"))
        native.setEditFilter(callback: nil)
        XCTAssertTrue(native.textField(input, shouldChangeCharactersIn: NSRange(location: 0, length: 0), replacementString: "a"))
    }

    func testHeldEditsAreAnsweredInOrderAndAStaleAnswerIsIgnored() async throws {
        let host = try await AyuMemberTestHost()
        let field = try await host.construct("android.widget.EditText")
        let filters = try await host.call("java.proxy", ["interfaces": .array([.string("java.lang.Runnable")]), "callbacks": .object(["run": .object(["$callback": .string("held")])])])
        XCTAssertNotEqual(filters, .null)
        _ = try await host.call("ui.text_filters", ["view": field, "callback": .object(["$callback": .string("held")])])
        let native = try await host.mount(field)
        let input = try XCTUnwrap(native.textField)
        for key in ["a", "b"] { XCTAssertFalse(native.textField(input, shouldChangeCharactersIn: NSRange(location: 0, length: 0), replacementString: key)) }
        // One edit is with the filters at a time.
        var delivered = await host.deliveredCallbacks(count: 1)
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(delivered[0].arguments, [field, .integer(1), .string(""), .string("a"), .integer(0), .integer(0)])
        ayuExpect(try await host.call("ui.text_commit", ["view": field, "seq": .integer(7), "text": .string("zzz")]), .bool(false))
        ayuExpect(try await host.call("ui.text_commit", ["view": field, "seq": .integer(1), "text": .string("A")]), .bool(true))
        ayuExpect(try await host.call("ui.text_commit", ["view": field, "seq": .integer(1), "text": .string("A")]), .bool(false))
        // The next one lands behind the first, where it was typed.
        delivered = await host.deliveredCallbacks(count: 2)
        XCTAssertEqual(delivered.last?.arguments, [field, .integer(2), .string("A"), .string("b"), .integer(1), .integer(1)])
        ayuExpect(try await host.call("ui.text_commit", ["view": field, "seq": .integer(2), "text": .null]), .bool(true))
        ayuExpect(try await host.call("ui.text_read", ["view": field]), .string("A"))
        // A backspace is a held edit too.
        XCTAssertFalse(native.textField(input, shouldChangeCharactersIn: NSRange(location: 0, length: 1), replacementString: ""))
        delivered = await host.deliveredCallbacks(count: 3)
        XCTAssertEqual(delivered.last?.arguments, [field, .integer(3), .string("A"), .string(""), .integer(0), .integer(1)])
        ayuExpect(try await host.call("ui.text_commit", ["view": field, "seq": .integer(3), "text": .string("")]), .bool(true))
        ayuExpect(try await host.call("ui.text_read", ["view": field]), .string(""))
        // Without filters the field takes edits itself again.
        _ = try await host.call("ui.text_filters", ["view": field, "callback": .null])
        try await host.flush(field)
        XCTAssertTrue(native.textField(input, shouldChangeCharactersIn: NSRange(location: 0, length: 0), replacementString: "a"))
        let label = try await host.construct("android.widget.TextView")
        let refused = await host.failure { try await host.call("ui.text_filters", ["view": label, "callback": .null]) }
        XCTAssertEqual(refused, "UNSUPPORTED_API")
        let malformed = await host.failure { try await host.call("ui.text_commit", ["view": field, "seq": .string("1"), "text": .null]) }
        XCTAssertEqual(malformed, "INVALID_ARGUMENTS")
    }

    func testAHostWithoutAWindowDoesNotDeclareIt() async throws {
        let host = try await AyuMemberTestHost()
        let code = await host.failure { try await host.call("window.keyboard.hide", ["view": try await host.construct("android.widget.EditText")]) }
        XCTAssertEqual(code, "UNSUPPORTED_API")
    }
}
