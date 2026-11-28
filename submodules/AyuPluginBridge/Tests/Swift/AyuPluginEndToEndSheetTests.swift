import Foundation
import XCTest
@testable import AyuPluginBridge

/// Number pickers and bottom sheets through the real SDK and interpreter. Each plugin passes the
/// member-aware preflight against the host's own tables before it runs. This runner has no
/// window, so a sheet goes as far as the presenter: the host must accept the whole description
/// and fail only for the missing screen.
@MainActor
final class AyuPluginEndToEndSheetTests: XCTestCase {
    func testNumberPickersOfBothClassesFollowAndroid() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_number_picker", """
        from android.widget import LinearLayout, NumberPicker
        from base_plugin import BasePlugin
        from java import dynamic_proxy, jclass
        from org.telegram.ui.Components import LayoutHelper

        \(AyuEndToEnd.recorder)

        TelegramPicker = jclass("org.telegram.ui.Components.NumberPicker")


        class PickerPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                picker = NumberPicker(None)
                self.record("defaults", lambda: [picker.getMinValue(), picker.getMaxValue(), picker.getValue(), picker.getWrapSelectorWheel()])
                labels = ["None", "Five", "Ten"]
                self.record("labels", lambda: [picker.setMinValue(0), picker.setMaxValue(len(labels) - 1), picker.setDisplayedValues(labels),
                                               picker.setValue(2), picker.setWrapSelectorWheel(False), picker.setTextColor(0xFF112233),
                                               picker.getValue(), picker.getWrapSelectorWheel()])
                hours = NumberPicker(None)
                self.record("hours", lambda: [hours.setMinValue(0), hours.setMaxValue(23), hours.setValue(30), hours.getValue(),
                                              hours.getWrapSelectorWheel(), hours.setValue(7), hours.getValue()])
                self.record("negative", lambda: hours.setMinValue(-1))
                self.record("short_labels", lambda: picker.setDisplayedValues([]))
                self.record("listener", lambda: hours.setOnValueChangedListener(lambda view, old, new: None))
                # Telegram's member is not Android's; the name is spelled indirectly so preflight lets the probe run.
                self.record("telegram_only", lambda: getattr(hours, "set" + "ItemCount")(5))

                formatted = []

                class Month(dynamic_proxy(TelegramPicker.Formatter)):
                    def format(self_, value):
                        formatted.append(value)
                        if len(formatted) == 5 * 128:
                            self.set_setting("formatted", [min(formatted), max(formatted), len(set(formatted))])
                        return "m%d" % (value % 12 + 1)

                wheel = TelegramPicker(None, None)
                self.record("telegram", lambda: [wheel.setItemCount(5), wheel.getItemsCount(), wheel.setMinValue(0), wheel.setMaxValue(100000),
                                                 wheel.setWrapSelectorWheel(False), wheel.setFormatter(Month()), wheel.setValue(50000),
                                                 wheel.getValue(), wheel.getWrapSelectorWheel()])
                row = LinearLayout(None)
                self.record("in_a_row", lambda: [row.addView(wheel, LayoutHelper.createLinear(-2, -2, 1.0)), row.getChildCount(),
                                                 wheel.getParent() is row])
        """))
        func stored(_ key: String) -> AyuBridgeValue { stack.stored(id, key) }
        XCTAssertEqual(stored("defaults"), .array([.integer(0), .integer(0), .integer(0), .bool(false)]))
        XCTAssertEqual(stored("labels"), .array([.null, .null, .null, .null, .null, .null, .integer(2), .bool(false)]))
        // Android wraps a long enough range by default: 30 becomes 0 + (30 - 23) % 23 - 1.
        XCTAssertEqual(stored("hours"), .array([.null, .null, .null, .integer(6), .bool(true), .null, .integer(7)]))
        XCTAssertEqual(stored("negative").string?.hasPrefix("!BridgeError: INVALID_ARGUMENTS"), true, "\(stored("negative"))")
        XCTAssertEqual(stored("short_labels").string?.hasPrefix("!BridgeError: INVALID_ARGUMENTS"), true, "\(stored("short_labels"))")
        XCTAssertEqual(stored("listener"), .null)
        XCTAssertEqual(stored("telegram_only").string?.hasPrefix("!MissingMember: UNSUPPORTED_API"), true, "\(stored("telegram_only"))")
        XCTAssertEqual(stored("telegram"), .array([.null, .integer(5), .null, .null, .null, .null, .null, .integer(50_000), .bool(false)]))
        XCTAssertEqual(stored("in_a_row"), .array([.null, .integer(1), .bool(true)]))
        // The host asked the formatter for the pages at the first value and around the one set next,
        // and took the labels the SDK sent back: five windows of 128 values.
        let formatted = await stack.waitForStored(id, "formatted")
        XCTAssertEqual(formatted, .array([.integer(0), .integer(50_175), .integer(640)]), "\(formatted)")
        XCTAssertNil(stack.record(id)?.error)
        await stack.remove(id)
    }

    func testSheetsAreDescribedAndHandedToThePresenter() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_bottom_sheet", """
        from android.view import Gravity
        from android.widget import LinearLayout, NumberPicker, TextView
        from base_plugin import BasePlugin
        from client_utils import get_last_fragment
        from java import jclass
        from org.telegram.ui.ActionBar import BottomSheet
        from org.telegram.ui.Components import LayoutHelper

        \(AyuEndToEnd.recorder)


        class SheetPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                act = get_last_fragment().getParentActivity()
                builder = BottomSheet.Builder(act)
                root = LinearLayout(act)
                root.setOrientation(LinearLayout.VERTICAL)
                title = TextView(act)
                title.setText("Pick")
                title.setGravity(Gravity.CENTER)
                root.addView(title, LayoutHelper.createLinear(-1, -2))
                picker = NumberPicker(act)
                picker.setMaxValue(59)
                root.addView(picker, LayoutHelper.createLinear(-1, -2, Gravity.CENTER, 32, 0, 32, 0))
                self.record("builder", lambda: [builder.setApplyTopPadding(False) is builder, builder.setApplyBottomPadding(False) is builder,
                                                builder.setCustomView(root) is builder, builder.create() is builder.bottomSheet,
                                                builder.create().isShowing(), builder.create().isDismissed()])
                sheet = builder.create()
                self.record("show", sheet.show)
                self.record("after", lambda: [sheet.isShowing(), sheet.dismiss()])

                direct = BottomSheet(act, True)
                self.record("direct", lambda: [direct.setCustomView(LinearLayout(act)), direct.setCanDismissWithSwipe(False), direct.show()])
                items = BottomSheet.Builder(act, False, None)
                self.record("items", lambda: items.setTitle("Actions", True).setItems(["One", "Two"], lambda dialog, which: None).show())
                self.record("empty", BottomSheet(act, False).show)
                self.record("icons", lambda: BottomSheet.Builder(act).setItems(["One"], [1], None))
                self.record("missing", lambda: hasattr(sheet, "setAllowNestedScroll") or hasattr(sheet, "getContainer"))

                QRCodeBottomSheet = jclass("org.telegram.ui.Components.QRCodeBottomSheet")
                self.record("qr_fragment", lambda: QRCodeBottomSheet(get_last_fragment(), "Title", "https://t.me/synthetic", "", False))
                short = (act, "https://t.me/synthetic")
                self.record("qr_short", lambda: QRCodeBottomSheet(*short))
                self.record("qr", QRCodeBottomSheet(act, "Title", "https://t.me/synthetic", "", False).show)
        """))
        func stored(_ key: String) -> AyuBridgeValue { stack.stored(id, key) }
        func refusedForTheScreen(_ key: String, file: StaticString = #filePath, line: UInt = #line) {
            // Everything up to the presenter accepted the sheet; this runner has no screen to put it on.
            XCTAssertEqual(stored(key).string?.hasPrefix("!BridgeError: SCREEN_UNAVAILABLE"), true, "\(key): \(stored(key))", file: file, line: line)
        }
        XCTAssertEqual(stored("builder"), .array([.bool(true), .bool(true), .bool(true), .bool(true), .bool(false), .bool(false)]))
        refusedForTheScreen("show")
        XCTAssertEqual(stored("after"), .array([.bool(false), .null]))
        refusedForTheScreen("direct")
        refusedForTheScreen("items")
        XCTAssertEqual(stored("empty").string?.hasPrefix("!UnsupportedAPI: UNSUPPORTED_API"), true, "\(stored("empty"))")
        XCTAssertEqual(stored("icons").string?.hasPrefix("!UnsupportedAPI: UNSUPPORTED_API"), true, "\(stored("icons"))")
        XCTAssertEqual(stored("missing"), .bool(false))
        XCTAssertEqual(stored("qr_fragment").string?.hasPrefix("!TypeError"), true, "\(stored("qr_fragment"))")
        XCTAssertEqual(stored("qr_short").string?.hasPrefix("!TypeError"), true, "\(stored("qr_short"))")
        refusedForTheScreen("qr")
        XCTAssertNil(stack.record(id)?.error)
        await stack.remove(id)
    }
}
