import UIKit
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// A multi-line `EditText`: Android's is one until it is made single-line; the bridge swaps its
/// single-line field for a text view when a plugin asks for more than one line.
@MainActor
final class AyuMultilineEditTextTests: XCTestCase {
    private let boldCursor = "org.telegram.ui.Components.EditTextBoldCursor"
    private let editText = "android.widget.EditText"
    private let frame = "android.widget.FrameLayout"

    private func mount(_ session: AyuMemberTestHost, _ field: AyuBridgeValue) async throws -> AyuBridgeView {
        let root = try await session.construct(self.frame)
        _ = try await session.invoke(root, "addView", [field, try await session.construct(self.frame + "$LayoutParams", [.integer(-1), .integer(-2)])])
        let mounted = try await session.mount(root, size: CGSize(width: 320, height: 400))
        return try XCTUnwrap(mounted.bridgeChildren.first)
    }

    private func relayout(_ session: AyuMemberTestHost, _ field: AyuBridgeValue, _ view: AyuBridgeView) async throws {
        try await session.flush(field)
        view.superview?.setNeedsLayout()
        view.superview?.layoutIfNeeded()
    }

    func testAMultilineInputTypeEditsInATextViewBetweenItsLineCounts() async throws {
        let session = try await AyuMemberTestHost()
        let field = try await session.construct(self.boldCursor)
        _ = try await session.invoke(field, "setHint", [.string("Text to encrypt")])
        _ = try await session.invoke(field, "setHintTextColor", [.integer(-7_829_368)])
        _ = try await session.invoke(field, "setTextSize", [.integer(16)])
        _ = try await session.invoke(field, "setTextColor", [.integer(-16_777_216)])
        _ = try await session.invoke(field, "setCursorColor", [.integer(-65_536)])
        _ = try await session.invoke(field, "setLineColors", [.integer(-7_829_368), .integer(-16_776_961), .integer(-65_536)])
        _ = try await session.invoke(field, "setInputType", [.integer(0x2_0001)])
        _ = try await session.invoke(field, "setMinLines", [.integer(3)])
        _ = try await session.invoke(field, "setMaxLines", [.integer(5)])
        let view = try await self.mount(session, field)

        // The text view took the field's place and its settings; the field only keeps the caret's.
        let editor = try XCTUnwrap(view.textView)
        XCTAssertNil(view.textField?.superview)
        XCTAssertTrue(editor.superview === view)
        XCTAssertEqual(editor.font?.pointSize, 16)
        XCTAssertEqual(editor.placeholderText, "Text to encrypt")
        XCTAssertEqual(editor.tintColor, UIColor(red: 1, green: 0, blue: 0, alpha: 1))
        XCTAssertTrue(editor.isEditable)
        let line = editor.lineHeight
        XCTAssertEqual(view.frame.width, 320)
        XCTAssertEqual(view.frame.height, ceil(3 * line), accuracy: 0.5)
        XCTAssertEqual(editor.frame, view.bounds)
        // The line of `setLineColors` stays under the editor.
        let bold = try XCTUnwrap(view.textField as? AyuBridgeBoldCursorField)
        XCTAssertTrue(bold.line.superlayer === view.layer)
        XCTAssertEqual(bold.line.frame, CGRect(x: 0, y: view.bounds.height - 3, width: 320, height: 1))

        // It grows with its lines up to the maximum, then scrolls.
        _ = try await session.invoke(field, "setText", [.string("one\ntwo\nthree\nfour")])
        try await self.relayout(session, field, view)
        XCTAssertEqual(view.frame.height, ceil(4 * line), accuracy: 1)
        _ = try await session.invoke(field, "setText", [.string((1...9).map(String.init).joined(separator: "\n"))])
        try await self.relayout(session, field, view)
        XCTAssertEqual(view.frame.height, ceil(5 * line), accuracy: 0.5)
        ayuExpect(try await session.invoke(try await session.invoke(field, "getText"), "toString"), .string("1\n2\n3\n4\n5\n6\n7\n8\n9"))
        if let directory = ProcessInfo.processInfo.environment["AYU_PLUGIN_TEST_SNAPSHOT_DIR"], let root = view.superview {
            root.backgroundColor = .white
            let image = UIGraphicsImageRenderer(bounds: CGRect(x: 0, y: 0, width: 320, height: 140)).image { root.layer.render(in: $0.cgContext) }
            try? image.pngData()?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("multiline-edittext.png"))
        }
        _ = try await session.invoke(field, "setSelection", [.integer(4)])
        ayuExpect(try await session.invoke(field, "getSelectionStart"), .integer(4))
        ayuExpect(try await session.invoke(field, "hasFocus"), .bool(false))

        // Later settings reach the editor too.
        _ = try await session.invoke(field, "setTextSize", [.integer(20)])
        _ = try await session.invoke(field, "setHint", [.string("Other")])
        _ = try await session.invoke(field, "setEnabled", [.bool(false)])
        _ = try await session.invoke(field, "setCursorVisible", [.bool(false)])
        try await self.relayout(session, field, view)
        XCTAssertEqual(editor.font?.pointSize, 20)
        XCTAssertEqual(editor.placeholderText, "Other")
        XCTAssertFalse(editor.isEditable)
        XCTAssertEqual(editor.tintColor, .clear)

        // A masked editor is the single-line field, and a multi-line one does not become it.
        for (method, arguments) in [("setInputType", [AyuBridgeValue.integer(0x2_0081)]), ("setInputType", [.integer(1)]), ("setSingleLine", [.bool(true)])] {
            let refused = await session.failure { try await session.invoke(field, method, arguments) }
            XCTAssertEqual(refused, "UNSUPPORTED_API", method)
        }
        XCTAssertNotNil(view.textView)
    }

    func testTypingInTheEditorReachesTheTextWatchersAndTheSize() async throws {
        let session = try await AyuMemberTestHost()
        let field = try await session.construct(self.editText)
        _ = try await session.invoke(field, "setSingleLine", [.bool(false)])
        let watcher = try await session.proxy("android.text.TextWatcher", ["beforeTextChanged": "before", "onTextChanged": "changed", "afterTextChanged": "after"])
        _ = try await session.invoke(field, "addTextChangedListener", [watcher])
        let view = try await self.mount(session, field)
        let editor = try XCTUnwrap(view.textView)
        let empty = view.frame.height
        XCTAssertEqual(empty, max(36, ceil(editor.lineHeight)), accuracy: 0.5)

        editor.text = "a\nb\nc\nd"
        view.textViewDidChange(editor)
        view.superview?.layoutIfNeeded()
        XCTAssertEqual(view.frame.height, ceil(4 * editor.lineHeight), accuracy: 1)
        XCTAssertGreaterThan(view.frame.height, empty)
        let delivered = await session.deliveredCallbacks(count: 3)
        XCTAssertEqual(delivered.map(\.id), ["before", "changed", "after"])
        XCTAssertEqual(delivered.last?.arguments.first, .string("a\nb\nc\nd"))
        ayuExpect(try await session.invoke(try await session.invoke(field, "getText"), "toString"), .string("a\nb\nc\nd"))
        XCTAssertFalse(view.textView(editor, shouldChangeTextIn: NSRange(location: 0, length: 0), replacementText: String(repeating: "x", count: AyuBridgeTextSpans.textByteLimit)))
    }

    func testATransparentBackgroundTintIsTheOnlyOneWithoutTheDefaultUnderline() async throws {
        let session = try await AyuMemberTestHost()
        let field = try await session.construct(self.boldCursor)
        let transparent = try await session.invokeStatic("android.content.res.ColorStateList", "valueOf", [.integer(0)])
        let red = try await session.invokeStatic("android.content.res.ColorStateList", "valueOf", [.integer(-65_536)])
        _ = try await session.invoke(field, "setBackgroundTintList", [transparent])
        _ = try await session.invoke(field, "setBackgroundTintList", [.null])
        let visible = await session.failure { try await session.invoke(field, "setBackgroundTintList", [red]) }
        XCTAssertEqual(visible, "UNSUPPORTED_API")
        // Over a background that is itself transparent the tint still shows nothing.
        _ = try await session.invoke(field, "setBackground", [try await session.construct("android.graphics.drawable.ColorDrawable", [.integer(0)])])
        _ = try await session.invoke(field, "setBackgroundTintList", [transparent])
        _ = try await session.invoke(field, "setBackgroundColor", [.integer(0)])
        _ = try await session.invoke(field, "setBackgroundTintList", [transparent])
        _ = try await session.invoke(field, "setBackgroundColor", [.integer(-1)])
        let covered = await session.failure { try await session.invoke(field, "setBackgroundTintList", [transparent]) }
        XCTAssertEqual(covered, "UNSUPPORTED_API")
        let label = try await session.construct("android.widget.TextView")
        let other = await session.failure { try await session.invoke(label, "setBackgroundTintList", [transparent]) }
        XCTAssertEqual(other, "UNSUPPORTED_API")
    }

    func testLineCountsOnAFieldNobodyMadeSingleLine() async throws {
        let session = try await AyuMemberTestHost()
        // More than one line: the field wraps as Android's default EditText does.
        let wrapping = try await session.construct(self.editText)
        _ = try await session.invoke(wrapping, "setMaxLines", [.integer(4)])
        // One line stays a field, and so does a field made single-line whatever its maximum is.
        let one = try await session.construct(self.editText)
        _ = try await session.invoke(one, "setMaxLines", [.integer(1)])
        _ = try await session.invoke(one, "setMinLines", [.integer(1)])
        let single = try await session.construct(self.editText)
        _ = try await session.invoke(single, "setSingleLine", [.bool(true)])
        _ = try await session.invoke(single, "setMaxLines", [.integer(5)])
        let taller = await session.failure { try await session.invoke(single, "setMinLines", [.integer(3)]) }
        XCTAssertEqual(taller, "UNSUPPORTED_API")
        let label = try await session.construct("android.widget.ImageView")
        let refused = await session.failure { try await session.invoke(label, "setMaxLines", [.integer(2)]) }
        XCTAssertEqual(refused, "UNSUPPORTED_API")

        let root = try await session.construct("android.widget.LinearLayout")
        _ = try await session.invoke(root, "setOrientation", [.integer(1)])
        for view in [wrapping, one, single] { _ = try await session.invoke(root, "addView", [view]) }
        let mounted = try await session.mount(root, size: CGSize(width: 320, height: 400))
        XCTAssertEqual(mounted.bridgeChildren.map { $0.textView != nil }, [true, false, false])
        XCTAssertEqual(mounted.bridgeChildren.map { $0.textField?.superview != nil }, [false, true, true])
    }
}
