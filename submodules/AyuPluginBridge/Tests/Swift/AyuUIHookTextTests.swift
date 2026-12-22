import UIKit
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// Exercise the original methods behind the text hooks through the native plugin host.
@MainActor
final class AyuUIHookTextTests: XCTestCase {
    func testReplacementRestylesTheDisplayedTextButRetainsTheSource() async throws {
        for name in ["android.widget.TextView", "android.widget.Button"] {
            let session = try await AyuMemberTestHost()
            let text = try await session.construct(name)
            let view = try await session.mount(text)
            let label = try XCTUnwrap(view.label)
            _ = try await session.invoke(text, "setText", [.string("old")])
            _ = try await session.invoke(text, "setAllCaps", [.bool(true)])
            _ = try await session.invoke(text, "setGravity", [.integer(17)])
            _ = try await session.invoke(text, "setTextSize", [.number(18)])
            let scaled = try await session.invoke(text, "getTextSize")
            let expectedSize = 18 * AyuBridgeDisplayUnits.fontScale(view.traitCollection)
            XCTAssertEqual(try XCTUnwrap(scaled.number), expectedSize, accuracy: 0.001)
            XCTAssertEqual(Double(label.font.pointSize), expectedSize, accuracy: 0.001)
            let face = try await session.field("android.graphics.Typeface", "DEFAULT")
            _ = try await session.invoke(text, "setTypeface", [face])
            ayuExpect(try await session.invoke(text, "getTypeface"), face)
            _ = try await session.invoke(text, "setTypeface", [face, .integer(2)])
            _ = try await session.invoke(text, "setLetterSpacing", [.number(0.125)])
            _ = try await session.invoke(text, "setLineSpacing", [.number(4), .number(1.25)])
            _ = try await session.invoke(text, "setTextSize", [.integer(0), .number(20)])
            _ = try await session.invoke(text, "setTextColor", [.integer(-65536)])
            _ = try await session.invoke(text, "setText", [.string("new\ntext")])
            ayuExpect(try await session.invoke(text, "getText"), .string("new\ntext"))
            ayuExpect(try await session.invoke(text, "isAllCaps"), .bool(true))
            ayuExpect(try await session.invoke(text, "getGravity"), .integer(17))
            ayuExpect(try await session.invoke(text, "getTextSize"), .number(20))
            ayuExpect(try await session.invoke(text, "getLetterSpacing"), .number(0.125))
            ayuExpect(try await session.invoke(text, "getLineSpacingExtra"), .number(4))
            ayuExpect(try await session.invoke(text, "getLineSpacingMultiplier"), .number(1.25))

            let displayed = try XCTUnwrap(label.attributedText)
            XCTAssertEqual(displayed.string, "NEW\nTEXT")
            guard displayed.length > 0 else { return }
            XCTAssertTrue(label.font.fontDescriptor.symbolicTraits.contains(.traitItalic))
            XCTAssertEqual(label.textAlignment, .center)
            XCTAssertEqual(label.textColor, UIColor(red: 1, green: 0, blue: 0, alpha: 1))
            let attributes = displayed.attributes(at: 0, effectiveRange: nil)
            XCTAssertEqual(attributes[.kern] as? CGFloat, 2.5)
            let paragraph = try XCTUnwrap(attributes[.paragraphStyle] as? NSParagraphStyle)
            XCTAssertEqual(paragraph.lineSpacing, 4 + label.font.lineHeight * 0.25, accuracy: 0.01)
        }
    }

    func testWrappedLabelSwitchesFromLineLimitsToPixelBounds() async throws {
        let session = try await AyuMemberTestHost()
        let root = try await session.construct("android.widget.FrameLayout")
        let text = try await session.construct("android.widget.TextView")
        let wrap = try await session.construct("android.widget.FrameLayout$LayoutParams", [.integer(-2), .integer(-2)])
        _ = try await session.invoke(root, "addView", [text, wrap])
        _ = try await session.invoke(text, "setText", [.string("x")])
        _ = try await session.invoke(text, "setSingleLine", [.bool(true)])
        let mounted = try await session.mount(root)
        let child = try XCTUnwrap(mounted.bridgeChildren.first)
        let label = try XCTUnwrap(child.label)
        XCTAssertEqual(label.numberOfLines, 1)
        let initialHeight = child.bounds.height
        _ = try await session.invoke(text, "setSingleLine", [.bool(false)])
        _ = try await session.invoke(text, "setMinLines", [.integer(2)])
        _ = try await session.invoke(text, "setMaxLines", [.integer(3)])
        try await session.flush(text)
        XCTAssertGreaterThan(child.bounds.height, initialHeight)
        XCTAssertEqual(label.numberOfLines, 3)
        _ = try await session.invoke(text, "setMinWidth", [.integer(120)])
        _ = try await session.invoke(text, "setMinHeight", [.integer(80)])
        try await session.flush(text)
        XCTAssertEqual(child.bounds.size, CGSize(width: 120, height: 80))
        ayuExpect(try await session.invoke(text, "getMinWidth"), .integer(120))
        ayuExpect(try await session.invoke(text, "getMinHeight"), .integer(80))
        _ = try await session.invoke(text, "setHeight", [.integer(24)])
        _ = try await session.invoke(text, "setText", [.string("a\nb\nc")])
        try await session.flush(text)
        XCTAssertEqual(child.bounds.height, 24)
        ayuExpect(try await session.invoke(text, "getMinHeight"), .integer(24))
    }

    func testEditableReceiversUseUTF16OffsetsAfterTheEditorChanges() async throws {
        for name in ["android.widget.EditText", "org.telegram.ui.Components.EditTextBoldCursor"] {
            let session = try await AyuMemberTestHost()
            let field = try await session.construct(name)
            let view = try await session.mount(field)
            _ = try await session.invoke(field, "setImeOptions", [.integer(3)])
            _ = try await session.invoke(field, "setInputType", [.integer(0x2_0001)])
            _ = try await session.invoke(field, "setText", [.string("A😀\nB")])
            _ = try await session.invoke(field, "setCursorVisible", [.bool(false)])
            _ = try await session.invoke(field, "setSelection", [.integer(3)])
            let editor = try XCTUnwrap(view.textView)
            XCTAssertEqual(editor.returnKeyType, .search)
            XCTAssertEqual(editor.text, "A😀\nB")
            XCTAssertEqual(editor.tintColor, .clear)
            XCTAssertEqual(editor.selectedRange, NSRange(location: 3, length: 0))
            ayuExpect(try await session.invoke(field, "isCursorVisible"), .bool(false))
            let error = await session.failure { try await session.invoke(field, "setSelection", [.integer(6)]) }
            XCTAssertEqual(error, "INVALID_ARGUMENTS")
            ayuExpect(try await session.invoke(field, "getSelectionStart"), .integer(3))
            ayuExpect(try await session.invoke(field, "getSelectionEnd"), .integer(3))
        }
    }

    func testCompoundButtonsUpdateTheVisibleTitle() async throws {
        for name in ["android.widget.CheckBox", "android.widget.Switch"] {
            let session = try await AyuMemberTestHost()
            let control = try await session.construct(name)
            _ = try await session.invoke(control, "setText", [.string("Alerts")])
            _ = try await session.invoke(control, "setTextSize", [.integer(0), .number(19)])
            let view = try await session.mount(control)
            let button = try XCTUnwrap(view.checkBoxButton)
            XCTAssertEqual(button.title(for: .normal), "Alerts")
            XCTAssertEqual(button.titleLabel?.font.pointSize, 19)
            ayuExpect(try await session.invoke(control, "getText"), .string("Alerts"))
            ayuExpect(try await session.invoke(control, "getTextSize"), .number(19))
        }
    }
}
