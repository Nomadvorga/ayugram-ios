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

        WORDS = "привет как дела хорошо спасибо да нет можно нужно время слово текст скорость печать тест буква строка".split() * 15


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
        // 255 words, as many as the game shows (250).
        let words = Array(repeating: "привет как дела хорошо спасибо да нет можно нужно время слово текст скорость печать тест буква строка", count: 15).joined(separator: " ")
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

        // One keystroke: the text and its 258 spans are built in Python and cross in one `setText`.
        let before = try await stack.host(id, "host.metrics")["commands"].integer ?? 0
        type("х")
        let second = await stack.waitForStored(id, "shown") { $0["count"].integer == 2 || $0["error"] != .null }
        let requests = (try await stack.host(id, "host.metrics")["commands"].integer ?? 0) - before - 1
        print("wave9 spans: host requests for one keystroke of 255 words: \(requests)")
        XCTAssertLessThanOrEqual(requests, 8, "building the spanned text asks the host nothing")
        XCTAssertEqual(second["partial"], .string("нх"), "\(second)")
        XCTAssertEqual((0..<3).map { argb(.foregroundColor, current.location + $0) }, [0xFFE8E8E8, 0xFFFF0000, 0xFFFFFFFF])
        XCTAssertEqual((0..<3).map { label.attributedText?.attribute(.underlineStyle, at: current.location + $0, effectiveRange: nil) as? Int }, [nil, nil, 1])
        XCTAssertEqual(second["line"].integer, Int64(line))
    }

    /// A floating control panel as a plugin builds one: a `Switch` and a `SeekBar` under a title, measured before it
    /// has a parent to learn its height, added at the top left corner and moved into place with `setX`/`setY`.
    func testAMeasuredPanelIsPlacedAndItsSwitchAndSeekBarReportTheUser() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_wave9_panel", """
        from android.widget import FrameLayout, LinearLayout, TextView
        from base_plugin import BasePlugin
        from java import dynamic_proxy, jclass
        from org.telegram.messenger import ApplicationLoader

        \(AyuEndToEnd.recorder)


        class Check(dynamic_proxy(jclass("android.widget.CompoundButton$OnCheckedChangeListener"))):
            def __init__(self, fn):
                super().__init__()
                self.fn = fn

            def onCheckedChanged(self, button, checked):
                self.fn(button, bool(checked))


        class Seek(dynamic_proxy(jclass("android.widget.SeekBar$OnSeekBarChangeListener"))):
            def __init__(self, *fns):
                super().__init__()
                self.fns = fns

            def onProgressChanged(self, bar, progress, from_user):
                self.fns[0](bar, int(progress), bool(from_user))

            def onStartTrackingTouch(self, bar):
                pass

            def onStopTrackingTouch(self, bar):
                self.fns[1](bar)


        class PanelPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                context = ApplicationLoader.applicationContext
                MeasureSpec = jclass("android.view.View$MeasureSpec")
                Switch = jclass("android.widget.Switch")
                SeekBar = jclass("android.widget.SeekBar")
                self.events = []
                self.screen = FrameLayout(context)
                root = LinearLayout(context)
                root.setOrientation(1)
                root.setPadding(10, 10, 10, 10)
                title = TextView(context)
                title.setText("Panel")
                root.addView(title, LinearLayout.LayoutParams(-1, -2))

                self.toggle = Switch(context)
                self.toggle.setText("Turbo")
                self.toggle.setTextColor(-1)
                self.toggle.setTextSize(2, 14.0)
                self.toggle.setChecked(True)
                self.toggle.setOnCheckedChangeListener(Check(self.toggled))
                params = LinearLayout.LayoutParams(-1, -2)
                params.setMargins(0, 8, 0, 0)
                root.addView(self.toggle, params)

                wrap = LinearLayout(context)
                wrap.setOrientation(1)
                self.label = TextView(context)
                self.bar = SeekBar(context)
                self.bar.setMax(20)
                self.label.setText("Speed: 5")
                self.bar.setProgress(5)
                wrap.addView(self.label, LinearLayout.LayoutParams(-1, -2))
                wrap.addView(self.bar, LinearLayout.LayoutParams(-1, -2))
                self.bar.setOnSeekBarChangeListener(Seek(self.changed, self.stopped))
                params = LinearLayout.LayoutParams(-1, -2)
                params.setMargins(0, 8, 0, 0)
                root.addView(wrap, params)

                width = 220
                root.measure(MeasureSpec.makeMeasureSpec(width, 1073741824), MeasureSpec.makeMeasureSpec(0, 0))
                height = int(root.getMeasuredHeight())
                x, y = float(300 - width - 12), float(400 - height - 72)
                params = FrameLayout.LayoutParams(width, -2)
                params.gravity = 51
                self.screen.addView(root, params)
                root.setX(x)
                root.setY(y)
                self.root = root
                self.set_setting("placed", {"height": height, "width": int(root.getMeasuredWidth()), "x": x, "y": y})
                self.set_setting("root", [self.screen._handle, self.screen._class_name])

            def note(self, *event):
                self.events.append(list(event))
                self.set_setting("events", self.events)

            def changed(self, bar, progress, from_user):
                self.label.setText("Speed: %d" % progress)
                self.note("slide", progress, from_user)

            def stopped(self, bar):
                self.note("stop", int(bar.getProgress()), self.root.getX(), self.root.getY(), self.root.getHeight())

            def toggled(self, button, checked):
                self.note("toggle", checked, button.isChecked(), button.getText() if hasattr(button, "getText") else None)
        """))
        let reference = try XCTUnwrap(stack.stored(id, "root").array)
        let root: AyuBridgeValue = .object(["$handle": reference[0], "$class": reference[1]])
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        let mounted = XCTestExpectation(description: "container attached")
        stack.service.host.setMountContainer(container, pluginID: id) { mounted.fulfill() }
        await self.fulfillment(of: [mounted], timeout: 2)
        _ = try await stack.host(id, "ui.mount", ["target": root])
        _ = try await stack.host(id, "java.invoke", ["target": root, "name": .string("getWidth"), "args": .array([])])
        let native = try XCTUnwrap(container.subviews.first as? AyuBridgeView)
        let panel = try XCTUnwrap(native.bridgeChildren.first)
        XCTAssertEqual(panel.bridgeChildren.count, 3)
        let toggle = panel.bridgeChildren[1], wrap = panel.bridgeChildren[2]
        let thumb = try XCTUnwrap(toggle.switchControl)
        let label = try XCTUnwrap(wrap.bridgeChildren.first?.label), slider = try XCTUnwrap(wrap.bridgeChildren.last?.seekBar)

        // The height measured before the panel had a parent is the height the layout gave it, and it sits where it was put.
        let placed = stack.stored(id, "placed")
        XCTAssertEqual(placed["width"].integer, 220)
        XCTAssertEqual(placed["height"].integer, Int64(panel.bounds.height.rounded()), "\(placed)")
        XCTAssertGreaterThan(panel.bounds.height, 80)
        XCTAssertEqual(panel.bounds.width, 220)
        XCTAssertEqual(Double(panel.frame.minX), placed["x"].number)
        XCTAssertEqual(Double(panel.frame.minY), placed["y"].number)
        XCTAssertEqual(panel.frame.maxX, 300 - 12)
        XCTAssertEqual(panel.frame.maxY, 400 - 72, accuracy: 0.5)
        XCTAssertTrue(thumb.isOn)
        XCTAssertEqual(toggle.checkBoxButton?.title(for: .normal), "Turbo")
        XCTAssertEqual([slider.maximumValue, slider.value], [20, 5])
        XCTAssertEqual(slider.frame.width, 200)
        XCTAssertEqual(stack.stored(id, "events"), .null, "setting the bar up before its listener says nothing")

        slider.userBegan()
        slider.userMoved(to: 11.6)
        slider.userEnded()
        thumb.isOn = false
        toggle.perform(NSSelectorFromString("switchChanged"))
        let events = await stack.waitForStored(id, "events") { $0.array?.count == 3 }
        XCTAssertEqual(events, .array([
            .array([.string("slide"), .integer(12), .bool(true)]),
            .array([.string("stop"), .integer(12), placed["x"], placed["y"], placed["height"]]),
            .array([.string("toggle"), .bool(false), .bool(false), .string("Turbo")]),
        ]), "\(events)")
        XCTAssertEqual(label.text, "Speed: 12")
    }

    /// A file viewer as a plugin builds one: the text in a multi-line field inside a `ScrollView`, a scrollbar thumb
    /// the plugin moves itself from a `ViewTreeObserver` scroll listener, and a read-only switch that takes the
    /// field's key listener away and gives it one from a fresh field.
    func testAScrollListenerMovesAThumbAndAFieldLosesAndRegainsItsKeyListener() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_wave9_reader", """
        from android.text import InputType, SpannableStringBuilder, Spanned
        from android.text.style import ForegroundColorSpan
        from android.view import Gravity, ViewTreeObserver
        from android.widget import FrameLayout, LinearLayout, ScrollView, TextView
        from android_utils import OnClickListener
        from base_plugin import BasePlugin
        from java import dynamic_proxy
        from org.telegram.messenger import ApplicationLoader
        from org.telegram.ui.Components import EditTextBoldCursor

        \(AyuEndToEnd.recorder)


        class ReaderPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                context = self.context = ApplicationLoader.applicationContext
                lines = ["line %d of the file" % number for number in range(1, 7001)]
                content = "\\n".join(lines)
                builder = SpannableStringBuilder(content)
                builder.setSpan(ForegroundColorSpan(-16777216), 0, len(content), Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                offset = 0
                for line in lines:
                    builder.setSpan(ForegroundColorSpan(-65536), offset, offset + 4, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    offset += len(line) + 1
                self.set_setting("file", {"bytes": len(content), "spans": len(builder.getSpans(0, len(content), ForegroundColorSpan))})
                self.editor = EditTextBoldCursor(context)
                self.editor.setText(builder)
                self.editor.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_MULTI_LINE)
                self.editor.setSingleLine(False)
                row = LinearLayout(context)
                row.setOrientation(LinearLayout.HORIZONTAL)
                row.addView(self.editor, LinearLayout.LayoutParams(0, -2, 1.0))
                self.scroll = ScrollView(context)
                self.scroll.setLayoutParams(FrameLayout.LayoutParams(-1, -1))
                self.scroll.addView(row)
                container = FrameLayout(context)
                container.addView(self.scroll)
                self.thumb = TextView(context)
                params = FrameLayout.LayoutParams(7, 48)
                params.gravity = Gravity.END | Gravity.TOP
                self.thumb.setLayoutParams(params)
                container.addView(self.thumb)
                self.button = TextView(context)
                self.button.setText("read only")
                self.button.setOnClickListener(OnClickListener(lambda *args: self.toggle()))
                root = LinearLayout(context)
                root.setOrientation(LinearLayout.VERTICAL)
                root.addView(container, LinearLayout.LayoutParams(-1, 0, 1.0))
                root.addView(self.button, LinearLayout.LayoutParams(-1, 40))
                plugin = self

                class Watcher(dynamic_proxy(ViewTreeObserver.OnScrollChangedListener)):
                    def onScrollChanged(self):
                        plugin.move_thumb()

                self.scroll.getViewTreeObserver().addOnScrollChangedListener(Watcher())
                self.read_only, self.moves = False, []
                self.set_setting("root", [root._handle, root._class_name])

            def move_thumb(self):
                content_height = self.scroll.getChildAt(0).getHeight()
                view_height = self.scroll.getHeight()
                offset = self.scroll.getScrollY()
                top = int(offset / float(content_height - view_height) * max(0, view_height - self.thumb.getHeight()))
                params = self.thumb.getLayoutParams()
                params.topMargin = top
                self.thumb.setLayoutParams(params)
                self.moves.append([offset, content_height, view_height, top])
                self.set_setting("moves", self.moves)

            def toggle(self):
                self.read_only = not self.read_only
                if self.read_only:
                    self.editor.setKeyListener(None)
                else:
                    self.editor.setKeyListener(EditTextBoldCursor(self.context).getKeyListener())
                self.set_setting("mode", {"read_only": self.read_only, "keys": self.editor.getKeyListener() is not None,
                                          "lines": self.editor.getText().toString().count("\\n") + 1})
        """))
        let reference = try XCTUnwrap(stack.stored(id, "root").array)
        let root: AyuBridgeValue = .object(["$handle": reference[0], "$class": reference[1]])
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        let mounted = XCTestExpectation(description: "container attached")
        stack.service.host.setMountContainer(container, pluginID: id) { mounted.fulfill() }
        await self.fulfillment(of: [mounted], timeout: 2)
        _ = try await stack.host(id, "ui.mount", ["target": root])
        func flush() async throws { _ = try await stack.host(id, "java.invoke", ["target": root, "name": .string("getWidth"), "args": .array([])]) }
        try await flush()
        let native = try XCTUnwrap(container.subviews.first as? AyuBridgeView)
        let frame = native.bridgeChildren[0], button = native.bridgeChildren[1]
        let scrollView = frame.bridgeChildren[0], thumb = frame.bridgeChildren[1]
        let scroll = try XCTUnwrap(scrollView.scrollingView)
        let editorView = try XCTUnwrap(scrollView.bridgeChildren.first?.bridgeChildren.first)
        let editor = try XCTUnwrap(editorView.textView)
        // A file past the old limits (64 KiB, 1,024 spans): 7,000 lines, a span on the first word of each.
        XCTAssertEqual(stack.stored(id, "file"), .object(["bytes": .integer(152_892), "spans": .integer(7_001)]))
        XCTAssertEqual(editor.text.components(separatedBy: "\n").count, 7_000)
        func tint(_ index: Int) -> [CGFloat] {
            var red: CGFloat = 1, green: CGFloat = 1, blue: CGFloat = 1, alpha: CGFloat = 0
            (editor.attributedText.attribute(.foregroundColor, at: index, effectiveRange: nil) as? UIColor)?.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            return [red, green, blue, alpha]
        }
        XCTAssertEqual([tint(0), tint(5), tint(editor.attributedText.length - 4)], [[1, 0, 0, 1], [0, 0, 0, 1], [0, 0, 0, 1]])
        XCTAssertEqual(scroll.bounds.height, 360)
        XCTAssertGreaterThan(scroll.contentSize.height, 700)
        XCTAssertEqual(thumb.frame, CGRect(x: 293, y: 0, width: 7, height: 48))

        // Three offsets in one turn are one scroll for the listener; the thumb goes where the plugin computes.
        let span = scroll.contentSize.height - 360
        for offset in [100, 150, span / 2] { scroll.contentOffset = CGPoint(x: 0, y: offset) }
        let first = await stack.waitForStored(id, "moves") { $0.array?.count == 1 }
        let half = Int64((span / 2).rounded()), height = Int64(scroll.contentSize.height.rounded())
        let top = Int64(Double(half) / Double(height - 360) * 312)
        XCTAssertTrue([155, 156].contains(top))
        XCTAssertEqual(first, .array([.array([.integer(half), .integer(height), .integer(360), .integer(top)])]), "\(first)")
        try await flush()
        XCTAssertEqual(thumb.frame.minY, CGFloat(top))
        scroll.contentOffset = CGPoint(x: 0, y: span)
        let second = await stack.waitForStored(id, "moves") { $0.array?.count == 2 }
        XCTAssertEqual(second.array?.last?.array?.last, .integer(312))
        try await flush()
        XCTAssertEqual(thumb.frame.maxY, 360)

        func typed() -> Bool { editorView.textView(editor, shouldChangeTextIn: NSRange(location: 0, length: 0), replacementText: "x") }
        XCTAssertTrue(typed())
        button.perform(NSSelectorFromString("clicked"))
        let locked = await stack.waitForStored(id, "mode") { $0["read_only"] == .bool(true) }
        XCTAssertEqual(locked, .object(["read_only": .bool(true), "keys": .bool(false), "lines": .integer(7_000)]))
        XCTAssertFalse(editor.isEditable)
        XCTAssertTrue(editor.isSelectable)
        XCTAssertFalse(typed())
        button.perform(NSSelectorFromString("clicked"))
        let open = await stack.waitForStored(id, "mode") { $0["read_only"] == .bool(false) }
        XCTAssertEqual(open["keys"], .bool(true))
        XCTAssertTrue(editor.isEditable)
        XCTAssertTrue(typed())
    }

    /// The editor of a file viewer plugin, in the shape of `file_viewer_editor_pg`: a 150 KB source file is read,
    /// highlighted and shown in a field; the user edits it, searches it (counter, scroll to the match, next and
    /// previous), makes it read-only and saves it. Sending the saved file is not part of this: see the round notes.
    func testAFileIsOpenedHighlightedEditedSearchedLockedAndSaved() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_wave9_editor", """
        import os
        import re
        import tempfile
        from android.text import InputType, SpannableStringBuilder, Spanned, TextWatcher
        from android.text.style import BackgroundColorSpan, ForegroundColorSpan
        from android.util import TypedValue
        from android.widget import FrameLayout, LinearLayout, ScrollView, TextView
        from android_utils import OnClickListener
        from base_plugin import BasePlugin
        from java import dynamic_proxy
        from org.telegram.messenger import AndroidUtilities, ApplicationLoader
        from org.telegram.ui.Components import EditTextBoldCursor

        \(AyuEndToEnd.recorder)

        SEARCH_CURRENT_COLOR, SEARCH_HIGHLIGHT_COLOR = -256, -16711681


        class EditorPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                context = self.context = ApplicationLoader.applicationContext
                self.directory = tempfile.mkdtemp(prefix="ayu-editor-")
                self.path = os.path.join(self.directory, "source.py")
                lines = []
                for number in range(1, 4101):
                    line = "def function_%05d(value):  # line %d" % (number, number) if number % 2 else '    return "value %d" + str(%d)' % (number, number)
                    lines.append(line + "  # needle" if number in (10, 1500, 2900) else line)
                with open(self.path, "wb") as stream:
                    stream.write("\\n".join(lines).encode("utf-8"))
                self.matches, self.current, self.read_only, self.edits = [], [0], False, 0

                self.search = EditTextBoldCursor(context)
                self.search.setSingleLine(True)
                self.counter = TextView(context)
                previous, following = TextView(context), TextView(context)
                previous.setText("<")
                following.setText(">")
                bar = LinearLayout(context)
                bar.setOrientation(LinearLayout.HORIZONTAL)
                bar.addView(self.search, LinearLayout.LayoutParams(0, 40, 1.0))
                bar.addView(self.counter, LinearLayout.LayoutParams(60, 40))
                bar.addView(previous, LinearLayout.LayoutParams(30, 40))
                bar.addView(following, LinearLayout.LayoutParams(30, 40))

                self.editor = EditTextBoldCursor(context)
                self.numbers = TextView(context)
                row = LinearLayout(context)
                row.setOrientation(LinearLayout.HORIZONTAL)
                row.addView(self.numbers, LinearLayout.LayoutParams(40, -2))
                row.addView(self.editor, LinearLayout.LayoutParams(0, -2, 1.0))
                self.scroll = ScrollView(context)
                self.scroll.addView(row)
                self.status = TextView(context)
                self.lock, save = TextView(context), TextView(context)
                self.lock.setText("read only: off")
                save.setText("save")
                root = LinearLayout(context)
                root.setOrientation(LinearLayout.VERTICAL)
                root.addView(bar, LinearLayout.LayoutParams(-1, 40))
                root.addView(self.scroll, LinearLayout.LayoutParams(-1, 0, 1.0))
                root.addView(self.status, LinearLayout.LayoutParams(-1, 20))
                root.addView(self.lock, LinearLayout.LayoutParams(-1, 30))
                root.addView(save, LinearLayout.LayoutParams(-1, 30))
                plugin = self

                class EditorWatcher(dynamic_proxy(TextWatcher)):
                    def beforeTextChanged(self, s, start, count, after): pass
                    def onTextChanged(self, s, start, before, count): pass
                    def afterTextChanged(self, s):
                        txt = s.toString()
                        plugin.numbers.setText("\\n".join(str(i) for i in range(1, txt.count("\\n") + 2)))
                        plugin.show_status(txt, plugin.editor.getSelectionStart())
                        plugin.edits += 1
                        plugin.set_setting("edited", {"count": plugin.edits, "chars": len(txt), "head": txt[:8]})

                class SearchWatcher(dynamic_proxy(TextWatcher)):
                    def beforeTextChanged(self, s, start, count, after): pass
                    def onTextChanged(self, s, start, before, count): pass
                    def afterTextChanged(self, s):
                        plugin.apply_search(s.toString())
                        plugin.report()

                self.editor.addTextChangedListener(EditorWatcher())
                self.search.addTextChangedListener(SearchWatcher())
                previous.setOnClickListener(OnClickListener(lambda *args: (self.navigate(-1), self.report())))
                following.setOnClickListener(OnClickListener(lambda *args: (self.navigate(1), self.report())))
                self.lock.setOnClickListener(OnClickListener(lambda *args: self.toggle()))
                save.setOnClickListener(OnClickListener(lambda *args: self.save()))
                self.open_file()
                self.set_setting("root", [root._handle, root._class_name])

            def open_file(self):
                with open(self.path, "rb") as stream:
                    content = stream.read().decode("utf-8")
                builder = SpannableStringBuilder(content)
                builder.setSpan(ForegroundColorSpan(-16777216), 0, len(content), Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                for match in re.finditer(r"\\b(def|return)\\b", content):
                    builder.setSpan(ForegroundColorSpan(-65536), match.start(), match.end(), Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                for match in re.finditer(r"\\b\\d+\\b", content):
                    builder.setSpan(ForegroundColorSpan(-16711936), match.start(), match.end(), Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                for match in re.finditer(r'"[^"\\n]*"', content):
                    builder.setSpan(ForegroundColorSpan(-16776961), match.start(), match.end(), Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                for match in re.finditer(r"#[^\\n]*", content):
                    builder.setSpan(ForegroundColorSpan(-8355712), match.start(), match.end(), Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                self.editor.setText(builder)
                self.editor.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_MULTI_LINE)
                self.editor.setSingleLine(False)
                self.editor.setTextSize(TypedValue.COMPLEX_UNIT_DIP, 12)
                self.editor.setTextColor(-16777216)
                self.numbers.setTextSize(TypedValue.COMPLEX_UNIT_DIP, 12)
                self.numbers.setText("\\n".join(str(i) for i in range(1, content.count("\\n") + 2)))
                self.show_status(content, 0)
                self.set_setting("file", {"bytes": len(content.encode("utf-8")), "spans": len(builder.getSpans(0, len(content), ForegroundColorSpan))})

            def show_status(self, text, selection):
                before = text[:selection] if selection >= 0 else ""
                self.status.setText("lines %d chars %d line %d" % (text.count("\\n") + 1, len(text), before.count("\\n") + 1))

            def report(self):
                self.set_setting("search", {"total": len(self.matches), "current": self.current[0], "counter": str(self.counter.getText()),
                                            "found": len(self.editor.getText().getSpans(0, self.editor.getText().length(), BackgroundColorSpan))})

            def clear_search(self):
                try:
                    sp = self.editor.getText()
                    for span in sp.getSpans(0, sp.length(), BackgroundColorSpan):
                        sp.removeSpan(span)
                except Exception:
                    pass

            def apply_search(self, query):
                self.clear_search()
                del self.matches[:]
                if not query:
                    self.counter.setText("")
                    return
                txt = self.editor.getText().toString()
                low_txt, low_q, pos = txt.lower(), query.lower(), 0
                while True:
                    idx = low_txt.find(low_q, pos)
                    if idx == -1:
                        break
                    self.matches.append((idx, idx + len(query)))
                    pos = idx + 1
                if not self.matches:
                    self.counter.setText("0")
                    return
                self.current[0] = 0
                sp = self.editor.getText()
                for i, (s, e) in enumerate(self.matches):
                    sp.setSpan(BackgroundColorSpan(SEARCH_CURRENT_COLOR if i == 0 else SEARCH_HIGHLIGHT_COLOR), s, e, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                self.counter.setText("%d/%d" % (1, len(self.matches)))
                self.scroll_to_match(0)

            def scroll_to_match(self, idx):
                s, e = self.matches[idx]
                layout = self.editor.getLayout()
                if layout:
                    line = layout.getLineForOffset(s)
                    y = layout.getLineTop(line)
                    self.scroll.scrollTo(0, max(0, y - AndroidUtilities.dp(60)))
                    self.set_setting("scrolled", [idx, s, line, y])

            def navigate(self, delta):
                if not self.matches:
                    return
                total, old_idx = len(self.matches), self.current[0]
                new_idx = (old_idx + delta) % total
                s_old, e_old = self.matches[old_idx]
                sp = self.editor.getText()
                for span in sp.getSpans(s_old, e_old, BackgroundColorSpan):
                    sp.removeSpan(span)
                sp.setSpan(BackgroundColorSpan(SEARCH_HIGHLIGHT_COLOR), s_old, e_old, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                s_new, e_new = self.matches[new_idx]
                for span in sp.getSpans(s_new, e_new, BackgroundColorSpan):
                    sp.removeSpan(span)
                sp.setSpan(BackgroundColorSpan(SEARCH_CURRENT_COLOR), s_new, e_new, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                self.current[0] = new_idx
                self.counter.setText("%d/%d" % (new_idx + 1, total))
                self.scroll_to_match(new_idx)

            def toggle(self):
                self.read_only = not self.read_only
                self.editor.setEnabled(not self.read_only)
                self.editor.setCursorVisible(not self.read_only)
                self.lock.setText("read only: on" if self.read_only else "read only: off")
                if self.read_only:
                    self.editor.setKeyListener(None)
                else:
                    self.editor.setKeyListener(EditTextBoldCursor(self.context).getKeyListener())
                self.set_setting("mode", {"read_only": self.read_only, "keys": self.editor.getKeyListener() is not None})

            def save(self):
                content = self.editor.getText().toString()
                path = os.path.join(self.directory, "edited_source.py")
                with open(path, "wb") as stream:
                    stream.write(content.encode("utf-8"))
                self.set_setting("saved", {"path": path, "chars": len(content)})
        """))
        let reference = try XCTUnwrap(stack.stored(id, "root").array)
        let root: AyuBridgeValue = .object(["$handle": reference[0], "$class": reference[1]])
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 520))
        let mounted = XCTestExpectation(description: "container attached")
        stack.service.host.setMountContainer(container, pluginID: id) { mounted.fulfill() }
        await self.fulfillment(of: [mounted], timeout: 2)
        _ = try await stack.host(id, "ui.mount", ["target": root])
        func commands() async throws -> Int64 { try await stack.host(id, "host.metrics")["commands"].integer ?? 0 }
        func flush() async throws { _ = try await stack.host(id, "java.invoke", ["target": root, "name": .string("getWidth"), "args": .array([])]) }
        try await flush()
        let native = try XCTUnwrap(container.subviews.first as? AyuBridgeView)
        let bar = native.bridgeChildren[0], scrollView = native.bridgeChildren[1], status = native.bridgeChildren[2], lock = native.bridgeChildren[3], save = native.bridgeChildren[4]
        let searchView = bar.bridgeChildren[0], counter = bar.bridgeChildren[1], previous = bar.bridgeChildren[2], following = bar.bridgeChildren[3]
        let scroll = try XCTUnwrap(scrollView.scrollingView)
        let editorView = try XCTUnwrap(scrollView.bridgeChildren.first?.bridgeChildren.last)
        let editor = try XCTUnwrap(editorView.textView)
        let search = try XCTUnwrap(searchView.textField)
        func argb(_ key: NSAttributedString.Key, _ index: Int) -> UInt32? {
            guard let color = editor.attributedText.attribute(key, at: index, effectiveRange: nil) as? UIColor else { return nil }
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            return UInt32((alpha * 255).rounded()) << 24 | UInt32((red * 255).rounded()) << 16 | UInt32((green * 255).rounded()) << 8 | UInt32((blue * 255).rounded())
        }
        /// Where the field draws the character at `offset`.
        func lineTop(_ offset: Int) throws -> CGFloat {
            let start = try XCTUnwrap(editor.position(from: editor.beginningOfDocument, offset: offset))
            return editor.firstRect(for: try XCTUnwrap(editor.textRange(from: start, to: try XCTUnwrap(editor.position(from: start, offset: 1))))).minY
        }

        // Opened: every byte of the file, with the colours of its keywords, numbers, strings and comments.
        let file = await stack.waitForStored(id, "file") { $0["bytes"].integer != nil }
        let bytes = try XCTUnwrap(file["bytes"].integer), spans = try XCTUnwrap(file["spans"].integer)
        XCTAssertGreaterThan(bytes, 150_000)
        XCTAssertGreaterThan(spans, 10_000)
        XCTAssertEqual(Int64(editor.text.utf8.count), bytes)
        XCTAssertTrue(editor.text.hasPrefix("def function_00001(value):  # line 1\n    return \"value 2\" + str(2)\n"))
        XCTAssertEqual([0, 4, 28, 41, 48, 64].map { argb(.foregroundColor, $0) }, [0xFFFF0000, 0xFF000000, 0xFF808080, 0xFFFF0000, 0xFF0000FF, 0xFF00FF00])
        // `setText` reaches the watcher too, as on Android.
        _ = await stack.waitForStored(id, "edited") { $0["count"].integer == 1 }
        try await flush()
        XCTAssertEqual(status.label?.text?.hasPrefix("lines 4100 chars \(bytes) line "), true)
        XCTAssertEqual(native.bridgeChildren[1].bridgeChildren.first?.bridgeChildren.first?.label?.text?.hasSuffix("\n4099\n4100"), true)

        // The user types at the start: the watcher of a field of more than 64 KiB still hears it and reads the text.
        var before = try await commands()
        XCTAssertTrue(editorView.textView(editor, shouldChangeTextIn: NSRange(location: 0, length: 0), replacementText: "# "))
        editor.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: NSAttributedString(string: "# ", attributes: editor.typingAttributes))
        editorView.textViewDidChange(editor)
        let edited = await stack.waitForStored(id, "edited") { $0["count"].integer == 2 }
        print("wave9 editor: host requests for one typed edit of a \(bytes)-byte file: \((try await commands()) - before - 1)")
        XCTAssertEqual(edited, .object(["count": .integer(2), "chars": .integer(bytes + 2), "head": .string("# def fu")]))
        try await flush()
        XCTAssertEqual(status.label?.text?.hasPrefix("lines 4100 chars \(bytes + 2) line "), true)
        XCTAssertEqual([0, 2].map { argb(.foregroundColor, $0) }, [0xFF000000, 0xFFFF0000], "typed text takes the field's own colour")

        // Search: three matches, the first one current, the counter, and the scroll view at its line.
        func typeSearch(_ text: String) {
            search.text = text
            searchView.perform(NSSelectorFromString("textFieldChanged:"), with: search)
        }
        let text = editor.text as NSString
        var matches: [Int] = [], from = 0
        while true {
            let found = text.range(of: "needle", range: NSRange(location: from, length: text.length - from))
            guard found.location != NSNotFound else { break }
            matches.append(found.location); from = found.location + 1
        }
        XCTAssertEqual(matches.count, 3)
        before = try await commands()
        typeSearch("needle")
        var found = await stack.waitForStored(id, "search") { $0["total"].integer == 3 }
        print("wave9 editor: host requests for a search with 3 matches: \((try await commands()) - before - 1)")
        XCTAssertEqual(found, .object(["total": .integer(3), "current": .integer(0), "counter": .string("1/3"), "found": .integer(3)]))
        XCTAssertEqual(counter.label?.text, "1/3")
        XCTAssertEqual(matches.map { argb(.backgroundColor, $0) }, [0xFFFFFF00, 0xFF00FFFF, 0xFF00FFFF])
        XCTAssertEqual([matches[0] - 1, matches[0] + 6].map { argb(.backgroundColor, $0) }, [nil, nil])
        XCTAssertEqual(argb(.foregroundColor, matches[0]), 0xFF808080, "the comment's colour stays under the highlight")
        let limit = scroll.contentSize.height - scroll.bounds.height
        XCTAssertGreaterThan(limit, 10_000)
        XCTAssertEqual(scroll.contentOffset.y, max(0, try lineTop(matches[0]) - 60), accuracy: 2)
        XCTAssertGreaterThan(scroll.contentOffset.y, 0)

        // Next, next, then previous: the current colour moves and the scroll view follows.
        before = try await commands()
        following.perform(NSSelectorFromString("clicked"))
        found = await stack.waitForStored(id, "search") { $0["current"].integer == 1 }
        print("wave9 editor: host requests for one step to the next match: \((try await commands()) - before - 1)")
        XCTAssertEqual(found["counter"], .string("2/3"))
        XCTAssertEqual(found["found"], .integer(3))
        XCTAssertEqual(matches.map { argb(.backgroundColor, $0) }, [0xFF00FFFF, 0xFFFFFF00, 0xFF00FFFF])
        XCTAssertEqual(scroll.contentOffset.y, try lineTop(matches[1]) - 60, accuracy: 2)
        following.perform(NSSelectorFromString("clicked"))
        found = await stack.waitForStored(id, "search") { $0["current"].integer == 2 }
        XCTAssertEqual(scroll.contentOffset.y, try lineTop(matches[2]) - 60, accuracy: 2)
        previous.perform(NSSelectorFromString("clicked"))
        found = await stack.waitForStored(id, "search") { $0["current"].integer == 1 }
        XCTAssertEqual(matches.map { argb(.backgroundColor, $0) }, [0xFF00FFFF, 0xFFFFFF00, 0xFF00FFFF])
        XCTAssertEqual(scroll.contentOffset.y, try lineTop(matches[1]) - 60, accuracy: 2)

        // The user types before the matches: the highlights move with the text. An empty query takes them off.
        XCTAssertTrue(editorView.textView(editor, shouldChangeTextIn: NSRange(location: 0, length: 0), replacementText: "!"))
        editor.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: NSAttributedString(string: "!", attributes: editor.typingAttributes))
        editorView.textViewDidChange(editor)
        _ = await stack.waitForStored(id, "edited") { $0["count"].integer == 3 }
        XCTAssertEqual(matches.map { argb(.backgroundColor, $0 + 1) }, [0xFF00FFFF, 0xFFFFFF00, 0xFF00FFFF])
        XCTAssertNil(argb(.backgroundColor, matches[0]))
        typeSearch("")
        found = await stack.waitForStored(id, "search") { $0["total"].integer == 0 }
        XCTAssertEqual(found, .object(["total": .integer(0), "current": .integer(1), "counter": .string(""), "found": .integer(0)]))
        XCTAssertEqual(matches.map { argb(.backgroundColor, $0 + 1) }, [nil, nil, nil])
        XCTAssertEqual(argb(.foregroundColor, matches[1] + 1), 0xFF808080)

        // Read-only and back.
        func typed() -> Bool { editorView.textView(editor, shouldChangeTextIn: NSRange(location: 0, length: 0), replacementText: "x") }
        lock.perform(NSSelectorFromString("clicked"))
        let locked = await stack.waitForStored(id, "mode") { $0["read_only"] == .bool(true) }
        XCTAssertEqual(locked["keys"], .bool(false))
        try await flush()
        XCTAssertEqual(lock.label?.text, "read only: on")
        XCTAssertFalse(typed())
        lock.perform(NSSelectorFromString("clicked"))
        _ = await stack.waitForStored(id, "mode") { $0["read_only"] == .bool(false) }
        try await flush()
        XCTAssertTrue(typed())

        // Saved: the file holds what the field shows, the user's edits included.
        before = try await commands()
        save.perform(NSSelectorFromString("clicked"))
        let saved = await stack.waitForStored(id, "saved") { $0["path"].string != nil }
        print("wave9 editor: host requests for saving: \((try await commands()) - before - 1)")
        let written = try String(contentsOfFile: try XCTUnwrap(saved["path"].string), encoding: .utf8)
        XCTAssertEqual(written, editor.text)
        XCTAssertTrue(written.hasPrefix("!# def function_00001(value):"))
        XCTAssertEqual(Int64(written.utf8.count), bytes + 3)
    }
}
