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
        try await host.flush(text)
        checkSpans(base: 0xFFFFFF00)
        _ = try await host.invoke(text, "setTextSize", [.integer(0), .number(30)])
        try await host.flush(text)
        checkSpans(base: 0xFFFFFF00)
        XCTAssertEqual((drawn(.font, 8) as? UIFont)?.pointSize, 30)
        _ = try await host.invoke(text, "setLetterSpacing", [.number(0.1)])
        try await host.flush(text)
        checkSpans(base: 0xFFFFFF00)
        XCTAssertEqual(drawn(.kern, 0) as? CGFloat ?? 0, 3, accuracy: 0.01)
        _ = try await host.invoke(text, "setLetterSpacing", [.number(0)])
        try await host.flush(text)
        checkSpans(base: 0xFFFFFF00)

        // The layout measures the drawn text.
        let found = try await self.layout(host, text)
        XCTAssertEqual(found.starts, [0, Int64(source.utf16.count)])

        // Plain text has no spans, and the label's own colour and font are back.
        _ = try await host.invoke(text, "setText", [.string("ab cd")])
        try await host.flush(text)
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

    func testASeekBarMovesInWholeStepsAndItsListenerHearsWhoMovedIt() async throws {
        let host = try await AyuMemberTestHost(registry: try AyuBridgeClassRegistry.standard.adding([AyuBridgeClassAdapter(name: "android.content.Context", constructor: { _, _ in [:] })]))
        let context = try await host.construct("android.content.Context")
        let bar = try await host.construct("android.widget.SeekBar", [context])
        func read(_ name: String) async throws -> Int64? { try await host.invoke(bar, name).integer }
        try await XCTAssertEqualAsync(try await read("getMax"), 100)
        try await XCTAssertEqualAsync(try await read("getMin"), 0)
        try await XCTAssertEqualAsync(try await read("getProgress"), 0)
        let listener = try await host.proxy("android.widget.SeekBar$OnSeekBarChangeListener",
                                            ["onProgressChanged": "changed", "onStartTrackingTouch": "start", "onStopTrackingTouch": "stop"])
        _ = try await host.invoke(bar, "setOnSeekBarChangeListener", [listener])
        // A new limit reports the progress, moved or not; a progress only when it changes, clamped to the limits.
        _ = try await host.invoke(bar, "setMax", [.integer(10)])
        _ = try await host.invoke(bar, "setProgress", [.integer(7)])
        _ = try await host.invoke(bar, "setProgress", [.integer(7)])
        _ = try await host.invoke(bar, "setProgress", [.integer(99), .bool(true)])
        _ = try await host.invoke(bar, "incrementProgressBy", [.integer(-4)])
        try await XCTAssertEqualAsync(try await read("getProgress"), 6)
        let native = try await host.mount(bar, size: CGSize(width: 200, height: 60))
        let slider = try XCTUnwrap(native.seekBar)
        XCTAssertEqual(slider.frame.width, 200)
        XCTAssertEqual([slider.minimumValue, slider.maximumValue, slider.value], [0, 10, 6])
        // A drag: the thumb rests on whole steps and each new step is reported once, as the user's.
        slider.userBegan()
        slider.userMoved(to: 3.6)
        slider.userMoved(to: 3.8)
        slider.userMoved(to: 2.2)
        slider.userEnded()
        XCTAssertEqual(slider.value, 2)
        try await XCTAssertEqualAsync(try await read("getProgress"), 2)
        _ = try await host.invoke(bar, "setMin", [.integer(5)])
        try await XCTAssertEqualAsync(try await read("getProgress"), 5)
        let heard = await host.deliveredCallbacks(count: 10)
        XCTAssertEqual(heard.map(\.id), ["changed", "changed", "changed", "changed", "start", "changed", "changed", "stop", "changed"])
        XCTAssertEqual(heard.filter { $0.id == "changed" }.map { Array($0.arguments.suffix(2)) }, [
            [.integer(0), .bool(false)], [.integer(7), .bool(false)], [.integer(10), .bool(false)], [.integer(6), .bool(false)],
            [.integer(4), .bool(true)], [.integer(2), .bool(true)], [.integer(5), .bool(false)],
        ])
        XCTAssertEqual(heard.first?.arguments.first?["$handle"], bar["$handle"], "\(String(describing: heard.first))")

        _ = try await host.invoke(bar, "setOnSeekBarChangeListener", [.null])
        _ = try await host.invoke(bar, "setProgress", [.integer(9)])
        let runnable = try await host.proxy("java.lang.Runnable", ["run": "run"])
        let wrong = await host.failure { try await host.invoke(bar, "setOnSeekBarChangeListener", [runnable]) }
        XCTAssertEqual(wrong, "UNSUPPORTED_API")
        let text = await host.failure { try await host.invoke(bar, "setProgress", [.string("9")]) }
        XCTAssertEqual(text, "INVALID_ARGUMENTS")
        let plain = try await host.construct("android.widget.TextView")
        let other = await host.failure { try await host.invoke(plain, "setOnSeekBarChangeListener", [listener]) }
        XCTAssertEqual(other, "UNSUPPORTED_API")
        let after = await host.deliveredCallbacks(count: 10, timeout: 0.2)
        XCTAssertEqual(after.count, 9)
    }

    func testASwitchIsACompoundButtonWithItsTextAndAThumb() async throws {
        let host = try await AyuMemberTestHost(registry: try AyuBridgeClassRegistry.standard.adding([AyuBridgeClassAdapter(name: "android.content.Context", constructor: { _, _ in [:] })]))
        let context = try await host.construct("android.content.Context")
        let toggle = try await host.construct("android.widget.Switch", [context])
        _ = try await host.invoke(toggle, "setText", [.string("Wi-Fi")])
        _ = try await host.invoke(toggle, "setChecked", [.bool(true)])
        let listener = try await host.proxy("android.widget.CompoundButton$OnCheckedChangeListener", ["onCheckedChanged": "checked"])
        _ = try await host.invoke(toggle, "setOnCheckedChangeListener", [listener])
        let native = try await host.mount(toggle, size: CGSize(width: 240, height: 60))
        let thumb = try XCTUnwrap(native.switchControl), text = try XCTUnwrap(native.checkBoxButton)
        XCTAssertTrue(thumb.isOn)
        XCTAssertEqual(text.title(for: .normal), "Wi-Fi")
        XCTAssertNil(text.image(for: .normal))
        // The thumb sits at the end of the row, after the text.
        XCTAssertEqual(thumb.frame.maxX, native.bounds.width, accuracy: 0.5)
        XCTAssertLessThanOrEqual(text.frame.maxX, thumb.frame.minX)
        let alone = try XCTUnwrap(native.label).sizeThatFits(.zero)
        XCTAssertEqual(native.sizeThatFits(.zero).width, alone.width + 8 + thumb.bounds.width, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(native.sizeThatFits(.zero).height, thumb.bounds.height)
        try await XCTAssertEqualAsync(try await host.invoke(toggle, "isChecked"), .bool(true))
        // The user flips the thumb; the program sets it back; setting the same state says nothing.
        thumb.isOn = false
        native.perform(NSSelectorFromString("switchChanged"))
        try await XCTAssertEqualAsync(try await host.invoke(toggle, "isChecked"), .bool(false))
        _ = try await host.invoke(toggle, "setChecked", [.bool(true)])
        _ = try await host.invoke(toggle, "setChecked", [.bool(true)])
        try await host.flush(toggle)
        XCTAssertTrue(thumb.isOn)
        let heard = await host.deliveredCallbacks(count: 2)
        XCTAssertEqual(heard.map { [$0.arguments.last ?? .null] }, [[.bool(false)], [.bool(true)]])
        XCTAssertEqual(heard.first?.arguments.first?["$handle"], toggle["$handle"])
    }

    func testSetXMovesAViewFromWhereTheLayoutLeftItAndMeasureAnswersTheLayoutEngine() async throws {
        let host = try await AyuMemberTestHost()
        let root = try await host.construct("android.widget.FrameLayout")
        let child = try await host.construct("android.view.View")
        let params = try await host.construct("android.widget.FrameLayout$LayoutParams", [.integer(50), .integer(40)])
        _ = try await host.invoke(params, "setMargins", [.integer(10), .integer(20), .integer(0), .integer(0)])
        _ = try await host.invoke(root, "addView", [child, params])
        _ = try await host.mount(root, size: CGSize(width: 300, height: 200))
        func number(_ name: String) async throws -> Double? { try await host.invoke(child, name).number }
        try await XCTAssertEqualAsync(try await number("getX"), 10)
        _ = try await host.invoke(child, "setX", [.number(100)])
        _ = try await host.invoke(child, "setY", [.number(5.5)])
        try await XCTAssertEqualAsync(try await number("getX"), 100)
        try await XCTAssertEqualAsync(try await number("getY"), 5.5)
        try await XCTAssertEqualAsync(try await number("getTranslationX"), 90)
        try await XCTAssertEqualAsync(try await number("getTranslationY"), -14.5)
        _ = try await host.invoke(child, "setTranslationX", [.number(0)])
        try await XCTAssertEqualAsync(try await number("getX"), 10)

        // A panel that is not in any parent yet: its width given, its height asked.
        let panel = try await host.construct("android.widget.LinearLayout")
        _ = try await host.invoke(panel, "setOrientation", [.integer(1)])
        _ = try await host.invoke(panel, "setPadding", [.integer(10), .integer(10), .integer(10), .integer(10)])
        for line in ["one", self.words] {
            let text = try await host.construct("android.widget.TextView")
            _ = try await host.invoke(text, "setText", [.string(line)])
            _ = try await host.invoke(panel, "addView", [text, try await host.construct("android.widget.LinearLayout$LayoutParams", [.integer(-1), .integer(-2)])])
        }
        func measured(_ width: Int64, _ height: Int64) async throws -> [Int64?] {
            _ = try await host.invoke(panel, "measure", [.integer(width), .integer(height)])
            return [try await host.invoke(panel, "getMeasuredWidth").integer, try await host.invoke(panel, "getMeasuredHeight").integer]
        }
        let exactly: Int64 = 1 << 30, atMost = Int64(Int32(bitPattern: 2 << 30))
        let narrow = try await measured(exactly | 200, 0), wide = try await measured(exactly | 280, 0)
        XCTAssertEqual([narrow[0], wide[0]], [200, 280])
        XCTAssertGreaterThan(try XCTUnwrap(narrow[1]), try XCTUnwrap(wide[1]), "narrower text takes more lines")
        XCTAssertGreaterThan(try XCTUnwrap(wide[1]), 40)
        try await XCTAssertEqualAsync(try await measured(exactly | 200, atMost | 50), [200, 50])
        try await XCTAssertEqualAsync(try await measured(exactly | 200, exactly | 333), [200, 333])
        let free = try await measured(0, 0)
        XCTAssertGreaterThan(try XCTUnwrap(free[0]), 280)
        try await XCTAssertEqualAsync(try await host.invoke(panel, "getWidth").integer, 0)
        let bad = await host.failure { try await host.invoke(panel, "measure", [.integer(200)]) }
        XCTAssertEqual(bad, "INVALID_ARGUMENTS")
        // In a parent the layout decides: the measured size is the laid-out one.
        _ = try await host.invoke(root, "addView", [panel, try await host.construct("android.widget.FrameLayout$LayoutParams", [.integer(120), .integer(-2)])])
        try await XCTAssertEqualAsync(try await host.invoke(panel, "getMeasuredWidth").integer, 120)
        try await XCTAssertEqualAsync(try await host.invoke(panel, "getMeasuredHeight").integer, try await host.invoke(panel, "getHeight").integer)
    }

    func testScrollListenerCoalescesWhileItsPreviousCallbackIsInFlight() async throws {
        let pending = AyuTestBox<[AyuPluginNativeHost.Delivery]>([])
        let host = try await AyuMemberTestHost(delivery: { delivery in pending.update { $0.append(delivery) } })
        let scroll = try await host.construct("android.widget.HorizontalScrollView")
        let content = try await host.construct("android.view.View")
        let size = try await host.construct("android.widget.FrameLayout$LayoutParams", [.integer(1000), .integer(-1)])
        _ = try await host.invoke(scroll, "addView", [content, size])
        let native = try await host.mount(scroll)
        let scrolling = try XCTUnwrap(native.scrollingView)
        let listener = try await host.proxy("android.view.View$OnScrollChangeListener", ["onScrollChange": "position"])
        scrolling.contentOffset.x = 10
        _ = try await host.invoke(scroll, "setOnScrollChangeListener", [listener])
        try await host.flush(scroll)
        func next(_ index: Int) async throws -> AyuPluginNativeHost.Delivery {
            let deadline = Date().addingTimeInterval(2)
            while pending.value.count <= index, Date() < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
            return try XCTUnwrap(pending.value.dropFirst(index).first)
        }
        scrolling.contentOffset.x = 20
        let first = try await next(0)
        XCTAssertEqual(first.callbackID, "position")
        XCTAssertEqual(first.arguments, [scroll, .integer(20), .integer(0), .integer(10), .integer(0)])
        first.started()
        for offset in [30, 40, 50] { scrolling.contentOffset = CGPoint(x: offset, y: 0) }
        try await host.flush(scroll)
        XCTAssertEqual(pending.value.count, 1)
        first.completion()
        let second = try await next(1)
        XCTAssertEqual(second.arguments, [scroll, .integer(50), .integer(0), .integer(20), .integer(0)])
        second.started()
        scrolling.contentOffset.x = 80
        _ = try await host.invoke(scroll, "setOnScrollChangeListener", [.null])
        try await host.flush(scroll)
        second.completion()
        scrolling.contentOffset.x = 100
        try await host.flush(scroll)
        XCTAssertEqual(pending.value.count, 2)
        let wrongAxis = await host.failure { try await host.invoke(scroll, "smoothScrollBy", [.integer(0), .integer(30)]) }
        XCTAssertEqual(wrongAxis, "UNSUPPORTED_API")
        _ = try await host.invoke(scroll, "smoothScrollBy", [.integer(-20), .integer(0)])
    }

    func testScrollWatchersHearTheirTreeOncePerTurn() async throws {
        let host = try await AyuMemberTestHost()
        let root = try await host.construct("android.widget.FrameLayout")
        let scroll = try await host.construct("android.widget.ScrollView")
        let content = try await host.construct("android.view.View")
        let sibling = try await host.construct("android.view.View")
        let stranger = try await host.construct("android.view.View")
        _ = try await host.invoke(scroll, "addView", [content, try await host.construct("android.widget.FrameLayout$LayoutParams", [.integer(-1), .integer(1000)])])
        _ = try await host.invoke(root, "addView", [scroll, try await host.construct("android.widget.FrameLayout$LayoutParams", [.integer(200), .integer(100)])])
        _ = try await host.invoke(root, "addView", [sibling, try await host.construct("android.widget.FrameLayout$LayoutParams", [.integer(10), .integer(10)])])
        let native = try await host.mount(root, size: CGSize(width: 300, height: 200))
        let scrolling = try XCTUnwrap(native.bridgeChildren.first?.scrollingView)
        func turn() async { await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } } }

        // Nobody listens: nothing is sent.
        scrolling.contentOffset = CGPoint(x: 0, y: 10)
        await turn()
        // A watcher anywhere in the tree hears a scroll in it; one in another tree does not.
        _ = try await host.call("ui.scroll_watch", ["view": sibling, "callback": .object(["$callback": .string("sibling")])])
        _ = try await host.call("ui.scroll_watch", ["view": scroll, "callback": .object(["$callback": .string("scroll")])])
        _ = try await host.call("ui.scroll_watch", ["view": stranger, "callback": .object(["$callback": .string("stranger")])])
        for offset in [20, 30, 40] { scrolling.contentOffset = CGPoint(x: 0, y: offset) }
        await turn()
        _ = try await host.invoke(scroll, "scrollTo", [.integer(0), .integer(300)])
        try await host.flush(scroll)
        await turn()
        XCTAssertEqual(scrolling.contentOffset.y, 300)
        // The same offset again is no scroll.
        _ = try await host.invoke(scroll, "scrollTo", [.integer(0), .integer(300)])
        try await host.flush(scroll)
        await turn()
        let heard = await host.deliveredCallbacks(count: 4)
        XCTAssertEqual(heard.map(\.id).sorted(), ["scroll", "scroll", "sibling", "sibling"])
        XCTAssertEqual(heard.first { $0.id == "scroll" }?.arguments, [scroll])
        _ = try await host.call("ui.scroll_watch", ["view": scroll, "callback": .null])
        _ = try await host.call("ui.scroll_watch", ["view": sibling, "callback": .null])
        scrolling.contentOffset = CGPoint(x: 0, y: 5)
        await turn()
        let after = await host.deliveredCallbacks(count: 5, timeout: 0.2)
        XCTAssertEqual(after.count, 4)
        let bad = await host.failure { try await host.call("ui.scroll_watch", ["view": scroll]) }
        XCTAssertEqual(bad, "INVALID_ARGUMENTS")
    }

    func testAFieldWithoutAKeyListenerTakesNoTypingAndKeepsItsText() async throws {
        for multiline in [false, true] {
            let host = try await AyuMemberTestHost()
            let field = try await host.construct("android.widget.EditText")
            if multiline { _ = try await host.invoke(field, "setInputType", [.integer(0x2_0001)]) }
            _ = try await host.invoke(field, "setText", [.string("abc")])
            let native = try await host.mount(field, size: CGSize(width: 200, height: 80))
            func typed() -> Bool {
                let end = NSRange(location: 3, length: 0)
                if let editor = native.textView { return native.textView(editor, shouldChangeTextIn: end, replacementText: "x") }
                return native.textField(try! XCTUnwrap(native.textField), shouldChangeCharactersIn: end, replacementString: "x")
            }
            XCTAssertEqual(native.textView != nil, multiline)
            try await XCTAssertEqualAsync(try await host.call("ui.text_editable", ["view": field]), .bool(true))
            XCTAssertTrue(typed())
            try await XCTAssertEqualAsync(try await host.call("ui.text_editable", ["view": field, "editable": .bool(false)]), .bool(false))
            try await XCTAssertEqualAsync(try await host.call("ui.text_editable", ["view": field]), .bool(false))
            XCTAssertFalse(typed())
            if let editor = native.textView {
                XCTAssertFalse(editor.isEditable)
                XCTAssertTrue(editor.isSelectable)
            } else {
                XCTAssertNotNil(native.textField?.inputView, "no keyboard for a field that takes no keys")
                XCTAssertEqual(native.textField?.isEnabled, true)
            }
            // The program still sets the text, and disabling and enabling the view does not bring typing back.
            _ = try await host.invoke(field, "setText", [.string("abcd")])
            _ = try await host.invoke(field, "setEnabled", [.bool(false)])
            _ = try await host.invoke(field, "setEnabled", [.bool(true)])
            try await host.flush(field)
            XCTAssertEqual(native.inputText, "abcd")
            XCTAssertFalse(typed())
            if let editor = native.textView { XCTAssertFalse(editor.isEditable) }
            try await XCTAssertEqualAsync(try await host.call("ui.text_editable", ["view": field, "editable": .bool(true)]), .bool(true))
            XCTAssertTrue(typed())
            if let editor = native.textView { XCTAssertTrue(editor.isEditable) } else { XCTAssertNil(native.textField?.inputView) }
        }
        let host = try await AyuMemberTestHost()
        let label = try await host.construct("android.widget.TextView")
        let other = await host.failure { try await host.call("ui.text_editable", ["view": label]) }
        XCTAssertEqual(other, "UNSUPPORTED_API")
    }

    private func spanned(_ text: String, _ spans: [[AyuBridgeValue]]) -> AyuBridgeValue {
        .object(["$text": .string(text), "spans": .array(spans.map { .array($0) })])
    }

    private func argb(_ value: Any?) -> UInt32? {
        guard let color = value as? UIColor else { return nil }
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return UInt32((alpha * 255).rounded()) << 24 | UInt32((red * 255).rounded()) << 16 | UInt32((green * 255).rounded()) << 8 | UInt32((blue * 255).rounded())
    }

    func testASpannedTextOfTheSDKIsDrawnInALabelAndCheckedOnArrival() async throws {
        let host = try await AyuMemberTestHost()
        let text = try await host.construct("android.widget.TextView")
        _ = try await host.invoke(text, "setTextSize", [.integer(0), .number(20)])
        _ = try await host.invoke(text, "setText", [self.spanned("big small bold", [
            [.integer(0), .integer(3), .string("relative_size"), .number(1.5)], [.integer(4), .integer(9), .string("absolute_size"), .integer(10)],
            [.integer(10), .integer(14), .string("style"), .integer(1)], [.integer(0), .integer(3), .string("foreground"), .integer(-65536)],
        ])])
        let native = try await host.mount(text, size: CGSize(width: 300, height: 200))
        let label = try XCTUnwrap(native.label)
        func font(_ index: Int) -> UIFont? { label.attributedText?.attribute(.font, at: index, effectiveRange: nil) as? UIFont }
        XCTAssertEqual(label.attributedText?.string, "big small bold")
        XCTAssertEqual([0, 3, 4, 10].map { font($0)?.pointSize }, [30, 20, 10, 20])
        XCTAssertEqual([3, 10].map { font($0)?.fontDescriptor.symbolicTraits.contains(.traitBold) }, [false, true])
        XCTAssertEqual(self.argb(label.attributedText?.attribute(.foregroundColor, at: 0, effectiveRange: nil)), 0xFFFF0000)

        // Every range and value is checked: nothing malformed is drawn.
        let malformed: [AyuBridgeValue] = [
            self.spanned("ab", [[.integer(0), .integer(3), .string("underline"), .null]]),
            self.spanned("ab", [[.integer(1), .integer(1), .string("underline"), .null]]),
            self.spanned("ab", [[.integer(0), .integer(2), .string("blink"), .null]]),
            self.spanned("ab", [[.integer(0), .integer(2), .string("foreground"), .string("red")]]),
            self.spanned("ab", [[.integer(0), .integer(2), .string("style"), .integer(7)]]),
            self.spanned("ab", [[.integer(0), .integer(2), .string("underline")]]),
            .object(["$text": .string("ab")]),
            .object(["$text": .string("ab"), "spans": .array([]), "more": .null]),
        ]
        for value in malformed {
            let code = await host.failure { try await host.invoke(text, "setText", [value]) }
            XCTAssertEqual(code, "INVALID_ARGUMENTS", "\(value)")
        }
        // A text container holds 1 MiB of text; a plain string for a label may be as long.
        let long = String(repeating: "a", count: AyuBridgeTextSpans.textByteLimit + 1)
        let tooLong = await host.failure { try await host.invoke(text, "setText", [self.spanned(long, [[.integer(0), .integer(1), .string("underline"), .null]])]) }
        XCTAssertEqual(tooLong, "RESOURCE_LIMIT")
        let plainTooLong = await host.failure { try await host.invoke(text, "setText", [.string(long)]) }
        XCTAssertEqual(plainTooLong, "RESOURCE_LIMIT")
        _ = try await host.invoke(text, "setText", [.string(String(repeating: "word ", count: 40_000))])
        try await host.flush(text)
        XCTAssertEqual(label.text?.utf8.count, 200_000)
        XCTAssertNil(label.attributedText?.attribute(.underlineStyle, at: 0, effectiveRange: nil))
        // A source file with a span on every token: 600 KB of text and 20,000 spans in one request.
        let token = String(repeating: "x", count: 29) + " "
        let source = String(repeating: token, count: 20_000)
        let started = Date()
        var tokens: [[AyuBridgeValue]] = []
        for index in 0..<20_000 {
            let start = Int64(index * 30), tint: Int64 = index % 2 == 0 ? -65536 : -16776961
            tokens.append([.integer(start), .integer(start + 29), .string("foreground"), .integer(tint)])
        }
        _ = try await host.invoke(text, "setText", [self.spanned(source, tokens)])
        try await host.flush(text)
        print("wave9 spans: 600 KB with 20,000 spans set in \(Date().timeIntervalSince(started)) s")
        XCTAssertEqual(label.attributedText?.length, 600_000)
        func color(_ index: Int) -> UInt32? { self.argb(label.attributedText?.attribute(.foregroundColor, at: index, effectiveRange: nil)) }
        let gap: UInt32? = color(599_999)
        XCTAssertEqual(color(0), 0xFFFF0000)
        XCTAssertEqual(color(29), gap)
        XCTAssertEqual(color(30), 0xFF0000FF)
        XCTAssertEqual(color(599_970), 0xFF0000FF)
        XCTAssertNotEqual(gap, 0xFF0000FF)
        // Only `setText` takes one.
        let hint = await host.failure { try await host.invoke(text, "setContentDescription", [self.spanned("ab", [])]) }
        XCTAssertEqual(hint, "INVALID_ARGUMENTS")
    }

    func testAFieldKeepsTheSpansOfItsTextThroughRestylingTypingAndEdits() async throws {
        let host = try await AyuMemberTestHost()
        let field = try await host.construct("android.widget.EditText")
        _ = try await host.invoke(field, "setTextColor", [.integer(-1)])
        _ = try await host.invoke(field, "setTextSize", [.integer(0), .number(20)])
        _ = try await host.invoke(field, "setText", [self.spanned("red plain\nbig", [
            [.integer(0), .integer(3), .string("foreground"), .integer(-65536)], [.integer(4), .integer(9), .string("background"), .integer(-256)],
            [.integer(10), .integer(13), .string("relative_size"), .number(2)],
        ])])
        let native = try await host.mount(field, size: CGSize(width: 300, height: 200))
        let editor = try XCTUnwrap(native.textView, "a text with a line break makes the field multi-line")
        func drawn(_ key: NSAttributedString.Key, _ index: Int) -> Any? { editor.attributedText.attribute(key, at: index, effectiveRange: nil) }
        func size(_ index: Int) -> CGFloat? { (drawn(.font, index) as? UIFont)?.pointSize }
        XCTAssertEqual(editor.text, "red plain\nbig")
        XCTAssertEqual([0, 4].map { self.argb(drawn(.foregroundColor, $0)) }, [0xFFFF0000, 0xFFFFFFFF])
        XCTAssertEqual([3, 4, 8, 9].map { self.argb(drawn(.backgroundColor, $0)) }, [nil, 0xFFFFFF00, 0xFFFFFF00, nil])
        XCTAssertEqual([0, 10].map(size), [20, 40])

        // The field's own colour and size change under the spans.
        _ = try await host.invoke(field, "setTextColor", [.integer(-16711936)])
        _ = try await host.invoke(field, "setTextSize", [.integer(0), .number(10)])
        try await host.flush(field)
        XCTAssertEqual([0, 4].map { self.argb(drawn(.foregroundColor, $0)) }, [0xFFFF0000, 0xFF00FF00])
        XCTAssertEqual(self.argb(drawn(.backgroundColor, 4)), 0xFFFFFF00)
        XCTAssertEqual([0, 10].map(size), [10, 20])

        // What is typed takes the field's own colour, and an edit by the program moves the runs with the text.
        XCTAssertTrue(native.textView(editor, shouldChangeTextIn: NSRange(location: 3, length: 0), replacementText: "x"))
        XCTAssertEqual(self.argb(editor.typingAttributes[.foregroundColor]), 0xFF00FF00)
        _ = try await host.call("ui.text_replace", ["view": field, "start": .integer(0), "end": .integer(0), "text": .string(">> "), "depth": .integer(0)])
        XCTAssertEqual(editor.text, ">> red plain\nbig")
        XCTAssertEqual([0, 3, 5, 6].map { self.argb(drawn(.foregroundColor, $0)) }, [0xFF00FF00, 0xFFFF0000, 0xFFFF0000, 0xFF00FF00])
        XCTAssertEqual(self.argb(drawn(.backgroundColor, 7)), 0xFFFFFF00)

        // Plain text has no spans, and the field's own colour and size are back.
        _ = try await host.invoke(field, "setText", [.string("plain")])
        try await host.flush(field)
        XCTAssertEqual(editor.text, "plain")
        XCTAssertNil(drawn(.backgroundColor, 4))
        XCTAssertEqual(self.argb(drawn(.foregroundColor, 0)), 0xFF00FF00)
        XCTAssertEqual(size(0), 10)

        // A single-line field draws them too, and a command that is not about font or colour leaves them.
        let other = try await AyuMemberTestHost()
        let line = try await other.construct("android.widget.EditText")
        _ = try await other.invoke(line, "setText", [self.spanned("ab cd", [[.integer(0), .integer(2), .string("foreground"), .integer(-65536)]])])
        _ = try await other.invoke(line, "setGravity", [.integer(17)])
        let single = try await other.mount(line, size: CGSize(width: 200, height: 60))
        let input = try XCTUnwrap(single.textField)
        XCTAssertNil(single.textView)
        XCTAssertEqual(self.argb(input.attributedText?.attribute(.foregroundColor, at: 0, effectiveRange: nil)), 0xFFFF0000)
        XCTAssertNotEqual(self.argb(input.attributedText?.attribute(.foregroundColor, at: 3, effectiveRange: nil)), 0xFFFF0000)
    }

    func testAFieldHoldsTheSpansOfItsLiveTextMovesThemWithEveryEditAndPutsBackWhatWasUnder() async throws {
        let host = try await AyuMemberTestHost()
        let field = try await host.construct("android.widget.EditText")
        _ = try await host.invoke(field, "setTextColor", [.integer(-1)])
        _ = try await host.invoke(field, "setTextSize", [.integer(0), .number(10)])
        _ = try await host.invoke(field, "setText", [self.spanned("red one\ntwo one", [[.integer(0), .integer(3), .string("foreground"), .integer(-65536)]])])
        let native = try await host.mount(field, size: CGSize(width: 300, height: 200))
        let editor = try XCTUnwrap(native.textView)
        func drawn(_ key: NSAttributedString.Key, _ index: Int) -> UInt32? { self.argb(editor.attributedText.attribute(key, at: index, effectiveRange: nil)) }
        func state() async throws -> (length: Int64?, spans: [[Int64]]) {
            let found = try await host.call("ui.text_spans", ["view": field]).object
            return (found?["length"]?.integer, (found?["spans"]?.array ?? []).map { ($0.array ?? []).compactMap(\.integer) })
        }
        func update(_ set: [[AyuBridgeValue]], remove: [Int64] = []) async throws {
            _ = try await host.call("ui.text_spans", ["view": field, "set": .array(set.map { .array($0) }), "remove": .array(remove.map { .integer($0) })])
        }
        var found = try await state()
        XCTAssertEqual(found.length, 15)
        XCTAssertEqual(found.spans, [])
        try await update([[.integer(1), .integer(0), .integer(7), .string("background"), .integer(-256)],
                          [.integer(2), .integer(12), .integer(15), .string("background"), .integer(-16711936)],
                          [.integer(3), .integer(4), .integer(5), .string("mark"), .null]])
        found = try await state()
        XCTAssertEqual(found.spans, [[1, 0, 7], [2, 12, 15], [3, 4, 5]])
        XCTAssertEqual([0, 6, 7, 12].map { drawn(.backgroundColor, $0) }, [0xFFFFFF00, 0xFFFFFF00, nil, 0xFF00FF00])
        // What the text had under a span stays under it, and of two spans the later one is drawn.
        XCTAssertEqual([0, 4].map { drawn(.foregroundColor, $0) }, [0xFFFF0000, 0xFFFFFFFF])
        try await update([[.integer(4), .integer(2), .integer(5), .string("background"), .integer(-16711681)]])
        XCTAssertEqual([1, 3, 5].map { drawn(.backgroundColor, $0) }, [0xFFFFFF00, 0xFF00FFFF, 0xFFFFFF00])

        // An edit by the program and one by the user move the spans; a span whose text is deleted is gone.
        _ = try await host.call("ui.text_replace", ["view": field, "start": .integer(0), "end": .integer(0), "text": .string(">> "), "depth": .integer(0)])
        found = try await state()
        XCTAssertEqual(found.spans, [[1, 3, 10], [2, 15, 18], [3, 7, 8], [4, 5, 8]])
        XCTAssertTrue(native.textView(editor, shouldChangeTextIn: NSRange(location: 15, length: 3), replacementText: ""))
        editor.textStorage.replaceCharacters(in: NSRange(location: 15, length: 3), with: "")
        native.textViewDidChange(editor)
        XCTAssertTrue(native.textView(editor, shouldChangeTextIn: NSRange(location: 0, length: 0), replacementText: "!"))
        editor.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: NSAttributedString(string: "!", attributes: editor.typingAttributes))
        native.textViewDidChange(editor)
        found = try await state()
        XCTAssertEqual(found.length, 16)
        XCTAssertEqual(found.spans, [[1, 4, 11], [3, 8, 9], [4, 6, 9]])
        XCTAssertNil(drawn(.backgroundColor, 0))

        // A font command rebuilds the text under the spans and they go back over it.
        _ = try await host.invoke(field, "setTextSize", [.integer(0), .number(20)])
        try await host.flush(field)
        XCTAssertEqual((editor.attributedText.attribute(.font, at: 5, effectiveRange: nil) as? UIFont)?.pointSize, 20)
        XCTAssertEqual([4, 7, 10, 11].map { drawn(.backgroundColor, $0) }, [0xFFFFFF00, 0xFF00FFFF, 0xFFFFFF00, nil])
        found = try await state()
        XCTAssertEqual(found.spans, [[1, 4, 11], [3, 8, 9], [4, 6, 9]])

        // Taking a span off shows what was under it; the removal and the new span are one request.
        try await update([[.integer(5), .integer(13), .integer(16), .string("foreground"), .integer(-16776961)]], remove: [1, 4, 99])
        XCTAssertEqual([4, 7].map { drawn(.backgroundColor, $0) }, [nil, nil])
        XCTAssertEqual([4, 8, 13].map { drawn(.foregroundColor, $0) }, [0xFFFF0000, 0xFFFFFFFF, 0xFF0000FF])
        found = try await state()
        XCTAssertEqual(found.spans, [[3, 8, 9], [5, 13, 16]])

        // A refused update changes nothing.
        for set in [[AyuBridgeValue.integer(6), .integer(0), .integer(17), .string("underline"), .null], [.integer(5), .integer(0), .integer(1), .string("underline"), .null],
                    [.integer(6), .integer(2), .integer(2), .string("underline"), .null], [.integer(6), .integer(0), .integer(1), .string("link"), .null],
                    [.integer(6), .integer(0), .integer(1), .string("background"), .string("red")]] {
            let refused = await host.failure { try await host.call("ui.text_spans", ["view": field, "set": .array([.array(set)]), "remove": .array([.integer(3)])]) }
            XCTAssertEqual(refused, "INVALID_ARGUMENTS")
        }
        found = try await state()
        XCTAssertEqual(found.spans, [[3, 8, 9], [5, 13, 16]])
        let label = try await host.construct("android.widget.TextView")
        let other = await host.failure { try await host.call("ui.text_spans", ["view": label]) }
        XCTAssertEqual(other, "UNSUPPORTED_API")

        // A new text is a new Editable.
        _ = try await host.invoke(field, "setText", [.string("plain")])
        found = try await state()
        XCTAssertEqual(found.length, 5)
        XCTAssertEqual(found.spans, [])
    }

    func testAMultiLineFieldAnswersTheLinesItDrawsAndALargeFieldSendsItsWatchersNoText() async throws {
        let host = try await AyuMemberTestHost()
        let field = try await host.construct("android.widget.EditText")
        _ = try await host.invoke(field, "setText", [.string("one\n" + self.words + "\nlast")])
        let native = try await host.mount(field, size: CGSize(width: 300, height: 400))
        let editor = try XCTUnwrap(native.textView)
        let found = try await self.layout(host, field)
        XCTAssertEqual(found.width, 300)
        XCTAssertEqual(Array(found.starts.prefix(2)), [0, 4])
        XCTAssertGreaterThan(found.starts.count, 5)
        XCTAssertEqual(found.starts.last, Int64(editor.textStorage.length))
        XCTAssertEqual(found.starts.count, found.tops.count)
        // Each line starts where the field puts the caret for its first character.
        for (start, top) in zip(found.starts.dropLast(), found.tops) {
            let position = try XCTUnwrap(editor.position(from: editor.beginningOfDocument, offset: Int(start)))
            XCTAssertEqual(editor.caretRect(for: position).minY, CGFloat(top), accuracy: 2, "line at \(start)")
        }
        XCTAssertEqual(CGFloat(try XCTUnwrap(found.tops.last)), editor.sizeThatFits(CGSize(width: 300, height: CGFloat.greatestFiniteMagnitude)).height, accuracy: 2)

        // Over 64 KiB a watcher delivery carries the edit without the text.
        let watcher = try await host.proxy("android.text.TextWatcher", ["beforeTextChanged": "before", "onTextChanged": "changed", "afterTextChanged": "after"])
        _ = try await host.invoke(field, "addTextChangedListener", [watcher])
        let large = String(repeating: "x", count: 70_000), short = Int64(editor.textStorage.length)
        try await self.replace(host, field, .integer(0), .null, large)
        try await self.replace(host, field, .integer(5), .integer(6), "да")
        let delivered = await host.deliveredCallbacks(count: 6)
        XCTAssertEqual(delivered.map(\.id), ["before", "changed", "after", "before", "changed", "after"])
        XCTAssertEqual(delivered[1].arguments, [.null, .integer(0), .integer(short), .integer(70_000), .integer(0), field])
        XCTAssertEqual(delivered[2].arguments, [.null, .integer(0), field])
        XCTAssertEqual(delivered[3].arguments, [.null, .integer(5), .integer(1), .integer(2), .integer(0), field])
        XCTAssertEqual(delivered[5].arguments, [.null, .integer(0), field])
        ayuExpect(try await host.call("ui.text_read", ["view": field]), .string("xxxxxдаx" + String(repeating: "x", count: 69_993)))
    }

    func testFocusFlagsAreTheViewsOwnAndAFieldWithoutThemTakesNoFocus() async throws {
        let host = try await AyuMemberTestHost()
        let field = try await host.construct("android.widget.EditText")
        let label = try await host.construct("android.widget.TextView")
        let group = try await host.construct("android.widget.FrameLayout")
        func flags(_ view: AyuBridgeValue) async throws -> AyuBridgeValue {
            .array([try await host.invoke(view, "isFocusable"), try await host.invoke(view, "isFocusableInTouchMode")])
        }
        // Android's defaults: a field has both, any other view neither.
        ayuExpect(try await flags(field), .array([.bool(true), .bool(true)]))
        ayuExpect(try await flags(label), .array([.bool(false), .bool(false)]))
        ayuExpect(try await flags(group), .array([.bool(false), .bool(false)]))
        // Focusable in touch mode makes a view focusable; not focusable clears both; focusable alone gives back one.
        _ = try await host.invoke(label, "setFocusableInTouchMode", [.bool(true)])
        ayuExpect(try await flags(label), .array([.bool(true), .bool(true)]))
        _ = try await host.invoke(label, "setFocusableInTouchMode", [.bool(false)])
        ayuExpect(try await flags(label), .array([.bool(true), .bool(false)]))
        _ = try await host.invoke(field, "setFocusable", [.bool(false)])
        ayuExpect(try await flags(field), .array([.bool(false), .bool(false)]))
        _ = try await host.invoke(field, "setFocusable", [.bool(true)])
        ayuExpect(try await flags(field), .array([.bool(true), .bool(false)]))

        _ = try await host.invoke(group, "addView", [field])
        let native = try await host.mount(group, size: CGSize(width: 200, height: 80))
        let fieldView = try XCTUnwrap(native.bridgeChildren.first)
        let input = try XCTUnwrap(fieldView.textField)
        // A field that is not focusable in touch mode refuses the tap and `requestFocus`, also through its parent.
        XCTAssertFalse(fieldView.textFieldShouldBeginEditing(input))
        XCTAssertFalse(input.becomeFirstResponder())
        ayuExpect(try await host.invoke(field, "requestFocus"), .bool(false))
        ayuExpect(try await host.invoke(group, "requestFocus"), .bool(false))
        _ = try await host.invoke(field, "setFocusableInTouchMode", [.bool(true)])
        try await host.flush(field)
        XCTAssertTrue(fieldView.textFieldShouldBeginEditing(input))
        // A container made focusable in touch mode takes the focus itself, as Android's does before its descendants.
        _ = try await host.invoke(group, "setFocusableInTouchMode", [.bool(true)])
        ayuExpect(try await host.invoke(group, "requestFocus"), .bool(true))
        _ = try await host.invoke(group, "setFocusable", [.bool(false)])
        ayuExpect(try await host.invoke(group, "requestFocus"), .bool(false))
        let malformed = await host.failure { try await host.invoke(field, "setFocusableInTouchMode", [.integer(1)]) }
        XCTAssertEqual(malformed, "INVALID_ARGUMENTS")
    }

    func testAnImageViewThatAdjustsItsBoundsKeepsThePicturesAspectInTheDimensionTheLayoutLeavesIt() async throws {
        let host = try await AyuMemberTestHost()
        let column = try await host.construct("android.widget.LinearLayout")
        _ = try await host.invoke(column, "setOrientation", [.integer(1)])
        // width, height of the LayoutParams, and whether the view adjusts its bounds.
        let cases: [(Int64, Int64, Bool)] = [(-1, -2, true), (100, -2, true), (-2, 40, true), (-2, -2, true), (-1, -2, false), (-1, 60, true)]
        var views: [AyuBridgeValue] = []
        for (width, height, adjust) in cases {
            let image = try await host.construct("android.widget.ImageView")
            if adjust { _ = try await host.invoke(image, "setAdjustViewBounds", [.bool(true)]) }
            ayuExpect(try await host.invoke(image, "getAdjustViewBounds"), .bool(adjust))
            _ = try await host.invoke(column, "addView", [image, try await host.construct("android.widget.LinearLayout$LayoutParams", [.integer(width), .integer(height)])])
            views.append(image)
        }
        let native = try await host.mount(column, size: CGSize(width: 300, height: 2000))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 300), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 300))
        }
        for child in native.bridgeChildren {
            child.image?.image = picture
            child.invalidateBridgeLayout()
        }
        native.layoutBridgeHierarchy()
        let sizes = native.bridgeChildren.map(\.bounds.size)
        // Matched width: the height follows it. A fixed width or height: the other follows. Both wrapped: the
        // picture shrinks into the width. Without the flag the picture's own height stays.
        XCTAssertEqual(sizes, [CGSize(width: 300, height: 150), CGSize(width: 100, height: 50), CGSize(width: 80, height: 40),
                               CGSize(width: 300, height: 150), CGSize(width: 300, height: 300), CGSize(width: 300, height: 60)])
        XCTAssertEqual(native.bridgeChildren[0].image?.contentMode, .scaleAspectFit, "Android sets FIT_CENTER with the flag")
        let label = try await host.construct("android.widget.TextView")
        let other = await host.failure { try await host.invoke(label, "setAdjustViewBounds", [.bool(true)]) }
        XCTAssertEqual(other, "UNSUPPORTED_API")
        let malformed = await host.failure { try await host.invoke(views[0], "setAdjustViewBounds", [.integer(1)]) }
        XCTAssertEqual(malformed, "INVALID_ARGUMENTS")
    }

    func testAKeyListenerHearsTheEnterKeyOfASingleLineFieldDownThenUp() async throws {
        let host = try await AyuMemberTestHost()
        let field = try await host.construct("android.widget.EditText")
        let listener = try await host.proxy("android.view.View$OnKeyListener", ["onKey": "key"])
        _ = try await host.invoke(field, "setOnKeyListener", [listener])
        let native = try await host.mount(field, size: CGSize(width: 200, height: 60))
        let input = try XCTUnwrap(native.textField)
        XCTAssertTrue(native.textFieldShouldReturn(input))
        let delivered = await host.deliveredCallbacks(count: 2)
        XCTAssertEqual(delivered.map(\.id), ["key", "key"])
        for (index, action) in [Int64(0), 1].enumerated() {
            XCTAssertEqual(delivered[index].arguments, [field, .integer(66), .object(["$key_event": .object(["action": .integer(action), "code": .integer(66)])])])
        }
        // Without a listener the key reaches nobody.
        _ = try await host.invoke(field, "setOnKeyListener", [.null])
        try await host.flush(field)
        XCTAssertNil(native.keyCallback)
        XCTAssertTrue(native.textFieldShouldReturn(input))
        // Any view takes a listener, as on Android; only a field has a key to report.
        let group = try await host.construct("android.widget.FrameLayout")
        _ = try await host.invoke(group, "setOnKeyListener", [listener])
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

    private final class SnapshotProvider: AyuPluginHostProvider, AyuPluginOverlayHost, AyuPluginWindowSnapshotHost, @unchecked Sendable {
        let window: UIView
        var available = true, refuses = false
        init(window: UIView) { self.window = window }
        var capabilities: [String] { [] }
        func call(pluginID: String, operation: String, arguments: [String: AyuBridgeValue]) throws -> AyuBridgeValue {
            throw AyuBridgeFailure.unsupported(operation)
        }
        func detach(pluginID: String) {}
        @MainActor func bridgeOverlayParent(pluginID: String) -> UIView? { self.window }
        var bridgeWindowSnapshotAvailable: Bool { self.available }
        @MainActor func bridgeWindowSnapshot(pluginID: String, source: CGRect?, size: CGSize) throws -> CGImage {
            if self.refuses { throw AyuBridgeFailure("screen_unavailable", "Protected content is on screen") }
            return try ayuTestWindowPicture(self.window, source: source, size: size)
        }
    }

    private func snapshotWindow() -> UIView {
        let window = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 200))
        window.backgroundColor = UIColor(red: 1, green: 0, blue: 0, alpha: 1)
        let corner = UIView(frame: CGRect(x: 50, y: 100, width: 50, height: 100))
        corner.backgroundColor = UIColor(red: 0, green: 0, blue: 1, alpha: 1)
        window.addSubview(corner)
        return window
    }

    func testAWindowSnapshotFillsThePluginsOwnImageOneUnitPerPixelAndIsRefusedPastItsRate() async throws {
        let host = try await AyuMemberTestHost(provider: SnapshotProvider(window: self.snapshotWindow()))
        func image(_ width: Int64, _ height: Int64) async throws -> AyuBridgeValue {
            try await host.call("image.create", ["mode": .string("RGBA"), "width": .integer(width), "height": .integer(height)])["image"]
        }
        func pixel(_ image: AyuBridgeValue, _ x: Int64, _ y: Int64) async throws -> [UInt8] {
            let found = try await host.call("image.pixels.get", ["image": image, "box": .array([x, y, x + 1, y + 1].map(AyuBridgeValue.integer))])
            return [UInt8](try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(found["data"].string))))
        }
        let (red, blue): ([UInt8], [UInt8]) = ([255, 0, 0, 255], [0, 0, 255, 255])
        let operations = try await AyuEndToEnd.capabilities(of: host.host)["operations"].array ?? []
        XCTAssertTrue(operations.contains(.string("window.snapshot")))
        XCTAssertFalse(AyuBridgeWindowOperations.operations.contains("window.snapshot"))

        let full = try await image(100, 200)
        ayuExpect(try await host.call("window.snapshot", ["image": full]), .null)
        try await XCTAssertEqualAsync(try await pixel(full, 49, 99), red)
        try await XCTAssertEqualAsync(try await pixel(full, 50, 100), blue)
        try await XCTAssertEqualAsync(try await pixel(full, 99, 199), blue)
        try await XCTAssertEqualAsync(try await pixel(full, 99, 99), red)

        // A smaller bitmap takes the window scaled, as PixelCopy scales; a source rectangle is that part.
        let half = try await image(50, 100)
        ayuExpect(try await host.call("window.snapshot", ["image": half]), .null)
        try await XCTAssertEqualAsync(try await pixel(half, 23, 48), red)
        try await XCTAssertEqualAsync(try await pixel(half, 26, 51), blue)
        let part = try await image(10, 10)
        ayuExpect(try await host.call("window.snapshot", ["image": part, "source": .array([50, 100, 100, 200].map(AyuBridgeValue.integer))]), .null)
        try await XCTAssertEqualAsync(try await pixel(part, 0, 0), blue)
        try await XCTAssertEqualAsync(try await pixel(part, 9, 9), blue)

        let empty = await host.failure { try await host.call("window.snapshot", ["image": part, "source": .array([5, 5, 5, 9].map(AyuBridgeValue.integer))]) }
        XCTAssertEqual(empty, "INVALID_ARGUMENTS")
        let stranger = await host.failure { try await host.call("window.snapshot", ["image": .string("no-such-image")]) }
        XCTAssertEqual(stranger, "INVALID_HANDLE")

        XCTAssertEqual(AyuBridgeWindowSnapshot.perSecond, 4)
        ayuExpect(try await host.call("window.snapshot", ["image": part]), .null)
        let fifth = await host.failure { try await host.call("window.snapshot", ["image": part]) }
        XCTAssertEqual(fifth, "RESOURCE_LIMIT")
    }

    func testARefusedSnapshotLeavesTheImageAndAHostWithoutASourceDoesNotDeclareIt() async throws {
        let provider = SnapshotProvider(window: self.snapshotWindow())
        provider.refuses = true
        let host = try await AyuMemberTestHost(provider: provider)
        let image = try await host.call("image.create", ["mode": .string("RGBA"), "width": .integer(4), "height": .integer(4)])["image"]
        let refused = await host.failure { try await host.call("window.snapshot", ["image": image]) }
        XCTAssertEqual(refused, "SCREEN_UNAVAILABLE")
        let found = try await host.call("image.pixels.get", ["image": image, "box": .array([0, 0, 4, 4].map(AyuBridgeValue.integer))])
        XCTAssertEqual(Data(base64Encoded: try XCTUnwrap(found["data"].string)), Data(count: 64))

        provider.refuses = false
        provider.available = false
        let undeclared = await host.failure { try await host.call("window.snapshot", ["image": image]) }
        XCTAssertEqual(undeclared, "UNSUPPORTED_API")
        let operations = try await AyuEndToEnd.capabilities(of: host.host)["operations"].array ?? []
        XCTAssertFalse(operations.contains(.string("window.snapshot")))
        XCTAssertTrue(operations.contains(.string("window.decor")))
    }

    func testAHostWithoutAWindowDoesNotDeclareIt() async throws {
        let host = try await AyuMemberTestHost()
        let code = await host.failure { try await host.call("window.keyboard.hide", ["view": try await host.construct("android.widget.EditText")]) }
        XCTAssertEqual(code, "UNSUPPORTED_API")
    }
}

/// `XCTAssertEqual` whose arguments are awaited before the call.
private func XCTAssertEqualAsync<T: Equatable>(_ value: T, _ expected: T, file: StaticString = #filePath, line: UInt = #line) async throws {
    XCTAssertEqual(value, expected, file: file, line: line)
}

/// The runner has no screen, so a test draws its stand-in window in process. The application copies its
/// window through the render server only (`AyuBridgeWindowSnapshot.capture`).
@MainActor func ayuTestWindowPicture(_ view: UIView, source: CGRect?, size: CGSize) throws -> CGImage {
    let part = (source ?? view.bounds).intersection(view.bounds)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    format.preferredRange = .standard
    let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
        context.cgContext.scaleBy(x: size.width / part.width, y: size.height / part.height)
        context.cgContext.translateBy(x: -part.minX, y: -part.minY)
        view.layer.render(in: context.cgContext)
    }
    return try XCTUnwrap(image.cgImage)
}
