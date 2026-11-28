import Foundation
import UIKit
import XCTest
@testable import AyuPluginBridge

/// A drag game's touch path through the real SDK: a `dynamic_proxy` touch listener reads the event, asks its
/// parent not to intercept, locates its board on the screen and moves a view, as the corpus games do.
@MainActor
final class AyuPluginEndToEndTouchTests: XCTestCase {
    func testADragReachesThePluginInScreenCoordinates() async throws {
        let stack = try AyuEndToEnd.shared()
        stack.bindApplication()
        let id = try await stack.start(AyuEndToEnd.source(id: "e2e_touch_drag", """
        import time
        from android.graphics import Color
        from android.graphics.drawable import GradientDrawable
        from android.view import MotionEvent, View
        from android.widget import FrameLayout, LinearLayout
        from base_plugin import BasePlugin
        from java import dynamic_proxy
        from org.telegram.messenger import AndroidUtilities, ApplicationLoader

        \(AyuEndToEnd.recorder)


        class BoardTouch(dynamic_proxy(View.OnTouchListener)):
            def __init__(self, plugin):
                super().__init__()
                self.plugin = plugin
                self.seen = []
                self.spent = []

            def onTouch(self, v, event):
                started = time.perf_counter()
                action = event.getAction() & MotionEvent.ACTION_MASK
                raw_x, raw_y = event.getRawX(), event.getRawY()
                if action == MotionEvent.ACTION_DOWN:
                    v.getParent().requestDisallowInterceptTouchEvent(True)
                location = [0, 0]
                self.plugin.board.getLocationOnScreen(location)
                if action == MotionEvent.ACTION_MOVE:
                    params = FrameLayout.LayoutParams(20, 20)
                    params.leftMargin = int(raw_x - location[0])
                    params.topMargin = int(raw_y - location[1])
                    self.plugin.piece.setLayoutParams(params)
                    background = GradientDrawable()
                    background.setColor(Color.argb(120, 255, 80, 80))
                    background.setCornerRadius(AndroidUtilities.dp(3))
                    self.plugin.piece.setBackground(background)
                self.seen.append([action, event.getX(), event.getY(), raw_x - location[0], raw_y - location[1],
                                  event.getEventTime() - event.getDownTime(), type(raw_x).__name__])
                self.spent.append(time.perf_counter() - started)
                if action in (MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL):
                    self.plugin.set_setting("spent_ms", [round(value * 1000, 2) for value in self.spent])
                    self.plugin.set_setting("touches", self.seen)
                return True


        class TouchPlugin(Recorder, BasePlugin):
            def on_plugin_load(self):
                context = ApplicationLoader.applicationContext
                self.root = FrameLayout(context)
                row = LinearLayout(context)
                self.board = FrameLayout(context)
                params = LinearLayout.LayoutParams(120, 80)
                params.setMargins(10, 20, 0, 0)
                row.addView(self.board, params)
                self.root.addView(row)
                self.piece = View(context)
                self.board.addView(self.piece, FrameLayout.LayoutParams(20, 20))
                self.listener = BoardTouch(self)
                self.board.setOnTouchListener(self.listener)
                self.set_setting("root", [self.root._handle, self.root._class_name])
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
        let board = try XCTUnwrap(native.bridgeChildren.first?.bridgeChildren.first)
        XCTAssertEqual(board.frame, CGRect(x: 10, y: 20, width: 120, height: 80))
        // The dialog's scroll view around the plugin's view.
        let scroll = UIScrollView(frame: container.frame)
        scroll.addSubview(container)
        let pan = AyuTestRecordingPan()
        scroll.addGestureRecognizer(pan)

        let touch = AyuTestTouch(root: scroll, point: CGPoint(x: 25, y: 30), time: 100)
        board.touchesBegan([touch], with: nil)
        for step in 1...6 {
            touch.point = CGPoint(x: 25 + CGFloat(step) * 4, y: 30 + CGFloat(step) * 2); touch.time += 0.016
            board.touchesMoved([touch], with: nil)
            // One position per frame, each handled before the next: none is skipped.
            try await Task.sleep(nanoseconds: 60_000_000)
        }
        touch.time += 0.016
        board.touchesEnded([touch], with: nil)

        let touches = await stack.waitForStored(id, "touches")
        let rows = try XCTUnwrap(touches.array)
        func cell(_ row: Int, _ column: Int) -> AyuBridgeValue { rows[row].array?[column] ?? .null }
        XCTAssertEqual(rows.indices.map { cell($0, 0) }, [.integer(0)] + Array(repeating: .integer(2), count: 6) + [.integer(1)], "\(touches)")
        // Local and screen-relative positions agree once the board's screen location is taken off.
        ayuExpect(cell(0, 1), .number(15)); ayuExpect(cell(0, 2), .number(10))
        ayuExpect(cell(0, 3), .number(15)); ayuExpect(cell(0, 4), .number(10))
        ayuExpect(cell(6, 1), .number(39)); ayuExpect(cell(6, 3), .number(39)); ayuExpect(cell(6, 4), .number(22))
        ayuExpect(cell(7, 5), .number(112))
        XCTAssertEqual(cell(0, 6), .string("float"))
        // The plugin's request reached the scroll view around it, and the last MOVE moved the piece.
        XCTAssertEqual(pan.changes, [false, true])
        _ = try await stack.host(id, "java.invoke", ["target": root, "name": .string("getWidth"), "args": .array([])])
        let piece = try XCTUnwrap(board.bridgeChildren.first)
        XCTAssertEqual(piece.frame.origin, CGPoint(x: 39, y: 22))
        XCTAssertNil(stack.record(id)?.error)
        await stack.remove(id)
    }
}
