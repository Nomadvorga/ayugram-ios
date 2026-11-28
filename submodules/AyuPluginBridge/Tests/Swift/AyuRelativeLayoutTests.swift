import CoreGraphics
import UIKit
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// `android.widget.RelativeLayout` without rules: children at the top-left corner, moved together by the layout's gravity.
/// Frames are hand-computed from AOSP `RelativeLayout.onMeasure`.
@MainActor
final class AyuRelativeLayoutTests: XCTestCase {
    private typealias Child = AyuBridgeRelativeLayout.Child
    private static let name = "android.widget.RelativeLayout"
    private static let params = "android.widget.RelativeLayout$LayoutParams"

    private func gravity(_ value: Int64) throws -> AyuBridgeViewGravity { try AyuBridgeViewGravity(.integer(value)) }

    func testChildrenStandAtTheCornerAndTheGravityMovesThemAsOneBlock() throws {
        let children = [Child(size: CGSize(width: 40, height: 20), margins: (0, 0, 0, 0)), Child(size: CGSize(width: 10, height: 50), margins: (4, 6, 2, 0))]
        let container = CGSize(width: 200, height: 100)
        func frames(_ value: Int64, rightToLeft: Bool = false) throws -> [CGRect] {
            AyuBridgeRelativeLayout.place(children, container: container, gravity: try self.gravity(value), rightToLeft: rightToLeft)
        }
        let corner = [CGRect(x: 0, y: 0, width: 40, height: 20), CGRect(x: 4, y: 6, width: 10, height: 50)]
        XCTAssertEqual(try frames(0), corner)
        XCTAssertEqual(try frames(0x0080_0003 | 0x30), corner)                        // START | TOP, the default
        // The block is 40 by 56 (the second child with its margins is 16 by 56).
        XCTAssertEqual(try frames(17), corner.map { $0.offsetBy(dx: 80, dy: 22) })    // CENTER
        XCTAssertEqual(try frames(1), corner.map { $0.offsetBy(dx: 80, dy: 0) })      // CENTER_HORIZONTAL
        XCTAssertEqual(try frames(16), corner.map { $0.offsetBy(dx: 0, dy: 22) })     // CENTER_VERTICAL
        XCTAssertEqual(try frames(5 | 80), corner.map { $0.offsetBy(dx: 160, dy: 44) }) // RIGHT | BOTTOM
        XCTAssertEqual(try frames(0x0080_0005), corner.map { $0.offsetBy(dx: 160, dy: 0) }) // END
        XCTAssertEqual(try frames(0x0080_0005, rightToLeft: true), corner)
        XCTAssertEqual(try frames(0x0080_0003, rightToLeft: true), corner.map { $0.offsetBy(dx: 160, dy: 0) })
        // A block larger than the layout is centred past its edges, as `Gravity.apply` does without a clip flag.
        XCTAssertEqual(AyuBridgeRelativeLayout.place([Child(size: CGSize(width: 300, height: 20), margins: (0, 0, 0, 0))], container: container,
                                                    gravity: try self.gravity(17), rightToLeft: false), [CGRect(x: -50, y: 40, width: 300, height: 20)])
        XCTAssertEqual(AyuBridgeRelativeLayout.place([], container: container, gravity: try self.gravity(17), rightToLeft: false), [])
    }

    func testTheHostLaysARelativeLayoutOut() async throws {
        let host = try await AyuMemberTestHost()
        let layout = try await host.construct(Self.name)
        let first = try await host.construct("android.view.View")
        let second = try await host.construct("android.view.View")
        let wide = try await host.construct(Self.params, [.integer(60), .integer(30)])
        _ = try await host.invoke(layout, "addView", [first, wide])
        // Without LayoutParams a child wraps its content, as `generateDefaultLayoutParams` says.
        _ = try await host.invoke(layout, "addView", [second])
        let generated = try await host.invoke(second, "getLayoutParams")
        XCTAssertEqual(generated["$class"], .string(Self.params))
        ayuExpect(try await host.call("java.get_field", ["target": generated, "name": .string("width")]), .integer(-2))
        _ = try await host.invoke(layout, "setPadding", [.integer(10), .integer(10), .integer(10), .integer(10)])
        let root = try await host.mount(layout, size: CGSize(width: 240, height: 160))
        XCTAssertEqual(root.bridgeChildren.map(\.frame), [CGRect(x: 10, y: 10, width: 60, height: 30), CGRect(x: 10, y: 10, width: 0, height: 0)])
        _ = try await host.invoke(layout, "setGravity", [.integer(17)])
        try await host.flush(layout)
        // Content box 220 by 140, block 60 by 30: moved by 80 and 55.
        XCTAssertEqual(root.bridgeChildren.map(\.frame), [CGRect(x: 90, y: 65, width: 60, height: 30), CGRect(x: 90, y: 65, width: 0, height: 0)])
        // Margins belong to the block.
        let margins = try await host.construct(Self.params, [.integer(60), .integer(30)])
        _ = try await host.invoke(margins, "setMargins", [.integer(20), .integer(0), .integer(0), .integer(10)])
        _ = try await host.invoke(first, "setLayoutParams", [margins])
        try await host.flush(layout)
        XCTAssertEqual(root.bridgeChildren[0].frame, CGRect(x: 100, y: 60, width: 60, height: 30))
        // A wrapping layout is as large as its block.
        XCTAssertEqual(root.sizeThatFits(CGSize(width: 240, height: 160)), CGSize(width: 100, height: 60))
    }

    func testRulesAndOtherLayoutsParamsAreRefused() async throws {
        let host = try await AyuMemberTestHost()
        let layout = try await host.construct(Self.name)
        let child = try await host.construct("android.view.View")
        let params = try await host.construct(Self.params, [.integer(-2), .integer(-2)])
        ayuExpect(try await host.call("java.member", ["target": AyuMemberTestHost.type(Self.params), "name": .string("MATCH_PARENT")])["value"], .integer(-1))
        for rule in ["addRule", "removeRule", "getRules", "alignWithParent"] {
            let refused = await host.failure { try await host.call("java.member", ["target": params, "name": .string(rule)]) }
            XCTAssertEqual(refused, "UNSUPPORTED_API", rule)
        }
        for constant in ["CENTER_IN_PARENT", "ALIGN_PARENT_RIGHT", "BELOW", "TRUE"] {
            let refused = await host.failure { try await host.call("java.member", ["target": AyuMemberTestHost.type(Self.name), "name": .string(constant)]) }
            XCTAssertEqual(refused, "UNSUPPORTED_API", constant)
        }
        let gravity = await host.failure { try await host.call("java.get_field", ["target": params, "name": .string("gravity")]) }
        XCTAssertNotNil(gravity)
        let frame = try await host.construct("android.widget.FrameLayout$LayoutParams", [.integer(-2), .integer(-2)])
        let mismatched = await host.failure { try await host.invoke(layout, "addView", [child, frame]) }
        XCTAssertEqual(mismatched, "INVALID_ARGUMENTS")
        let other = try await host.construct("android.widget.FrameLayout")
        let foreign = await host.failure { try await host.invoke(other, "addView", [child, params]) }
        XCTAssertEqual(foreign, "INVALID_ARGUMENTS")
        let getter = await host.failure { try await host.invoke(layout, "getGravity") }
        XCTAssertEqual(getter, "UNSUPPORTED_API")
    }
}
