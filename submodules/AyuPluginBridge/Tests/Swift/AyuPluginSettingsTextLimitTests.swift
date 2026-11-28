import Foundation
import UIKit
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// `EditText(max_length=...)` of a plugin's settings page: the limit reaches the native row and is
/// enforced while typing and when saving, as Android's `PluginEditTextCell` does (UTF-16 units).
@MainActor
final class AyuPluginSettingsTextLimitTests: XCTestCase {
    private func row(_ descriptor: [String: AyuBridgeValue], value: String = "") -> AyuPluginSetting {
        AyuPluginSetting(descriptor: .object(descriptor), value: .string(value))
    }

    func testOnlyAnEditTextRowWithAPositiveLengthIsLimited() {
        XCTAssertEqual(AyuPluginSettingsTextLimit.limit(self.row(["type": .string("Input"), "key": .string("k"), "max_length": .integer(140)])), 140)
        XCTAssertNil(AyuPluginSettingsTextLimit.limit(self.row(["type": .string("Input"), "key": .string("k"), "max_length": .integer(0)])), "zero is no limit on Android")
        XCTAssertNil(AyuPluginSettingsTextLimit.limit(self.row(["type": .string("Input"), "key": .string("k"), "max_length": .integer(-1)])))
        XCTAssertNil(AyuPluginSettingsTextLimit.limit(self.row(["type": .string("Input"), "key": .string("k")])), "an Input row has no limit")
        XCTAssertNil(AyuPluginSettingsTextLimit.limit(self.row(["type": .string("Switch"), "key": .string("k"), "max_length": .integer(5)])))
    }

    func testTheLengthFilterKeepsWhatFitsAsAndroidDoes() {
        func accepted(_ replacement: String, _ location: Int, _ length: Int, _ current: String, _ limit: Int?) -> String {
            AyuPluginSettingsTextLimit.accepted(replacement, replacing: NSRange(location: location, length: length), in: current, limit: limit)
        }
        XCTAssertEqual(accepted("abc", 0, 0, "", 5), "abc")
        XCTAssertEqual(accepted("abcdefgh", 0, 0, "", 5), "abcde", "a paste is cut to what fits")
        XCTAssertEqual(accepted("x", 5, 0, "abcde", 5), "", "a full field takes nothing")
        XCTAssertEqual(accepted("xyz", 1, 2, "abcde", 5), "xy", "a replaced selection frees its own length")
        XCTAssertEqual(accepted("", 2, 1, "abcde", 5), "", "deleting is always allowed")
        XCTAssertEqual(accepted("xyz", 0, 0, "abcde", nil), "xyz", "no limit")
        // UTF-16 units, and never half of a surrogate pair.
        XCTAssertEqual(accepted("a😀", 0, 0, "", 2), "a")
        XCTAssertEqual(accepted("😀😀", 0, 0, "", 3), "😀")
        XCTAssertEqual(accepted("😀", 0, 0, "", 1), "")
        XCTAssertEqual(accepted("x", 9, 0, "abc", 5), "", "a range outside the text is refused")

        XCTAssertEqual(AyuPluginSettingsTextLimit.stored("abcdefgh", limit: 5), "abcde")
        XCTAssertEqual(AyuPluginSettingsTextLimit.stored("abc", limit: 5), "abc")
        XCTAssertEqual(AyuPluginSettingsTextLimit.stored("abcdefgh", limit: nil), "abcdefgh")
        XCTAssertEqual(AyuPluginSettingsTextLimit.counter("a😀", limit: 140), "3 / 140")
    }

    func testTheOneLineFieldRefusesWhatDoesNotFit() {
        let filter = AyuPluginSettingsLengthFilter(limit: 5)
        let field = UITextField()
        field.delegate = filter
        field.text = "abc"
        XCTAssertTrue(filter.textField(field, shouldChangeCharactersIn: NSRange(location: 3, length: 0), replacementString: "de"))
        field.text = "abcde"
        XCTAssertFalse(filter.textField(field, shouldChangeCharactersIn: NSRange(location: 5, length: 0), replacementString: "f"))
        XCTAssertEqual(field.text, "abcde")
        // A paste that only partly fits is cut, not dropped.
        field.text = "abc"
        XCTAssertFalse(filter.textField(field, shouldChangeCharactersIn: NSRange(location: 3, length: 0), replacementString: "defgh"))
        XCTAssertEqual(field.text, "abcde")
        // Text that arrives another way (a committed composition) is cut when the field reports it.
        field.text = "abcdefgh"
        filter.editingChanged(field)
        XCTAssertEqual(field.text, "abcde")
        let unlimited = AyuPluginSettingsLengthFilter(limit: nil)
        XCTAssertTrue(unlimited.textField(field, shouldChangeCharactersIn: NSRange(location: 5, length: 0), replacementString: "more"))
    }

    func testTheMultilineEditorEnforcesTheLimitAndSavesWhatAndroidStores() {
        var saved: [String] = []
        let editor = AyuPluginSettingsTextEditorViewController(title: "Template", hint: "Game template", text: "line one\nline two is long", limit: 12) { text, done in
            saved.append(text)
            done(false)
        }
        editor.loadViewIfNeeded()
        // A stored value above the limit is shown as Android would store it.
        XCTAssertEqual(editor.textView.text, "line one\nlin")
        XCTAssertEqual(editor.counter.text, "12 / 12")
        XCTAssertFalse(editor.counter.isHidden)
        XCTAssertTrue(editor.placeholder.isHidden)
        XCTAssertFalse(editor.textView(editor.textView, shouldChangeTextIn: NSRange(location: 12, length: 0), replacementText: "x"))
        XCTAssertTrue(editor.textView(editor.textView, shouldChangeTextIn: NSRange(location: 8, length: 4), replacementText: "\nab"), "a line break is text like any other")
        editor.textView.text = "ab\ncd"
        editor.textViewDidChange(editor.textView)
        XCTAssertEqual(editor.counter.text, "5 / 12")
        XCTAssertFalse(editor.textView(editor.textView, shouldChangeTextIn: NSRange(location: 5, length: 0), replacementText: "0123456789"))
        XCTAssertEqual(editor.textView.text, "ab\ncd0123456", "a paste is cut to what fits")
        editor.navigationItem.rightBarButtonItem.map { _ = $0.target?.perform($0.action) }
        XCTAssertEqual(saved, ["ab\ncd0123456"])
        XCTAssertEqual(editor.navigationItem.rightBarButtonItem?.isEnabled, true, "a failed save leaves the editor open and usable")

        let free = AyuPluginSettingsTextEditorViewController(title: "Notes", hint: "Notes", text: "", limit: nil) { _, done in done(true) }
        free.loadViewIfNeeded()
        XCTAssertTrue(free.counter.isHidden)
        XCTAssertFalse(free.placeholder.isHidden)
        XCTAssertTrue(free.textView(free.textView, shouldChangeTextIn: NSRange(location: 0, length: 0), replacementText: String(repeating: "a", count: 5000)))
    }

    func testAPluginPageWithLimitedAndMultilineRowsOpensAndStoresItsValues() async throws {
        let stack = try AyuEndToEnd.shared()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_edit_text_limits", """
        from base_plugin import BasePlugin
        from java.lang import Integer
        from ui.settings import Divider, EditText, Header, Input, Switch


        class LimitedRowsPlugin(BasePlugin):
            def create_settings(self):
                return [
                    Header("Setup"),
                    Switch(key="enabled", text="Enabled", default=False),
                    Input(key="account", text="Account", default=""),
                    EditText(key="template", hint="Template", default="playing {name}", max_length=140, multiline=True),
                    Divider(text="Variables: {name}"),
                    EditText(key="status", hint="Status", default="", max_length=Integer(5)),
                    EditText(key="notes", hint="Notes", multiline=True, max_length=0),
                    EditText(key="odd", hint="Odd", max_length="many", mask=""),
                ]
        """))
        let rows = try await stack.service.settings(id)
        XCTAssertEqual(rows.map(\.type), ["Header", "Switch", "Input", "Input", "Divider", "Input", "Input", "Input"])
        XCTAssertEqual(rows[3].descriptor["max_length"], .integer(140))
        XCTAssertEqual(rows[3].descriptor["multiline"], .bool(true))
        XCTAssertEqual(rows[3].value, .string("playing {name}"))
        XCTAssertEqual(rows.map { AyuPluginSettingsTextLimit.limit($0) }, [nil, nil, nil, 140, nil, 5, nil, 256])
        // What the editor stores for a value above the limit, and the page still opens afterwards.
        let long = String(repeating: "x", count: 200)
        try await stack.service.set(rows[3], value: .string(AyuPluginSettingsTextLimit.stored(long, limit: AyuPluginSettingsTextLimit.limit(rows[3]))), pluginID: id)
        try await stack.service.set(rows[1], value: .bool(true), pluginID: id)
        let again = try await stack.service.settings(id)
        XCTAssertEqual(again[3].value.string?.count, 140)
        XCTAssertEqual(again[1].value, .bool(true))
        await stack.remove(id)
    }
}
