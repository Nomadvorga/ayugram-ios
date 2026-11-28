import Foundation
import UIKit
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// `android.widget.NumberPicker` and Telegram's `NumberPicker`: the value rules of each class and the wheel that shows them.
@MainActor final class AyuNumberPickerTests: XCTestCase {
    private static let android = "android.widget.NumberPicker"
    private static let telegram = "org.telegram.ui.Components.NumberPicker"

    private func labels(in view: UIView) -> [UILabel] {
        ((view as? UILabel).map { [$0] } ?? []) + view.subviews.flatMap { self.labels(in: $0) }
    }

    private func snapshot(_ view: UIView, _ name: String) {
        guard let directory = ProcessInfo.processInfo.environment["AYU_PLUGIN_TEST_SNAPSHOT_DIR"] else { return }
        let image = UIGraphicsImageRenderer(bounds: view.bounds).image { context in
            UIColor.systemBackground.setFill(); context.fill(view.bounds)
            view.layer.render(in: context.cgContext)
        }
        try? image.pngData()?.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
    }

    func testTheAndroidModelWrapsByDefaultAndClampsLikeAndroid() throws {
        var model = AyuBridgeNumberPickerModel(flavor: .android)
        XCTAssertEqual([model.minimum, model.maximum, model.value, model.count], [0, 0, 0, 1])
        XCTAssertFalse(model.wraps, "A range shorter than the three visible items does not wrap")
        try model.setMaximum(23)
        XCTAssertTrue(model.wraps, "mWrapSelectorWheelPreferred is true")
        model.setValue(30)
        XCTAssertEqual(model.value, 6, "A wrapping wheel wraps an out-of-range value: 0 + (30 - 23) % 23 - 1")
        model.setWrap(false)
        model.setValue(30)
        XCTAssertEqual(model.value, 23)
        model.setValue(-4)
        XCTAssertEqual(model.value, 0)
        try model.setMinimum(5)
        XCTAssertEqual(model.value, 5, "A new minimum above the value moves it")
        try model.setMaximum(7)
        model.setWrap(true)
        XCTAssertFalse(model.wraps, "5...7 is not longer than the wheel")
        XCTAssertThrowsError(try model.setMinimum(-1)) { XCTAssertEqual(($0 as? AyuBridgeFailure)?.code, "INVALID_ARGUMENTS") }
        XCTAssertThrowsError(try model.setMaximum(-1)) { XCTAssertEqual(($0 as? AyuBridgeFailure)?.code, "INVALID_ARGUMENTS") }
        XCTAssertThrowsError(try model.setMaximum(5_000_000)) { XCTAssertEqual(($0 as? AyuBridgeFailure)?.code, "RESOURCE_LIMIT") }
        XCTAssertEqual(model.maximum, 7)

        // Android reads the label of the current value at once.
        XCTAssertThrowsError(try model.setDisplayedValues([])) { XCTAssertEqual(($0 as? AyuBridgeFailure)?.code, "INVALID_ARGUMENTS") }
        XCTAssertNil(model.displayedValues)
        try model.setDisplayedValues(["five", "six", "seven"])
        XCTAssertEqual([5, 6, 7, 8].map(model.plainLabel), ["five", "six", "seven", ""])
        try model.setDisplayedValues(nil)
        XCTAssertEqual(model.plainLabel(6), "6")
        XCTAssertEqual(model.select(7), 5)
        XCTAssertNil(model.select(7))
        XCTAssertNil(model.select(9), "The wheel has no row outside the range")
        XCTAssertEqual(model.value, 7)
    }

    func testTheTelegramModelStopsWrappingOnceBothBoundsAreSetAndRestoresItsValue() throws {
        var model = AyuBridgeNumberPickerModel(flavor: .telegram)
        model.setWrap(true)
        XCTAssertTrue(model.wraps)
        try model.setMinimum(0)
        XCTAssertTrue(model.wraps, "setMinValue(0) leaves the range and only marks the bound as set")
        try model.setMaximum(100_000)
        XCTAssertFalse(model.wraps, "Telegram allows wrapping only until both bounds are set")
        model.setValue(50_012)
        XCTAssertEqual(model.value, 50_012)
        // mFantomValue: a minimum pushed the value up; a maximum below it gives the value last set back.
        try model.setMinimum(60_000)
        XCTAssertEqual(model.value, 60_000)
        try model.setMinimum(0)
        XCTAssertEqual(model.value, 60_000)
        try model.setMaximum(55_000)
        XCTAssertEqual(model.value, 50_012)
        try model.setMaximum(100)
        XCTAssertEqual(model.value, 100)
        XCTAssertEqual(model.itemCount, 3)
        try model.setItemCount(5)
        XCTAssertEqual(model.itemCount, 5)
        XCTAssertThrowsError(try model.setItemCount(0))
    }

    func testAPickerShowsItsValuesAndReportsWhatTheUserChose() async throws {
        let host = try await AyuMemberTestHost()
        let picker = try await host.construct(Self.android)
        ayuExpect(try await host.invoke(picker, "getValue"), .integer(0))
        _ = try await host.invoke(picker, "setMinValue", [.integer(0)])
        _ = try await host.invoke(picker, "setMaxValue", [.integer(5)])
        _ = try await host.invoke(picker, "setDisplayedValues", [.array(["None", "5 s", "10 s", "30 s", "Minutes", "5 minutes"].map(AyuBridgeValue.string))])
        _ = try await host.invoke(picker, "setValue", [.integer(2)])
        _ = try await host.invoke(picker, "setWrapSelectorWheel", [.bool(false)])
        _ = try await host.invoke(picker, "setTextColor", [.integer(Int64(Int32(bitPattern: 0xFF22_2222)))])
        _ = try await host.invoke(picker, "setOnValueChangedListener", [.object(["$callback": .string("changed")])])
        ayuExpect(try await host.invoke(picker, "getValue"), .integer(2))
        ayuExpect(try await host.invoke(picker, "getMinValue"), .integer(0))
        ayuExpect(try await host.invoke(picker, "getMaxValue"), .integer(5))
        ayuExpect(try await host.invoke(picker, "getWrapSelectorWheel"), .bool(false))

        // A column as a plugin builds it: the picker takes Android's 180dp and the width of its widest label.
        let column = try await host.construct("android.widget.LinearLayout")
        _ = try await host.invoke(column, "setOrientation", [.integer(1)])
        _ = try await host.invoke(column, "addView", [picker, try await host.construct("android.widget.LinearLayout$LayoutParams", [.integer(-2), .integer(-2)])])
        let root = try await host.mount(column, size: CGSize(width: 320, height: 240))
        let view = try XCTUnwrap(root.bridgeChildren.first)
        let wheel = try XCTUnwrap(view.numberPicker)
        XCTAssertEqual(view.frame.height, 180)
        XCTAssertGreaterThan(view.frame.width, 64)
        XCTAssertLessThan(view.frame.width, 140)
        XCTAssertEqual(wheel.wheel.numberOfRows(inComponent: 0), 6, "A wheel that does not wrap has a row per value")
        XCTAssertEqual(wheel.wheel.selectedRow(inComponent: 0), 2)
        XCTAssertEqual(wheel.rowHeight, 60, "Android shows three items in 180dp")
        XCTAssertEqual((0..<6).map { wheel.label(for: $0) }, ["None", "5 s", "10 s", "30 s", "Minutes", "5 minutes"])
        wheel.layoutIfNeeded()
        XCTAssertTrue(self.labels(in: wheel).contains { $0.text == "10 s" }, "The selected row is drawn")
        self.snapshot(root, "number-picker.png")

        // The wheel comes to rest on another row.
        wheel.wheel.selectRow(4, inComponent: 0, animated: false)
        wheel.userSelected(row: 4)
        ayuExpect(try await host.invoke(picker, "getValue"), .integer(4))
        let delivered = await host.deliveredCallbacks(count: 1)
        XCTAssertEqual(delivered.first?.id, "changed")
        XCTAssertEqual(delivered.first?.arguments.dropFirst().map { $0 }, [.integer(2), .integer(4)], "onValueChange(picker, oldVal, newVal)")
        XCTAssertEqual(delivered.first?.arguments.first?["$class"], .string(Self.android))
        // setValue does not notify (Android: notifyChange is false).
        _ = try await host.invoke(picker, "setValue", [.integer(1)])
        ayuExpect(try await host.invoke(picker, "getValue"), .integer(1))
        XCTAssertEqual(wheel.wheel.selectedRow(inComponent: 0), 1)
        XCTAssertEqual(host.callbacks.value.count, 1)

        // A range without labels wraps, as a time picker's hours do.
        _ = try await host.invoke(picker, "setDisplayedValues", [.null])
        _ = try await host.invoke(picker, "setMaxValue", [.integer(23)])
        _ = try await host.invoke(picker, "setWrapSelectorWheel", [.bool(true)])
        _ = try await host.invoke(picker, "setValue", [.integer(23)])
        ayuExpect(try await host.invoke(picker, "getWrapSelectorWheel"), .bool(true))
        let rows = wheel.wheel.numberOfRows(inComponent: 0)
        XCTAssertGreaterThan(rows, 24 * 3)
        XCTAssertEqual(rows % 24, 0)
        let selected = wheel.wheel.selectedRow(inComponent: 0)
        XCTAssertEqual(selected % 24, 23)
        wheel.userSelected(row: selected + 1)
        ayuExpect(try await host.invoke(picker, "getValue"), .integer(0), "The row after 23 is 0")
        XCTAssertEqual(wheel.wheel.selectedRow(inComponent: 0), selected - 23, "The selection returns to the middle copy")
    }

    func testTheFormatterIsAskedForWindowsOfLabels() async throws {
        let host = try await AyuMemberTestHost()
        let picker = try await host.construct(Self.telegram, [.null, .null])
        _ = try await host.invoke(picker, "setItemCount", [.integer(5)])
        ayuExpect(try await host.invoke(picker, "getItemsCount"), .integer(5))
        _ = try await host.invoke(picker, "setMinValue", [.integer(0)])
        _ = try await host.invoke(picker, "setMaxValue", [.integer(100_000)])
        _ = try await host.invoke(picker, "setWrapSelectorWheel", [.bool(false)])
        _ = try await host.invoke(picker, "setFormatterSource", [.object(["$callback": .string("format")])])
        _ = try await host.invoke(picker, "setValue", [.integer(50_010)])
        let root = try await host.mount(picker, size: CGSize(width: 90, height: 180))
        let wheel = try XCTUnwrap(root.numberPicker)
        XCTAssertEqual(wheel.rowHeight, 36)
        XCTAssertEqual(wheel.wheel.numberOfRows(inComponent: 0), 100_001)
        XCTAssertEqual(wheel.wheel.selectedRow(inComponent: 0), 50_010)
        XCTAssertEqual(wheel.label(for: 50_010), "", "A label is empty until the formatter answered")

        // The host asks for the pages around the value, each once: (view, first, count, token).
        let requests = await host.deliveredCallbacks(count: 5)
        XCTAssertEqual(requests.count, 5, "Two pages at the first value, three around the one set next; laying the wheel out asks for none again")
        let token = wheel.formatterToken
        XCTAssertTrue(requests.allSatisfy { $0.id == "format" && $0.arguments.count == 4 && $0.arguments[3] == .integer(Int64(token)) })
        XCTAssertEqual(requests.first?.arguments.first?["$class"], .string(Self.telegram))
        XCTAssertEqual(Set(requests.map { $0.arguments[1] }), [.integer(0), .integer(128), .integer(49_920), .integer(50_048), .integer(49_792)])
        XCTAssertTrue(requests.allSatisfy { $0.arguments[2] == .integer(128) })

        let first = 49_920
        let answer = (0..<128).map { AyuBridgeValue.string("d" + String((first + $0) % 31 + 1)) }
        // Labels of an older formatter (another token) are dropped.
        _ = try await host.invoke(picker, "setFormattedValues", [.integer(Int64(first)), .array(answer), .integer(Int64(token - 1))])
        XCTAssertEqual(wheel.label(for: 50_010), "")
        _ = try await host.invoke(picker, "setFormattedValues", [.integer(Int64(first)), .array(answer), .integer(Int64(token))])
        XCTAssertEqual(wheel.label(for: 50_010), "d" + String(50_010 % 31 + 1))
        wheel.layoutIfNeeded()
        XCTAssertTrue(self.labels(in: wheel).contains { $0.text == "d" + String(50_010 % 31 + 1) }, "The rows on screen take their labels in place")
        self.snapshot(root, "number-picker-formatter.png")

        // The same page is not asked for twice; a far value asks for its own pages.
        let before = host.callbacks.value.count
        wheel.userSelected(row: 50_011)
        XCTAssertEqual(host.callbacks.value.count, before)
        _ = try await host.invoke(picker, "setValue", [.integer(1000)])
        let far = await host.deliveredCallbacks(count: before + 3)
        XCTAssertEqual(Set(far.dropFirst(before).map { $0.arguments[1] }), [.integer(768), .integer(896), .integer(1024)])

        // Without a formatter the numbers are back.
        _ = try await host.invoke(picker, "setFormatterSource", [.null])
        XCTAssertEqual(wheel.label(for: 1000), "1000")
    }

    func testMembersOutsideTheSubsetAreRefused() async throws {
        let host = try await AyuMemberTestHost()
        let android = try await host.construct(Self.android, [.null])
        let telegram = try await host.construct(Self.telegram)
        for (target, method, args, code) in [
            (android, "setMinValue", [AyuBridgeValue.integer(-1)], "INVALID_ARGUMENTS"),
            (android, "setMaxValue", [.integer(2_000_000)], "RESOURCE_LIMIT"),
            (android, "setValue", [.string("3")], "INVALID_ARGUMENTS"),
            (android, "setValue", [], "INVALID_ARGUMENTS"),
            (android, "setDisplayedValues", [.array([])], "INVALID_ARGUMENTS"),
            (android, "setDisplayedValues", [.array([.integer(1)])], "INVALID_ARGUMENTS"),
            // Telegram-only, never-provided and SDK-served members are not the host's.
            (android, "setItemCount", [.integer(5)], "UNSUPPORTED_API"),
            (android, "setFormatter", [.null], "UNSUPPORTED_API"),
            (telegram, "getDisplayedValues", [], "UNSUPPORTED_API"),
            (telegram, "setSelectorColor", [.integer(0)], "UNSUPPORTED_API"),
            (telegram, "setItemCount", [.integer(0)], "INVALID_ARGUMENTS"),
            (telegram, "setText", [.string("x")], "UNSUPPORTED_API"),
            (telegram, "addView", [android], "UNSUPPORTED_API"),
        ] {
            let failure = await host.failure { try await host.invoke(target, method, args) }
            XCTAssertEqual(failure, code, method)
        }
        for arguments in [[AyuBridgeValue.null, .integer(18)], [.null, .null, .null]] {
            let failure = await host.failure { try await host.construct(Self.telegram, arguments) }
            XCTAssertEqual(failure, "UNSUPPORTED_API")
        }
        let failure = await host.failure { try await host.construct(Self.android, [.null, .null]) }
        XCTAssertEqual(failure, "UNSUPPORTED_API", "Android's picker has no (Context, ResourcesProvider) constructor")
        // A view that is not a picker has none of these members.
        let text = try await host.construct("android.widget.TextView")
        let missing = await host.failure { try await host.invoke(text, "setMinValue", [.integer(0)]) }
        XCTAssertEqual(missing, "UNSUPPORTED_API")
        // The generic view members still work on a picker.
        _ = try await host.invoke(telegram, "setPadding", [.integer(4), .integer(0), .integer(4), .integer(0)])
        _ = try await host.invoke(telegram, "setEnabled", [.bool(false)])
        let root = try await host.mount(telegram, size: CGSize(width: 100, height: 200))
        XCTAssertEqual(root.numberPicker?.isUserInteractionEnabled, false)
        XCTAssertEqual(root.numberPicker?.frame, CGRect(x: 4, y: 0, width: 92, height: 200))
    }

    func testAStringArrayOfTheHostIsAcceptedAsDisplayedValues() async throws {
        let host = try await AyuMemberTestHost()
        let picker = try await host.construct(Self.android)
        _ = try await host.invoke(picker, "setMaxValue", [.integer(1)])
        let labels = try await host.array("java.lang.String", [.string("Today"), .string("Tomorrow")])
        _ = try await host.invoke(picker, "setDisplayedValues", [labels])
        let root = try await host.mount(picker, size: CGSize(width: 120, height: 180))
        XCTAssertEqual(root.numberPicker?.label(for: 1), "Tomorrow")
        let numbers = try await host.array("int", [.integer(1), .integer(2)])
        let failure = await host.failure { try await host.invoke(picker, "setDisplayedValues", [numbers]) }
        XCTAssertEqual(failure, "INVALID_ARGUMENTS")
    }
}
