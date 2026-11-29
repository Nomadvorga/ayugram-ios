import Foundation
import UIKit
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// The `small` lane: what `chat_stats` draws (a layered progress drawable, an exact text height).
@MainActor
final class AyuWave9SmallTests: XCTestCase {
    private let gradient = "android.graphics.drawable.GradientDrawable"
    private let clip = "android.graphics.drawable.ClipDrawable"
    private let layers = "android.graphics.drawable.LayerDrawable"

    private func shape(_ session: AyuMemberTestHost, color: Int64, radius: Double) async throws -> AyuBridgeValue {
        let drawable = try await session.construct(self.gradient)
        _ = try await session.invoke(drawable, "setShape", [.integer(0)])
        _ = try await session.invoke(drawable, "setCornerRadius", [.number(radius)])
        _ = try await session.invoke(drawable, "setColor", [.integer(color)])
        return drawable
    }

    func testAProgressBarDrawsItsLayersAndCutsTheClipToTheProgress() async throws {
        let session = try await AyuMemberTestHost()
        let track = try await self.shape(session, color: -2_890_755, radius: 8)
        let fill = try await self.shape(session, color: -16_033_840, radius: 8)
        // ClipDrawable(fill, Gravity.START, ClipDrawable.HORIZONTAL)
        let cut = try await session.construct(self.clip, [fill, .integer(8_388_611), .integer(1)])
        let stack = try await session.construct(self.layers, [.array([track, cut])])
        ayuExpect(try await session.invoke(stack, "getNumberOfLayers"), .integer(2))
        ayuExpect(try await session.invoke(stack, "getId", [.integer(1)]), .integer(-1))
        _ = try await session.invoke(stack, "setId", [.integer(0), .integer(0x0102_0000)])
        _ = try await session.invoke(stack, "setId", [.integer(1), .integer(0x0102_000d)])
        ayuExpect(try await session.invoke(stack, "getId", [.integer(1)]), .integer(0x0102_000d))

        let bar = try await session.construct("android.widget.ProgressBar", [.null, .null, .integer(0x0101_0078)])
        _ = try await session.invoke(bar, "setMax", [.integer(1000)])
        _ = try await session.invoke(bar, "setProgress", [.integer(0)])
        ayuExpect(try await session.invoke(bar, "setProgressDrawable", [stack]), .null)
        let native = try await session.mount(bar, size: CGSize(width: 200, height: 14))
        let drawn = try XCTUnwrap(native.members.progressLayers)
        let system = try XCTUnwrap(native.progressBar)
        XCTAssertEqual(system.alpha, 0, "The layers replace the system bar")
        XCTAssertTrue(drawn.root.superlayer === native.layer)
        XCTAssertEqual(drawn.root.sublayers?.count, 2)
        XCTAssertEqual(drawn.root.frame, system.frame)
        let bounds = CGRect(origin: .zero, size: system.frame.size)
        // The track is whole; the fill is cut from the start edge.
        XCTAssertEqual(drawn.clipRects(in: bounds), [nil, CGRect(x: 0, y: 0, width: 0, height: bounds.height)])

        _ = try await session.invoke(bar, "setProgress", [.integer(250)])
        try await session.flush(bar)
        XCTAssertEqual(drawn.level, 0.25)
        XCTAssertEqual(drawn.clipRects(in: bounds), [nil, CGRect(x: 0, y: 0, width: bounds.width / 4, height: bounds.height)])
        XCTAssertEqual(drawn.root.sublayers?.last?.mask?.frame, CGRect(x: 0, y: 0, width: bounds.width / 4, height: bounds.height))
        _ = try await session.invoke(bar, "setMax", [.integer(500)])
        try await session.flush(bar)
        XCTAssertEqual(drawn.level, 0.5)

        // Gravity and orientation follow `ClipDrawable.onDraw`.
        let box = CGRect(x: 0, y: 0, width: 100, height: 20)
        XCTAssertEqual(AyuBridgeLayerDrawables.clipRect(bounds: box, level: 0.3, gravity: 5, orientation: 1), CGRect(x: 70, y: 0, width: 30, height: 20))
        XCTAssertEqual(AyuBridgeLayerDrawables.clipRect(bounds: box, level: 0.5, gravity: 80, orientation: 2), CGRect(x: 0, y: 10, width: 100, height: 10))
        XCTAssertEqual(AyuBridgeLayerDrawables.clipRect(bounds: box, level: 0.5, gravity: 17, orientation: 3), CGRect(x: 25, y: 5, width: 50, height: 10))

        // What is not drawn is refused: a circular bar, null, a drawable that is no layer.
        let circular = try await session.construct("android.widget.ProgressBar", [.null])
        var code = await session.failure { try await session.invoke(circular, "setProgressDrawable", [stack]) }
        XCTAssertEqual(code, "UNSUPPORTED_API")
        code = await session.failure { try await session.invoke(bar, "setProgressDrawable", [.null]) }
        XCTAssertEqual(code, "UNSUPPORTED_API")
        code = await session.failure { try await session.construct(self.clip, [cut, .integer(3), .integer(1)]) }
        XCTAssertEqual(code, "UNSUPPORTED_API")
        code = await session.failure { try await session.construct(self.layers, [.array([])]) }
        XCTAssertEqual(code, "UNSUPPORTED_API")
        let text = try await session.construct("android.widget.TextView")
        code = await session.failure { try await session.invoke(text, "setProgressDrawable", [stack]) }
        XCTAssertEqual(code, "UNSUPPORTED_API")
        // Outside a progress bar the layers have no drawing: refused, not ignored.
        code = await session.failure { try await session.invoke(text, "setBackground", [stack]) }
        XCTAssertEqual(code, "UNSUPPORTED_API")
    }

    func testSetHeightIsTheExactHeightOfAText() async throws {
        let session = try await AyuMemberTestHost()
        let text = try await session.construct("android.widget.TextView")
        _ = try await session.invoke(text, "setText", [.string("one\ntwo\nthree")])
        let native = try await session.mount(text)
        let unbounded = CGSize(width: 240, height: CGFloat.greatestFiniteMagnitude)
        XCTAssertGreaterThan(native.sizeThatFits(unbounded).height, 30)
        ayuExpect(try await session.invoke(text, "setHeight", [.integer(1)]), .null)
        try await session.flush(text)
        XCTAssertEqual(native.sizeThatFits(unbounded).height, 1)
        ayuExpect(try await session.invoke(text, "getMinHeight"), .integer(1))
        _ = try await session.invoke(text, "setHeight", [.integer(90)])
        try await session.flush(text)
        XCTAssertEqual(native.sizeThatFits(unbounded).height, 90)
    }

    func testImeOptionsNameTheReturnKeyAndSurviveTheMultilineEditor() async throws {
        let session = try await AyuMemberTestHost()
        let field = try await session.construct("android.widget.EditText")
        _ = try await session.invoke(field, "setSingleLine", [.bool(true)])
        let native = try await session.mount(field)
        let key = { native.textField?.superview != nil ? native.textField?.returnKeyType : native.textView?.returnKeyType }
        XCTAssertEqual(key(), .default)
        // EditorInfo.IME_ACTION_SEARCH with IME_FLAG_NO_EXTRACT_UI: the flag has no counterpart.
        ayuExpect(try await session.invoke(field, "setImeOptions", [.integer(0x1000_0003)]), .null)
        try await session.flush(field)
        XCTAssertEqual(key(), .search)
        for (options, expected) in [(2, UIReturnKeyType.go), (4, .send), (5, .next), (6, .done), (1, .default), (7, .default), (3, .search)] {
            _ = try await session.invoke(field, "setImeOptions", [.integer(Int64(options))])
            try await session.flush(field)
            XCTAssertEqual(key(), expected, "\(options)")
        }
        _ = try await session.invoke(field, "setSingleLine", [.bool(false)])
        try await session.flush(field)
        XCTAssertEqual(key(), .search)
        do {
            _ = try await session.invoke(field, "setImeOptions", [.string("search")])
            XCTFail("a text is not an option set")
        } catch {}
    }
}
