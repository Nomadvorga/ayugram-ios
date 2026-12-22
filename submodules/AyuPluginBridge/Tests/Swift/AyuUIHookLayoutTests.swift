import UIKit
@preconcurrency import XCTest
@testable import AyuPluginBridge

/// Native originals behind `_ayu_ui_layout`: compare the Java handles with the mounted UIKit tree.
@MainActor
final class AyuUIHookLayoutTests: XCTestCase {
    private let frame = "android.widget.FrameLayout"
    private let leaf = "android.view.View"

    func testFrameLayoutInsertionOrderClippingAndDetachment() async throws {
        let host = try await AyuMemberTestHost()
        let layout = try await host.construct(self.frame)
        let back = try await host.construct(self.leaf)
        let front = try await host.construct(self.leaf)
        let middle = try await host.construct(self.leaf)
        let badge = try await host.construct(self.leaf)
        let params = try await host.construct(self.frame + "$LayoutParams", [.integer(28), .integer(12)])
        let small = try await host.construct(self.frame + "$LayoutParams", [.integer(10), .integer(8)])
        _ = try await host.invoke(layout, "addView", [front])
        _ = try await host.invoke(layout, "addView", [back, .integer(0)])
        _ = try await host.invoke(layout, "addView", [badge, small])
        _ = try await host.invoke(layout, "addView", [middle, .integer(1), params])
        let root = try await host.mount(layout)
        ayuExpect(try await host.invoke(layout, "getChildCount"), .integer(4))
        for (index, child) in [back, middle, front, badge].enumerated() {
            ayuExpect(try await host.invoke(layout, "getChildAt", [.integer(Int64(index))]), child)
        }
        ayuExpect(try await host.invoke(layout, "getChildAt", [.integer(4)]), .null)
        XCTAssertEqual(root.bridgeChildren.map(\.frame.size), [root.bounds.size, CGSize(width: 28, height: 12),
                                                             root.bounds.size, CGSize(width: 10, height: 8)])
        for clips in [true, false] {
            _ = try await host.invoke(layout, "setClipChildren", [.bool(clips)])
            ayuExpect(try await host.invoke(layout, "getClipChildren"), .bool(clips))
            XCTAssertEqual(root.clipsToBounds, clips)
        }
        let children = root.bridgeChildren
        _ = try await host.invoke(layout, "removeView", [middle])
        try await host.flush(layout)
        XCTAssertNil(children[1].superview)
        ayuExpect(try await host.invoke(layout, "getChildAt", [.integer(1)]), front)
        _ = try await host.invoke(layout, "removeAllViews")
        try await host.flush(layout)
        XCTAssertTrue(children.allSatisfy { $0.superview == nil })
        ayuExpect(try await host.invoke(layout, "getChildCount"), .integer(0))
    }

    func testWeightedLineChangesAxisInsideBottomRightRelativeBlock() async throws {
        let host = try await AyuMemberTestHost()
        let layout = try await host.construct("android.widget.RelativeLayout")
        let line = try await host.construct("android.widget.LinearLayout")
        let box = try await host.construct("android.widget.RelativeLayout$LayoutParams", [.integer(120), .integer(80)])
        _ = try await host.invoke(layout, "addView", [line, box])
        let child = try await host.construct(self.leaf)
        let weighted = try await host.construct("android.widget.LinearLayout$LayoutParams", [.integer(20), .integer(20), .number(1)])
        _ = try await host.invoke(line, "addView", [child, weighted])
        _ = try await host.invoke(line, "setWeightSum", [.number(2.5)])
        _ = try await host.invoke(line, "setGravity", [.integer(17)]) // CENTER
        let root = try await host.mount(layout, size: CGSize(width: 200, height: 100))
        let nativeLine = try XCTUnwrap(root.bridgeChildren.first)
        let item = try XCTUnwrap(nativeLine.bridgeChildren.first)
        ayuExpect(try await host.invoke(line, "getGravity"), .integer(17))
        ayuExpect(try await host.invoke(line, "getWeightSum"), .number(2.5))
        XCTAssertEqual(item.frame, CGRect(x: 30, y: 30, width: 60, height: 20))
        _ = try await host.invoke(layout, "setGravity", [.integer(85)]) // RIGHT | BOTTOM
        _ = try await host.invoke(line, "setOrientation", [.integer(1)])
        try await host.flush(layout)
        ayuExpect(try await host.invoke(line, "getOrientation"), .integer(1))
        XCTAssertEqual(nativeLine.frame, CGRect(x: 80, y: 20, width: 120, height: 80))
        // Now 60 points remain on the vertical axis; the child receives 60 / 2.5.
        XCTAssertEqual(item.frame, CGRect(x: 50, y: 18, width: 20, height: 44))
    }

    func testScrollOverridesEnforceOneChildAndClampToItsExtent() async throws {
        let host = try await AyuMemberTestHost()
        let scroll = try await host.construct("android.widget.ScrollView")
        let root = try await host.mount(scroll, size: CGSize(width: 120, height: 80))
        let viewport = try XCTUnwrap(root.scrollingView)
        let short = try await host.construct(self.frame + "$LayoutParams", [.integer(-1), .integer(30)])
        let tall = try await host.construct(self.frame + "$LayoutParams", [.integer(-1), .integer(210)])
        let other = try await host.construct(self.leaf)
        let variants: [[AyuBridgeValue]] = [[], [.integer(0)], [short], [.integer(0), tall]]
        for suffix in variants {
            let child = try await host.construct(self.leaf)
            _ = try await host.invoke(scroll, "addView", [child] + suffix)
            let error = await host.failure { try await host.invoke(scroll, "addView", [other] + suffix) }
            XCTAssertEqual(error, "INVALID_STATE")
            try await host.flush(scroll)
            let content = try XCTUnwrap(root.bridgeChildren.first)
            XCTAssertTrue(content.superview === viewport)
            ayuExpect(try await host.invoke(scroll, "getChildAt", [.integer(0)]), child)
            if suffix == [short] {
                XCTAssertEqual(content.bounds.height, 30)
                _ = try await host.invoke(scroll, "setFillViewport", [.bool(true)])
                try await host.flush(scroll)
                ayuExpect(try await host.invoke(scroll, "isFillViewport"), .bool(true))
                XCTAssertEqual(content.bounds.height, 80)
            } else if suffix.count == 2 {
                XCTAssertEqual(viewport.contentSize.height, 210)
                _ = try await host.invoke(scroll, "scrollTo", [.integer(0), .integer(500)])
                try await host.flush(scroll)
                XCTAssertEqual(viewport.contentOffset, CGPoint(x: 0, y: 130))
                let pan = AyuTestRecordingPan()
                viewport.addGestureRecognizer(pan)
                pan.changes = []
                _ = try await host.invoke(scroll, "requestDisallowInterceptTouchEvent", [.bool(true)])
                try await host.flush(scroll)
                XCTAssertEqual(pan.changes, [false, true])
            }
            _ = try await host.invoke(scroll, "removeView", [child])
            try await host.flush(scroll)
            XCTAssertNil(content.superview)
        }
    }
}
