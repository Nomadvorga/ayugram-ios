import Foundation
import UIKit
import XCTest
@testable import AyuPluginBridge

/// A typing game's field through the real SDK: a plugin-written `InputFilter` cleans what is typed, a
/// `TextWatcher` reads the `Editable` it is handed, and the field is emptied through `getText().clear()`.
@MainActor
final class AyuWave9WidgetsEndToEndTests: XCTestCase {
    func testTypedTextIsFilteredWatchedAndCleared() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_wave9_field", """
        from android.text import InputFilter, TextWatcher
        from android.widget import EditText, FrameLayout
        from android_utils import run_on_ui_thread
        from base_plugin import BasePlugin
        from java import dynamic_proxy
        from org.telegram.messenger import ApplicationLoader

        \(AyuEndToEnd.recorder)

        LETTERS = set("abcdefghijklmnopqrstuvwxyz ")


        class Lower(dynamic_proxy(InputFilter)):
            def filter(self, source, start, end, dest, dstart, dend):
                text = str(source)
                kept = "".join(c.lower() for c in text[start:end] if c.lower() in LETTERS)
                return None if kept == text[start:end] else kept


        class Watch(dynamic_proxy(TextWatcher)):
            def __init__(self, plugin):
                super().__init__()
                self.plugin = plugin

            def beforeTextChanged(self, s, start, count, after):
                self.plugin.before.append(str(s))

            def onTextChanged(self, s, start, before, count):
                self.plugin.changes.append([str(s), start, before, count, s.length()])

            def afterTextChanged(self, s):
                self.plugin.typed(s.toString())


        class FieldPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                context = ApplicationLoader.applicationContext
                self.root = FrameLayout(context)
                self.field = EditText(context)
                self.field.setFilters([Lower()])
                self.root.addView(self.field, FrameLayout.LayoutParams(200, 40))
                self.words, self.seen, self.changes, self.before = [], [], [], []
                self.watcher = Watch(self)
                self.field.addTextChangedListener(self.watcher)
                self.set_setting("root", [self.root._handle, self.root._class_name])
                self.set_setting("field", [self.field._handle, self.field._class_name])

            def typed(self, text):
                self.seen.append(text)
                if text.endswith(" "):
                    self.words.append(text.strip())
                    run_on_ui_thread(self.clear)

            def clear(self):
                self.field.removeTextChangedListener(self.watcher)
                self.field.getText().clear()
                left = self.field.getText().toString()
                self.field.addTextChangedListener(self.watcher)
                self.set_setting("state", {"words": self.words, "seen": self.seen, "changes": self.changes, "before": self.before,
                                           "left": left, "filters": len(self.field.getFilters())})
        """))
        let reference = try XCTUnwrap(stack.stored(id, "root").array)
        let root: AyuBridgeValue = .object(["$handle": reference[0], "$class": reference[1]])
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 240, height: 160))
        let mounted = XCTestExpectation(description: "container attached")
        stack.service.host.setMountContainer(container, pluginID: id) { mounted.fulfill() }
        await self.fulfillment(of: [mounted], timeout: 2)
        _ = try await stack.host(id, "ui.mount", ["target": root])
        _ = try await stack.host(id, "java.invoke", ["target": root, "name": .string("getWidth"), "args": .array([])])
        let native = try XCTUnwrap(container.subviews.first as? AyuBridgeView)
        let view = try XCTUnwrap(native.bridgeChildren.first)
        let field = try XCTUnwrap(view.textField)
        XCTAssertEqual(field.autocorrectionType, .no)

        // Typed faster than the filters answer: every key is refused by the field and reaches it in order.
        func type(_ keys: [String]) {
            for key in keys {
                XCTAssertFalse(view.textField(field, shouldChangeCharactersIn: NSRange(location: (field.text ?? "").utf16.count, length: 0), replacementString: key))
            }
        }
        type(["H", "i", "!", "Ё", " "])
        let first = await stack.waitForStored(id, "state") { $0["words"].array?.count == 1 }
        XCTAssertEqual(first["words"], .array([.string("hi")]), "\(first)")
        XCTAssertEqual(first["seen"], .array([.string("h"), .string("hi"), .string("hi ")]))
        XCTAssertEqual(first["before"], .array([.string(""), .string("h"), .string("hi")]))
        XCTAssertEqual(first["changes"], .array([
            .array([.string("h"), .integer(0), .integer(0), .integer(1), .integer(1)]),
            .array([.string("hi"), .integer(1), .integer(0), .integer(1), .integer(2)]),
            .array([.string("hi "), .integer(2), .integer(0), .integer(1), .integer(3)]),
        ]))
        XCTAssertEqual(first["left"], .string(""))
        XCTAssertEqual(first["filters"], .integer(1))
        XCTAssertEqual(field.text, "")

        // A composing keyboard's marked text is an ordinary insertion for a filtered field, and a pasted run is one edit.
        field.setMarkedText("O", selectedRange: NSRange(location: 1, length: 0))
        type(["K 2", "x"])
        let second = await stack.waitForStored(id, "state") { $0["words"].array?.count == 2 }
        XCTAssertEqual(second["words"], .array([.string("hi"), .string("ok")]), "\(second)")
        XCTAssertEqual(Array((second["seen"].array ?? []).suffix(2)), [.string("o"), .string("ok ")])
        // The key typed after the word waits behind it and lands in the emptied field or before the clear, never out of order.
        let text = try await stack.host(id, "ui.text_read", ["view": .object(["$handle": try XCTUnwrap(stack.stored(id, "field").array)[0], "$class": .string("android.widget.EditText")])])
        XCTAssertTrue([AyuBridgeValue.string(""), .string("x")].contains(text), "\(text)")
    }

    /// The same game's word list: every typed key rebuilds a `SpannableStringBuilder` (done words coloured, the
    /// current word on a background with a caret underline), sets it on the label, asks the label's layout for the
    /// line of the current word and scrolls that line into view.
    func testTypedKeysRecolourTheWordListAndScrollToTheCurrentLine() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_wave9_spans", """
        from android.graphics import Color
        from android.text import InputFilter, SpannableStringBuilder, Spanned, TextWatcher
        from android.text.style import BackgroundColorSpan, ForegroundColorSpan, UnderlineSpan
        from android.widget import EditText, FrameLayout, ScrollView, TextView
        from android_utils import run_on_ui_thread
        from base_plugin import BasePlugin
        from java import dynamic_proxy
        from org.telegram.messenger import ApplicationLoader

        \(AyuEndToEnd.recorder)

        WORDS = "привет как дела хорошо спасибо да нет можно нужно время слово текст скорость печать тест буква строка".split()


        class Keep(dynamic_proxy(InputFilter)):
            def filter(self, source, start, end, dest, dstart, dend):
                return None


        class Watch(dynamic_proxy(TextWatcher)):
            def __init__(self, plugin):
                super().__init__()
                self.plugin = plugin

            def beforeTextChanged(self, s, start, count, after):
                pass

            def onTextChanged(self, s, start, before, count):
                pass

            def afterTextChanged(self, s):
                self.plugin.partial = s.toString()
                run_on_ui_thread(self.plugin.show)


        class SpanPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                context = ApplicationLoader.applicationContext
                self.root = FrameLayout(context)
                self.field = EditText(context)
                self.field.setFilters([Keep()])
                self.field.addTextChangedListener(Watch(self))
                self.root.addView(self.field, FrameLayout.LayoutParams(1, 1))
                self.scroll = ScrollView(context)
                self.text = TextView(context)
                self.text.setTextSize(1, 20)
                self.text.setTextColor(Color.parseColor("#FFFFFF"))
                self.scroll.addView(self.text, FrameLayout.LayoutParams(-1, -2))
                self.root.addView(self.scroll, FrameLayout.LayoutParams(200, 60))
                self.results, self.partial, self.last_line, self.shown = {0: True, 1: False, 2: True, 3: True, 4: True, 5: False}, "", -1, 0
                self.set_setting("root", [self.root._handle, self.root._class_name])
                self.set_setting("text", self.text._handle)

            def show(self):
                try:
                    current, partial = len(self.results), self.partial
                    green, red, dim = Color.parseColor("#00FF00"), Color.parseColor("#FF0000"), Color.parseColor("#808080")
                    exclusive = Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
                    ssb = SpannableStringBuilder()
                    for index, word in enumerate(WORDS):
                        start = ssb.length()
                        ssb.append(word)
                        end = ssb.length()
                        if index in self.results:
                            ssb.setSpan(ForegroundColorSpan(green if self.results[index] else red), start, end, exclusive)
                        elif index == current:
                            ssb.setSpan(BackgroundColorSpan(Color.parseColor("#1A2A3A")), start, end, exclusive)
                            for position in range(len(word)):
                                typed = position < len(partial)
                                color = Color.parseColor("#FFFFFF") if not typed else Color.parseColor("#E8E8E8") if partial[position] == word[position] else red
                                ssb.setSpan(ForegroundColorSpan(color), start + position, start + position + 1, exclusive)
                            caret = min(len(partial), len(word) - 1)
                            ssb.setSpan(UnderlineSpan(), start + caret, start + caret + 1, exclusive)
                        else:
                            ssb.setSpan(ForegroundColorSpan(dim), start, end, exclusive)
                        if index < len(WORDS) - 1:
                            ssb.append(" ")
                    self.text.setText(ssb)
                    offset = sum(len(WORDS[index]) + 1 for index in range(current))
                    layout = self.text.getLayout()
                    line = top = None
                    if layout is not None:
                        line = layout.getLineForOffset(min(offset, max(0, ssb.length() - 1)))
                        top = layout.getLineTop(line)
                        if line != self.last_line:
                            self.last_line = line
                            self.scroll.smoothScrollTo(0, max(0, top - 30))
                    self.shown += 1
                    self.set_setting("shown", {"count": self.shown, "offset": offset, "line": line, "top": top, "lines": layout and layout.getLineCount(),
                                               "length": ssb.length(), "partial": partial})
                except Exception as error:
                    self.set_setting("shown", {"error": type(error).__name__ + ": " + str(error)})
        """))
        let reference = try XCTUnwrap(stack.stored(id, "root").array)
        let root: AyuBridgeValue = .object(["$handle": reference[0], "$class": reference[1]])
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 240, height: 160))
        let mounted = XCTestExpectation(description: "container attached")
        stack.service.host.setMountContainer(container, pluginID: id) { mounted.fulfill() }
        await self.fulfillment(of: [mounted], timeout: 2)
        _ = try await stack.host(id, "ui.mount", ["target": root])
        _ = try await stack.host(id, "java.invoke", ["target": root, "name": .string("getWidth"), "args": .array([])])
        let native = try XCTUnwrap(container.subviews.first as? AyuBridgeView)
        let fieldView = try XCTUnwrap(native.bridgeChildren.first)
        let field = try XCTUnwrap(fieldView.textField)
        let scrollView = try XCTUnwrap(native.bridgeChildren.last)
        let scroll = try XCTUnwrap(scrollView.scrollingView)
        let label = try XCTUnwrap(scrollView.bridgeChildren.first?.label)

        func type(_ key: String) {
            XCTAssertFalse(fieldView.textField(field, shouldChangeCharactersIn: NSRange(location: (field.text ?? "").utf16.count, length: 0), replacementString: key))
        }
        func argb(_ key: NSAttributedString.Key, _ index: Int) -> UInt32? {
            guard let color = label.attributedText?.attribute(key, at: index, effectiveRange: nil) as? UIColor else { return nil }
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            return UInt32((alpha * 255).rounded()) << 24 | UInt32((red * 255).rounded()) << 16 | UInt32((green * 255).rounded()) << 8 | UInt32((blue * 255).rounded())
        }
        let words = "привет как дела хорошо спасибо да нет можно нужно время слово текст скорость печать тест буква строка"
        let current = (words as NSString).range(of: "нет")

        // The seventh word is "нет": a right first letter, then a wrong second one.
        type("н")
        let first = await stack.waitForStored(id, "shown") { $0["count"].integer == 1 || $0["error"] != .null }
        XCTAssertEqual(first["error"], .null, "\(first)")
        XCTAssertEqual(first["offset"].integer, Int64(current.location))
        XCTAssertEqual(first["length"].integer, Int64((words as NSString).length))
        XCTAssertEqual(label.attributedText?.string, words)
        XCTAssertEqual(argb(.foregroundColor, 0), 0xFF00FF00)
        XCTAssertEqual(argb(.foregroundColor, 7), 0xFFFF0000)
        XCTAssertEqual(argb(.foregroundColor, 6), 0xFFFFFFFF, "the space between words keeps the label's colour")
        XCTAssertEqual((0..<5).map { argb(.backgroundColor, current.location - 1 + $0) }, [nil, 0xFF1A2A3A, 0xFF1A2A3A, 0xFF1A2A3A, nil])
        XCTAssertEqual((0..<3).map { argb(.foregroundColor, current.location + $0) }, [0xFFE8E8E8, 0xFFFFFFFF, 0xFFFFFFFF])
        XCTAssertEqual((0..<3).map { label.attributedText?.attribute(.underlineStyle, at: current.location + $0, effectiveRange: nil) as? Int }, [nil, 1, nil])
        XCTAssertEqual(argb(.foregroundColor, current.location + 4), 0xFF808080)

        // The plugin's line and top are the label's own, and the scroll view went to that line.
        let layout = try await stack.host(id, "ui.text_layout", ["view": .object(["$handle": stack.stored(id, "text"), "$class": .string("android.widget.TextView")])])
        let starts = (layout["starts"].array ?? []).compactMap(\.integer), tops = (layout["tops"].array ?? []).compactMap(\.integer)
        let line = try XCTUnwrap(starts.lastIndex { $0 <= Int64(current.location) })
        XCTAssertGreaterThan(line, 0)
        XCTAssertEqual(first["line"].integer, Int64(line), "\(first) \(starts)")
        XCTAssertEqual(first["top"].integer, tops[line])
        XCTAssertEqual(first["lines"].integer, Int64(starts.count - 1))
        XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height)
        let target = min(CGFloat(max(0, tops[line] - 30)), scroll.contentSize.height - scroll.bounds.height)
        XCTAssertGreaterThan(target, 0)
        for _ in 0..<40 where abs(scroll.contentOffset.y - target) > 0.5 { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(scroll.contentOffset.y, target, accuracy: 0.5)

        type("х")
        let second = await stack.waitForStored(id, "shown") { $0["count"].integer == 2 || $0["error"] != .null }
        XCTAssertEqual(second["partial"], .string("нх"), "\(second)")
        XCTAssertEqual((0..<3).map { argb(.foregroundColor, current.location + $0) }, [0xFFE8E8E8, 0xFFFF0000, 0xFFFFFFFF])
        XCTAssertEqual((0..<3).map { label.attributedText?.attribute(.underlineStyle, at: current.location + $0, effectiveRange: nil) as? Int }, [nil, nil, 1])
        XCTAssertEqual(second["line"].integer, Int64(line))
    }
}
